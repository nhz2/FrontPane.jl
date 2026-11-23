# Immediate-mode widgets.
#
# A widget is a function that is called every frame, between `begin_drawing!`
# and `done_drawing!`, with the rectangle it is to occupy. It draws itself
# there, reacts to this frame's input, and returns what the user did: whether
# a button was clicked, the new value of a slider. Nothing has to be created,
# kept or destroyed; a widget exists for as long as its function keeps being
# called. The little that must be remembered between frames (which widget is
# being pressed, which has focus, where a caret is) lives in `window.gui`.
#
# Nothing is laid out automatically. Where each widget goes is up to the
# caller; `layout.jl` has functions for working rectangles out.
#
# Widgets are placed relative to the window: their rectangles are in fractions
# of its width and height, so that an interface keeps its arrangement when the
# window is resized. Inside, everything is worked out in pixels; the public
# functions convert on the way in with `pixel_rect`.

# ---------------------------------------------------------------------------
# The frame.

# How many times `button` went down in this frame's input.
function _presses(window::Window, button::Button; repeats::Bool = false)
    count = 0
    for event in window.frame_events
        if event.tag === EventTags.button && event.button === button && event.pressed &&
           (repeats || !event.repeat)
            count += 1
        end
    end
    return count
end

# The event with which the left mouse button last went down in this frame's
# input. Only called in frames that have one.
function _last_press(window::Window)
    events = window.frame_events
    index = findlast(events) do event
        event.tag === EventTags.button && event.button === Buttons.mouse_left && event.pressed
    end
    return events[index::Int]
end

# Whether `point` is on the interface of the last frame drawn. While a frame is
# being drawn, its own regions are not all known yet; those of the last are.
function _on_interface(window::Window, point::Tuple{Float32,Float32})
    gui = window.gui
    regions = window.drawing ? gui.regions_before : gui.regions
    return any(region -> _contains(region[2], point), regions)
end

function _begin_gui_frame!(window::Window)
    gui = window.gui
    # A locked mouse is the application's: to the widgets it is not there.
    locked = window.mouse_locked
    gui.mouse = locked ? (NaN32, NaN32) : window.mouse
    gui.mouse_down = !locked && Buttons.mouse_left in window.buttons
    gui.mouse_pressed = gui.mouse_released = gui.press_taken = false
    gui.scroll = 0.0f0
    for event in window.frame_events
        event.locked && continue
        if event.tag === EventTags.button && event.button === Buttons.mouse_left
            event.pressed ? (gui.mouse_pressed = true) : (gui.mouse_released = true)
        elseif event.tag === EventTags.scroll
            gui.scroll += event.scroll[2]
        end
    end

    # The topmost of last frame's regions under the mouse is what it is over.
    empty!(gui.regions_before)
    append!(gui.regions_before, gui.regions)
    empty!(gui.regions)
    gui.hovered = NO_ID
    for (id, rect) in gui.regions_before
        _contains(rect, gui.mouse) && (gui.hovered = id)
    end

    # Dragging the scene, through the frame's events in order: from a press of
    # the left button that is not on the interface to its release.
    drag = (0.0f0, 0.0f0)
    previous = window.frame_start_mouse
    for event in window.frame_events
        tag = event.tag
        if event.locked
            gui.scene_drag = false          # a locked mouse moves by `mouse_moved`
        elseif tag === EventTags.button && event.button === Buttons.mouse_left
            gui.scene_drag = event.pressed && !_on_interface(window, event.mouse)
        elseif tag === EventTags.motion && gui.scene_drag
            if !(Buttons.mouse_left in event.buttons)
                gui.scene_drag = false                  # its release was not seen
            elseif all(isfinite, (event.mouse..., previous...))
                drag = drag .+ (event.mouse .- previous)
            end
        end
        previous = event.mouse
    end
    gui.drag = drag

    # Tab moves the focus through last frame's widgets, Shift+Tab backward.
    empty!(gui.focusable_before)
    append!(gui.focusable_before, gui.focusable)
    empty!(gui.focusable)
    order = gui.focusable_before
    tabs = _presses(window, Buttons.key_tab; repeats = true)
    if locked
        # While the mouse is locked, the interface takes no input at all: no
        # widget has the keyboard, so every key is the application's.
        gui.focus = NO_ID
    elseif tabs > 0 && !isempty(order)
        backward = _shift_held(window.buttons)
        index = something(findfirst(==(gui.focus), order), backward ? 1 : 0)
        index = mod1(index + (backward ? -tabs : tabs), length(order))
        _set_focus!(gui, order[index])
    end
    gui.keyboard_taken = gui.focus != NO_ID

    empty!(gui.drawn)
    gui.seen_active = gui.seen_focus = false
    gui.text_field_active = false
    gui.cursor = Cursors.arrow
    gui.requested_cursor = nothing
    gui.used = false
    return
end

