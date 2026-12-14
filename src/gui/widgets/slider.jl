# `slider!`: a number in a range, dragged along a bar.

# Sliders work on a position between 0 and 1; these go back and forth between
# that and the values of a range, or of an interval given as `(low, high)`.
function _slider_position(value, range::AbstractRange)
    length(range) <= 1 && return 0.0
    # The element nearest to `value`, found by arithmetic so that ranges with
    # millions of elements cost nothing.
    nearest = clamp(round((value - first(range)) / step(range)), 0, length(range) - 1)
    return nearest / (length(range) - 1)
end
_slider_value(position, range::AbstractRange) =
    range[begin + round(Int, clamp(position, 0, 1) * (length(range) - 1))]
_slider_step(range::AbstractRange) = length(range) <= 1 ? 0.0 : 1 / (length(range) - 1)

_slider_position(value, (low, high)::Tuple{Real,Real}) =
    high == low ? 0.0 : clamp((value - low) / (high - low), 0.0, 1.0)
_slider_value(position, (low, high)::Tuple{Real,Real}) =
    float(low) + clamp(position, 0, 1) * (float(high) - float(low))
_slider_step(::Tuple{Real,Real}) = 0.01

_format_value(value::Integer) = string(value)
_format_value(value::AbstractFloat) = string(round(value; sigdigits = 4))
_format_value(value) = string(value)

"""
    slider!(window, id::ID, rect, value, range; format = ..., name = "", enabled = true) -> WidgetResult

A slider filling `rect`, showing its value. Returns a [`WidgetResult`](@ref)
whose value is the new value: `value`, or what the user chose by dragging
along the slider, or with the Left and Right keys while it has keyboard
focus. It is in an edit while it is held, done when it is let go after being
moved; each step of a key is an edit done at once.

`range` is either a range such as `0:10` or `0:0.25:5`, in which case what the
user chooses is always one of its elements, or a tuple `(low, high)` for any
number in between, which is returned as a floating-point number.

`format` turns the value into the text shown on the slider. By default
numbers are shown with up to four significant digits.

`name` says what the slider is for, as a [`label!`](@ref) beside it says it
to the eye. It is for screen readers, which FrontPane does not support yet.
With `enabled = false` it is grayed out and cannot be changed (see [`button!`](@ref)).

```julia
gain = slider!(window, ID(AUDIO, 1), rect, gain, 0:0.1:2; name = "Gain")[]
angle = slider!(window, ID(VIEW, 1), rect, angle, (0, 2π); format = a -> "\$(round(Int, rad2deg(a)))°")[]
```
"""
function slider!(window::Window, id::ID, rect::Rect, value,
                 range::Union{AbstractRange,Tuple{Real,Real}}; format = _format_value,
                 name::String = "", enabled::Bool = true)
    _check_drawing(window)
    rect = pixel_rect(window, rect)
    gui = window.gui
    style = gui.style
    widget = id
    position = _slider_position(value, range)
    given = position
    if enabled
        hovered, held, _ = _interact!(window, widget, rect)
        focused = gui.focus == widget
        if _left_down_on_during_frame(gui, widget) && rect.width > 0 && !isnan(gui.mouse[1])    # NaN: the mouse left the window
            position = clamp((gui.mouse[1] - rect.x) / rect.width, 0.0, 1.0)
            value = _slider_value(position, range)
        else
            steps = _key_presses_for(window, widget, Buttons.key_right; repeats = true) -
                    _key_presses_for(window, widget, Buttons.key_left; repeats = true)
            if steps != 0
                value = _slider_value(position + steps * _slider_step(range), range)
            end
        end
        use = _take_use!(gui, id, :slider)
        use === nothing || (value = _slider_value(_slider_position(use.number, range), range))
        (hovered || held) && (gui.cursor = Cursors.resize_horizontal)
    else
        _disabled!(window, id, rect)
        hovered = held = focused = false
    end
    range isa Tuple && (value = float(value))
    position = _slider_position(value, range)
    # Compared as positions: a value given between the elements of a range is
    # moved to the nearest one, which is not the user's doing.
    # Let go and taken again in one frame, the edit that was let go is done.
    edit_done = _edit_done!(gui, id; value_changed = position != given, in_edit = held,
                            ended = enabled && gui.released_hold == id)

    # Its corners are rounder than a button's, which tells it apart.
    radius = floor(rect.height / 4)
    # Under the mouse its outline lights up, as a checkbox's does.
    _draw_box!(window, rect, style.widget; focused, hovered = hovered || held, radius)
    # The filled part is the whole bar in the accent color, seen through a
    # clip, so that its left corners stay rounded.
    edge = _box_edge(window, focused, hovered || held)
    push_clip!(window, PixelRect(rect.x, rect.y, round(rect.width * position), rect.height))
    draw_rect!(window, inset(rect, edge), enabled ? style.accent : style.disabled; radius = max(0, radius - edge))
    pop_clip!(window)
    _draw_label!(window, string(format(value)), rect, enabled ? style.text : style.dim_text; align = :center)
    return WidgetResult(value, edit_done, held)
end

"""
    use_slider!(window, id::ID, value::Real)

Use the slider `id` as a user would: in the next frame, [`slider!`](@ref)
returns `value`, or what the user could choose nearest to it: the nearest
element of its range, or the nearest number in its interval. See
[`use_button!`](@ref) for what the `use_*!` functions have in common.
"""
use_slider!(window::Window, id::ID, value::Real) =
    _use!(window, id, Use(:slider; number = value))
