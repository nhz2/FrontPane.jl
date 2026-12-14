# Rendering glyphs (see `render_glyphs!` in api.jl): the outline of each,
# read from the font file (see outlines.jl), scaled, and rendered (see
# raster.jl).
#
# Glyphs are not hinted: each outline is read in design units and scaled
# here, to 1/64 pixel, with the same arithmetic that `_glyph_box` scales the
# boxes with. A glyph's bitmap is rendered into exactly the box that
# `_glyph_box` gives, so layout knows every bitmap's size and place before
# it is rendered. Bitmaps embedded in the font are not used: some fonts have
# them in black and white only.
#
# Color glyphs are rendered the same way: the outline of each layer of one
# (see `_color_layers`) into the glyph's box, blended over the layers below
# it in linear light. Those that are graphs of paints, of 'COLR' version 1,
# are rendered in colr.jl, and those that are PNG images are read in
# bitmaps.jl.
#
# Every bitmap is made of texels as `GlyphBitmaps` has them: colors with
# their alpha multiplied in, in linear light, then sRGB-encoded. A plain
# glyph is white, with its coverage as alpha.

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

_encoded(x::Float32) = reinterpret(N0f8, @inbounds SRGB_ENCODED[unsafe_trunc(Int, _unit(x) * 65535.0f0 + 0.5f0) + 1])

# `x` made from 0 to 1, and NaN 0.
_unit(x::Float32) = x >= 0.0f0 ? min(x, 1.0f0) : 0.0f0

# The texel of a color in linear light with alpha multiplied in. No channel
# of the color is more than the alpha, as rounded.
function _texel(r::Float32, g::Float32, b::Float32, a::Float32)
    alpha = unsafe_trunc(UInt8, _unit(a) * 255.0f0 + 0.5f0)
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
    outline::Outline
    xs::Vector{Int32}                   # the outline's points, scaled
    ys::Vector{Int32}
    cells::Vector{Float32}              # see raster.jl
    coverage::Vector{UInt8}             # of an outline
    colors::Vector{Float32}             # four a pixel: linear light, alpha multiplied in
    masks::Vector{Vector{Float32}}      # see `_paint!`: where what is painted is clipped to, from 0
                                        # to 1 a pixel, one for each paint above that clips
    groups::Vector{Vector{Float32}}     # two for each composite above: the source and backdrop of
                                        # one, as `colors`
    box::Outline                        # a clip box, as an outline of straight lines
    stops::Vector{NTuple{5,Float64}}    # a color line (see `_read_color_line!`)
end
RenderScratch() = RenderScratch(Outline(), Int32[], Int32[], Float32[], UInt8[], Float32[], Vector{Float32}[],
                                Vector{Float32}[], Outline(), NTuple{5,Float64}[])

function Base.empty!(b::GlyphBitmaps)
    foreach(empty!, (b.pixels, b.offsets, b.widths, b.heights))
    return b
end

# Render `glyph` at `size_key` into its box, and add it to `out`.
function _render_glyph!(out::GlyphBitmaps, scratch::RenderScratch, face::FontFace, glyph::UInt32, size_key::Int64)
    left, top, width, height = _glyph_box(face, glyph, size_key)
    push!(out.offsets, length(out.pixels) + 1)
    push!(out.widths, width); push!(out.heights, height)
    width == 0 && return
    count = width * height
    start = length(out.pixels)
    resize!(out.pixels, start + count)
    pixels = out.pixels
    if !_is_color(face, glyph)
        _render_outline!(pixels, start, scratch, face, glyph, size_key, left, top, width, height)
        return
    end
    colors = scratch.colors
    resize!(colors, 4count)
    fill!(colors, 0.0f0)
    image = _bitmap_of(face.bitmaps, glyph, size_key)
    if image !== nothing
        strike, b = image
        _render_bitmap_glyph!(colors, face, strike, b, size_key, left, top, width, height)
    elseif haskey(face.color_layers, glyph)
        _blend_layers!(colors, scratch, face, glyph, size_key, left, top, width, height)
    else
        _render_paints!(colors, scratch, face, glyph, size_key, left, top, width, height)
    end
    for i in 1:count
        k = 4(i - 1)
        pixels[start + i] = _texel(colors[k + 1], colors[k + 2], colors[k + 3], colors[k + 4])
    end
    return
end

# Render `glyph`'s outline at `size_key` into the `width` by `height` pixels
# of `pixels` after `start`, whose top-left corner is `left` right of the pen
# and `top` above the baseline: the glyph's box, or a box around it. Each
# pixel is its coverage, or the texel of a plain glyph with that coverage.
function _render_outline!(pixels::Union{Vector{UInt8},Vector{RGBA{N0f8}}}, start::Int, scratch::RenderScratch, face::FontFace,
                          glyph::UInt32, size_key::Int64, left::Int, top::Int, width::Int, height::Int)
    outline = scratch.outline
    _load_outline!(outline, face.outlines, glyph) || error("glyph $glyph has lost its outline")
    # Scale the points, and move them so that the bottom-left corner of the
    # box is at (0, 0).
    xs, ys = scratch.xs, scratch.ys
    count = length(outline.xs)
    resize!(xs, count); resize!(ys, count)
    x0, y0 = 64 * Int64(left), 64 * Int64(top - height)
    for i in 1:count
        xs[i] = _scale_units(outline.xs[i], size_key, face) - x0
        ys[i] = _scale_units(outline.ys[i], size_key, face) - y0
    end
    _rasterize!(pixels, start, scratch.cells, xs, ys, outline, width, height)
    return
end

# Blend the layers of color glyph `glyph` (see `_color_layers`) into
# `scratch.colors`, four numbers a pixel of its box, which are all zero: each
# layer, bottom first, rendered into the box, its color times its coverage
# over what is below it, in linear light with alpha multiplied in, as the
# OpenType spec has 'COLR' version 1 composite.
function _blend_layers!(colors::Vector{Float32}, scratch::RenderScratch, face::FontFace, glyph::UInt32,
                        size_key::Int64, left::Int, top::Int, width::Int, height::Int)
    coverage = scratch.coverage
    resize!(coverage, width * height)
    for layer in face.color_layers[glyph]
        _render_outline!(coverage, 0, scratch, face, layer.glyph, size_key, left, top, width, height)
        red, green, blue, alpha = layer.color
        r, g, b = SRGB_DECODED[red + 1], SRGB_DECODED[green + 1], SRGB_DECODED[blue + 1]
        opacity = alpha / 255.0f0^2               # a byte of coverage to the layer's alpha
        for i in eachindex(coverage)
            c = coverage[i]
            c == 0x00 && continue
            a = c * opacity
            rest = 1.0f0 - a
            k = 4(i - 1)
            colors[k + 1] = colors[k + 1] * rest + r * a
            colors[k + 2] = colors[k + 2] * rest + g * a
            colors[k + 3] = colors[k + 3] * rest + b * a
            colors[k + 4] = colors[k + 4] * rest + a
        end
    end
    return
end
