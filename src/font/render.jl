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
# (see `_color_layers`) into the glyph's box, blended over the layers below
# it in linear light. Those that are PNG images are not FreeType's to read:
# see bitmaps.jl.
#
# Every bitmap is made of texels as `GlyphBitmaps` has them: colors with
# their alpha multiplied in, in linear light, then sRGB-encoded. A plain
# glyph is white, with its coverage as alpha.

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
# Texels.

# sRGB-encoded values of linear light from 0 to 1 in 65536 steps, which is
# precise to a twentieth of a step of the encoding, even near black.
const SRGB_ENCODED = UInt8[round(UInt8, 255 * _linear_to_srgb(Float32(x / 65535))) for x in 0:65535]

# The linear light of each sRGB-encoded byte.
const SRGB_DECODED = Float32[_srgb_to_linear(Float32(c / 255)) for c in 0:255]

_encoded(x::Float32) = reinterpret(N0f8, @inbounds SRGB_ENCODED[unsafe_trunc(Int, clamp(x, 0.0f0, 1.0f0) * 65535.0f0 + 0.5f0) + 1])

# The texel of a color in linear light with alpha multiplied in. No channel
# of the color is more than the alpha, as rounded.
function _texel(r::Float32, g::Float32, b::Float32, a::Float32)
    alpha = unsafe_trunc(UInt8, clamp(a, 0.0f0, 1.0f0) * 255.0f0 + 0.5f0)
    most = alpha / 255.0f0
    return RGBA{N0f8}(_encoded(min(r, most)), _encoded(min(g, most)), _encoded(min(b, most)), reinterpret(N0f8, alpha))
end

# White, with `coverage` (0 to 255) as alpha: a texel of a plain glyph. Its
# color is the first sRGB-encoded value not less than the coverage, rather
# than the nearest, so that it is never less than its alpha: red text over
# white keeps its red, `c + (1 - c)`, at 1, where the nearest would leave it
# a step short at some coverages.
function _coverage_texel_of(c::Int)
    linear = Float32(c / 255)
    code = findfirst(>=(linear), SRGB_DECODED) - 1
    return RGBA{N0f8}(reinterpret.(N0f8, (UInt8(code), UInt8(code), UInt8(code), UInt8(c)))...)
end
const COVERAGE_TEXELS = [_coverage_texel_of(c) for c in 0:255]
_coverage_texel(coverage::UInt8) = @inbounds COVERAGE_TEXELS[coverage + 1]

# ---------------------------------------------------------------------------
# Rendering.

# Room that rendering a glyph needs, kept between glyphs.
struct RenderScratch
    coverage::Vector{UInt8}             # of an outline
    colors::Vector{Float32}             # four a pixel: linear light, alpha multiplied in
end
RenderScratch() = RenderScratch(UInt8[], Float32[])

function Base.empty!(b::GlyphBitmaps)
    foreach(empty!, (b.pixels, b.offsets, b.widths, b.heights))
    return b
end

# Render `glyph` at `size_key` into its box, and add it to `out`. `library`
# and `handle` are not used for an image, and can be null.
function _render_glyph!(out::GlyphBitmaps, scratch::RenderScratch, library::FT.FT_Library, handle::FT.FT_Face,
                        face::FontFace, glyph::UInt32, size_key::Int64)
    left, top, width, height = _glyph_box(face, glyph, size_key)
    push!(out.offsets, length(out.pixels) + 1)
    push!(out.widths, width); push!(out.heights, height)
    width == 0 && return
    count = width * height
    start = length(out.pixels)
    resize!(out.pixels, start + count)
    pixels, coverage = out.pixels, scratch.coverage
    if !_is_color(face, glyph)
        resize!(coverage, count)
        _render_outline!(coverage, 0, library, handle, face, glyph, size_key, left, top, width, height)
        for i in 1:count
            @inbounds pixels[start + i] = _coverage_texel(coverage[i])
        end
        return
    end
    colors = scratch.colors
    resize!(colors, 4count)
    fill!(colors, 0.0f0)
    image = _bitmap_of(face.bitmaps, glyph, size_key)
    if image === nothing
        _blend_layers!(colors, coverage, library, handle, face, glyph, size_key, left, top, width, height)
    else
        strike, b = image
        _render_bitmap_glyph!(colors, face, strike, b, size_key, left, top, width, height)
    end
    for i in 1:count
        k = 4(i - 1)
        @inbounds pixels[start + i] = _texel(colors[k + 1], colors[k + 2], colors[k + 3], colors[k + 4])
    end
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

# Blend the layers of color glyph `glyph` (see `_color_layers`) into `colors`,
# four numbers a pixel of its box, which are all zero: each layer, bottom
# first, rendered into the box, its color times its coverage over what is
# below it, in linear light with alpha multiplied in, as the OpenType spec
# has 'COLR' version 1 composite. `coverage` is room to render a layer in.
function _blend_layers!(colors::Vector{Float32}, coverage::Vector{UInt8}, library::FT.FT_Library,
                        handle::FT.FT_Face, face::FontFace, glyph::UInt32, size_key::Int64, left::Int, top::Int,
                        width::Int, height::Int)
    resize!(coverage, width * height)
    for layer in face.color_layers[glyph]
        _render_outline!(coverage, 0, library, handle, face, layer.glyph, size_key, left, top, width, height)
        red, green, blue, alpha = layer.color
        r, g, b = SRGB_DECODED[red + 1], SRGB_DECODED[green + 1], SRGB_DECODED[blue + 1]
        opacity = alpha / 255.0f0^2               # a byte of coverage to the layer's alpha
        for i in eachindex(coverage)
            c = @inbounds coverage[i]
            c == 0x00 && continue
            a = c * opacity
            rest = 1.0f0 - a
            k = 4(i - 1)
            @inbounds begin
                colors[k + 1] = colors[k + 1] * rest + r * a
                colors[k + 2] = colors[k + 2] * rest + g * a
                colors[k + 3] = colors[k + 3] * rest + b * a
                colors[k + 4] = colors[k + 4] * rest + a
            end
        end
    end
    return
end
