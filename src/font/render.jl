# FreeType: the boxes of a face's glyphs, read when the face is made, and
# rendering them (see `render_glyphs!` in api.jl). Nothing of FreeType's
# outlives a call: each one makes a FreeType library, opens the face on the
# font's bytes, does what it was asked, and frees it all again.
#
# Glyphs are not hinted, and FreeType does not scale them: each outline is
# loaded in design units and scaled here, to 1/64 pixel, with the same
# arithmetic that `_glyph_box` scales the boxes with. A glyph's bitmap is
# rendered into exactly the box that `_glyph_box` gives, so layout knows
# every bitmap's size and place without FreeType. Hinting would move the
# outline by amounts that only FreeType knows, and without it, opening a
# face is cheap. Bitmaps embedded in the font are not used: some fonts have
# them in black and white only.

_check_ft(code, what::String) = code == 0 || error("FreeType: $what failed (error $code)")

const FT_PIXEL_MODE_GRAY = 2

# In design units, unhinted, and never an embedded bitmap.
const LOAD_FLAGS = Int32(FT.FT_LOAD_NO_SCALE)

# Call `f(face)` with `data`'s face `index` open in FreeType.
function _with_ft_face(f::F, data::Vector{UInt8}, index::Integer) where {F}
    library = Ref{FT.FT_Library}(C_NULL)
    _check_ft(FT.FT_Init_FreeType(library), "FT_Init_FreeType")
    try
        handle = Ref{FT.FT_Face}(C_NULL)
        GC.@preserve data begin     # FreeType reads from it for as long as the face is open
            code = FT.FT_New_Memory_Face(library[], pointer(data), length(data), index, handle)
            code == 0 || _bad_font("FreeType cannot open it (error $code)")
            try
                return f(library[], handle[])
            finally
                FT.FT_Done_Face(handle[])
            end
        end
    finally
        FT.FT_Done_FreeType(library[])
    end
end

# The outline of the glyph that was loaded last, or `nothing` if it has none
# (a space, or a glyph that is only an embedded bitmap).
function _loaded_outline(handle::FT.FT_Face)
    slot = unsafe_load(unsafe_load(handle).glyph)
    slot.format == FT.FT_GLYPH_FORMAT_OUTLINE && slot.outline.n_points > 0 || return nothing
    return slot.outline
end

# The control box (the box around all the points, on the outline or not) of
# every glyph of a face, in design units, as `FontFace` keeps them. A glyph
# with no outline, or one that FreeType cannot load, has an empty box, all
# zeros, and so nothing to draw.
function _outline_boxes(data::Vector{UInt8}, index::Integer, glyph_count::Integer)
    boxes = fill((Int32(0), Int32(0), Int32(0), Int32(0)), glyph_count)
    _with_ft_face(data, index) do library, handle
        box = Ref{FT.FT_BBox}()
        for glyph in 0:glyph_count - 1
            FT.FT_Load_Glyph(handle, glyph, LOAD_FLAGS) == 0 || continue
            outline = _loaded_outline(handle)
            outline === nothing && continue
            FT.FT_Outline_Get_CBox(Ref(outline), box)
            b = box[]
            all(v -> typemin(Int32) <= v <= typemax(Int32), (b.xMin, b.yMin, b.xMax, b.yMax)) ||
                _bad_font("glyph $glyph is too large")
            boxes[glyph + 1] = (b.xMin, b.yMin, b.xMax, b.yMax)
        end
    end
    return boxes
end

# A length in design units, times `size_key`, in 1/64 pixel, to the nearest.
# It never decreases as the length grows, so the box of the scaled points of
# an outline is its scaled box.
_scale_units(value::Integer, size_key::Int64, face::FontFace) =
    _nearest_pixels(value * size_key, Int64(face.units_per_em))

# ---------------------------------------------------------------------------
# Rendering.

function Base.empty!(b::GlyphBitmaps)
    foreach(empty!, (b.pixels, b.offsets, b.widths, b.heights))
    return b
end

function _push_bitmap!(out::GlyphBitmaps, width, height)
    push!(out.offsets, length(out.pixels) + 1)
    push!(out.widths, width); push!(out.heights, height)
    return
end

# Render `glyph`'s outline into its box at `size_key`, and add it to `out`.
function _render_glyph!(out::GlyphBitmaps, library::FT.FT_Library, handle::FT.FT_Face,
                        face::FontFace, glyph::UInt32, size_key::Int64)
    left, top, width, height = _glyph_box(face, glyph, size_key)
    _push_bitmap!(out, width, height)
    width == 0 && return
    _check_ft(FT.FT_Load_Glyph(handle, glyph, LOAD_FLAGS), "FT_Load_Glyph")
    outline = _loaded_outline(handle)
    outline === nothing && error("FreeType: glyph $glyph has lost its outline")
    # Scale the points, and move them so that the bottom-left corner of the
    # box is at (0, 0), where FreeType puts the bottom-left of the bitmap.
    x0, y0 = 64 * Int64(left), 64 * Int64(top - height)
    for i in 1:Int(outline.n_points)
        p = unsafe_load(outline.points, i)
        unsafe_store!(outline.points, FT.FT_Vector(_scale_units(p.x, size_key, face) - x0,
                                                   _scale_units(p.y, size_key, face) - y0), i)
    end
    start = length(out.pixels)
    resize!(out.pixels, start + width * height)
    pixels = out.pixels
    fill!(view(pixels, start + 1:start + width * height), 0x00)
    GC.@preserve pixels begin
        # Rows from the top, `width` bytes apart.
        bitmap = Ref(FT.FT_Bitmap(height, width, width, pointer(pixels, start + 1), 256,
                                  FT_PIXEL_MODE_GRAY, 0, C_NULL))
        _check_ft(FT.FT_Outline_Get_Bitmap(library, Ref(outline), bitmap), "FT_Outline_Get_Bitmap")
    end
    return
end
