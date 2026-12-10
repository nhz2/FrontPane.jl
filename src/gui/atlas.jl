# The glyph atlas: one image that holds every glyph that has been drawn, in
# colors with their alpha multiplied in, in linear light, and then
# sRGB-encoded, as `GlyphBitmaps` has them. A plain glyph is white, with its
# coverage as alpha; the vertex color makes it the text's color.

# A bitmap in the atlas.
struct Glyph
    u::Float32          # top-left corner of the bitmap in the atlas, in texels
    v::Float32
    width::Int32        # size of the bitmap in pixels; zero for a blank glyph
    height::Int32
end

const ATLAS_WIDTH = 1024
const ATLAS_INITIAL_HEIGHT = 256
const ATLAS_MAX_HEIGHT = 131072

# A glyph in the atlas is known by its face's `id`, its size (see
# `font_size_key`) and its number in the face. The key holds no reference to the
# font, so the atlas keeps no font alive, and fonts made from the same bytes
# share glyphs.
const GlyphKey = Tuple{UInt128,Int32,UInt32}

# One glyph of a string that is being drawn, as `layout_text` placed it: its
# bitmap, in whole pixels.
struct PlacedGlyph
    face::Int32         # in `font.faces`
    glyph::UInt32
    color::Bool         # in its own colors, not the text's
    left::Int32         # from the start of the text to the left edge
    top::Int32          # from the baseline up to the top edge
    width::Int32
    height::Int32
end

# A `GlyphAtlas` is the window's one texture: the image that text, and anything
# given to `add_to_atlas!`, is drawn from. Glyphs are added to it
# the first time they are drawn, at the exact size they are needed, so text
# is sharp at any size; the atlas grows as required, and `clear_atlas!`
# empties it. Every window owns one and uploads the rows of it that have
# changed as its texture (see `_upload_atlas!`).
mutable struct GlyphAtlas
    pixels::Matrix{RGBA{N0f8}}  # [column, row], so that each row is together, as the GPU takes them
    shelf_x::Int                # where the next glyph goes: glyphs fill a row ("shelf")
    shelf_y::Int                # from left to right, then a new shelf starts below
    shelf_height::Int
    version::Int                # bumped whenever `pixels` changes
    dirty_top::Int              # the rows that have changed since the last upload,
    dirty_bottom::Int           # zero-based, from `dirty_top` to before `dirty_bottom`
    const glyphs::Dict{GlyphKey,Glyph}
    const discs::Dict{Int,Glyph}              # filled discs by radius, for rounded corners
    const checks::Dict{Int,Glyph}             # check marks by size
    # Scratch space for `draw_text!`.
    const placed::Vector{PlacedGlyph}
    const missing_glyphs::Vector{UInt32}
    const bitmaps::GlyphBitmaps
    const vertices::Vector{Vertex}

    function GlyphAtlas()
        atlas = new(Matrix{RGBA{N0f8}}(undef, 0, 0), 0, 0, 0, 0, 0, 0, Dict{GlyphKey,Glyph}(),
                    Dict{Int,Glyph}(), Dict{Int,Glyph}(),
                    PlacedGlyph[], UInt32[], GlyphBitmaps(), Vertex[])
        return _reset!(atlas)
    end
end

const OPAQUE_WHITE = RGBA{N0f8}(1, 1, 1, 1)

# Empty the atlas and make it as new.
function _reset!(atlas::GlyphAtlas)
    pixels = zeros(RGBA{N0f8}, ATLAS_WIDTH, ATLAS_INITIAL_HEIGHT)
    # A block of opaque white in the corner, so that triangles whose texture
    # coordinates are all (0, 0) are drawn in their plain vertex colors. It
    # is three texels wide so that bilinear sampling near the corner never
    # picks up a glyph.
    pixels[1:3, 1:3] .= OPAQUE_WHITE
    atlas.pixels = pixels
    atlas.shelf_x, atlas.shelf_y, atlas.shelf_height = 4, 0, 4
    atlas.version += 1
    _changed!(atlas, 0, ATLAS_INITIAL_HEIGHT)
    empty!(atlas.glyphs)
    empty!(atlas.discs)
    empty!(atlas.checks)
    return atlas
end

Base.show(io::IO, atlas::GlyphAtlas) =
    print(io, "GlyphAtlas(", size(atlas.pixels, 1), "×", size(atlas.pixels, 2), ", ",
          length(atlas.glyphs), " glyphs)")

# Note that rows `top` to before `bottom` (zero-based) have changed, for
# `_upload_atlas!`.
function _changed!(atlas::GlyphAtlas, top::Int, bottom::Int)
    atlas.dirty_top = min(atlas.dirty_top, top)
    atlas.dirty_bottom = max(atlas.dirty_bottom, bottom)
    atlas.version += 1
    return
end

# The rows that are in use, or may be sampled: those of every shelf, and the
# empty row below the last one.
_used_rows(atlas::GlyphAtlas) = min(size(atlas.pixels, 2), atlas.shelf_y + atlas.shelf_height + 1)

# Room for a `width` × `height` bitmap at `x0`, `y0`, zero-based, has been
# filled: note that its rows have changed, and the empty row below it, which
# bilinear sampling at its bottom edge reads, and which may not have been
# uploaded yet.
_filled!(atlas::GlyphAtlas, x0::Int, y0::Int, height::Int) =
    _changed!(atlas, y0, min(y0 + height + 1, size(atlas.pixels, 2)))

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
    if needed > size(atlas.pixels, 2)
        needed <= ATLAS_MAX_HEIGHT || error(
            "the glyph atlas is full; too many different glyphs and sizes have been drawn " *
            "(`clear_atlas!` empties it)")
        new_height = min(ATLAS_MAX_HEIGHT, max(needed, 2 * size(atlas.pixels, 2)))
        pixels = zeros(RGBA{N0f8}, ATLAS_WIDTH, new_height)
        # Glyphs keep their place, and coordinates are in texels, so everything
        # already laid out stays valid. The texture is made anew, with every
        # row in use.
        copyto!(pixels, atlas.pixels)
        atlas.pixels = pixels
        atlas.version += 1
    end
    corner = (atlas.shelf_x, atlas.shelf_y)
    atlas.shelf_x += width + 1
    atlas.shelf_height = max(atlas.shelf_height, height)
    return corner
end

# Put bitmap `i` of `bitmaps` in the atlas.
function _store_glyph!(atlas::GlyphAtlas, bitmaps::GlyphBitmaps, i::Int)
    width, height = Int(bitmaps.widths[i]), Int(bitmaps.heights[i])
    (width == 0 || height == 0) && return Glyph(0, 0, 0, 0)
    x0, y0 = _allocate!(atlas, width, height)
    pixels, source, start = atlas.pixels, bitmaps.pixels, bitmaps.offsets[i] - 1
    for row in 1:height
        copyto!(pixels, (y0 + row - 1) * ATLAS_WIDTH + x0 + 1, source, start + (row - 1) * width + 1, width)
    end
    _filled!(atlas, x0, y0, height)
    return Glyph(x0, y0, width, height)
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
