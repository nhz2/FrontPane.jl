# Drawing text. Layout and measuring are in font/api.jl.

"""
    draw_text!(window, text, x, y; size, color, font = window.gui.font) -> (width, height)

Draw `text` on one line with its top-left corner at `(x, y)`, in pixels, and
return the size it took up, the same as [`measure_text`](@ref).

- `size`: the font size in pixels. For text that should look the same size on
  every display, multiply by `window.scale`.
- `color`: any `Colors.jl` color; white if not given.
- `font`: a [`Font`](@ref); the window's default font if not given.

The baseline is `font_metrics(font, size).ascent` below `y`. Line breaks,
tabs and other control characters are laid out as described for
[`measure_text`](@ref): line breaks as spaces, so that text from a file or
the clipboard stays on its line. To draw several lines, draw each one
`font_metrics(font, size).line_height` below the one before.

Glyphs are placed on whole pixels and each takes up a whole number of them,
mostly rounded up, so that the same letters are evenly spaced and a string is
the same pixels wherever it is drawn. Each character is drawn with the first
of the font's faces that has it (see [`Font`](@ref)); one that no face has is
drawn as the first face's "missing glyph" box.

Layout is simple: characters go left to right using the faces' advances and
kerning, and combining marks go where the faces' 'GPOS' tables attach them,
so that an accent sits on a capital as it does on a lowercase letter. There
is no shaping (substituting glyphs), so ligatures, right-to-left text and
scripts that need contextual forms are not handled.

Glyphs are rendered the first time they are drawn and kept in the window's
atlas (see [`clear_atlas!`](@ref)).

This must be called between `begin_drawing!` and `done_drawing!`.
"""
function draw_text!(window::Window, text::String, x::Real, y::Real; size::Real,
                    color::Colorant = RGBA{Float32}(1, 1, 1, 1), font::Font = window.gui.font)
    _check_drawing(window)
    atlas = window.gui.atlas
    key = font_size_key(size)
    metrics = font_metrics(font, size)
    rgba = convert(RGBA{Float32}, color)
    placed = empty!(atlas.placed)
    width = layout_text(font, text, key) do face, glyph, pen, dx, dy
        face == 0 || push!(placed, PlacedGlyph(face, glyph, pen + dx, dy))
        return
    end
    _add_glyphs!(atlas, font, key, placed)
    # Snap the origin; the pen moves by whole pixels from there, so a string
    # is the same pixels wherever it is drawn.
    origin_x = round(Float64(x))
    baseline = round(y + metrics.ascent)
    vertices = empty!(atlas.vertices)
    for p in placed
        glyph = atlas.glyphs[(font.faces[p.face].id, key, p.glyph)]
        glyph.width == 0 && continue
        left = origin_x + p.x + glyph.left
        top = baseline - p.rise - glyph.top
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
    return width, metrics.line_height
end
