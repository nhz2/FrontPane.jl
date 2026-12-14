# `choice!`: one of a few options, side by side.

"""
    choice!(window, id::ID, rect, value, options; format = string, name = "", enabled = true) -> WidgetResult

A row of buttons filling `rect`, one for each of `options` (a tuple or
vector), with the one equal to `value` pressed in. Returns a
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
    inner = inset(rect, _box_edge(window, focused))
    seam = max(1.0, round(_px(window, 1)))
    for (index, option) in enumerate(options)
        # Put each seam just inside the option on its right.
        x0 = round(rect.x + (index - 1) * segment)
        x1 = round(rect.x + index * segment)
        left, right = max(x0, inner.x), min(x1, inner.x + inner.width)
        if index > 1 && right > left
            width = min(seam, right - left)
            draw_rect!(window, PixelRect(left, inner.y, width, inner.height), style.halo)
            left += width
        end
        slot = PixelRect(left, inner.y, max(0.0, right - left), inner.height)
        if index == selected
            draw_rect!(window, slot, enabled ? style.accent : style.disabled)
            _choice_shadow!(window, slot, seam)
        elseif index == under_mouse
            draw_rect!(window, slot, style.hover)
        end
        # Lower the pressed label with its face. Keep the clipping margin
        # independent of the focus outline.
        drop = index == selected ? min(2seam, slot.height / 8) : 0.0
        place = inset(PixelRect(x0, rect.y + drop, x1 - x0, rect.height), _widest_box_edge(window) + seam, 0)
        _draw_label!(window, string(format(option)), place, enabled ? style.text : style.dim_text; align = :center)
    end
    return WidgetResult(value, edit_done, false)
end

# The top and side shadows fade into the pressed face.
function _choice_shadow!(window::Window, slot::PixelRect, seam)
    style = window.gui.style
    x, y = slot.x, slot.y
    right = x + slot.width
    bottom = y + slot.height
    depth = min(2seam, slot.height / 8)
    side = min(4seam, slot.width / 2)
    dark = style.halo
    clear = _with_alpha(dark, 0)

    # The top wall blocks the light completely before the shadow softens.
    draw_rect!(window, PixelRect(x, y, slot.width, depth), dark)
    a, b = Vertex(x, y + depth, 0, 0, dark), Vertex(right, y + depth, 0, 0, dark)
    c, d = Vertex(right, y + 4depth, 0, 0, clear), Vertex(x, y + 4depth, 0, 0, clear)
    draw_tri!(window, (a, b, c, a, c, d))
    for (edge, inside) in ((x, x + side), (right, right - side))
        a, b = Vertex(edge, y, 0, 0, dark), Vertex(inside, y, 0, 0, clear)
        c, d = Vertex(inside, bottom, 0, 0, clear), Vertex(edge, bottom, 0, 0, dark)
        draw_tri!(window, (a, b, c, a, c, d))
    end
    return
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
