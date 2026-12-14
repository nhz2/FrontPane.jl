# Immediate-mode widgets.
#
# A widget is a function that is called every frame, between `begin_drawing!`
# and `end_drawing!`, with the rectangle it is to occupy. It draws itself
# there, reacts to this frame's input, and returns what the user did: whether
# a button was clicked, the new value of a slider. Nothing has to be created,
# kept or destroyed; a widget exists for as long as its function keeps being
# called. The little that must be remembered between frames (which widget is
# being pressed, which has focus, where a caret is) lives in `window.gui`.
#
# Nothing is laid out automatically. Where each widget goes is up to the
# caller; `layout.jl` has functions for working rectangles out.
#
# Widgets are placed relative to the window: a `Rect` is in fractions of its
# width and height, so that an interface keeps its arrangement when the window
# is resized. Inside, everything is worked out in pixels, in `PixelRect`s; the
# public functions convert on the way in with `pixel_rect`.
#
# This file has what the widgets share: the frame, mouse and keyboard
# handling, overlays, popups, and what tests use to drive widgets. Each widget
# is in a file of its own in `widgets/`, with the `use_*!` function that tests
# use it with: `button!` and `use_button!` in `widgets/button.jl`, and so on.
#
# Adding a widget, say `thing!` (`widgets/button.jl` is the simplest to copy):
#
# 1. A file `widgets/thing.jl`, included in `FrontPane.jl` after the other
#    widgets, with `thing!` and `use_thing!` added to the exports there.
# 2. `thing!(window, id::ID, rect::Rect, ...)` calls `_check_drawing`, turns
#    `rect` into pixels with `pixel_rect`, and calls `_interact!`, which claims
#    the ID, handles focus and notes where the widget is for the mouse. Any
#    other area that takes the mouse goes through `_add_region!`, never
#    `push!(gui.mouse_taking_regions, ...)`, or overlays put it in the wrong order.
#    A widget with text to type into passes `focus_on_click = true`; one that
#    uses Tab itself, such as an editor that indents with it, `takes_tab = true`
#    (see `_interact!` for the other keys, and the wheel, that a widget can keep).
#    Its keys are those `_key_event_indices_for` gives it, never all of
#    `frame_events`.
#    A widget with a value the user can change returns a `WidgetResult`.
#    One whose edits last several frames calls `_edit_done!` for its
#    `edit_done`, once the frame's input is taken in.
# 3. What it keeps between frames goes in `Gui` (`gui.jl`): a field with its
#    starting value, keyed by ID if each widget has its own. That is for the
#    little a widget needs to do its work. What is the application's to keep,
#    a value or a whole text with its caret and history, is given to the
#    widget by the application in every frame, which keeps it in a variable
#    of its own: the offset of a scroll area, the `TextArea` of a `text_area!`.
#    A popup's state is a `PopupState` subtype in the widget's own file
#    instead; see "Popups" below.
# 4. `use_thing!(window, id, value) = _use!(window, id, Use(:thing; ...))`, and
#    in `thing!`, `use = _take_use!(gui, id, :thing)`. A kind of value that
#    `Use` has no field for needs one added in `gui.jl`. A widget that returns
#    nothing the user can change (`selectable_label!`) has no `use_thing!`,
#    but still calls `_take_use!`, so that another widget's `use_*!` given its
#    ID is an error rather than lost.
#    A widget the user can change also takes `enabled::Bool = true`. Not
#    enabled, it calls `_disabled!` instead of `_interact!` and takes no
#    input, and draws itself as usual but not hovered, held or focused, with
#    its text in `style.dim_text` and `style.disabled` for `style.accent`.
# 5. A box (`_draw_box!`) with square corners, unless it is a button's
#    (`_button_radius`) or a slider's, colors from `gui.style`, lengths
#    through `_px` so they follow `window.scale`, and `String` for text. A widget that
#    shows no text saying what it is for (a slider, unlike a checkbox) takes
#    `name::String = ""`, for screen readers.
# 6. No dynamic dispatch, so that `juliac --trim` can compile it: keyword
#    arguments of a `Union` type, and calls that pick a method by a value,
#    are the usual causes. JET's `@report_opt` finds them.
# 7. Tests in `test/widgets.jl`, or in a file of its own beside it, through
#    the mouse and keyboard and through `use_thing!`; a row in the README's
#    widget table and, if it has a `use_thing!`, a line in the README's
#    `use_*!` example. If its arguments are of fixed types, a `precompile`
#    statement for it in `precompile.jl`.

# ---------------------------------------------------------------------------
# The frame.

# How many times the key `button` went down in the keys of the widget `id` in
# this frame (see `_key_event_indices_for`).
function _key_presses_for(window::Window, id::ID, button::Button; repeats::Bool = false)
    count = 0
    for index in _key_event_indices_for(window, id)
        event = window.frame_events[index]
        if event.tag === EventTags.button && event.button === button && event.pressed &&
           (repeats || !event.repeat) && !_is_application_shortcut(window.gui, index, event)
            count += 1
        end
    end
    return count
end

# How many times the key `button` went down in this frame's keys, whoever they
# go to: for an open popup, which has the whole keyboard.
function _key_presses_in_run(window::Window, button::Button)
    count = 0
    for index in window.gui.key_run
        event = window.frame_events[index]
        if event.tag === EventTags.button && event.button === button && event.pressed && !event.repeat
            count += 1
        end
    end
    return count
end

# The mouse, in a frame, is where the frame's input left it, for the widgets
# and for what they leave to the application: everything the mouse did in the
# frame happened there. Its buttons went down and up in the order they did,
# but all there. That is the rule to remember when writing tests.
#
# The left button, in a frame. The user does one thing at a time with it, to
# one widget: presses it, drags, lets it go. The user is slower than the
# frames, but things do not start and end with them, so a frame holds at most
# the end of one thing and the start of the next. That is three things to
# know, in this order:
#
# - `released_hold`: a release let go of the widget held from an earlier
#   frame. Without one, it stays held, unless something was pressed.
# - `left_pressed`: the button went down after that, on `pressed_widget`,
#   what is under the mouse (NO_ID for no widget). It takes the focus from
#   anything else, and makes that widget held, if it is drawn under the mouse.
# - `left_released_after_press`: the button came up after that press,
#   letting go of that widget again.
#
# Where a slow frame holds more, the presses and releases between those are
# dropped. A click is a widget let go with the mouse over it, so there is at
# most one in a frame, of the widget under the mouse. Every press counts
# toward double clicks (`click_count`), dropped or not: that is about how
# quickly they came, whatever the frames.
function _fold_left_button!(window::Window)
    gui = window.gui
    held = gui.active
    gui.released_hold, gui.pressed_widget = NO_ID, NO_ID
    gui.left_pressed = gui.left_released_after_press = gui.mouse_held_by_widget = false
    window.mouse_locked && return
    near = _px(window, gui.double_click_distance)
    mouse = gui.mouse
    under = gui.hovered === nothing ? NO_ID : gui.hovered.id
    for event in window.frame_events
        (event.tag === EventTags.button && event.button === Buttons.mouse_left && !event.locked) || continue
        if event.pressed
            again = under == gui.click_target && event.time - gui.click_time < gui.double_click_time &&
                    abs(mouse[1] - gui.click_at[1]) <= near && abs(mouse[2] - gui.click_at[2]) <= near
            gui.click_count = again ? gui.click_count + 1 : 1
            gui.click_target, gui.click_time, gui.click_at = under, event.time, mouse
            gui.left_pressed, gui.left_released_after_press, gui.press_buttons = true, false, event.buttons
        elseif gui.left_pressed
            gui.left_released_after_press = true
        elseif held != NO_ID
            gui.released_hold = held
        end
    end
    if gui.left_pressed
        gui.pressed_widget = under
        gui.active = NO_ID      # what was held before is no longer: its release, if not seen, was lost
    end
    gui.mouse_held_by_widget = held != NO_ID || (gui.left_pressed && under != NO_ID)
    return
end

