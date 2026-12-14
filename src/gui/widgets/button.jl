# `button!`: something to click.

"""
    button!(window, id::ID, rect, label; enabled = true) -> Bool

A button filling `rect`, a [`Rect`](@ref): in fractions of the window's
width and height. Returns `true` in the frame it is clicked, which
means the mouse button was pressed and released on it, or Enter or Space was
pressed while it has keyboard focus.

```julia
button!(window, ID(TOOLBAR, 1), Rect(0.02, 0.02, 0.15, 0.05), "Save") && save(document)
```

With `enabled = false` it is grayed out and returns `false`. Every widget
the user can change takes `enabled`:

```julia
button!(window, ID(TOOLBAR, 1), rect, "Save"; enabled = document.changed) && save(document)
```

A disabled widget is drawn in `dim_text` and `disabled` (see [`Style`](@ref))
and returns its value unchanged. It ignores the mouse and keyboard, and Tab
skips it, but it still blocks the mouse from what is behind it (see
[`wants_mouse`](@ref)), and [`hovered`](@ref) still works, to say why it is
disabled. Disabled while in use, it loses the focus, closes its popup, and
finishes its edit (see [`WidgetResult`](@ref)). A disabled text field or
text area is still text to select and copy, as [`selectable_label!`](@ref)
and [`selectable_text!`](@ref) are. A `use_*!`
function given a disabled widget makes it throw an `ArgumentError`, as a
user could not use it.
"""
function button!(window::Window, id::ID, rect::Rect, label::String; enabled::Bool = true)
    _check_drawing(window)
    rect = pixel_rect(window, rect)
    gui = window.gui
    style = gui.style
    widget = id
    if enabled
        hovered, held, clicked = _interact!(window, widget, rect)
        focused = gui.focus == widget
        if _key_presses_for(window, widget, Buttons.key_enter) + _key_presses_for(window, widget, Buttons.key_space) > 0
            clicked = true
        end
        _take_use!(gui, id, :button) === nothing || (clicked = true)
        hovered && (gui.cursor = Cursors.hand)
    else
        _disabled!(window, id, rect)
        hovered = held = clicked = focused = false
    end
    _draw_box!(window, rect, held ? style.accent : hovered ? style.hover : style.widget; focused,
               hovered = held || hovered, radius = _button_radius(window))
    _draw_label!(window, label, rect, enabled ? style.text : style.dim_text; align = :center)
    return clicked
end

"""
    use_button!(window, id::ID)

Use the button `id` as a user would: in the next frame, [`button!`](@ref)
returns `true`, as if it had been clicked.

The `use_*!` functions are for tests of an application: there is one for each
widget that returns a value the user can change, named after it (`use_slider!` for `slider!`), and
each makes its widget return, in the next frame, what a user could have made
it return. A test so drives the interface by what the user does with it, and
needs to know nothing of how a widget works inside:

```julia
use_button!(window, RESET)
step!(app)                          # the application's frame
@test app.state.speed == 1
```

Each throws an `ArgumentError` if no widget `id` could be seen in the last
frame drawn, and the widget throws one if it is of another kind. If the
widget is not drawn in the next frame, what was asked is lost. Call them from
the task that draws. To go through the mouse and keyboard instead, see
[`feed_click!`](@ref) and [`feed_key!`](@ref).
"""
use_button!(window::Window, id::ID) = _use!(window, id, Use(:button))