function _end_gui_frame!(window::Window)
    gui = window.gui
    # A widget that is no longer drawn cannot stay pressed or focused, and
    # neither can one whose release was never seen.
    (gui.seen_active && gui.mouse_down) || (gui.active = NO_ID)
    gui.seen_focus || (gui.focus = NO_ID)
    if gui.started_text_input && !gui.text_field_active
        stop_text_input!(window)
        gui.started_text_input = false
    end
    # The pointer: a widget under the mouse decides; failing that, what the
    # application asked for during the frame; failing that, the plain arrow,
    # but only in frames that drew widgets, so that a pointer the application
    # set outside of frames stays as it is.
    if gui.cursor !== Cursors.arrow
        _apply_cursor!(window, gui.cursor)
    elseif gui.requested_cursor !== nothing
        _apply_cursor!(window, gui.requested_cursor)
    elseif gui.used
        _apply_cursor!(window, Cursors.arrow)
    end
    gui.wants_mouse = gui.active != NO_ID || any(region -> _contains(region[2], gui.mouse), gui.regions)
    gui.wants_keyboard = gui.focus != NO_ID
    return
end

# ---------------------------------------------------------------------------
# Helpers shared by the widgets.

# A length from the style, in pixels on this window.
_px(window::Window, length::Real) = round(Float32(length) * window.scale)

_font_px(window::Window) = max(1.0f0, _px(window, window.gui.style.font_size))

# Note that a widget with this id is drawn in this frame. An id may be used
# once per frame: two widgets with one identity would share what is
# remembered about them, and each would react to input meant for the other.
function _claim_id!(gui::Gui, id::ID)
    id == NO_ID && throw(ArgumentError("ID(0, 0, 0, 0) is reserved; give the widget another ID"))
    id in gui.drawn && throw(ArgumentError(
        "two widgets were given $id in the same frame; every widget needs an ID of its own"))
    push!(gui.drawn, id)
    return id
end

"""
    pixel_rect(window, rect::Rect) -> Rect

Convert `rect` from the relative coordinates widgets use, fractions of the
window's width and height, to pixels: the rectangle to give to
[`draw_rect!`](@ref), [`push_clip!`](@ref) and the other drawing functions in
order to draw exactly where a widget with that rectangle is. The edges are on
whole pixels, as those of widgets are.

```julia
area = Rect(0.02, 0.02, 0.3, 0.2)                 # for widgets
draw_text!(window, "Total", pixel_rect(window, area).x, 4; size = 14)
```

See also [`relative_rect`](@ref), which goes the other way.
"""
function pixel_rect(window::Window, rect::Rect)
    width, height = window.size
    x0, y0 = round(rect.x * width), round(rect.y * height)
    x1, y1 = round((rect.x + rect.width) * width), round((rect.y + rect.height) * height)
    return Rect(x0, y0, max(0.0f0, x1 - x0), max(0.0f0, y1 - y0))
end

"""
    relative_rect(window, rect::Rect) -> Rect

Convert `rect` from pixels to the relative coordinates widgets use, fractions
of the window's width and height. Use it for a widget that should have a size
in pixels rather than follow the size of the window:

```julia
s = window.scale
button!(window, ID(1), relative_rect(window, Rect(16s, 16s, 120s, 28s)), "Reset")
```

See also [`pixel_rect`](@ref), which goes the other way.
"""
function relative_rect(window::Window, rect::Rect)
    width, height = max.(window.size, 1)        # a minimized window has no size
    return Rect(rect.x / width, rect.y / height, rect.width / width, rect.height / height)
end

"""
    fit_text(window, text; padding = window.gui.style.padding) -> (width, height)

The size of a rectangle that just fits `text` as widgets draw it, in the
relative coordinates widgets use: fractions of the window's width and height.

Text in widgets has a fixed size (`style.font_size`), while rectangles that
are fractions of the window shrink with it. Use this to give a widget at least
the room its text needs, or to size it by its text altogether:

```julia
width, height = fit_text(window, "Reset view")
button!(window, ID(1), Rect(0.02, 0.02, width, height), "Reset view")

row = max(0.05, fit_text(window, "")[2])        # rows that are never too low for text
```

`padding` is the room left on each side of the text, in the units of the
style (multiplied by `window.scale`); the default suits buttons and text
fields, and `padding = 0` gives the size of the text alone, for a label. The
height is that of one line, whatever the text.
"""
function fit_text(window::Window, text::AbstractString;
                  padding::Real = window.gui.style.padding)
    size = _font_px(window)
    room = 2 * _px(window, padding)
    width = ceil(measure_text(window, text; size)[1]) + room
    height = ceil(font_metrics(window.gui.font, size).line_height) + room
    window_width, window_height = max.(window.size, 1)
    return width / window_width, height / window_height
end

# The part of `rect` that the current clip lets through.
function _visible(window::Window, rect::Rect)
    x, y, width, height = _current_clip(window)
    x0, y0 = max(rect.x, x), max(rect.y, y)
    x1, y1 = min(rect.x + rect.width, x + width), min(rect.y + rect.height, y + height)
    return Rect(x0, y0, max(0.0f0, x1 - x0), max(0.0f0, y1 - y0))
end