# The keyboard, in a frame. Keys go to the widget with the focus, or to the
# application if none has it, and the user types into one at a time; moving
# the focus, with Tab, a press of the left button or a drop, ends one thing
# and starts the next. Keys are handled as each widget is drawn, so if two
# widgets had keys in one frame, what one did with them (copying, say) could
# come after what the other did (pasting) although it was typed before. So:
#
# A frame's keys go to one place: where the last key was typed, and only the
# keys typed there since the focus last moved (`key_widget`, `key_run`). The
# keys typed anywhere else in the frame are dropped. That is nearly always
# all of them: a key and a Tab in one frame go where the key was typed, and
# only a slow frame has keys on both sides of a move.
#
# A key is a press of a key other than Shift, Ctrl, Alt and Super, which only
# change what other keys do, or text, or what an input method composes. A
# frame without any goes to where the focus ends up, with what came after
# its last move.
#
# Tab moves the focus through the widgets of the last frame, Shift+Tab (as
# held when Tab went down) backward. A widget that takes Tab (see
# `_interact!`) keeps it while it has the focus, as one of its keys, and
# only Ctrl+Tab and Ctrl+Shift+Tab move the focus away from it; they also
# move it from any other widget. A press of the left button moves it
# away from whatever it is not on, to what it is on if that takes the focus
# from a click (see `_interact!`). A drop moves it to the drop target's
# widget, if that takes the focus with a drop, as a text field does (see
# `drop_targets_taking_focus`). Escape moves it away from the widget that has
# it, and Enter from a text field or selectable label (which take the focus
# from a click), to no widget; but while a popup is open, Escape closes the
# popup, unless a text field in it has the focus. A widget that takes Enter
# (see `_interact!`), as a text area does for a new line, keeps it as one of
# its keys. Anything that leaves the focus where it is moves nothing. While a popup is open, the focus is on its
# widget, in it or nowhere: if Tab took it elsewhere in the frame the popup
# opened, it comes back to the popup's widget.
function _fold_keyboard!(window::Window)
    gui = window.gui
    events = window.frame_events
    gui.focus_before = gui.focus
    gui.caret_before = _caret_state(gui)
    gui.popup_open_at_start = gui.popup != NO_ID
    gui.tabbed = false
    gui.focus_left_from, gui.focus_left_by = NO_ID, Buttons.none
    empty!(gui.undo_shortcut_events)
    order = gui.focusable_before
    # While a popup is open, Tab stays inside it.
    if gui.popup != NO_ID
        order = filter(_in_popup, order)
        gui.focus == NO_ID || gui.focus == gui.popup || _in_popup(gui.focus) || (gui.focus = gui.popup)
    end
    focus = gui.focus
    run_start = 1                       # of the keys typed where the focus is now
    owner, owner_start, owner_end = focus, 0, 0     # where the last key was typed; 0: no key yet
    for (index, event) in pairs(events)
        tag = event.tag
        moved = focus
        # The shortcuts for undo are the widget's where they are typed, if
        # it takes them, and the application's everywhere else.
        takes_undo = focus in gui.undo_takers_before
        takes_undo && _is_shortcut_with(event, _UNDO_SHORTCUT_KEYS) && push!(gui.undo_shortcut_events, index)
        if tag === EventTags.drop_text || tag === EventTags.drop_paths
            event.target in gui.drop_targets_taking_focus_before && (moved = event.target)
        elseif _is_application_shortcut(event, takes_undo)
            continue                        # neither a key nor a move: the application's
        elseif tag === EventTags.button && event.pressed && !event.repeat && !event.locked &&
               focus != NO_ID && _leaves_focus(gui, focus, event.button)
            moved = NO_ID
            gui.focus_left_from, gui.focus_left_by = focus, event.button
        elseif tag === EventTags.button && event.pressed && event.button === Buttons.mouse_left
            region = gui.hovered            # where the mouse is (see `_fold_left_button!`)
            if !event.locked && !(region !== nothing && region.id == focus)
                moved = region !== nothing && region.focus_on_click ? region.id : NO_ID
            end
        elseif tag === EventTags.button && event.pressed && event.button === Buttons.key_tab &&
               !event.locked && !isempty(order) &&
               !(focus in gui.tab_takers_before && !_control_held(event.buttons))  # else kept, as a key
            backward = _shift_held(event.buttons)
            at = something(findfirst(==(focus), order), backward ? 1 : 0)
            moved = order[mod1(at + (backward ? -1 : 1), length(order))]
            gui.tabbed = true
        elseif _is_key(event)
            owner, owner_start, owner_end = focus, run_start, 0
            continue
        end
        moved == focus && continue
        owner_start > 0 && owner_end == 0 && (owner_end = index - 1)
        focus = moved
        run_start = index + 1
    end
    if owner_start == 0                 # no keys: the last run, where the focus ended up
        owner, owner_start = focus, run_start
    end
    owner_end == 0 && (owner_end = length(events))
    gui.key_widget, gui.key_run = owner, owner_start:owner_end
    gui.focus = focus
    return
end

# Whether pressing `button` moves the focus away from the widget `focus`, to no
# widget (see `_fold_keyboard!`): Escape does from any, unless a popup is open
# and `focus` is not a line of text, when Escape closes the popup; Enter does
# from a line of text, unless it takes Enter itself.
function _leaves_focus(gui::Gui, focus::ID, button::Button)
    if button === Buttons.key_escape
        return gui.popup == NO_ID || _focus_on_click(gui, focus)
    elseif button === Buttons.key_enter || button === Buttons.key_kp_enter
        return _focus_on_click(gui, focus) && !(focus in gui.enter_takers_before)
    end
    return false
end

# Whether the widget `id` takes the focus from a click, as lines of text do,
# as of the last frame.
_focus_on_click(gui::Gui, id::ID) =
    any(region -> region.id == id && region.focus_on_click, gui.mouse_taking_regions_before)

# Whether `event` is a key for `_fold_keyboard!`, which has dealt with the
# shortcuts that are the application's: a press of a key other than a
# modifier, text, or what an input method composes. Text that comes with a
# shortcut is not one, nor is an input method ending what it composed.
function _is_key(event::Event)
    tag = event.tag
    tag === EventTags.text && return !_is_shortcut_text(event)
    tag === EventTags.composition && return !isempty(event.text)
    tag === EventTags.button && event.pressed || return false
    button = event.button
    return Int(button) < _FIRST_MOUSE_BUTTON && !_is_modifier(button)
end

# Whether text in `event` comes with a shortcut, as some systems also report
# a character for Ctrl or Cmd with a letter: then it is not typed. Ctrl with
# Alt is AltGr (see `_altgr_held`), which does type.
_is_shortcut_text(event::Event) = _shortcut_held(event.buttons)

# Whether `buttons` hold what Windows reports AltGr as, Ctrl with Alt: on many
# keyboards outside the US, the key that types characters such as `@`. There
# is no AltGr on macOS, where Ctrl with Option is a shortcut like any other.
_altgr_held(buttons::ButtonSet) = !Sys.isapple() && _control_held(buttons) && _alt_held(buttons)

_is_modifier(button::Button) =
    button in (Buttons.key_left_shift, Buttons.key_right_shift, Buttons.key_left_control,
               Buttons.key_right_control, Buttons.key_left_alt, Buttons.key_right_alt,
               Buttons.key_left_super, Buttons.key_right_super)

# The keys that widgets use with Ctrl (Cmd on macOS) held: select all, copy,
# cut, paste, moving and deleting by words, Home and End, the arrows of a
# color picker, and Tab, which moves the focus.
const _WIDGET_SHORTCUT_KEYS = (Buttons.key_a, Buttons.key_c, Buttons.key_x, Buttons.key_v, Buttons.key_left,
                               Buttons.key_right, Buttons.key_up, Buttons.key_down, Buttons.key_home,
                               Buttons.key_end, Buttons.key_backspace, Buttons.key_delete, Buttons.key_tab)

# The keys that a widget with an undo history of its own, a text area, also
# uses with Ctrl (Cmd on macOS): Z, which undoes, and with Shift does again,
# and Y, which does again. They are such a widget's only while it has the
# focus (see `_interact!`): everywhere else they are the application's, so
# that its own undo works while a slider or a text field has the focus.
const _UNDO_SHORTCUT_KEYS = (Buttons.key_z, Buttons.key_y)

# Whether `event` is a press of one of `keys` with Ctrl (Cmd on macOS) held.
function _is_shortcut_with(event::Event, keys::Tuple{Vararg{Button}})
    event.tag === EventTags.button && event.pressed || return false
    return event.button in keys && _shortcut_held(event.buttons)
end

# Whether `event` is a shortcut that is the application's although a widget
# has the keys, so that Ctrl+S saves while a text field is being typed into:
# a key that widgets do not use with Ctrl (Cmd on macOS), pressed with it.
# `takes_undo` says that the widget with the focus when it was pressed takes
# the shortcuts for undo. Ctrl and Alt together are AltGr on Windows, which
# types characters (`@` on a German keyboard), so that is typing.
function _is_application_shortcut(event::Event, takes_undo::Bool)
    event.tag === EventTags.button && event.pressed || return false
    button, buttons = event.button, event.buttons
    return Int(button) < _FIRST_MOUSE_BUTTON && !_is_modifier(button) && !(button in _WIDGET_SHORTCUT_KEYS) &&
           !(takes_undo && button in _UNDO_SHORTCUT_KEYS) && _shortcut_held(buttons)
