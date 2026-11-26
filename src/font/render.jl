# Rendering glyphs with FreeType. Nothing of FreeType's outlives a call: each
# one makes a FreeType library, opens the face on the font's bytes, renders
# the glyphs it was asked for, and frees it all again.

_check_ft(code, what::String) = code == 0 || error("FreeType: $what failed (error $code)")

const FT_PIXEL_MODE_GRAY = 2

# Light hinting snaps glyphs to the pixel grid vertically only, which keeps
# text crisp without distorting the shapes of its letters, and leaves the
# advances alone, so layout does not need FreeType. Bitmaps embedded in the
# font are not used: some fonts have them in black and white only.
const LOAD_FLAGS = Int32(FT.FT_LOAD_RENDER) | FT.FT_LOAD_TARGET_LIGHT | FT.FT_LOAD_NO_BITMAP

# Rendered glyphs, as filled in by `render_glyphs!`. Glyph `i`'s bitmap is
# `widths[i] * heights[i]` bytes of coverage (0 to 255) in `pixels`, from
# `offsets[i]` on, row after row from the top.
struct GlyphBitmaps
    pixels::Vector{UInt8}
    offsets::Vector{Int}
    widths::Vector{Int32}       # zero for a glyph with nothing to draw, such as a space
    heights::Vector{Int32}
    lefts::Vector{Int32}        # from the pen to the left edge of the bitmap
    tops::Vector{Int32}         # from the baseline up to the top edge
end

GlyphBitmaps() = GlyphBitmaps(UInt8[], Int[], Int32[], Int32[], Int32[], Int32[])

function Base.empty!(b::GlyphBitmaps)
    foreach(empty!, (b.pixels, b.offsets, b.widths, b.heights, b.lefts, b.tops))
    return b
end

function _push_bitmap!(out::GlyphBitmaps, width, height, left, top)
    push!(out.offsets, length(out.pixels) + 1)
    push!(out.widths, width); push!(out.heights, height)
    push!(out.lefts, left); push!(out.tops, top)
    return
end

"""
    render_glyphs!(out::GlyphBitmaps, face::FontFace, size_key::Int32, glyphs) -> out

Replace the contents of `out` with the bitmaps of `glyphs` (glyph numbers of
`face`) at `size_key / 64` pixels, in the same order.
"""
function render_glyphs!(out::GlyphBitmaps, face::FontFace, size_key::Int32,
                        glyphs::AbstractVector{UInt32})
    empty!(out)
    for glyph in glyphs
        glyph < face.glyph_count || throw(ArgumentError(
            "glyph $glyph is not in the face, which has $(face.glyph_count)"))
    end
    isempty(glyphs) && return out
    library = Ref{FT.FT_Library}(C_NULL)
    _check_ft(FT.FT_Init_FreeType(library), "FT_Init_FreeType")
    try
        data = face.data
        handle = Ref{FT.FT_Face}(C_NULL)
        GC.@preserve data begin     # FreeType reads from it for as long as the face is open
            _check_ft(FT.FT_New_Memory_Face(library[], pointer(data), length(data), face.index, handle),
                      "FT_New_Memory_Face")
            try
                _check_ft(FT.FT_Set_Char_Size(handle[], 0, size_key, 72, 72), "FT_Set_Char_Size")
                for glyph in glyphs
                    _check_ft(FT.FT_Load_Glyph(handle[], glyph, LOAD_FLAGS), "FT_Load_Glyph")
                    _copy_bitmap!(out, unsafe_load(unsafe_load(handle[]).glyph))
                end
            finally
                FT.FT_Done_Face(handle[])
            end
        end
    finally
        FT.FT_Done_FreeType(library[])
    end
    return out
end

function _copy_bitmap!(out::GlyphBitmaps, slot::FT.FT_GlyphSlotRec)
    bitmap = slot.bitmap
    width, height, pitch = Int(bitmap.width), Int(bitmap.rows), Int(bitmap.pitch)
    if width == 0 || height == 0 || bitmap.pixel_mode != FT_PIXEL_MODE_GRAY
        _push_bitmap!(out, 0, 0, 0, 0)
        return
    end
    _push_bitmap!(out, width, height, slot.bitmap_left, slot.bitmap_top)
    start = length(out.pixels)
    resize!(out.pixels, start + width * height)
    pixels = out.pixels
    GC.@preserve pixels for row in 0:height - 1
        # With a negative pitch, the rows are stored from the bottom up.
        source = bitmap.buffer + (pitch >= 0 ? row * pitch : (height - 1 - row) * -pitch)
        unsafe_copyto!(pointer(pixels, start + row * width + 1), source, width)
    end
    return
end
