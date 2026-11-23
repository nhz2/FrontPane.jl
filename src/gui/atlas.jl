# The glyph atlas: one grayscale image that holds every glyph that has been
# drawn, as coverage (how much of each pixel the glyph covers).

# One rasterized glyph: where its bitmap sits in the atlas, where the bitmap
# goes relative to the pen position on the baseline, and how far the pen moves.
struct Glyph
    u::Float32          # top-left corner of the bitmap in the atlas, in texels
    v::Float32
    width::Int32        # size of the bitmap in pixels; zero for a blank glyph
    height::Int32
    left::Int32         # from the pen to the left edge of the bitmap
    top::Int32          # from the baseline up to the top edge of the bitmap
    advance::Float32
end

const ATLAS_WIDTH = 1024
const ATLAS_INITIAL_HEIGHT = 256
const ATLAS_MAX_HEIGHT = 8192

# A `GlyphAtlas` is the window's one texture: the image that text, and anything
# given to `append_texture!`, is drawn from. Glyphs are added to it
# the first time they are drawn or measured, at the exact size they are
# needed, so text is sharp at any size; the atlas grows as required. Every
# window owns one, shared by all of its fonts, and uploads it as its texture
# whenever it has changed (see `done_drawing!`).
mutable struct GlyphAtlas
    pixels::Matrix{UInt8}       # [row, column]
    shelf_x::Int                # where the next glyph goes: glyphs fill a row ("shelf")
    shelf_y::Int                # from left to right, then a new shelf starts below
    shelf_height::Int
    version::Int                # bumped whenever `pixels` changes
    const glyphs::IdDict{Font,Dict{Tuple{Int32,UInt32},Glyph}}
    const discs::Dict{Int,Glyph}              # filled discs by radius, for rounded corners
    const checks::Dict{Int,Glyph}             # check marks by size
    const vertices::Vector{Vertex}            # scratch space for `draw_text!`

    function GlyphAtlas()
        pixels = zeros(UInt8, ATLAS_INITIAL_HEIGHT, ATLAS_WIDTH)
        # A block of full coverage in the corner, so that triangles whose
        # texture coordinates are all (0, 0) are drawn in their plain vertex
        # colors. It is three texels wide so that bilinear sampling near the
        # corner never picks up a glyph.
        pixels[1:3, 1:3] .= 0xff
        return new(pixels, 4, 0, 4, 1, IdDict{Font,Dict{Tuple{Int32,UInt32},Glyph}}(),
                   Dict{Int,Glyph}(), Dict{Int,Glyph}(),
                   Vertex[])
    end
end

Base.show(io::IO, atlas::GlyphAtlas) =
    print(io, "GlyphAtlas(", size(atlas.pixels, 2), "×", size(atlas.pixels, 1), ", ",
          sum(length, values(atlas.glyphs); init = 0), " glyphs)")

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
            "the glyph atlas is full; too many different glyphs and sizes have been drawn")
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

const FT_PIXEL_MODE_GRAY = 2

# Light hinting snaps glyphs to the pixel grid vertically only, which keeps
# text crisp without distorting the shapes of its letters.
const LOAD_FLAGS = Int32(FT.FT_LOAD_RENDER) | FT.FT_LOAD_TARGET_LIGHT

# A distance of `value / unit` pixels as a whole number of them. It is
# rounded up, since letters that are a little too far apart read better than
# ones that touch, unless it is less than a tenth of a pixel over.
_whole_pixels(value::Integer, unit::Integer) = cld(value - unit ÷ 10, unit)

function _rasterize!(atlas::GlyphAtlas, font::Font, size_key::Int32, index::UInt32)
    _set_size!(font, size_key)
    _check_ft(FT.FT_Load_Glyph(font.face, index, LOAD_FLAGS), "FT_Load_Glyph")
    slot = unsafe_load(unsafe_load(font.face).glyph)
    bitmap = slot.bitmap
    # Glyphs are drawn on whole pixels, so the advance is a whole number of
    # them: the same letters are then evenly spaced. It is the unhinted
    # advance, which is in 1/65536 pixel.
    advance = Float32(_whole_pixels(slot.linearHoriAdvance, 65536))
    width, height = Int(bitmap.width), Int(bitmap.rows)
    if width == 0 || height == 0 || bitmap.pixel_mode != FT_PIXEL_MODE_GRAY
        return Glyph(0, 0, 0, 0, 0, 0, advance)
    end
    x0, y0 = _allocate!(atlas, width, height)
    pixels = atlas.pixels
    for row in 1:height
        source = bitmap.buffer + (row - 1) * bitmap.pitch
        for column in 1:width
            pixels[y0 + row, x0 + column] = unsafe_load(source, column)
        end
    end
    atlas.version += 1
    return Glyph(x0, y0, width, height, slot.bitmap_left, slot.bitmap_top, advance)
end

function _glyph(atlas::GlyphAtlas, font::Font, size_key::Int32, index::UInt32)
    cache = get!(() -> Dict{Tuple{Int32,UInt32},Glyph}(), atlas.glyphs, font)::Dict{Tuple{Int32,UInt32},Glyph}
    return get!(() -> _rasterize!(atlas, font, size_key, index), cache, (size_key, index))
end