end

# The same for the event at `index` of this frame's input, once
# `_fold_keyboard!` has gone through it.
_is_application_shortcut(gui::Gui, index::Int, event::Event) =
    _is_application_shortcut(event, index in gui.undo_shortcut_events)

# What the interface leaves to the application in this frame, for `pressed`
# and `shortcut_pressed`, worked out at its start so that they answer the same
# wherever they are called in it: the presses of mouse buttons while the mouse
# is the application's (see `_mouse_for_application`), and the presses of keys that the
# frame's keys are the application's for (see `_fold_keyboard!`), or that are
# its shortcuts (see `_is_application_shortcut`), unless a popup is open.
# Repeats are left out.
function _fold_application_presses!(window::Window)
    gui = window.gui
    presses = ButtonSet()
    empty!(gui.application_key_presses)
    mouse = _mouse_for_application(window)
    for (index, event) in pairs(window.frame_events)
        (event.tag === EventTags.button && event.pressed && !event.repeat) || continue
        button = event.button
        if Int(button) >= _FIRST_MOUSE_BUTTON
            event.locked || mouse || continue
        else
            gui.popup_open_at_start && continue
            _is_application_shortcut(gui, index, event) || (gui.key_widget == NO_ID && index in gui.key_run) || continue
            push!(gui.application_key_presses, (button, event.buttons))
        end
        presses = _with(presses, Integer(button), true)
    end
    gui.application_presses = presses
    return
end

# The indices in this frame's input of the keys of the widget `id` (see
# `_fold_keyboard!`): of all of them if they go to it, of none otherwise. It
# may no longer have the focus, if the last key was typed before a Tab.
_key_event_indices_for(window::Window, id::ID) =
    id != NO_ID && window.gui.key_widget == id ? window.gui.key_run : (1:0)


# Whether the mouse is the application's in this frame: it is locked, or it is
# not over the interface (as of the last frame, where the frame's input left
# it), no widget is held, and no popup is open, which has the whole mouse.
function _mouse_for_application(window::Window)
    gui = window.gui
    window.mouse_locked && return true
    return !gui.mouse_held_by_widget && !gui.popup_open_at_start && !_on_interface(window, gui.mouse)
end

# Whether the left button went down on the widget `id` in this frame. After
# the widget's `_interact!`, only if it was drawn under the mouse.
_left_pressed_on(gui::Gui, id::ID) = id != NO_ID && gui.pressed_widget == id

# Whether the left button was down on the widget `id` at some point in this
# frame, once `_interact!` has taken the widget's input: it is held, or was
# let go in this frame. A widget that follows the mouse while held follows
# it in the frame it is let go too, so that what the mouse did then is not lost.
_left_down_on_during_frame(gui::Gui, id::ID) = gui.active == id || gui.released_hold == id || _left_pressed_on(gui, id)

# Whether the mouse is over the widget `id`, which is drawn at `visible` in
# this frame: on it in the last frame, and still on it now. Unlike
# `_hovered`, whatever is held.
function _mouse_on_widget(gui::Gui, id::ID, visible::PixelRect)
    region = gui.hovered
    return region !== nothing && region.id == id && _contains(visible, gui.mouse)
end

# Whether `point` is on the interface of the last frame drawn. While a frame is
# being drawn, its own regions are not all known yet; those of the last are.
function _on_interface(window::Window, point::Tuple{Float64,Float64})
    gui = window.gui
    regions = window.drawing ? gui.mouse_taking_regions_before : gui.mouse_taking_regions
    return any(region -> _contains(region.rect, point), regions)
end

# The topmost of `regions` that contains `point`, or nothing.
function _region_at(regions::Vector{MouseTakingRegion}, point::Tuple{Float64,Float64})
    index = findlast(region -> _contains(region.rect, point), regions)
    return index === nothing ? nothing : regions[index]
end

# Whether the scene is being dragged with the left button, the one that
# widgets are used with: they do not react to the mouse meanwhile. Dragging it
# with another button leaves them as they are.
_left_drags_scene(gui::Gui) = Buttons.mouse_left in gui.scene_drags

# Whether the mouse is over the widget `id`: it is in the region under the
# mouse, and no other widget is held, as the widget being held takes the
# mouse wherever it goes.
function _hovered(gui::Gui, id::ID)
    region = gui.hovered
    return id != NO_ID && region !== nothing && region.id == id && !_left_drags_scene(gui) &&
           (gui.active == NO_ID || gui.active == id)
end

# The scroll area that the wheel at `point` goes to, as of the last frame
# drawn: that of the topmost region there (see `begin_scroll!`), or NO_ID.
function _wheel_owner_at(window::Window, point::Tuple{Float64,Float64})
    gui = window.gui
    regions = window.drawing ? gui.mouse_taking_regions_before : gui.mouse_taking_regions
    region = _region_at(regions, point)
    return region === nothing ? NO_ID : region.wheel_owner
end

# `drags`, how far each mouse button dragged the scene, after the mouse moved
# by `moved` with the buttons in `dragging` dragging it.
function _add_to_drags(drags::NTuple{_MOUSE_BUTTON_COUNT,Tuple{Float64,Float64}}, dragging::ButtonSet,
                       moved::Tuple{Float64,Float64})
    return ntuple(_MOUSE_BUTTON_COUNT) do index
        value = (_FIRST_MOUSE_BUTTON + index - 1) % UInt8       # of the button, see `_with`
        _has(dragging, value) ? drags[index] .+ moved : drags[index]
    end
end

function _begin_gui_frame!(window::Window)
    gui = window.gui
    # Drags from other programs, as the platform reported them. Nothing moves
    # the mouse while one is over the window, so motion means it is over,
    # should its end not have been told.
    empty!(gui.drops)
    for event in window.frame_events
        tag = event.tag
        if tag === EventTags.drag
            gui.drop_hovered = event.target
        elseif tag === EventTags.drag_end || tag === EventTags.motion
            gui.drop_hovered = NO_ID
        elseif tag === EventTags.drop_text || tag === EventTags.drop_paths
            push!(gui.drops, event)
        end
    end
    empty!(gui.drop_targets)
    empty!(gui.drop_layers)

    # A locked mouse is the application's: to the widgets it is not there.
    locked = window.mouse_locked
    gui.mouse = locked ? (NaN, NaN) : window.mouse
    gui.mouse_down = !locked && Buttons.mouse_left in window.buttons

    # The topmost of last frame's regions under the mouse is what it is over.
    empty!(gui.mouse_taking_regions_before)
    append!(gui.mouse_taking_regions_before, gui.mouse_taking_regions)
    empty!(gui.mouse_taking_regions)
    gui.hovered = _region_at(gui.mouse_taking_regions_before, gui.mouse)

    _fold_left_button!(window)

    # Dragging the scene, through the frame's events in order: with each mouse
    # button, from a press of it that is not on the interface to its release.
    # The other buttons are not the application's while a widget is held (see
    # `_mouse_for_application`), so a press of one then drags nothing.
    drags = ntuple(_ -> (0.0, 0.0), _MOUSE_BUTTON_COUNT)
    dragging = gui.scene_drags
    previous = window.frame_start_mouse
    for event in window.frame_events
        tag = event.tag
        if event.locked
            dragging = ButtonSet()          # a locked mouse moves by `locked_motion`
        elseif tag === EventTags.button && Int(event.button) >= _FIRST_MOUSE_BUTTON
            button = event.button
            starts = event.pressed && !_on_interface(window, event.mouse) &&
                     (button === Buttons.mouse_left || !gui.mouse_held_by_widget)
            dragging = _with(dragging, Integer(button), starts)
        elseif tag === EventTags.motion && !isempty(dragging)
            dragging = _both(dragging, event.buttons)       # a button no longer held: its release was not seen
            moved = event.mouse .- previous
            if all(isfinite, moved)                         # not if the mouse was outside the window
                drags = _add_to_drags(drags, dragging, moved)
            end
        end
        previous = event.mouse
    end
    gui.scene_drags, gui.drags = dragging, drags

    empty!(gui.focusable_before)
    append!(gui.focusable_before, gui.focusable)
    empty!(gui.focusable)
    empty!(gui.tab_takers_before)
    append!(gui.tab_takers_before, gui.tab_takers)
    empty!(gui.tab_takers)
    empty!(gui.enter_takers_before)
    append!(gui.enter_takers_before, gui.enter_takers)
    empty!(gui.enter_takers)
    empty!(gui.undo_takers_before)
    append!(gui.undo_takers_before, gui.undo_takers)
    empty!(gui.undo_takers)
    empty!(gui.drop_targets_taking_focus_before)
    append!(gui.drop_targets_taking_focus_before, gui.drop_targets_taking_focus)
    empty!(gui.drop_targets_taking_focus)
    if locked
        # While the mouse is locked, the interface takes no input at all: no
        # widget has the keyboard, so every key is the application's, and a
        # drag in progress ends here, before the widget is drawn.
        gui.focus = NO_ID
        gui.popup = NO_ID
        gui.active = NO_ID
    end
    # An open popup has the keyboard too, so that Escape closes it rather than
    # reaching the application.
    _fold_keyboard!(window)
    _fold_application_presses!(window)

    # What `use_*!` asked for this frame; what no widget takes is lost.
    gui.uses, gui.next_uses = gui.next_uses, gui.uses
    empty!(gui.next_uses)
    resize!(gui.layer_parents, 1)
    resize!(gui.layer_stack, 1)
    empty!(gui.mouse_taking_region_layers)
    empty!(gui.saved_clips)
    empty!(gui.saved_clip_counts)
    empty!(gui.scroll_stack)
    gui.scroll_focus_owner = NO_ID
    gui.popup_seen = false
    gui.file_picker_seen = false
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
    # Nor can it stay in an edit, which ends without being done.
    filter!(edit -> edit.first in gui.drawn, gui.value_changed_in_edit)
    if !gui.popup_seen                 # its widget was not drawn: the popup is gone
        gui.popup = NO_ID
        gui.popup_state = NoPopup()
    end
    # Likewise a file picker, and the system's file dialog with it.
    gui.file_picker == NO_ID || gui.file_picker_seen || _end_file_picker!(window)
    _order_layers!(window)
    # Where things can be dropped, for the platform, until the next frame: in
    # one list, those on top last.
    inbox = window.inbox
    lock(inbox.lock)
    try
        copy!(inbox.drop_targets, gui.drop_targets)
    finally
        unlock(inbox.lock)
    end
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
    # What the mouse is over, until the next frame works it out again where
    # the mouse is then (see `hovered`).
    gui.hovered = _region_at(gui.mouse_taking_regions, gui.mouse)
    gui.wants_mouse = !_left_drags_scene(gui) && (gui.active != NO_ID || gui.hovered !== nothing)
    gui.wants_keyboard = gui.focus != NO_ID || gui.popup != NO_ID
    return