# Mouse handling common to all widgets. Returns whether the mouse is over the
# widget, whether the button is held on it, and whether it was clicked: pressed
# and released on the same widget.
#
# Keyboard focus is reached with Tab. Only a widget that is typed into takes it
# from a click as well (`focus_on_click`): if clicking a button left the focus
# on it, the next press of Space or Enter, which the application may well use
# as a shortcut, would click it again.
function _interact!(window::Window, id::ID, rect::Rect; focus_on_click::Bool = false)
    gui = window.gui
    gui.used = true
    _claim_id!(gui, id)
    push!(gui.focusable, id)
    visible = _visible(window, rect)
    push!(gui.regions, (id, visible))
    # The mouse is over this widget if it was the topmost thing there in the
    # last frame, and still is where the widget is now. While the button is
    # held on one widget, the others do not react to the mouse passing over.
    hovered = gui.hovered == id && _contains(visible, gui.mouse) &&
              (gui.active == NO_ID || gui.active == id)
    if gui.mouse_pressed
        if hovered && !gui.press_taken
            gui.press_taken = true
            gui.active = id
            # A click here ends the focus of whatever else had it.
            (focus_on_click || gui.focus != id) && _set_focus!(gui, focus_on_click ? id : NO_ID)
        elseif !hovered && gui.focus == id
            # A press anywhere else takes the focus away, in this same frame,
            # so that what is typed next does not still go to this widget.
            _set_focus!(gui, NO_ID)
        end
    end
    clicked = false
    if gui.active == id
        gui.seen_active = true
        if gui.mouse_released
            clicked = hovered
            gui.active = NO_ID
        end
    end
    # Escape leaves a widget that was reached with Tab, as it leaves a text
    # field (which handles its keys in order itself, so is not done here).
    if !focus_on_click && gui.focus == id && _presses(window, Buttons.key_escape) > 0
        _set_focus!(gui, NO_ID)
    end
    gui.focus == id && (gui.seen_focus = true)
    return hovered, gui.active == id, clicked
end

# A widget's body: filled, with an outline in the accent color when it has focus.
function _draw_box!(window::Window, rect::Rect, color::RGBA{Float32}; focused::Bool = false,
                    outline::Union{Nothing,RGBA{Float32}} = nothing)
    style = window.gui.style
    radius = _px(window, style.radius)
    edge = focused ? style.accent : outline
    if edge === nothing
        draw_rect!(window, rect, color; radius)
    else
        width = max(1.0f0, _px(window, focused ? 1.5 : 1))
        draw_rect!(window, rect, edge; radius)
        draw_rect!(window, inset(rect, width), color; radius = radius - width)
    end
    return
end

# Text in a rectangle, centered vertically and clipped to it. `align` is
# :left, :center or :right; `offset` shifts left-aligned text to the left.
function _draw_label!(window::Window, text::AbstractString, rect::Rect, color::RGBA{Float32};
                      align::Symbol = :left, offset::Real = 0)
    size = _font_px(window)
    line = font_metrics(window.gui.font, size).line_height
    x = rect.x - offset
    if align !== :left
        spare = max(0.0f0, rect.width - measure_text(window, text; size)[1])
        x = rect.x + (align === :center ? spare / 2 : spare)
    end
    push_clip!(window, rect)
    draw_text!(window, text, x, rect.y + (rect.height - line) / 2; size, color)
    pop_clip!(window)
    return
end

# ---------------------------------------------------------------------------
# Sharing the mouse and keyboard with the rest of the application.

"""
    block_mouse!(window, rect)

Declare that `rect`, in coordinates relative to the window like those of
widgets, belongs to the interface, although no widget is there.
The mouse over it then counts as over the interface (see [`over_gui`](@ref)),
and widgets drawn *earlier* in the frame do not react to the mouse where
`rect` covers them.

[`background!`](@ref) does this for the rectangle it draws. Call it yourself
for an area that you fill in some other way.
"""
function block_mouse!(window::Window, rect::Rect)
    _check_drawing(window)
    rect = pixel_rect(window, rect)
    window.gui.used = true
    push!(window.gui.regions, (NO_ID, _visible(window, rect)))
    return window
end

"""
    feed_click!(window, id::ID)

Feed a click on the widget `id`, as a user would make it: the mouse moves to
the middle of the part of the widget that could be seen in the last frame
drawn, and the left button goes down and up. The widget sees the click in the
next frame. For tests and precompile workloads, with [`feed_key!`](@ref):

```julia
feed_click!(window, ID(SETTINGS, 1))
begin_drawing!(window)
clicked = button!(window, ID(SETTINGS, 1), rect, "Reset")      # true
```

Throws an `ArgumentError` if no widget `id` could be seen in the last frame.
On a headless window, whose clock only moves when time is fed, two clicks on a
widget with no time fed between them are a double click. Call it from the task
that draws.
"""
function feed_click!(window::Window, id::ID)
    _check_open(window)
    gui = window.gui
    regions = window.drawing ? gui.regions_before : gui.regions
    index = findlast(region -> region[1] == id, regions)
    rect = index === nothing ? Rect(0, 0, 0, 0) : regions[index][2]
    (rect.width > 0 && rect.height > 0) || throw(ArgumentError(
        "no widget with $id could be seen in the last frame drawn, so it cannot be clicked"))
    feed_motion!(window, rect.x + rect.width / 2, rect.y + rect.height / 2)
    feed_button!(window, Buttons.mouse_left, true)
    feed_button!(window, Buttons.mouse_left, false)
    return nothing
end

"""
    over_gui(window, point = window.mouse) -> Bool

Whether `point`, an `(x, y)` in pixels, is on the interface: on a widget, or
on a rectangle given to [`block_mouse!`](@ref), as of the last frame drawn.

[`pressed`](@ref), [`scrolled`](@ref) and [`dragged`](@ref) already leave out
the input that lands on the interface; this is for an application that goes
through `window.frame_events` or `window.events` itself.
"""
over_gui(window::Window, point = window.mouse) =
    _on_interface(window, (Float32(point[1]), Float32(point[2])))

