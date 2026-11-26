# `selectable_label!`: a line of text that can be selected and copied, but not
# changed. It is `text_field!` without the editing and without the box; the
# two share `_line_input!` and `_draw_line!` (in `widgets/text_field.jl`).

"""
    selectable_label!(window, id::ID, rect, text::String;
                      color = window.gui.style.text, align = :left)

Text in `rect` that the user can select and copy, but not change: a path, a
version number, an error message. It looks like a [`label!`](@ref), which
takes the same keywords, with no box around it: on one line, centered
vertically, cut off at the edges of `rect`, and aligned `:left`, `:center` or
`:right`. Unlike a label, it needs an `ID`. Returns `window`. Line breaks in
`text` are shown as spaces, and copied as they are.

```julia
selectable_label!(window, ID(ABOUT, 1), rect, "Driver: " * device_name)
```

Click it to put the caret there, or reach it with Tab, which selects all of
its text. Then:

- Left, Right, Home and End move the caret; with Shift they select. With
  Ctrl (Option on macOS), Left and Right move by whole words.
- Dragging the mouse selects, a double click selects a word and a triple
  click everything.
- Ctrl+A selects everything, and Ctrl+C copies the selection to the clipboard
  (Cmd on macOS).
- Enter or Escape, or a click elsewhere, leaves it.

Keys repeat while they are held. Text that is longer than `rect` scrolls to
keep the caret in view. While it has focus, every key is its own:
[`wants_keyboard`](@ref) is `true`, so that the application's shortcuts do not
take Ctrl+C.

It has no `use_*!` function, as there is nothing for the user to change; tests
drive it with [`feed_click!`](@ref) and [`feed_key!`](@ref).
"""
function selectable_label!(window::Window, id::ID, rect::Rect, text::String;
                           color::Colorant = window.gui.style.text, align::Symbol = :left)
    _check_drawing(window)
    align in (:left, :center, :right) ||
        throw(ArgumentError("`align` must be :left, :center or :right, got :$align"))
    rect = pixel_rect(window, rect)
    hovered, held, _ = _interact!(window, id, rect; focus_on_click = true)
    _take_use!(window.gui, id, :selectable_label)   # only to reject another widget's
    _, focused = _line_input!(window, id, rect, text, hovered, held; editable = false, align)
    _draw_line!(window, rect, text, focused; editable = false,
                color = convert(RGBA{Float32}, color), align)
    return window
end