end

# ---------------------------------------------------------------------------
# Popups: what a widget opens over the rest of the interface, such as the
# color picker's. One is open at a time, of any widget; opening one closes
# any other. While it is open, Tab moves only through its parts, and the
# keyboard is the interface's. A widget with a popup:
#
# - opens it with `_open_popup!`, giving the state it keeps between frames, a
#   subtype of `PopupState` defined in the widget's own file;
# - while `gui.popup == id`, sets `gui.popup_seen = true` and draws the popup
#   in an overlay (`push_overlay!`), reading its state back with a type
#   assertion: `state = gui.popup_state::MyPopup`;
# - gives the parts of the popup IDs of FrontPane's own, `ID(k, n, 0, _POPUP)`,
#   with `n` a number of the widget's own (the color picker's is 0), so that
#   they never equal the parts of another widget's popup;
# - closes it with `_close_popup!`, and then does not draw it in that frame:
#   the overlay of a popup that is drawn and closed in the same frame keeps
#   the mouse from what was under it for one more frame, and the user's next
#   click is lost. So decide on closing before drawing, as the color picker
#   does for a click outside it. A popup that closes on a choice made in it,
#   which it learns of while drawing, can return the choice at once but note
#   in its state that it is done, and close at the start of the next frame.
#   It also closes by itself when its widget is not drawn in a frame, or the
#   mouse is locked.

# Open the popup of the widget `id`, which keeps `state`. `focused` says that
# it was opened from the keyboard, which gets the focus back on closing.
function _open_popup!(gui::Gui, id::ID, state::PopupState; focused::Bool)
    gui.popup = id
    gui.popup_state = state
    gui.popup_restore_focus = focused
    return
end

# Close the popup of the widget `id`, which is drawn in this frame. Closed
# from the keyboard (`restore`), one that was opened from the keyboard gives
# the focus back to its widget; closed by a click, the focus is where the
# click put it.
function _close_popup!(gui::Gui, id::ID; restore::Bool)
    gui.popup = NO_ID
    gui.popup_state = NoPopup()
    if restore && gui.popup_restore_focus
        _set_focus!(gui, id)
        gui.seen_focus = true
    elseif _in_popup(gui.focus)
        _set_focus!(gui, NO_ID)
    end
    return
end

"""
    push_overlay!(window)

Draw what follows over the rest of the frame, until the matching
[`pop_overlay!`](@ref): over what was drawn before, and also over what is
drawn after `pop_overlay!`. This is how a popup, a menu or a tooltip stays on
top of the interface around it, whatever the order of the calls that draw them.

Overlays nest, and form a tree: one pushed while another is being drawn is
that one's child. The frame is drawn in the order of the tree, depth first:
everything drawn in a layer, in the order of the calls, then each overlay
pushed from it, with all of its own overlays, in the order they were pushed.
So a child is over its parent, and a later sibling is over an earlier one.

```julia
background!(window, panel)
if menu_open
    push_overlay!(window)
    background!(window, menu)                    # over the panel, and over the
    button!(window, ID(MENU, 1), item, "Open")   # widgets drawn after this
    pop_overlay!(window)
end
button!(window, ID(PANEL, 2), rect, "Under")
```

Widgets in an overlay are over the others for the mouse too: where they
cover a widget, that one does not see the mouse. An overlay starts with no
clip (see [`push_clip!`](@ref)); the clips in force before come back with
`pop_overlay!`.
"""
function push_overlay!(window::Window)
    _check_drawing(window)
    gui = window.gui
    push!(gui.layer_parents, last(gui.layer_stack))
    push!(gui.layer_stack, length(gui.layer_parents))
    push!(gui.saved_clip_counts, length(window.clips))
    append!(gui.saved_clips, window.clips)
    empty!(window.clips)
    return
end

"""
    pop_overlay!(window)

End the overlay that the matching [`push_overlay!`](@ref) began, and go back
to drawing where it was pushed from. Every [`push_clip!`](@ref) made in the
overlay must have been popped.
"""
function pop_overlay!(window::Window)
    _check_drawing(window)
    gui = window.gui
    length(gui.layer_stack) > 1 ||
        throw(ArgumentError("`pop_overlay!` without a matching `push_overlay!`"))
    isempty(window.clips) || throw(ArgumentError(
        "`pop_overlay!` with $(length(window.clips)) `push_clip!` not yet popped in the overlay"))
    pop!(gui.layer_stack)
    start = length(gui.saved_clips) - pop!(gui.saved_clip_counts)
    append!(window.clips, @view gui.saved_clips[start + 1:end])
    resize!(gui.saved_clips, start)
    return
end

# Note that `rect` belongs to the widget `id` (NO_ID for none), in the layer
# being drawn. The wheel over it goes to the scroll area `owner`: by default,
# the one it is drawn in, if any.
function _add_region!(gui::Gui, id::ID, rect::PixelRect; owner::ID = _scroll_owner(gui),
                      focus_on_click::Bool = false)
    push!(gui.mouse_taking_regions, MouseTakingRegion(id, rect, owner, focus_on_click))
    push!(gui.mouse_taking_region_layers, last(gui.layer_stack))
    return
end

# The scroll area that what is drawn now is in: the innermost one begun and
# not yet ended, unless an overlay was pushed since, which is not in it.
function _scroll_owner(gui::Gui)
    isempty(gui.scroll_stack) && return NO_ID
    frame = last(gui.scroll_stack)
    return frame.layer == last(gui.layer_stack) ? frame.id : NO_ID
end

# Number the layers in the order they are drawn: `layer`, then its children
# in the order they were pushed, each with all of its descendants. `given` is
# the last number given so far; returns the last number given.
function _rank_layers!(ranks::Vector{Int32}, parents::Vector{Int32}, layer::Int, given::Int)
    given += 1
    ranks[layer] = given
    for child in layer + 1:length(parents)      # children are pushed after their parent
        parents[child] == layer && (given = _rank_layers!(ranks, parents, child, given))
    end
    return given
end