"""
    wants_mouse(window) -> Bool

Whether, as of the last frame drawn, the mouse was over the interface or a
widget was being pressed or dragged (in which case the mouse may be anywhere).
While this is `true`, the application should not act on the mouse itself.
See also [`over_gui`](@ref), which answers for the position of a given event.
"""
wants_mouse(window::Window) = window.gui.wants_mouse

"""
    wants_keyboard(window) -> Bool

Whether, as of the last frame drawn, a widget had keyboard focus: a text field
is being typed into, or the user is moving through the widgets with Tab. While
this is `true`, the application should not treat key presses as its own
shortcuts.

Clicking a button, slider or checkbox does not give it keyboard focus, so
shortcuts keep working after one has been used with the mouse.
"""
wants_keyboard(window::Window) = window.gui.wants_keyboard

"""
    pressed(window, button::Button) -> Bool

Whether `button` went down in this frame's input, and the press was not for
the interface. Call it between [`begin_drawing!`](@ref) and
[`done_drawing!`](@ref), like a widget.

A key press is the interface's while a widget has keyboard focus: a text field
is being typed into, or the user is moving through the widgets with Tab (see
[`wants_keyboard`](@ref)). That includes a widget that takes the focus in this
frame, once it has been drawn. A mouse button press is the interface's where
it lands on it (see [`over_gui`](@ref)), unless the mouse is locked (see
[`lock_mouse!`](@ref)). A key held down until it repeats
counts once, when it went down.

```julia
begin_drawing!(window)
pressed(window, Buttons.key_escape) && should_close!(window, true)
```
"""
function pressed(window::Window, button::Button)
    _check_drawing(window)
    gui = window.gui
    mouse = Int(button) >= _FIRST_MOUSE_BUTTON
    !mouse && gui.keyboard_taken && return false
    for event in window.frame_events
        if event.tag === EventTags.button && event.button === button && event.pressed && !event.repeat
            (mouse && !event.locked && _on_interface(window, event.mouse)) || return true
        end
    end
    return false
end

"""
    scrolled(window) -> (dx, dy)

How far the mouse wheel or touchpad scrolled in this frame's input, leaving out
what was scrolled over the interface; `(0, 0)` if nothing was. One notch of a
wheel is 1, and positive `dy` is the wheel turning away from the user (see
`scroll` under [`Event`](@ref)). Call it between [`begin_drawing!`](@ref) and
[`done_drawing!`](@ref).

```julia
_, dy = scrolled(window)
zoom *= 1.1^dy
```
"""
function scrolled(window::Window)
    _check_drawing(window)
    dx = dy = 0.0f0
    for event in window.frame_events
        if event.tag === EventTags.scroll && (event.locked || !_on_interface(window, event.mouse))
            dx, dy = dx + event.scroll[1], dy + event.scroll[2]
        end
    end
    return (dx, dy)
end

"""
    dragged(window) -> (dx, dy)

How far, in pixels, the mouse moved in this frame's input while the user was
dragging with the left button something other than the interface, such as a 3D
scene: from a press that did not land on the interface to its release.
`(0, 0)` otherwise, including while a slider is dragged. Call it between
[`begin_drawing!`](@ref) and [`done_drawing!`](@ref).

```julia
dx, dy = dragged(window)
view.yaw += 0.01 * dx
```
"""
function dragged(window::Window)
    _check_drawing(window)
    return window.gui.drag
end

"""
    mouse_moved(window) -> (dx, dy)

How far the mouse moved in this frame's input while it was locked (see
[`lock_mouse!`](@ref)), in about pixels; `(0, 0)` while it is not locked.
Positive `dx` is to the right and positive `dy` toward the user, as on the
screen. Call it between [`begin_drawing!`](@ref) and [`done_drawing!`](@ref).

```julia
dx, dy = mouse_moved(window)
camera.yaw += 0.003 * dx
camera.pitch = clamp(camera.pitch - 0.003 * dy, -1.5, 1.5)
```
"""
function mouse_moved(window::Window)
    _check_drawing(window)
    dx = dy = 0.0f0
    for event in window.frame_events
        if event.tag === EventTags.motion && event.locked
            dx, dy = dx + event.motion[1], dy + event.motion[2]
        end
    end
    return (dx, dy)
end

