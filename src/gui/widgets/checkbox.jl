# `checkbox!`: something that is on or off.

"""
    checkbox!(window, id::ID, rect, label, checked::Bool; enabled = true) -> WidgetResult{Bool}

A checkbox at the left of `rect` with `label` beside it. Returns a
[`WidgetResult`](@ref) whose value is the new state: `checked`, or its
opposite in the frame the user clicks anywhere in `rect`, or presses Space or
Enter while it has keyboard focus. Each change is an edit done at once.
With `enabled = false` it is grayed out and cannot be changed (see [`button!`](@ref)).

```julia
show_grid = checkbox!(window, ID(VIEW, 3), row, "Show grid", show_grid)[]
```
"""
function checkbox!(window::Window, id::ID, rect::Rect, label::String, checked::Bool; enabled::Bool = true)
    _check_drawing(window)
    rect = pixel_rect(window, rect)
    gui = window.gui
    style = gui.style
    widget = id
    given = checked
    if enabled
        hovered, held, clicked = _interact!(window, widget, rect)
        focused = gui.focus == widget
        if _key_presses_for(window, widget, Buttons.key_enter) + _key_presses_for(window, widget, Buttons.key_space) > 0
            clicked = true
        end
        clicked && (checked = !checked)
        use = _take_use!(gui, id, :checkbox)
        use === nothing || (checked = use.flag)
        hovered && (gui.cursor = Cursors.hand)
    else
        _disabled!(window, id, rect)
        hovered = held = focused = false
    end
    edit_done = checked != given            # each change is an edit of its own

    # A whole number of pixels, whatever the rectangle is.
    side = floor(min(rect.height, rect.width, font_px(window) * 1.25))
    box = PixelRect(rect.x, rect.y + round((rect.height - side) / 2), side, side)
    # Lighter under the mouse, checked or not, for a click changes it either way.
    fill = checked ? (!enabled ? style.disabled : held || hovered ? style.accent_hover : style.accent) :
           held || hovered ? style.hover : style.widget
    text = enabled ? style.text : style.dim_text
    # Two calls rather than `outline = checked ? nothing : style.border`, whose
    # keywords would have a type the compiler could not tell ahead of time.
    if checked
        _draw_box!(window, box, fill; focused)
    else
        _draw_box!(window, box, fill; focused, outline = style.border)
    end
    if checked && side >= 1
        mark = _check_mark(gui.atlas, Int(side))
        shape = empty!(gui.shape)
        _quad!(shape, box.x, box.y, box.x + side, box.y + side,
               mark.u, mark.v, mark.u + side, mark.v + side, _rgba8(text))
        draw_tri!(window, shape)
    end
    _, beside = cut_left(rect, side; gap = _px(window, style.padding) + 2)
    _draw_label!(window, label, beside, text)
    return WidgetResult(checked, edit_done, false)
end

"""
    use_checkbox!(window, id::ID, checked::Bool)

Use the checkbox `id` as a user would: in the next frame,
[`checkbox!`](@ref) returns `checked`. See [`use_button!`](@ref) for what the
`use_*!` functions have in common.
"""
use_checkbox!(window::Window, id::ID, checked::Bool) =
    _use!(window, id, Use(:checkbox; flag = checked))