# At the end of a frame with overlays: put its batches, with their vertices
# and images, and its regions in the order of their layers. Within a layer,
# the order of the calls stays.
function _order_layers!(window::Window)
    gui = window.gui
    parents = gui.layer_parents
    length(parents) == 1 && return
    ranks = resize!(gui.layer_ranks, length(parents))
    _rank_layers!(ranks, parents, 1, 0)

    batches, vertices = window.batches, window.vertices
    order = sortperm!(resize!(gui.order, length(batches)), batches; by = batch -> ranks[batch.layer])
    sorted_vertices, sorted_batches = empty!(gui.sorted_vertices), empty!(gui.sorted_batches)
    new_firsts = resize!(gui.new_firsts, length(batches))
    for index in order
        batch = batches[index]
        new_firsts[index] = length(sorted_vertices)
        append!(sorted_vertices, @view vertices[batch.first + 1:batch.first + batch.count])
        push!(sorted_batches, Batch(batch.scissor, new_firsts[index], batch.count,
                                    batch.texture, batch.sampler, batch.mode, batch.layer))
    end
    # An image's vertices move with their batch. Both are in the order drawn.
    images = window.frame_images
    holder = 1                                  # the batch with the image's vertices
    for (i, image) in enumerate(images)
        while batches[holder].first + batches[holder].count <= image.vertex
            holder += 1
        end
        moved = image.vertex - batches[holder].first + new_firsts[holder]
        images[i] = FrameImage(image.bytes, image.width, image.height, moved)
    end
    copyto!(batches, sorted_batches)
    copyto!(vertices, sorted_vertices)

    regions, layers = gui.mouse_taking_regions, gui.mouse_taking_region_layers
    order = sortperm!(resize!(gui.order, length(regions)), layers; by = layer -> ranks[layer])
    sorted_regions = empty!(gui.sorted_mouse_taking_regions)
    for index in order
        push!(sorted_regions, regions[index])
    end
    copyto!(regions, sorted_regions)

    # Drop targets likewise: within a layer they stay in the order given, so
    # the platform only has to take the last one at the pointer.
    targets, layers = gui.drop_targets, gui.drop_layers
    order = sortperm!(resize!(gui.order, length(targets)), layers; by = layer -> ranks[layer])
    sorted_targets = empty!(gui.sorted_drop_targets)
    for index in order
        push!(sorted_targets, targets[index])
    end
    copyto!(targets, sorted_targets)
    return
end

# ---------------------------------------------------------------------------
# Helpers shared by the widgets.

# A length from the style, in pixels on this window.
_px(window::Window, length::Real) = round(length * window.scale)

"""
    font_px(window) -> Float64

The size, in pixels, of the text that widgets draw on `window`:
`window.gui.style.font_size` times `window.scale`, rounded to a whole
pixel, and at least 1. Pass it as `size` to [`draw_text!`](@ref),
[`measure_text`](@ref) or [`font_metrics`](@ref) for text that matches
the widgets':

```julia
r = pixel_rect(window, area)
draw_text!(window, "Total", r.x, r.y; size = font_px(window), color = window.gui.style.text)
```

It follows the style and the window's scale, which can change from one
frame to the next, when the window moves to another display: call it in
each frame rather than keeping what it returns.
"""
font_px(window::Window) = max(1.0, _px(window, window.gui.style.font_size))

# Note that a widget with this id is drawn in this frame. An id may be used
# once per frame: two widgets with one identity would share what is
# remembered about them, and each would react to input meant for the other.
function _claim_id!(gui::Gui, id::ID)
    id in gui.drawn && throw(ArgumentError(
        "two widgets were given $id in the same frame; every widget needs an ID of its own"))
    push!(gui.drawn, id)
    return id
end

"""
    pixel_rect(window, rect::Rect) -> PixelRect

Convert `rect` from fractions of the window's width and height to pixels:
the rectangle to give to [`draw_rect!`](@ref), [`push_clip!`](@ref) and the
other drawing functions in order to draw exactly where a widget with that
rectangle is. The edges are on whole pixels, as those of widgets are.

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
    return PixelRect(x0, y0, max(0.0, x1 - x0), max(0.0, y1 - y0))
end

"""
    relative_rect(window, rect::PixelRect) -> Rect

Convert `rect` from pixels to fractions of the window's width and height. Use
it for a widget that should have a size in pixels rather than follow the size
of the window:

```julia
s = window.scale
button!(window, ID(1), relative_rect(window, PixelRect(16s, 16s, 120s, 28s)), "Reset")
```

See also [`pixel_rect`](@ref), which goes the other way.
"""
function relative_rect(window::Window, rect::PixelRect)
    width, height = max.(window.size, 1)        # a minimized window has no size
    return Rect(rect.x / width, rect.y / height, rect.width / width, rect.height / height)
end

"""
    text_box(window, text; padding = 0) -> Rect

The room `text` takes up as widgets draw it, as a [`Rect`](@ref) at `(0, 0)`:
the width is how far the pen moves, rounded up to whole pixels, and the
height is one line of the widgets' font, whatever the text. Line height
alone is `text_box(window, "").height`.

Text in widgets has a fixed size (`style.font_size` times `window.scale`),
while rectangles that are fractions of the window shrink with it. Use this to
give a widget at least the room its text needs, or to size it by its text:

```julia
padding = window.gui.style.padding
box = text_box(window, "Reset view"; padding)          # a button the size of its label
button!(window, ID(1), Rect(0.02, 0.02, box.width, box.height), "Reset view")

row = max(0.05, text_box(window, ""; padding).height)  # rows never too low for text
```

`padding` is room added on each side, in the units of the style (multiplied
by `window.scale`); `window.gui.style.padding` is what buttons and text fields
leave around their text. For the box the glyphs themselves cover, see
[`ink_box`](@ref).
"""
function text_box(window::Window, text::String; padding::Real = 0)
    size = font_px(window)
    room = 2 * _px(window, padding)
    width = ceil(measure_text(window.gui.font, text; size)[1]) + room
    height = ceil(font_metrics(window.gui.font, size).line_height) + room
    return relative_rect(window, PixelRect(0, 0, width, height))
end

"""
    ink_box(window, text) -> Rect

