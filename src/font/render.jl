# Helpers of `render_glyphs!` (in api.jl), which renders glyphs with
# FreeType. Nothing of FreeType's outlives a call: each one makes a FreeType
# library, opens the face on the font's bytes, renders the glyphs it was
# asked for, and frees it all again.

_check_ft(code, what::String) = code == 0 || error("FreeType: $what failed (error $code)")

const FT_PIXEL_MODE_GRAY = 2

# Light hinting snaps glyphs to the pixel grid vertically only, which keeps
# text crisp without distorting the shapes of its letters, and leaves the
# advances alone, so layout does not need FreeType. Bitmaps embedded in the
# font are not used: some fonts have them in black and white only.
const LOAD_FLAGS = Int32(FT.FT_LOAD_RENDER) | FT.FT_LOAD_TARGET_LIGHT | FT.FT_LOAD_NO_BITMAP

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
