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
#
# Color glyphs are rendered the same way: the outline of each layer of one
# (see `_color_layers`) into the glyph's box, blended in its color as
# FreeType blends them. Those that are PNG images are not FreeType's to read:
# see bitmaps.jl.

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

function Base.empty!(b::Union{GlyphBitmaps,ColorGlyphBitmaps})
    foreach(empty!, (b.pixels, b.offsets, b.widths, b.heights))
    return b
end

function _push_bitmap!(out::Union{GlyphBitmaps,ColorGlyphBitmaps}, width, height)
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
    start = length(out.pixels)
    resize!(out.pixels, start + width * height)
    _render_outline!(out.pixels, start, library, handle, face, glyph, size_key, left, top, width, height)
    return
end

# Render `glyph`'s outline at `size_key` into the `width` by `height` bytes of
# `pixels` after `start`, whose top-left corner is `left` right of the pen and
# `top` above the baseline: the glyph's box, or a box around it. What would
# be outside it is left out.
function _render_outline!(pixels::Vector{UInt8}, start::Int, library::FT.FT_Library, handle::FT.FT_Face,
                          face::FontFace, glyph::UInt32, size_key::Int64, left::Int, top::Int, width::Int,
                          height::Int)
    fill!(view(pixels, start + 1:start + width * height), 0x00)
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
    GC.@preserve pixels begin
        # Rows from the top, `width` bytes apart.
        bitmap = Ref(FT.FT_Bitmap(height, width, width, pointer(pixels, start + 1), 256,
                                  FT_PIXEL_MODE_GRAY, 0, C_NULL))
        _check_ft(FT.FT_Outline_Get_Bitmap(library, Ref(outline), bitmap), "FT_Outline_Get_Bitmap")
    end
    return
end

# Render color glyph `glyph` at `size_key` into its box, and add it to `out`,
# as premultiplied RGBA. `coverage` is room to render a layer in. `library`
# and `handle` are not used for an image, and can be null.
function _render_color_glyph!(out::ColorGlyphBitmaps, coverage::Vector{UInt8}, library::FT.FT_Library,
                              handle::FT.FT_Face, face::FontFace, glyph::UInt32, size_key::Int64)
    left, top, width, height = _glyph_box(face, glyph, size_key)
    _push_bitmap!(out, width, height)
    start = length(out.pixels)
    resize!(out.pixels, start + 4 * width * height)
    pixels = view(out.pixels, start + 1:start + 4 * width * height)
    fill!(pixels, 0x00)
    width == 0 && return
    image = _bitmap_of(face.bitmaps, glyph, size_key)
    if image !== nothing
        strike, b = image
        _render_bitmap_glyph!(pixels, face, strike, b, size_key, left, top, width, height)
        return
    end
    # Each layer, bottom first, rendered into the glyph's box and blended
    # over the layers before it with FreeType's arithmetic (see
    # `tt_face_colr_blend_layer` in its ttcolr.c), in sRGB, premultiplied.
    resize!(coverage, width * height)
    for layer in face.color_layers[glyph]
        _render_outline!(coverage, 0, library, handle, face, layer.glyph, size_key, left, top, width, height)
        red, green, blue, alpha = Int.(layer.color)
        for i in 1:width * height
            a = alpha * Int(coverage[i]) ÷ 255
            a == 0 && continue
            rest = 255 - a
            to = 4(i - 1)
            pixels[to + 1] = (Int(pixels[to + 1]) * rest ÷ 255 + red * a ÷ 255) % UInt8
            pixels[to + 2] = (Int(pixels[to + 2]) * rest ÷ 255 + green * a ÷ 255) % UInt8
            pixels[to + 3] = (Int(pixels[to + 3]) * rest ÷ 255 + blue * a ÷ 255) % UInt8
            pixels[to + 4] = (Int(pixels[to + 4]) * rest ÷ 255 + a) % UInt8
        end
    end
    return
end
