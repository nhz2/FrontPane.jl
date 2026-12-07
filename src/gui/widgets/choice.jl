# `choice!`: one of a few options, side by side.

"""
    choice!(window, id::ID, rect, value, options; format = string, name = "", enabled = true) -> WidgetResult

A row of buttons filling `rect`, one for each of `options` (a tuple or
vector), of which the one equal to `value` is lit. Returns a
[`WidgetResult`](@ref) whose value is the new value: `value`, or the option
the user clicked, or moved to with the Left and Right keys while it has
keyboard focus. Each change is an edit done at once.

Use it to pick one of a few alternatives that are all worth seeing at once.
`format` turns an option into the text shown for it.

`name` says what the choice is for, as a [`label!`](@ref) beside it says it
to the eye. It is for screen readers, which FrontPane does not support yet.
With `enabled = false` it is grayed out and cannot be changed (see [`button!`](@ref)).

```julia
mode = choice!(window, ID(VIEW, 2), rect, mode, (:orbit, :pan, :zoom); name = "Mode")[]
```
"""
function choice!(window::Window, id::ID, rect::Rect, value,
                 options::Union{Tuple,AbstractVector}; format = string, name::String = "",
                 enabled::Bool = true)
    _check_drawing(window)
    rect = pixel_rect(window, rect)
    gui = window.gui
    style = gui.style
    widget = id
    count = length(options)
    segment = count == 0 ? rect.width : rect.width / count
    selected = something(findfirst(isequal(value), options), 0)
    given = selected
    if enabled
        hovered, held, clicked = _interact!(window, widget, rect)
        focused = gui.focus == widget
        # The mouse position is NaN while the mouse is outside the window.
        under_mouse = count == 0 || segment <= 0 || !(hovered || held) || isnan(gui.mouse[1]) ? 0 :
                      clamp(floor(Int, (gui.mouse[1] - rect.x) / segment) + 1, 1, count)
        if clicked && under_mouse != 0
            selected = under_mouse
        elseif count > 0
            steps = _key_presses_for(window, widget, Buttons.key_right; repeats = true) -
                    _key_presses_for(window, widget, Buttons.key_left; repeats = true)
            steps != 0 && (selected = clamp(max(selected, 1) + steps, 1, count))
        end
        use = _take_use!(gui, id, :choice)
        if use !== nothing
            # A loop, not `findfirst` with a function of its own, which Base
            # calls by dynamic dispatch.
            chosen = 0
            for (index, option) in enumerate(options)
                string(option) == use.text && (chosen = index; break)
            end
            chosen == 0 && throw(ArgumentError(
                "`use_choice!` was given $(repr(use.text)), which is not an option of $id"))
            selected = chosen
        end
        hovered && (gui.cursor = Cursors.hand)
    else
        _disabled!(window, id, rect)
        hovered = held = focused = false
        under_mouse = 0
    end
    selected != 0 && (value = options[selected])
    edit_done = selected != given           # each change is an edit of its own

    _draw_box!(window, rect, style.widget; focused)
    edge = focused ? max(1.0, _px(window, 1.5)) : 0.0
    inner = inset(rect, edge)
    for (index, option) in enumerate(options)
        # Segment edges are shared, so that rounding never leaves a gap.
        x0 = round(rect.x + (index - 1) * segment)
        x1 = round(rect.x + index * segment)
        lit = index == selected ? (enabled ? style.accent : style.disabled) :
              index == under_mouse && (hovered || held) ? style.hover : nothing
        if lit !== nothing
            left, right = max(x0, inner.x), min(x1, inner.x + inner.width)
            draw_rect!(window, PixelRect(left, inner.y, right - left, inner.height), lit)
        end
        _draw_label!(window, string(format(option)), PixelRect(x0, rect.y, x1 - x0, rect.height),
                     enabled ? style.text : style.dim_text; align = :center)
    end
    return WidgetResult(value, edit_done, false)
end

"""
    use_choice!(window, id::ID, option)

Use the choice `id` as a user would: in the next frame, [`choice!`](@ref)
returns its option equal to `option`. Options are told apart by their
`string`, so `option` may also be given as that. The widget throws an
`ArgumentError` if it has no such option. See [`use_button!`](@ref) for what
the `use_*!` functions have in common.
"""
use_choice!(window::Window, id::ID, option) =
    _use!(window, id, Use(:choice; text = string(option)))
