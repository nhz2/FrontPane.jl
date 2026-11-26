# Drawing text. Layout and measuring are in font/layout.jl.

"""
    draw_text!(window, text, x, y; size, color, font = window.gui.font) -> (width, height)

Draw `text` with its top-left corner at `(x, y)`, in pixels, and return the
size it took up, the same as [`measure_text`](@ref).

- `size`: the font size in pixels. For text that should look the same size on
  every display, multiply by `window.scale`.
- `color`: any `Colors.jl` color; white if not given.
- `font`: a [`Font`](@ref); the window's default font if not given.

A line break starts a new line: `'\\n'`, `'\\r'` or `"\\r\\n"`, and the
rarer ones Unicode has (`'\\v'`, `'\\f'`, U+0085, U+2028 and U+2029). The
baseline of the first line is `font_metrics(font, size).ascent` below `y`,
and each line is `font_metrics(font, size).line_height` below the one before.
A tab moves to the next tab stop; they are four spaces apart, counted from
the start of the line. Other control characters take no room and draw
nothing.

Glyphs are placed on whole pixels and each takes up a whole number of them,
mostly rounded up, so that the same letters are evenly spaced and a string is
the same pixels wherever it is drawn. Each character is drawn with the first
of the font's faces that has it (see [`Font`](@ref)); one that no face has is
drawn as the first face's "missing glyph" box.

Layout is simple: characters go left to right using the faces' advances and
kerning tables. There is no shaping, so ligatures, right-to-left text and
scripts that need contextual forms are not handled.

Glyphs are rendered the first time they are drawn and kept in the window's
atlas (see [`clear_atlas!`](@ref)).

This must be called between `begin_drawing!` and `done_drawing!`.

See also [`draw_text_line!`](@ref), for text that must stay on one line.
"""
draw_text!(window::Window, text::String, x::Real, y::Real; size::Real,
           color::Colorant = RGBA{Float32}(1, 1, 1, 1), font::Font = window.gui.font) =
    _draw_text!(window, text, x, y, size, color, font, true)

"""
    draw_text_line!(window, text, x, y; size, color, font = window.gui.font) -> (width, height)

Draw `text` on one line: as [`draw_text!`](@ref) does, but with every line
break drawn as a space (`"\\r\\n"` as one). It returns the size it took up,
the same as [`measure_text_line`](@ref), whose height is always one line's.

This is for text in a place one line high, such as a label or a text field,
where text from a file or the clipboard may have line breaks in it. Widgets
draw their text this way.
"""
draw_text_line!(window::Window, text::String, x::Real, y::Real; size::Real,
                color::Colorant = RGBA{Float32}(1, 1, 1, 1), font::Font = window.gui.font) =
    _draw_text!(window, text, x, y, size, color, font, false)

function _draw_text!(window::Window, text::String, x::Real, y::Real, size::Real,
                     color::Colorant, font::Font, multiline::Bool)
    _check_drawing(window)
    atlas = window.gui.atlas
    key = _size_key(size)
    metrics = font_metrics(font, size)
    rgba = convert(RGBA{Float32}, color)
    placed = empty!(atlas.placed)
    width, lines = _layout(font, text, key, multiline) do face, glyph, pen, line
        face == 0 || push!(placed, PlacedGlyph(face, glyph, pen, line))
        return
    end
    _add_glyphs!(atlas, font, key, placed)
    # Snap the origin; the pen moves by whole pixels from there, so a string
    # is the same pixels wherever it is drawn.
    origin_x = round(Float64(x))
    baseline = round(y + metrics.ascent)
    line_height = metrics.line_height
    vertices = empty!(atlas.vertices)
    for p in placed
        glyph = atlas.glyphs[(font.faces[p.face].id, key, p.glyph)]
        glyph.width == 0 && continue
        left = origin_x + p.pen + glyph.left
        top = baseline + p.line * line_height - glyph.top
        right, bottom = left + glyph.width, top + glyph.height
        u0, v0 = glyph.u, glyph.v
        u1, v1 = u0 + glyph.width, v0 + glyph.height
        a = Vertex(left, top, u0, v0, rgba)
        b = Vertex(right, top, u1, v0, rgba)
        c = Vertex(right, bottom, u1, v1, rgba)
        d = Vertex(left, bottom, u0, v1, rgba)
        push!(vertices, a, b, c, a, c, d)
    end
    draw_tri!(window, vertices)
    return width, lines * line_height
end
