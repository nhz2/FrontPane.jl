# The glyph atlas: one grayscale image that holds every glyph that has been
# drawn, as coverage (how much of each pixel the glyph covers).

# A bitmap in the atlas, and where it goes relative to the pen position on
# the baseline.
struct Glyph
    u::Float32          # top-left corner of the bitmap in the atlas, in texels
    v::Float32
    width::Int32        # size of the bitmap in pixels; zero for a blank glyph
    height::Int32
    left::Int32         # from the pen to the left edge of the bitmap
    top::Int32          # from the baseline up to the top edge of the bitmap
end

const ATLAS_WIDTH = 1024
const ATLAS_INITIAL_HEIGHT = 256
const ATLAS_MAX_HEIGHT = 8192

# A glyph in the atlas is known by its face's `id`, its size (see
# `font_size_key`) and its number in the face. The key holds no reference to the
# font, so the atlas keeps no font alive, and fonts made from the same bytes
# share glyphs.
const GlyphKey = Tuple{UInt128,Int32,UInt32}

# One glyph of a string that is being drawn, as `layout_text` placed it.
struct PlacedGlyph
    face::Int32         # in `font.faces`
    glyph::UInt32
    x::Int32            # where to draw it from the start of the text, in whole pixels
    rise::Int32         # how far above the baseline, in whole pixels; zero but for marks
end

# A `GlyphAtlas` is the window's one texture: the image that text, and anything
# given to `append_texture!`, is drawn from. Glyphs are added to it
# the first time they are drawn, at the exact size they are needed, so text
# is sharp at any size; the atlas grows as required, and `clear_atlas!`
# empties it. Every window owns one and uploads it as its texture whenever it
# has changed (see `done_drawing!`).
mutable struct GlyphAtlas
    pixels::Matrix{UInt8}       # [row, column]
    shelf_x::Int                # where the next glyph goes: glyphs fill a row ("shelf")
    shelf_y::Int                # from left to right, then a new shelf starts below
    shelf_height::Int
    version::Int                # bumped whenever `pixels` changes
    const glyphs::Dict{GlyphKey,Glyph}
    const discs::Dict{Int,Glyph}              # filled discs by radius, for rounded corners
    const checks::Dict{Int,Glyph}             # check marks by size
    # Scratch space for `draw_text!`.
    const placed::Vector{PlacedGlyph}
    const missing_glyphs::Vector{UInt32}
    const bitmaps::GlyphBitmaps
    const vertices::Vector{Vertex}

    function GlyphAtlas()
        atlas = new(Matrix{UInt8}(undef, 0, 0), 0, 0, 0, 0, Dict{GlyphKey,Glyph}(),
                    Dict{Int,Glyph}(), Dict{Int,Glyph}(),
                    PlacedGlyph[], UInt32[], GlyphBitmaps(), Vertex[])
        return _reset!(atlas)
    end
end

# Empty the atlas and make it as new.
function _reset!(atlas::GlyphAtlas)
    pixels = zeros(UInt8, ATLAS_INITIAL_HEIGHT, ATLAS_WIDTH)
    # A block of full coverage in the corner, so that triangles whose
    # texture coordinates are all (0, 0) are drawn in their plain vertex
    # colors. It is three texels wide so that bilinear sampling near the
    # corner never picks up a glyph.
    pixels[1:3, 1:3] .= 0xff
    atlas.pixels = pixels
    atlas.shelf_x, atlas.shelf_y, atlas.shelf_height = 4, 0, 4
    atlas.version += 1
    empty!(atlas.glyphs)
    empty!(atlas.discs)
    empty!(atlas.checks)
    return atlas
end

Base.show(io::IO, atlas::GlyphAtlas) =
    print(io, "GlyphAtlas(", size(atlas.pixels, 2), "×", size(atlas.pixels, 1), ", ",
          length(atlas.glyphs), " glyphs)")

# Find room for a `width` × `height` bitmap and return its top-left corner,
# zero-based. Bitmaps are kept one texel apart so they cannot bleed into each
# other.
function _allocate!(atlas::GlyphAtlas, width::Int, height::Int)
    width + 1 <= ATLAS_WIDTH || error("a glyph of $width pixels is too wide for the glyph atlas")
    if atlas.shelf_x + width + 1 > ATLAS_WIDTH
        atlas.shelf_y += atlas.shelf_height + 1
        atlas.shelf_x = 0
        atlas.shelf_height = 0
    end
    needed = atlas.shelf_y + height + 1
    if needed > size(atlas.pixels, 1)
        needed <= ATLAS_MAX_HEIGHT || error(
            "the glyph atlas is full; too many different glyphs and sizes have been drawn " *
            "(`clear_atlas!` empties it)")
        new_height = min(ATLAS_MAX_HEIGHT, max(needed, 2 * size(atlas.pixels, 1)))
        pixels = zeros(UInt8, new_height, ATLAS_WIDTH)
        # Glyphs keep their place, and coordinates are in texels, so everything
        # already laid out stays valid.
        pixels[1:size(atlas.pixels, 1), :] .= atlas.pixels
        atlas.pixels = pixels
    end
    corner = (atlas.shelf_x, atlas.shelf_y)
    atlas.shelf_x += width + 1
    atlas.shelf_height = max(atlas.shelf_height, height)
    return corner
end

# Put bitmap `i` of `bitmaps` in the atlas.
function _store_glyph!(atlas::GlyphAtlas, bitmaps::GlyphBitmaps, i::Int)
    width, height = Int(bitmaps.widths[i]), Int(bitmaps.heights[i])
    (width == 0 || height == 0) && return Glyph(0, 0, 0, 0, 0, 0)
    x0, y0 = _allocate!(atlas, width, height)
    pixels, source, start = atlas.pixels, bitmaps.pixels, bitmaps.offsets[i] - 1
    for row in 1:height, column in 1:width
        pixels[y0 + row, x0 + column] = source[start + (row - 1) * width + column]
    end
    atlas.version += 1
    return Glyph(x0, y0, width, height, bitmaps.lefts[i], bitmaps.tops[i])
end

# Make sure that every glyph in `placed` is in the atlas, rendering those that
# are not: all those of one face at once.
function _add_glyphs!(atlas::GlyphAtlas, font::Font, size_key::Int32, placed::Vector{PlacedGlyph})
    for (number, face) in enumerate(font.faces)
        wanted = empty!(atlas.missing_glyphs)
        for p in placed
            p.face == number && !haskey(atlas.glyphs, (face.id, size_key, p.glyph)) &&
                push!(wanted, p.glyph)
        end
        isempty(wanted) && continue
        unique!(sort!(wanted))
        bitmaps = render_glyphs!(atlas.bitmaps, face, size_key, wanted)
        for i in eachindex(wanted)
            atlas.glyphs[(face.id, size_key, wanted[i])] = _store_glyph!(atlas, bitmaps, i)
        end
    end
    return
end
