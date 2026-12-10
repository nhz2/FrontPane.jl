# Drawing text. Layout and measuring are in font/api.jl.

"""
    draw_text!(window, text, x, y; size, color, font = window.gui.font) -> (width, height)

Draw `text`, a `String` or a `StringView`, on one line with its top-left
corner at `(x, y)`, in pixels, and return the size it took up, the same as
[`measure_text`](@ref).

- `size`: the font size in pixels. For text that should look the same size on
  every display, multiply by `window.scale`; for the size of the widgets'
  text, use [`font_px`](@ref).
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
so that an accent sits on a capital as it does on a lowercase letter. A mark
at the start of the text is drawn on a dotted circle. Emoji sequences can
form a single glyph. Other ligatures, right-to-left text and scripts that
need contextual forms are not handled. Color glyphs, such as emoji, are
drawn in their own colors, at the opacity of `color`.

Glyphs are rendered the first time they are drawn and kept in the window's
atlas (see [`clear_atlas!`](@ref)). The whole of `text` is laid out, but a
glyph that cannot be seen, because it is outside the window or the clip
(see [`push_clip!`](@ref)), is neither rendered nor drawn.

This must be called between `begin_drawing!` and `end_drawing!`.
"""
function draw_text!(window::Window, text::StringOrView, x::Real, y::Real; size::Real,
                    color::Colorant = RGBA{N0f8}(1, 1, 1, 1), font::Font = window.gui.font)
    _check_drawing(window)
    atlas = window.gui.atlas
    key = font_size_key(size)
    metrics = font_metrics(font, size)
    # Plain glyphs are white in the atlas, and take the text's color from
    # their vertices; color glyphs are drawn as they are, at its opacity.
    plain = _rgba8(color)
    opacity = RGBA{N0f8}(1, 1, 1, plain.alpha)
    placed = empty!(atlas.placed)
    # Snap the origin; the pen moves by whole pixels from there, so a string
    # is the same pixels wherever it is drawn.
    origin_x = round(Float64(x))
    baseline = round(y + metrics.ascent)
    # The whole line is laid out, but only the glyphs that can be seen (see
    # `push_clip!`) are rendered and drawn: of a long line scrolled sideways,
    # most cannot.
    clip_x, clip_y, clip_width, clip_height = _current_clip(window)
    width = layout_text(font, text, key) do face, glyph, in_color, left, top, w, h
        seen = origin_x + left < clip_x + clip_width && origin_x + left + w > clip_x &&
               baseline - top < clip_y + clip_height && baseline - top + h > clip_y
        seen && push!(placed, PlacedGlyph(face, glyph, in_color, left, top, w, h))
        return
    end
    _add_glyphs!(atlas, font, key, placed)
    vertices = empty!(atlas.vertices)
    for p in placed
        glyph = atlas.glyphs[(font.faces[p.face].id, key, p.glyph)]
        left = origin_x + p.left
        top = baseline - p.top
        right, bottom = left + p.width, top + p.height
        u0, v0 = glyph.u, glyph.v
        u1, v1 = u0 + p.width, v0 + p.height
        rgba = p.color ? opacity : plain
        a = Vertex(left, top, u0, v0, rgba)
        b = Vertex(right, top, u1, v0, rgba)
        c = Vertex(right, bottom, u1, v1, rgba)
        d = Vertex(left, bottom, u0, v1, rgba)
        push!(vertices, a, b, c, a, c, d)
    end
    draw_tri!(window, vertices)
    return width, metrics.line_height
end