"""
    scroll!(window, id::ID, rect, content_height) -> offset

Make `rect` a place that scrolls with the mouse wheel, and return how far its
content, `content_height` tall, is currently scrolled down: a number between 0
and `content_height - rect.height`. Like `rect`, both heights and the offset
are fractions of the window's height.

This only keeps track of the scrolling and draws a thin bar on the right edge
when there is more than fits. Showing the content is up to the caller: clip to
the rectangle and draw everything `offset` higher.

```julia
row = 0.04
offset = scroll!(window, ID(LOG, 1), area, row * length(lines))
push_clip!(window, pixel_rect(window, area))
for (i, line) in enumerate(lines)
    label!(window, Rect(area.x, area.y + row * (i - 1) - offset, area.width, row), line)
end
pop_clip!(window)
```
"""
function scroll!(window::Window, id::ID, rect::Rect, content_height::Real)
    _check_drawing(window)
    gui = window.gui
    gui.used = true
    area = _claim_id!(gui, id)
    limit = max(0.0f0, Float32(content_height) - rect.height)
    offset = get(gui.scrolls, area, 0.0f0)
    pixels = pixel_rect(window, rect)
    push!(gui.regions, (area, _visible(window, pixels)))    # its scrolling is not the application's
    window_height = max(window.size[2], 1)
    if gui.scroll != 0 && limit > 0 && _contains(_visible(window, pixels), gui.mouse)
        # One notch of the wheel moves three lines of text.
        offset -= gui.scroll * 3 * font_metrics(gui.font, _font_px(window)).line_height / window_height
        gui.scroll = 0.0f0          # used up: an area underneath does not scroll as well
    end
    # Content moves by whole pixels, so that text in it stays sharp.
    offset = clamp(round(offset * window_height) / window_height, 0.0f0, limit)
    gui.scrolls[area] = offset
    if limit > 0 && pixels.height > 0
        bar = max(2.0f0, _px(window, 3))
        length_ = max(2bar, pixels.height * rect.height / Float32(content_height))
        travel = (pixels.height - length_) * offset / limit
        draw_rect!(window, Rect(pixels.x + pixels.width - bar, pixels.y + travel, bar, length_),
                   gui.style.border; radius = bar / 2)
    end
    return offset
end

"""
    background!(window, rect; color = window.gui.style.panel)

A filled rectangle with rounded corners that belongs to the interface: what a
group of widgets is drawn on. `rect` is relative to the window, like those of
widgets. Draw it before the widgets that go on it.

The mouse over it counts as over the interface, so that clicks between the
widgets do not reach a scene underneath; it does [`block_mouse!`](@ref).
"""
function background!(window::Window, rect::Rect; color::Colorant = window.gui.style.panel)
    _check_drawing(window)
    pixels = pixel_rect(window, rect)
    draw_rect!(window, pixels, color; radius = _px(window, window.gui.style.radius) + 2)
    return block_mouse!(window, rect)
end

# ---------------------------------------------------------------------------
# Widgets.

"""
    label!(window, rect, text; color = window.gui.style.text, align = :left)

Text in `rect`, which is relative to the window like those of widgets: on one
line, centered vertically, cut off at the edges of the rectangle, and aligned
`:left`, `:center` or `:right`. The size of the text is `style.font_size`.
"""
function label!(window::Window, rect::Rect, text::AbstractString;
                color::Colorant = window.gui.style.text, align::Symbol = :left)
    _check_drawing(window)
    align in (:left, :center, :right) ||
        throw(ArgumentError("`align` must be :left, :center or :right, got :$align"))
    window.gui.used = true
    _draw_label!(window, text, pixel_rect(window, rect), convert(RGBA{Float32}, color); align)
    return window
end

"""
    button!(window, id::ID, rect, label) -> Bool

A button filling `rect`, which is in fractions of the window's width and
height. Returns `true` in the frame it is clicked, which
means the mouse button was pressed and released on it, or Enter or Space was
pressed while it has keyboard focus.

```julia
button!(window, ID(TOOLBAR, 1), Rect(0.02, 0.02, 0.15, 0.05), "Save") && save(document)
```
"""
function button!(window::Window, id::ID, rect::Rect, label::AbstractString)
    _check_drawing(window)
    rect = pixel_rect(window, rect)
    gui = window.gui
    style = gui.style
    widget = id
    hovered, held, clicked = _interact!(window, widget, rect)
    focused = gui.focus == widget
    if focused && _presses(window, Buttons.key_enter) + _presses(window, Buttons.key_space) > 0
        clicked = true
    end
    hovered && (gui.cursor = Cursors.hand)
    _draw_box!(window, rect, held ? style.accent : hovered ? style.hover : style.widget; focused)
    _draw_label!(window, label, rect, style.text; align = :center)
    return clicked
end

"""
    checkbox!(window, id::ID, rect, label, checked::Bool) -> Bool

A checkbox at the left of `rect` with `label` beside it. Returns the new
state: `checked`, or its opposite in the frame the user clicks anywhere in
`rect`, or presses Space or Enter while it has keyboard focus.

```julia
show_grid = checkbox!(window, ID(VIEW, 3), row, "Show grid", show_grid)
```
"""
function checkbox!(window::Window, id::ID, rect::Rect, label::AbstractString, checked::Bool)
    _check_drawing(window)
    rect = pixel_rect(window, rect)
    gui = window.gui
    style = gui.style
    widget = id
    hovered, held, clicked = _interact!(window, widget, rect)
    focused = gui.focus == widget
    if focused && _presses(window, Buttons.key_enter) + _presses(window, Buttons.key_space) > 0
        clicked = true
    end
    clicked && (checked = !checked)
    hovered && (gui.cursor = Cursors.hand)

    # A whole number of pixels, whatever the rectangle is.
    side = floor(min(rect.height, rect.width, _font_px(window) * 1.25f0))
    box = Rect(rect.x, rect.y + round((rect.height - side) / 2), side, side)
    fill = checked ? style.accent : held || hovered ? style.hover : style.widget
    _draw_box!(window, box, fill; focused, outline = checked ? nothing : style.border)
    if checked && side >= 1
        mark = _check_mark(gui.atlas, Int(side))
        shape = empty!(gui.shape)
        _quad!(shape, box.x, box.y, box.x + side, box.y + side,
               mark.u, mark.v, mark.u + side, mark.v + side, style.text)
        draw_tri!(window, shape)
    end
    _, beside = cut_left(rect, side; gap = _px(window, style.padding) + 2)
    _draw_label!(window, label, beside, style.text)
    return checked