The rectangle the glyphs of `text` cover as widgets draw it, relative to the
text's top-left corner, in fractions of the window: what
[`measure_ink`](@ref) gives in pixels for the widgets' font and text size,
as a [`Rect`](@ref). See that for what it holds.
"""
ink_box(window::Window, text::String) =
    relative_rect(window, measure_ink(window.gui.font, text; size = font_px(window)))

# The modifier that goes with C, X, V and A for the clipboard, and the one that
# makes the arrow keys move by words, both of which differ on macOS.
_either_held(buttons::ButtonSet, a::Button, b::Button) = a in buttons || b in buttons
_shift_held(buttons::ButtonSet) = _either_held(buttons, Buttons.key_left_shift, Buttons.key_right_shift)
_control_held(buttons::ButtonSet) = _either_held(buttons, Buttons.key_left_control, Buttons.key_right_control)
_alt_held(buttons::ButtonSet) = _either_held(buttons, Buttons.key_left_alt, Buttons.key_right_alt)
_super_held(buttons::ButtonSet) = _either_held(buttons, Buttons.key_left_super, Buttons.key_right_super)
_command_held(buttons::ButtonSet) = Sys.isapple() ?
    _either_held(buttons, Buttons.key_left_super, Buttons.key_right_super) :
    _either_held(buttons, Buttons.key_left_control, Buttons.key_right_control)
_word_held(buttons::ButtonSet) = Sys.isapple() ?
    _either_held(buttons, Buttons.key_left_alt, Buttons.key_right_alt) :
    _control_held(buttons) && !_altgr_held(buttons)

# Whether `buttons` hold the key that goes with shortcuts, Ctrl or Cmd, for a
# shortcut: not as part of AltGr (see `_altgr_held`), which types characters.
# Every shortcut, a widget's or the application's, goes by this.
_shortcut_held(buttons::ButtonSet) = _command_held(buttons) && !_altgr_held(buttons)

# The part of `rect` that the current clip lets through.
function _visible(window::Window, rect::PixelRect)
    x, y, width, height = _current_clip(window)
    x0, y0 = max(rect.x, x), max(rect.y, y)
    x1, y1 = min(rect.x + rect.width, x + width), min(rect.y + rect.height, y + height)
    return PixelRect(x0, y0, max(0.0, x1 - x0), max(0.0, y1 - y0))
end

# Mouse handling common to all widgets. Returns whether the mouse is over the
# widget, whether the button is held on it, and whether it was clicked: pressed
# and released on the same widget.
#
# Keyboard focus is reached with Tab. Only a widget with text to type into or
# select takes it from a click as well (`focus_on_click`): if clicking a button
# left the focus on it, the next press of Space or Enter, which the application
# may well use as a shortcut, would click it again.
#
# A widget that `takes_tab`, such as an editor that indents with it, keeps
# Tab and Shift+Tab while it has the focus: they are among its keys (see
# `_key_event_indices_for`) rather than moving the focus on. Ctrl+Tab and
# Ctrl+Shift+Tab move the focus away from it, so that the keyboard alone
# can always leave it.
#
# Likewise, one that `takes_enter` keeps Enter, which otherwise leaves a
# widget that takes the focus from a click; Escape still leaves it. One that
# `takes_undo` keeps the shortcuts for undo (see `_UNDO_SHORTCUT_KEYS`), which
# otherwise are the application's. And one that `takes_wheel` scrolls
# something of its own: the wheel over it is its own, not that of a scroll
# area it is in, nor the application's (see `scrolled`).
function _interact!(window::Window, id::ID, rect::PixelRect; focus_on_click::Bool = false,
                    takes_tab::Bool = false, takes_enter::Bool = false, takes_undo::Bool = false,
                    takes_wheel::Bool = false)
    gui = window.gui
    gui.used = true
    _claim_id!(gui, id)
    push!(gui.focusable, id)
    takes_tab && push!(gui.tab_takers, id)
    takes_enter && push!(gui.enter_takers, id)
    takes_undo && push!(gui.undo_takers, id)
    visible = _visible(window, rect)
    _add_region!(gui, id, visible; owner = takes_wheel ? id : _scroll_owner(gui), focus_on_click)
    # The mouse is over this widget if it was the topmost thing there in the
    # last frame, and still is where the widget is now. While the button is
    # held on one widget, the others do not react to the mouse passing over.
    hovered = _hovered(gui, id) && _contains(visible, gui.mouse)
    # The left button (see `_fold_left_button!`): first the release of a hold
    # from an earlier frame, then the frame's press, and the release after it.
    clicked = false
    if gui.released_hold == id
        clicked = _mouse_on_widget(gui, id, visible)
        gui.active == id && (gui.active = NO_ID)
    end
    # The press has moved the focus already (see `_fold_keyboard!`).
    if _left_pressed_on(gui, id)
        if !_mouse_on_widget(gui, id, visible)
            gui.pressed_widget = NO_ID        # it moved away: the press landed on nothing
            gui.focus == id && focus_on_click && (gui.focus = NO_ID)
        else
            gui.active = id
            if gui.left_released_after_press
                clicked = true
                gui.active = NO_ID
            end
        end
    end
    gui.active == id && (gui.seen_active = true)
    if gui.focus == id
        gui.seen_focus = true
        # A scroll area shows the focused widget when Tab moves to it.
        owner = _scroll_owner(gui)
        if owner != NO_ID
            gui.scroll_focus, gui.scroll_focus_owner = rect, owner
        end
    end
    return hovered, gui.active == id, clicked
end

# What a widget that is not enabled calls in place of `_interact!`, with
# its `id` and where it is drawn. It is drawn, but it is not a widget the
# user can use: it claims its ID, and takes the mouse from what is under it,
# the scene included, as `block_mouse!` does, so that `hovered` says when
# the mouse is over it (for a hint that says why it is not enabled). A
# `use_*!` function given it throws, as a user could not use it.
#
# It takes no input. What the start of the frame gave it, from the last
# frame, where it may have been enabled, it does not look at: a press, the
# focus and its keys, a hold. As it is not seen with the focus or held, the
# end of the frame lets those go, and closes its popup or file dialog, as for
# a widget that is not drawn.
function _disabled!(window::Window, id::ID, rect::PixelRect)
    gui = window.gui
    gui.used = true
    _claim_id!(gui, id)
    _add_region!(gui, id, _visible(window, rect))
    use = pop!(gui.uses, id, nothing)
    use === nothing || throw(_not_enabled(use, id))
    return
end

# The error of a widget that is not enabled, given `use` by a `use_*!` function.
_not_enabled(use::Use, id::ID) =
    ArgumentError("`use_$(use.kind)!` was given $id, which is not enabled, so a user could not use it")

# Whether an edit of the widget `id` (see `WidgetResult`) is done in this
# frame, given whether the user changed its value in this frame
# (`value_changed`) and whether it is `in_edit`, able to change over several
# frames (held, focused or with its popup open), now that the frame's input
# is taken in. An edit ends in the first frame the widget is not in one, and
# is done if the value changed at some point during it; a change made while
# not in an edit is done at once. An edit is often ended before the widget is
# called, by Tab, a click on another widget or locking the mouse, so the
# edits in progress are remembered here, not worked out from those.
function _edit_done!(gui::Gui, id::ID; value_changed::Bool, in_edit::Bool, ended::Bool = false)
    value_changed_in_edit = gui.value_changed_in_edit
    if ended && haskey(value_changed_in_edit, id)
        # Let go and taken again in one frame: the frame's change is the end
        # of the edit that is done, and the new one starts unchanged.
        done = pop!(value_changed_in_edit, id) | value_changed
        in_edit && (value_changed_in_edit[id] = false)
        return done
    elseif in_edit
        value_changed_in_edit[id] = get(value_changed_in_edit, id, false) | value_changed
        return false
    elseif haskey(value_changed_in_edit, id)
        return pop!(value_changed_in_edit, id) | value_changed
    else
        return value_changed
    end
end

# A widget's body: filled, inside a line of `style.halo` and, inside that, a
# line of `outline`. That line is wider, and `style.focus` when the widget has
# focus, or `style.border_hover` when it is `hovered`.
# One of the two lines shows on any background. Its corners are square,
# unless given a `radius` (in pixels).
function _draw_box!(window::Window, rect::PixelRect, color::RGBA{N0f8}; focused::Bool = false,
                    hovered::Bool = false, outline::RGBA{N0f8} = window.gui.style.border, radius::Real = 0)
    style = window.gui.style
    halo = max(1.0, _px(window, 1))
    line = _box_edge(window, focused, hovered) - halo
    draw_rect!(window, rect, style.halo; radius)
    inner = inset(rect, halo)
    draw_rect!(window, inner, focused ? style.focus : hovered ? style.border_hover : outline;
               radius = max(0, radius - halo))
    draw_rect!(window, inset(inner, line), color; radius = max(0, radius - halo - line))
    return
end

# The `radius` of a button's box, in pixels.
_button_radius(window::Window) = _px(window, window.gui.style.button_radius)

# How far inside the edge of a box (see `_draw_box!`) its fill starts.
_box_edge(window::Window, focused::Bool, hovered::Bool = false) =
    max(1.0, _px(window, 1)) + max(1.0, _px(window, focused || hovered ? 2 : 1))

# The most that is, for what must not move as the line changes.
_widest_box_edge(window::Window) = _box_edge(window, true)

# Text in a rectangle, centered vertically and clipped to it. `align` is
# :left, :center or :right; `offset` shifts left-aligned text to the left.
function _draw_label!(window::Window, text::String, rect::PixelRect, color::RGBA{N0f8};
                      align::Symbol = :left, offset::Real = 0)
    size = font_px(window)
    line = font_metrics(window.gui.font, size).line_height
    x = rect.x - offset
    if align !== :left
        spare = max(0.0, rect.width - measure_text(window.gui.font, text; size)[1])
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

Declare that `rect`, a [`Rect`](@ref) relative to the window like those of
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
    _add_region!(window.gui, NO_ID, _visible(window, rect))
    return
end

"""
    drop_target!(window, id::ID, rect; text = false, paths = false) -> (; hovering, drops)

Let things that are dragged from other programs be dropped on `rect`, a
[`Rect`](@ref) relative to the window like the rectangles of widgets: text (`text = true`), such as a selection or a link from a browser,
or files and folders (`paths = true`), such as from a file manager, or both.
Returns:

- `hovering::Bool`: something it takes is being dragged over it, which is
  worth showing.
- `drops::Vector{Event}`: what was dropped on it since the last frame, in
  order; nearly always nothing, or one drop. Each is an `EventTags.drop_paths`
  event, whose `paths` are the absolute paths of the files or folders dropped,
  never empty, or an `EventTags.drop_text` event, whose `text` was dropped and
  may be empty. Its `position` is where, in pixels like `window.mouse`. The
  vector is not yours to change.

```julia
target = drop_target!(window, ID(FILES, 1), area; paths = true)
draw_rect!(window, pixel_rect(window, area), target.hovering ? style.hover : style.panel)
for drop in target.drops
    append!(files, drop.paths)
end
```

