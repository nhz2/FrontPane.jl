# `label!`: text in a rectangle, for naming other widgets.

"""
    label!(window, rect, text; color = window.gui.style.text, align = :left)

Text in `rect`, which is relative to the window like those of widgets: on one
line (line breaks are drawn as spaces, see [`draw_text!`](@ref)), centered
vertically, cut off at the edges of the rectangle, and aligned `:left`,
`:center` or `:right`. The size of the text is `style.font_size`. Returns
`nothing`.
"""
function label!(window::Window, rect::Rect, text::String;
                color::Colorant = window.gui.style.text, align::Symbol = :left)
    _check_drawing(window)
    align in (:left, :center, :right) ||
        throw(ArgumentError("`align` must be :left, :center or :right, got :$align"))
    window.gui.used = true
    _draw_label!(window, text, pixel_rect(window, rect), convert(RGBA{Float32}, color); align)
    return
end