end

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
    slider!(window, id::ID, rect, value, range; format = ...)

A slider filling `rect`, showing its value. Returns the new value: `value`, or
what the user chose by dragging along the slider, or with the Left and Right
keys while it has keyboard focus.

`range` is either a range such as `0:10` or `0:0.25:5`, in which case what the
user chooses is always one of its elements, or a tuple `(low, high)` for any
number in between, which is returned as a floating-point number.

`format` turns the value into the text shown on the slider. By default
numbers are shown with up to four significant digits.

```julia
gain = slider!(window, ID(AUDIO, 1), rect, gain, 0:0.1:2)
angle = slider!(window, ID(VIEW, 1), rect, angle, (0, 2π); format = a -> "\$(round(Int, rad2deg(a)))°")
```
"""
function slider!(window::Window, id::ID, rect::Rect, value,
                 range::Union{AbstractRange,Tuple{Real,Real}}; format = _format_value)
    _check_drawing(window)
    rect = pixel_rect(window, rect)
    gui = window.gui
    style = gui.style
    widget = id
    hovered, held, _ = _interact!(window, widget, rect)
    focused = gui.focus == widget
    position = _slider_position(value, range)
    if held && rect.width > 0 && !isnan(gui.mouse[1])    # NaN: the mouse left the window
        position = clamp((gui.mouse[1] - rect.x) / rect.width, 0.0, 1.0)
        value = _slider_value(position, range)
    elseif focused
        steps = _presses(window, Buttons.key_right; repeats = true) -
                _presses(window, Buttons.key_left; repeats = true)
        if steps != 0
            value = _slider_value(position + steps * _slider_step(range), range)
        end
    end
    range isa Tuple && (value = float(value))
    position = _slider_position(value, range)
    (hovered || held) && (gui.cursor = Cursors.resize_horizontal)

    _draw_box!(window, rect, hovered || held ? style.hover : style.widget; focused)
    # The filled part is the whole bar in another color, seen through a clip,
    # so that its left end stays rounded.
    edge = focused ? max(1.0f0, _px(window, 1.5)) : 0.0f0
    push_clip!(window, Rect(rect.x, rect.y, round(rect.width * position), rect.height))
    draw_rect!(window, inset(rect, edge), style.accent; radius = _px(window, style.radius) - edge)
    pop_clip!(window)
    _draw_label!(window, format(value), rect, style.text; align = :center)
    return value
end

"""
    choice!(window, id::ID, rect, value, options; format = string)

A row of buttons filling `rect`, one for each of `options` (a tuple or
vector), of which the one equal to `value` is lit. Returns the new value:
`value`, or the option the user clicked, or moved to with the Left and Right
keys while it has keyboard focus.

Use it to pick one of a few alternatives that are all worth seeing at once.
`format` turns an option into the text shown for it.