Files go to a target that takes paths as paths; to one that takes only text,
as their paths, one per line. A link, from a browser say, comes as files do,
since what is dragged cannot be looked at until it is dropped: a target that
takes paths shows `hovering` for one too, and gets nothing for it if it is
not a local file, unless it takes text, when it gets the link's URL. While
the mouse is locked (see [`lock_mouse!`](@ref)), nothing can be dropped.

A drop target is not a widget: nothing is drawn, it does not take the mouse,
and widgets drawn over it do not keep drops from it. It can have the `ID` of
the widget it belongs to, which is how [`text_field!`](@ref) takes dropped
text, but no two drop targets in a frame may have the same `ID`. Where drop
targets overlap, the topmost counts, and it alone: the one given last, or in
the overlay drawn last (see [`push_overlay!`](@ref)). If it does not take
what is dragged, nothing can be dropped there. So one that takes nothing
keeps drops from what it covers, as the popup of a [`color_picker!`](@ref)
does for the whole window.

The window system is told at once whether a drop would be taken, from the
drop targets of the last frame drawn: a window with none takes nothing. It
is told when what is dragged gets somewhere, and not again until it moves, so
a drop target that only appears under a drag that is standing still takes it
once it moves. A drop comes in the frame after, to the drop target with the
`ID` it was dropped on, wherever that is by then; if there is none by then,
it is only among the window's events. To test one, see [`feed_drop!`](@ref).
"""
function drop_target!(window::Window, id::ID, rect::Rect; text::Bool = false, paths::Bool = false)
    _check_drawing(window)
    gui = window.gui
    any(target -> target.id == id, gui.drop_targets) && throw(ArgumentError(
        "two drop targets were given $id in the same frame; each needs an ID of its own"))
    visible = _visible(window, pixel_rect(window, rect))
    push!(gui.drop_targets, DropTarget(id, (visible.x, visible.y, visible.width, visible.height), text, paths))
    push!(gui.drop_layers, last(gui.layer_stack))
    drops = any(drop -> drop.target == id, gui.drops) ? filter(drop -> drop.target == id, gui.drops) : _NO_DROPS
    return (hovering = gui.drop_hovered == id, drops = drops)
end

# The `drops` of every drop target that nothing was dropped on.
const _NO_DROPS = Event[]

# Ask the widget `id` to act in the next frame as `use` says, for a `use_*!`
# function. The widget must have been seen in the last frame.
function _use!(window::Window, id::ID, use::Use)
    _check_open(window)
    _seen(window, id, "used")
    window.gui.next_uses[id] = use
    return nothing
end

# What a `use_*!` function asked of the widget `id`, of the kind `kind`, for
# this frame, or `nothing`. It is taken out, so that it counts once.
function _take_use!(gui::Gui, id::ID, kind::Symbol)
    use = pop!(gui.uses, id, nothing)
    use === nothing && return nothing
    use.kind === kind || throw(ArgumentError(
        "`use_$(use.kind)!` was given $id, which is not a $(use.kind) but a $kind"))
    return use
end

# Where the widget `id` could be seen in the last frame drawn. Throws if it
# could not be, saying that it cannot be `done` to.
function _seen(window::Window, id::ID, done::String)
    gui = window.gui
    regions = window.drawing ? gui.mouse_taking_regions_before : gui.mouse_taking_regions
    index = findlast(region -> region.id == id, regions)
    rect = index === nothing ? PixelRect(0, 0, 0, 0) : regions[index].rect
    (rect.width > 0 && rect.height > 0) || throw(ArgumentError(
        "no widget with $id could be seen in the last frame drawn, so it cannot be $done"))
    return rect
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
    rect = _seen(window, id, "clicked")
    feed_mouse_position!(window, rect.x + rect.width / 2, rect.y + rect.height / 2)
    feed_button!(window, Buttons.mouse_left, true)
    feed_button!(window, Buttons.mouse_left, false)
    return nothing
end

"""
    feed_drop!(window, paths::Vector{String}, id::ID)
    feed_drop!(window, text::String, id::ID)

Drop the files or folders `paths`, or `text`, on the drop target `id` (see
[`drop_target!`](@ref)), as a user would: at the middle of the part of it
that could be seen in the last frame drawn. The rest is what
[`feed_drop!`](@ref) at that point does: the drop target there decides what
the window gets, and gets it in the next frame, so a drop target on top of
the middle of this one gets it instead. A [`text_field!`](@ref) is a drop
target with its own ID.

```julia
feed_drop!(window, ["/home/me/notes.txt"], ID(FILES, 1))
begin_drawing!(window)
target = drop_target!(window, ID(FILES, 1), area; paths = true)
target.drops[1].paths == ["/home/me/notes.txt"]
```

Throws an `ArgumentError` if no drop target `id` could be seen in the last
frame drawn. Call it from the task that draws.
"""
function feed_drop!(window::Window, what::Union{Vector{String},String}, id::ID)
    _check_open(window)
    x, y = _drop_point(window, id)
    feed_drop!(window, what, x, y)
    return nothing
end

"""
    feed_drag!(window, id::ID; text = false, paths = false)

Deliver what a drag from another program over the drop target `id` would, as
[`feed_drag!`](@ref) at a place does, at the point that
[`feed_drop!(window, paths_or_text, id)`](@ref feed_drop!) drops on. In the
next frame the target shows `hovering` if it takes what is offered. Throws as
that does. Call it from the task that draws.
"""
function feed_drag!(window::Window, id::ID; text::Bool = false, paths::Bool = false)
    _check_open(window)
    x, y = _drop_point(window, id)
    feed_drag!(window, x, y; text, paths)
    return nothing
end

# The middle of the drop target `id` as it could be seen in the last frame
# drawn, in pixels: what `feed_drop!` and `feed_drag!` given an ID drop on.
# As `_seen` is for widgets; drop targets are not among the widgets' regions.
function _drop_point(window::Window, id::ID)
    inbox = window.inbox
    lock(inbox.lock)
    x, y, width, height = try
        index = findlast(target -> target.id == id, inbox.drop_targets)
        index === nothing ? (0.0, 0.0, 0.0, 0.0) : inbox.drop_targets[index].rect
    finally
        unlock(inbox.lock)
    end
    (width > 0 && height > 0) || throw(ArgumentError(
        "no drop target with $id could be seen in the last frame drawn, so nothing can be dropped on it"))
    return (x + width / 2, y + height / 2)
end

"""
    over_gui(window, point = window.mouse) -> Bool

Whether `point`, an `(x, y)` in pixels, is on the interface: on a widget, or
on a rectangle given to [`block_mouse!`](@ref), as of the last frame drawn.

[`pressed`](@ref) and [`dragged`](@ref) already leave out the input that
lands on the interface; this is for an application that goes through
`window.frame_events` or `window.events` itself. The wheel is the
interface's only over a scroll area (see [`scrolled`](@ref)).
"""
over_gui(window::Window, point = window.mouse) =
    _on_interface(window, (Float64(point[1]), Float64(point[2])))

"""
    wants_mouse(window) -> Bool

Whether, as of the last frame drawn, the mouse was over the interface or a
widget was being pressed or dragged (in which case the mouse may be anywhere).
While this is `true`, the application should not act on the mouse itself.
See also [`over_gui`](@ref), which answers for the position of a given event.
"""
wants_mouse(window::Window) = window.gui.wants_mouse

"""
    hovered(window, id::ID) -> Bool

Whether the mouse is over the widget `id`: it is the topmost thing under the
mouse, as of the last frame drawn, and no other widget is being pressed or
dragged. Widgets go by the last frame too, so this is known before the
widget is drawn in a frame as well as after: for a tooltip, a hint, or
highlighting what the widget stands for in a 3D view.

```julia
export_id = ID(TOOLS, 1)
button!(window, export_id, row, "Export") && export_scene(scene)
hovered(window, export_id) && label!(window, status_bar, "Write the scene to a .glb file")
```

It is `false` while the mouse is locked or outside the window, for a widget
covered by a popup or by [`block_mouse!`](@ref), and for one that was not
drawn in the last frame. For a scroll area's `id`, it is about its bar. For a
widget given `enabled = false` it is `true` as for any other, to say why it is
grayed out.
"""
hovered(window::Window, id::ID) = _hovered(window.gui, id)

"""
    wants_keyboard(window) -> Bool

Whether, as of the last frame drawn, a widget had keyboard focus: a text field
is being typed into, a selectable label was clicked, or the user is moving
through the widgets with Tab. While
this is `true`, the application should not treat key presses as its own
shortcuts.

