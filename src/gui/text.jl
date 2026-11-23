# Laying out, measuring and drawing text.

# Call `place(glyph, pen_x, line)` for every character of `text`, with the pen
# position on its line before the glyph and the zero-based line number.
# Returns the widest line and the number of lines.
function _layout(place::F, atlas::GlyphAtlas, font::Font, text::AbstractString,
                 size_key::Int32) where {F}
    _set_size!(font, size_key)
    pen = 0.0f0
    widest = 0.0f0
    line = 0
    previous = UInt32(0)
    kerning = Ref(FT.FT_Vector(0, 0))
    for character in text
        if character == '\n'
            widest = max(widest, pen)
            pen = 0.0f0
            line += 1
            previous = UInt32(0)
            continue
        end
        index = UInt32(FT.FT_Get_Char_Index(font.face, UInt32(character)))
        if font.has_kerning && previous != 0 && index != 0
            # Rasterizing a glyph may have changed the size FreeType is set to.
            _set_size!(font, size_key)
            FT.FT_Get_Kerning(font.face, previous, index, FT.FT_KERNING_UNFITTED, kerning)
            # Rounded up like the advances, to keep the pen on whole pixels.
            pen += Float32(_whole_pixels(kerning[].x, 64))
        end
        glyph = _glyph(atlas, font, size_key, index)
        place(glyph, pen, line)
        pen += glyph.advance
        previous = index
    end
    return max(widest, pen), line + 1
end

"""
    measure_text(window, text; size, font = window.gui.font) -> (width, height)

The size in pixels that `text` takes up when drawn with [`draw_text!`](@ref)
at `size` pixels. The width is that of the longest line, and the height is
the number of lines times the font's line height, so it does not depend on
which characters the text happens to contain.
"""
function measure_text(window::Window, text::AbstractString; size::Real,
                      font::Font = window.gui.font)
    key = _size_key(size)
    width, lines = _layout((glyph, pen, line) -> nothing, window.gui.atlas, font, text, key)
    return width, lines * font_metrics(font, size).line_height
end

"""
    draw_text!(window, text, x, y; size, color, font = window.gui.font) -> (width, height)

Draw `text` with its top-left corner at `(x, y)`, in pixels, and return the
size it took up, the same as [`measure_text`](@ref).

- `size`: the font size in pixels. For text that should look the same size on
  every display, multiply by `window.scale`.
- `color`: any `Colors.jl` color; white if not given.
- `font`: a [`Font`](@ref); the window's default font if not given.

A newline starts a new line. The baseline of the first line is
`font_metrics(font, size).ascent` below `y`. Glyphs are placed on whole
pixels and each takes up a whole number of them, mostly rounded up, so that the same
letters are evenly spaced and a string is the same pixels wherever it is drawn. Characters the
font does not have are drawn as its "missing glyph" box.

Layout is simple: characters go left to right using the font's advances and
kerning table. There is no shaping, so ligatures, right-to-left text and
scripts that need contextual forms are not handled.

This must be called between `begin_drawing!` and `done_drawing!`.
"""
function draw_text!(window::Window, text::AbstractString, x::Real, y::Real; size::Real,
                    color::Colorant = RGBA{Float32}(1, 1, 1, 1), font::Font = window.gui.font)
    _check_drawing(window)
    atlas = window.gui.atlas
    key = _size_key(size)
    metrics = font_metrics(font, size)
    rgba = convert(RGBA{Float32}, color)
    # Snap the origin; the pen moves by whole pixels from there, so a string
    # is the same pixels wherever it is drawn.
    origin_x = round(Float32(x))
    baseline = round(Float32(y) + metrics.ascent)
    line_height = round(metrics.line_height)
    vertices = empty!(atlas.vertices)
    width, lines = _layout(atlas, font, text, key) do glyph, pen, line
        glyph.width == 0 && return
        left = origin_x + pen + glyph.left
        top = baseline + line * line_height - glyph.top
        right, bottom = left + glyph.width, top + glyph.height
        u0, v0 = glyph.u, glyph.v
        u1, v1 = u0 + glyph.width, v0 + glyph.height
        a = Vertex(left, top, u0, v0, rgba)
        b = Vertex(right, top, u1, v0, rgba)
        c = Vertex(right, bottom, u1, v1, rgba)
        d = Vertex(left, bottom, u0, v1, rgba)
        push!(vertices, a, b, c, a, c, d)
        return
    end
    draw_tri!(window, vertices)
    return width, lines * metrics.line_height
end