```julia
mode = choice!(window, ID(VIEW, 2), rect, mode, (:orbit, :pan, :zoom))
```
"""
function choice!(window::Window, id::ID, rect::Rect, value,
                 options::Union{Tuple,AbstractVector}; format = string)
    _check_drawing(window)
    rect = pixel_rect(window, rect)
    gui = window.gui
    style = gui.style
    widget = id
    hovered, held, clicked = _interact!(window, widget, rect)
    focused = gui.focus == widget
    count = length(options)
    segment = count == 0 ? rect.width : rect.width / count
    # The mouse position is NaN while the mouse is outside the window.
    under_mouse = count == 0 || segment <= 0 || !(hovered || held) || isnan(gui.mouse[1]) ? 0 :
                  clamp(floor(Int, (gui.mouse[1] - rect.x) / segment) + 1, 1, count)
    selected = something(findfirst(isequal(value), options), 0)
    if clicked && under_mouse != 0
        selected = under_mouse
    elseif focused && count > 0
        steps = _presses(window, Buttons.key_right; repeats = true) -
                _presses(window, Buttons.key_left; repeats = true)
        steps != 0 && (selected = clamp(max(selected, 1) + steps, 1, count))
    end
    selected != 0 && (value = options[selected])
    hovered && (gui.cursor = Cursors.hand)

    _draw_box!(window, rect, style.widget; focused)
    edge = focused ? max(1.0f0, _px(window, 1.5)) : 0.0f0
    inner = inset(rect, edge)
    radius = _px(window, style.radius) - edge
    for (index, option) in enumerate(options)
        # Segment edges are shared, so that rounding never leaves a gap.
        x0 = round(rect.x + (index - 1) * segment)
        x1 = round(rect.x + index * segment)
        lit = index == selected ? style.accent :
              index == under_mouse && (hovered || held) ? style.hover : nothing
        if lit !== nothing
            left, right = max(x0, inner.x), min(x1, inner.x + inner.width)
            draw_rect!(window, Rect(left, inner.y, right - left, inner.height), lit; radius)
        end
        _draw_label!(window, format(option), Rect(x0, rect.y, x1 - x0, rect.height), style.text;
                     align = :center)
    end
    return value
end

# Fill `positions` with where the pen is before each character of `text`, and
# at its end.
function _pen_positions!(positions::Vector{Float32}, window::Window, text::AbstractString, size)
    empty!(positions)
    width, _ = _layout((glyph, pen, line) -> push!(positions, pen), window.gui.atlas,
                       window.gui.font, text, _size_key(size))
    push!(positions, width)
    return positions
end

# The modifier that goes with C, X, V and A for the clipboard, and the one that
# makes the arrow keys move by words, both of which differ on macOS.
_held(buttons::ButtonSet, a::Button, b::Button) = a in buttons || b in buttons
_shift_held(buttons::ButtonSet) = _held(buttons, Buttons.key_left_shift, Buttons.key_right_shift)
_command_held(buttons::ButtonSet) = Sys.isapple() ?
    _held(buttons, Buttons.key_left_super, Buttons.key_right_super) :
    _held(buttons, Buttons.key_left_control, Buttons.key_right_control)
_word_held(buttons::ButtonSet) = Sys.isapple() ?
    _held(buttons, Buttons.key_left_alt, Buttons.key_right_alt) :
    _held(buttons, Buttons.key_left_control, Buttons.key_right_control)

_in_word(character::Char) = isletter(character) || isnumeric(character) || character == '_'

# The pen position at caret position `caret`, and the caret position whose pen
# position is nearest to `target`.
_pen_at(positions::Vector{Float32}, caret::Int) =
    positions[clamp(caret, 0, length(positions) - 1) + 1]
function _nearest_boundary(positions::Vector{Float32}, target::Real)
    nearest = 1
    for i in eachindex(positions)
        abs(positions[i] - target) < abs(positions[nearest] - target) && (nearest = i)
    end
    return nearest - 1
end

# The editing steps of a text field, on the characters of its text. The first
# two return whether the text changed.
function _delete_selection!(gui::Gui, characters::Vector{Char})
    from, to = minmax(gui.anchor, gui.caret)
    from == to && return false
    deleteat!(characters, from + 1:to)
    gui.anchor = gui.caret = from
    return true
end
function _insert_text!(gui::Gui, characters::Vector{Char}, text::AbstractString)
    changed = _delete_selection!(gui, characters)
    for character in text
        # Pasted text may have line breaks and tabs; a field has one line.
        character = character in ('\n', '\r', '\t') ? ' ' : character
        iscntrl(character) && continue
        insert!(characters, gui.caret + 1, character)
        gui.caret += 1
        changed = true
    end
    gui.anchor = gui.caret
    return changed
end
function _move_caret!(gui::Gui, characters::Vector{Char}, to::Int, selecting::Bool)
    gui.caret = clamp(to, 0, length(characters))
    selecting || (gui.anchor = gui.caret)
    return
end

# Caret positions count the characters before the caret. These find the start
# of the word at or before a position, and the end of the word at or after it.
function _word_start(characters::Vector{Char}, position::Int)
    while position > 0 && !_in_word(characters[position])
        position -= 1
    end
    while position > 0 && _in_word(characters[position])
        position -= 1
    end
    return position
end

function _word_end(characters::Vector{Char}, position::Int)
    while position < length(characters) && !_in_word(characters[position + 1])
        position += 1
    end
    while position < length(characters) && _in_word(characters[position + 1])
        position += 1
    end
    return position
end

"""
    text_field!(window, id::ID, rect, text::AbstractString) -> String

A one-line text field filling `rect`. Returns the new text: `text`, or
what it became through the user's editing in this frame.

```julia
name = text_field!(window, ID(FORM, 1), rect, name)
```

Click the field to put the caret there, or reach it with Tab, which selects
all of its text. Then:

- Typing inserts at the caret, replacing what is selected.
- Left, Right, Home and End move the caret; with Shift they select. With
  Ctrl (Option on macOS), Left, Right, Backspace and Delete work on whole words.
- Dragging the mouse selects, a double click selects a word and a triple
  click everything.
- Ctrl+A selects everything, and Ctrl+C, Ctrl+X and Ctrl+V copy, cut and
  paste through the clipboard (Cmd on macOS).
- Enter or Escape, or a click elsewhere, ends the editing.