Clicking a button, slider or checkbox does not give it keyboard focus, so
shortcuts keep working after one has been used with the mouse.
"""
wants_keyboard(window::Window) = window.gui.wants_keyboard

"""
    pressed(window, button::Button) -> Bool

Whether `button` went down in this frame's input, and the press was not for
the interface, with any modifiers held. Call it between
[`begin_drawing!`](@ref) and [`end_drawing!`](@ref), like a widget; it gives
the same answer wherever it is called in the frame. For a shortcut such as
Ctrl+S, see [`shortcut_pressed`](@ref).

A key press is the interface's if a widget had keyboard focus when it was
pressed: a text field was being typed into, a selectable label had been
clicked, or the user was moving through the widgets with Tab (see
[`wants_keyboard`](@ref)); and so are all of them while a popup is open.
Tab, clicks and drops move the focus in the order they came in the frame. A
frame's keys go to one place, the application or a widget: where the last
key was typed, and only those typed there since the focus last moved. So
keys typed just before a click that leaves a text field are the field's, and
those just after it the application's; where a slow frame has both, the
earlier are no one's. Shift, Ctrl, Alt and Super do not count as keys for
this; in a frame with no other key, they go where the focus ends up.

Shortcuts are the exception: a key pressed with Ctrl (Cmd on macOS) is the
application's even while a widget has the focus, unless widgets use it: A,
C, X and V (select all, copy, cut, paste), the arrows, Home, End, Backspace,
Delete and Tab; and, while a [`text_area!`](@ref) has the focus, Z and Y,
with which it undoes its own edits. Ctrl and Alt together are AltGr on
Windows, which types characters, so they are left to the widgets.

A mouse button press is the interface's if the mouse is over the interface
(see [`over_gui`](@ref)) where this frame's input left it, as the widgets take
it, unless the mouse is locked (see [`lock_mouse!`](@ref)). A key held down
until it repeats counts once, when it went down.

```julia
begin_drawing!(window)
pressed(window, Buttons.key_escape) && should_close!(window, true)
```
"""
function pressed(window::Window, button::Button)
    _check_drawing(window)
    return button in window.gui.application_presses
end

"""
    shortcut_pressed(window, key::Button; command = false, shift = false, alt = false,
                     control = false, super = false) -> Bool

Whether `key` went down in this frame's input with exactly the modifiers
asked for held, and the press was the application's (see [`pressed`](@ref),
which ignores modifiers). Call it between [`begin_drawing!`](@ref) and
[`end_drawing!`](@ref).

- `command`: the key that goes with shortcuts on this system: Ctrl, or Cmd
  on macOS. Use it for shortcuts that work everywhere.
- `shift`, `alt` (Option on macOS), `control`, `super` (Cmd on macOS, the
  Windows key on Windows): the keys themselves, for shortcuts of one system.
  `command` and the key it stands for cannot both be given.

Either key of a pair counts, left or right. The modifiers are those held when
`key` went down, so Ctrl+S counts even if Ctrl was let go before S in the same
frame, and Ctrl+Shift+S is not Ctrl+S. A key held until it repeats counts
once, when it went down.

Keys are named by where they are on a US keyboard (see [`Button`](@ref)), not
by the letter they type, so on a French keyboard `Buttons.key_z` is the key
marked W. Shortcuts with Ctrl and Alt together collide with AltGr on many
layouts, which types characters, and are not seen while a widget has the
focus; better not to use them.

```julia
shortcut_pressed(window, Buttons.key_s; command = true) && save(document)
shortcut_pressed(window, Buttons.key_z; command = true, shift = true) && redo!(document)
```
"""
function shortcut_pressed(window::Window, key::Button; command::Bool = false, shift::Bool = false,
                          alt::Bool = false, control::Bool = false, super::Bool = false)
    _check_drawing(window)
    (key === Buttons.none || Int(key) >= _FIRST_MOUSE_BUTTON || _is_modifier(key)) && throw(ArgumentError(
        "`shortcut_pressed` takes a key that is not a modifier, not $(Symbol(key))"))
    if command
        if Sys.isapple()
            super && throw(ArgumentError("`command` is `super` on macOS: give one or the other"))
            super = true
        else
            control && throw(ArgumentError("`command` is `control` on this system: give one or the other"))
            control = true
        end
    end
    for (button, buttons) in window.gui.application_key_presses
        button === key && _shift_held(buttons) == shift && _control_held(buttons) == control &&
            _alt_held(buttons) == alt && _super_held(buttons) == super && return true
    end
    return false
end

"""
    scrolled(window) -> (dx, dy)

How far the mouse wheel or touchpad scrolled in this frame's input, leaving out
what was scrolled over a scroll area (see [`scroll!`](@ref)) or a text area
that has something to scroll (see [`text_area!`](@ref)); `(0, 0)` if nothing was. One notch of a wheel is
1, and positive `dy` is the wheel turning away from the user (see `scroll`
under [`Event`](@ref)). Other widgets do not use the wheel, so scrolling
over them is included, but not while a widget is
held, such as a slider being dragged, or a popup is open, which have the whole
mouse. Call it between [`begin_drawing!`](@ref) and [`end_drawing!`](@ref).

```julia
_, dy = scrolled(window)
zoom *= 1.1^dy
```
"""
function scrolled(window::Window)
    _check_drawing(window)
    gui = window.gui
    # Not over a scroll area, while no widget is held and no popup is open.
    application_wheel = !gui.mouse_held_by_widget && !gui.popup_open_at_start &&
                        _wheel_owner_at(window, gui.mouse) == NO_ID
    dx = dy = 0.0
    for event in window.frame_events
        if event.tag === EventTags.scroll && (event.locked || application_wheel)
            dx, dy = dx + event.scroll[1], dy + event.scroll[2]
        end
    end
    return (dx, dy)
end

"""
    dragged(window, button = Buttons.mouse_left) -> (dx, dy)

How far, in pixels, the mouse moved in this frame's input while the user was
dragging with `button`, a mouse button, something other than the interface,
such as a 3D scene: from a press of it that did not land on the interface to
its release. `(0, 0)` otherwise, including while a slider is dragged. Call it
between [`begin_drawing!`](@ref) and [`end_drawing!`](@ref).

Each button is followed on its own, so with two held from presses on the
scene, both answer with the same motion. A press of a button other than the
left one while a widget is held drags nothing, as it is not the application's
(see [`pressed`](@ref)).

While the scene is dragged with the left button, the widgets that the mouse
goes over do not react to it, and [`wants_mouse`](@ref) is `false`. The other
buttons do nothing to widgets, which go on as usual while one drags the scene.

```julia
dx, dy = dragged(window)
view.yaw += 0.01 * dx
view.center = view.center .+ dragged(window, Buttons.mouse_right)
```
"""
function dragged(window::Window, button::Button = Buttons.mouse_left)
    _check_drawing(window)
    index = Int(button) - _FIRST_MOUSE_BUTTON + 1
    index >= 1 || throw(ArgumentError(
        "`dragged` takes a mouse button, such as `Buttons.mouse_right`, not $(Symbol(button))"))
    return window.gui.drags[index]
end

"""
    locked_motion(window) -> (dx, dy)

How far the mouse moved in this frame's input while it was locked (see
[`lock_mouse!`](@ref)), in about pixels; `(0, 0)` while it is not locked.
Positive `dx` is to the right and positive `dy` toward the user, as on the
screen. Call it between [`begin_drawing!`](@ref) and [`end_drawing!`](@ref).

```julia
dx, dy = locked_motion(window)
camera.yaw += 0.003 * dx
camera.pitch = clamp(camera.pitch - 0.003 * dy, -1.5, 1.5)
```
"""
function locked_motion(window::Window)
    _check_drawing(window)
    dx = dy = 0.0
    for event in window.frame_events
        if event.tag === EventTags.motion && event.locked
            dx, dy = dx + event.locked_motion[1], dy + event.locked_motion[2]
        end
    end
    return (dx, dy)
end

"""
    background!(window, rect; color = window.gui.style.panel)

A filled rectangle that belongs to the interface: what a group of widgets is
drawn on. `rect` is a [`Rect`](@ref) relative to the window, like those of
widgets. Draw it before the widgets that go on it.

The mouse over it counts as over the interface, so that clicks between the
widgets do not reach a scene underneath; it does [`block_mouse!`](@ref).
"""
function background!(window::Window, rect::Rect; color::Colorant = window.gui.style.panel)
    _check_drawing(window)
    pixels = pixel_rect(window, rect)
    draw_rect!(window, pixels, color)
    block_mouse!(window, rect)
    return
end