Keys repeat while they are held. Text that is longer than the field scrolls to
keep the caret in view. While a text field has focus,
[`wants_keyboard`](@ref) is `true`, and the operating system is told where the
caret is (see [`start_text_input!`](@ref)).
"""
function text_field!(window::Window, id::ID, rect::Rect, text::AbstractString)
    _check_drawing(window)
    rect = pixel_rect(window, rect)
    gui = window.gui
    style = gui.style
    field = rect
    widget = id
    hovered, held, _ = _interact!(window, widget, field; focus_on_click = true)
    focused = gui.focus == widget
    size = _font_px(window)
    inner = inset(field, _px(window, style.padding), 0)
    result = String(text)

    if focused
        characters = collect(text)
        changed = false
        if gui.caret_owner != widget         # focus just arrived: everything is selected
            gui.caret_owner = widget
            gui.anchor = 0
            gui.caret = length(characters)
            gui.text_offset = 0
            gui.dragging_text = false
        end
        gui.caret = clamp(gui.caret, 0, length(characters))
        gui.anchor = clamp(gui.anchor, 0, length(characters))

        # The mouse. Its position is NaN while it is outside the window.
        pressed = hovered && gui.mouse_pressed
        if (pressed || held && gui.dragging_text) && !isnan(gui.mouse[1])
            # The character boundary nearest to the mouse.
            nearest = _nearest_boundary(_pen_positions!(gui.positions, window, text, size),
                                        gui.mouse[1] - inner.x + gui.text_offset)
            if pressed
                # A click soon after the last one, in the same place, adds to it.
                press = _last_press(window)
                repeated = gui.click_widget == widget &&
                           press.time - gui.click_time < style.double_click &&
                           abs(gui.mouse[1] - gui.click_x) <= _px(window, 4)
                gui.click_count = repeated ? gui.click_count + 1 : 1
                gui.click_widget, gui.click_time, gui.click_x = widget, press.time, gui.mouse[1]
                if gui.click_count == 2
                    gui.anchor, gui.caret = _word_start(characters, nearest), _word_end(characters, nearest)
                elseif gui.click_count >= 3
                    gui.anchor, gui.caret = 0, length(characters)
                else
                    gui.caret = nearest
                    # Shift, as it was when the button went down, extends the selection.
                    _shift_held(press.buttons) || (gui.anchor = nearest)
                end
                # Dragging extends a selection that a single click started.
                gui.dragging_text = gui.click_count == 1
            else
                gui.caret = nearest
            end
        end
        held || (gui.dragging_text = false)

        # The keyboard, in the order things were typed.
        for event in window.frame_events
            if event.tag === EventTags.text
                # Some systems also report a character for Ctrl or Cmd with a letter.
                _command_held(event.buttons) ||
                    (changed |= _insert_text!(gui, characters, event.text))
            elseif event.tag === EventTags.button && event.pressed
                key = event.button
                shift, words = _shift_held(event.buttons), _word_held(event.buttons)
                from, to = minmax(gui.anchor, gui.caret)
                if _command_held(event.buttons) && key === Buttons.key_a
                    gui.anchor, gui.caret = 0, length(characters)
                elseif _command_held(event.buttons) && (key === Buttons.key_c || key === Buttons.key_x)
                    if from != to
                        set_clipboard!(window, String(characters[from + 1:to]))
                        key === Buttons.key_x && (changed |= _delete_selection!(gui, characters))
                    end
                elseif _command_held(event.buttons) && key === Buttons.key_v
                    changed |= _insert_text!(gui, characters, get_clipboard(window))
                elseif key === Buttons.key_left
                    # Without Shift, a selection collapses to its near end.
                    _move_caret!(gui, characters, !shift && from != to ? from :
                                 words ? _word_start(characters, gui.caret) : gui.caret - 1, shift)
                elseif key === Buttons.key_right
                    _move_caret!(gui, characters, !shift && from != to ? to :
                                 words ? _word_end(characters, gui.caret) : gui.caret + 1, shift)
                elseif key === Buttons.key_home
                    _move_caret!(gui, characters, 0, shift)
                elseif key === Buttons.key_end
                    _move_caret!(gui, characters, length(characters), shift)
                elseif key === Buttons.key_backspace
                    if _delete_selection!(gui, characters)
                        changed = true
                    elseif gui.caret > 0
                        gui.anchor = words ? _word_start(characters, gui.caret) : gui.caret - 1
                        changed |= _delete_selection!(gui, characters)
                    end
                elseif key === Buttons.key_delete
                    if _delete_selection!(gui, characters)
                        changed = true
                    elseif gui.caret < length(characters)
                        gui.anchor = words ? _word_end(characters, gui.caret) : gui.caret + 1
                        changed |= _delete_selection!(gui, characters)
                    end
                elseif (key === Buttons.key_enter || key === Buttons.key_kp_enter ||
                        key === Buttons.key_escape) && !event.repeat
                    _set_focus!(gui, NO_ID)
                    focused = false
                    break                       # what follows is not for this field
                end
            end
        end
        changed && (result = String(characters))
    end
    # Once the field is left, the caret is forgotten: coming back by Tab starts
    # with everything selected again.
    if !focused && gui.caret_owner == widget
        gui.caret_owner = NO_ID
        gui.click_widget = NO_ID    # and a later click is a first click
    end
    hovered && (gui.cursor = Cursors.text)

    _draw_box!(window, field, style.field; focused, outline = hovered ? style.hover : style.border)
    offset = 0.0f0
    if focused
        stops = _pen_positions!(gui.positions, window, result, size)
        # Scroll just far enough to keep the caret inside the field.
        caret_x = _pen_at(stops, gui.caret)
        offset = clamp(gui.text_offset, max(0.0f0, caret_x - inner.width), caret_x)
        offset = min(offset, max(0.0f0, last(stops) - inner.width))
        gui.text_offset = offset
        metrics = font_metrics(gui.font, size)
        top = round(field.y + (field.height - metrics.line_height) / 2)
        left, right = _pen_at(stops, min(gui.anchor, gui.caret)), _pen_at(stops, max(gui.anchor, gui.caret))
        if left != right
            push_clip!(window, inner)
            draw_rect!(window, Rect(round(inner.x + left - offset), top,
                                    round(right - left), metrics.line_height), style.selection)
            pop_clip!(window)
        end
        _draw_label!(window, result, inner, style.text; offset)
        caret = Rect(round(inner.x + caret_x - offset), top, max(1.0f0, _px(window, 1)),
                     metrics.line_height)
        draw_rect!(window, caret, style.text)
        start_text_input!(window, caret)
        gui.started_text_input = true
        gui.text_field_active = true
    else
        _draw_label!(window, result, inner, style.text)
    end
    return result
end
