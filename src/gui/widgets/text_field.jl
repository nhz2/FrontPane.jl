# `text_field!`: a line of text to edit. Its caret, selection, mouse and keys,
# and how it draws its text, are shared with `selectable_label!`, which is the
# same line of text without the editing.

_in_word(character::Char) = isletter(character) || isnumeric(character) || character == '_'

# The pen position at caret position `caret`, and the caret position whose pen
# position is nearest to `target`.
_pen_at(positions::Vector{Float64}, caret::Int) =
    positions[clamp(caret, 0, length(positions) - 1) + 1]
function _nearest_boundary(positions::Vector{Float64}, target::Real)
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
function _insert_text!(gui::Gui, characters::Vector{Char}, text::String)
    changed = _delete_selection!(gui, characters)
    for character in text
        # Pasted line breaks and tabs are kept, and shown as spaces and tabs;
        # other control characters, which would not be seen at all, are not.
        isvalid(character) && iscntrl(character) && !islinebreak(character) &&
            character != '\t' && continue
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
    text_field!(window, id::ID, rect, text::String; name = "") -> WidgetResult{String}

A one-line text field filling `rect`. Returns a [`WidgetResult`](@ref) whose
value is the new text: `text`, or what it became through the user's editing
in this frame. It is in an edit while it has focus, done when it is left
after the text was changed.

The text is drawn on one line, with [`draw_text!`](@ref): line breaks in
it, whether in `text` or pasted, are shown as spaces but kept as they are.

```julia
title = text_field!(window, ID(FORM, 1), rect, title; name = "Title")[]
```

`name` says what the field is for, as a [`label!`](@ref) beside it says it
to the eye. It is for screen readers, which FrontPane does not support yet.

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

Text dragged from another program can be dropped on the field, which then
has focus, with the text inserted where it was dropped. So can files, whose
paths go in, one per line (see [`drop_target!`](@ref)). While either is over
the field, it is outlined as it is with focus.

Keys repeat while they are held. Text that is longer than the field scrolls to
keep the caret in view. While a text field has focus,
[`wants_keyboard`](@ref) is `true`, and the operating system is told where the
caret is (see [`start_text_input!`](@ref)), for input methods. Where what an
input method is composing is the application's to show (`EventTags.composition`,
see [`Event`](@ref)), it is shown underlined at the caret.
"""
function text_field!(window::Window, id::ID, rect::Rect, text::String; name::String = "")
    _check_drawing(window)
    field = pixel_rect(window, rect)
    gui = window.gui
    style = gui.style
    inner = inset(field, _px(window, style.padding), 0)
    given = text
    # Before `_interact!`, so that the focus a drop gives counts in this frame.
    # The keyboard knows of that focus from the next frame on, so that keys
    # typed after a drop go to the field (see `_fold_keyboard!`).
    target = drop_target!(window, id, rect; text = true)
    push!(gui.drop_targets_taking_focus, id)
    for drop in target.drops
        text = _drop_text!(window, id, inner, text, drop.text, drop.position[1])
    end
    hovered, held, _ = _interact!(window, id, field; focus_on_click = true)
    use = _take_use!(gui, id, :text_field)
    use === nothing || (text = use.text)
    result, focused = _line_input!(window, id, inner, text, hovered, held; editable = true)
    edit_done = _edit_done!(gui, id; value_changed = result != given, in_edit = focused)
    # Something that would go in is being dragged over it: outlined as with
    # focus, which a drop gives it.
    _draw_box!(window, field, style.field; focused = focused || target.hovering,
               outline = hovered ? style.hover : style.border)
    _draw_line!(window, inner, result, focused; editable = true)
    return WidgetResult(result, edit_done, focused)
end

# Text dropped on the field `id` at `x` goes in at the nearest character
# boundary, and the field gets focus with the caret after it. Returns the new text.
function _drop_text!(window::Window, id::ID, inner::PixelRect, text::String, dropped::String, x::Float64)
    gui = window.gui
    if gui.caret_owner != id        # as when focus arrives, but without selecting everything
        gui.caret_owner = id
        gui.text_offset = 0
        gui.dragging_text = false
        gui.composing = ""
    end
    _set_focus!(gui, id)
    stops = text_pens!(gui.positions, gui.font, text, font_size_key(_font_px(window)))
    gui.anchor = gui.caret = _nearest_boundary(stops, x - inner.x + gui.text_offset)
    characters = collect(text)
    _insert_text!(gui, characters, dropped)
    return String(characters)
end

# How far text `width` wide is moved to the right to align it in `room`; 0 if
# it does not fit, when it starts at the left edge and scrolls.
function _align_shift(width::Real, room::Real, align::Symbol)
    align === :left && return 0.0
    spare = max(0.0, room - width)
    return align === :center ? spare / 2 : spare
end

# The mouse and the keys of the line of text `id`, which is drawn in `inner`,
# for `text_field!` and `selectable_label!`: the caret, the selection, the
# clipboard and, if it is `editable`, the editing. Returns the new text and
# whether the line has focus at the end. `hovered` and `held` are from
# `_interact!`, and `align` is how the text is aligned when it fits.
function _line_input!(window::Window, widget::ID, inner::PixelRect, text::String, hovered::Bool,
                      held::Bool; editable::Bool, align::Symbol = :left)
    gui = window.gui
    focused = gui.focus == widget
    size = _font_px(window)
    result = text

    # Its keys (see `_fold_keyboard!`), if the frame's go to it. If it no
    # longer has the focus, they were typed before a move, and it takes them
    # with the caret as it was as the frame began (as if it had just got the
    # focus, if it had not had it then); whatever line has the caret now keeps it.
    leaving = !focused && gui.key_widget == widget
    if focused || leaving
        now = _caret_state(gui)
        leaving && _set_caret_state!(gui, gui.caret_before)
        characters = collect(text)
        changed = false
        if gui.caret_owner != widget         # focus just arrived: everything is selected
            gui.caret_owner = widget
            gui.anchor = 0
            gui.caret = length(characters)
            gui.composing = ""
            if focused                      # what is not in a `CaretState` is the focused line's
                gui.text_offset = 0
                gui.dragging_text = false
            end
        end
        gui.caret = clamp(gui.caret, 0, length(characters))
        gui.anchor = clamp(gui.anchor, 0, length(characters))

        # The mouse. Its position is NaN while it is outside the window.
        pressed = _left_pressed_on(gui, widget)
        x = gui.mouse[1]
        if focused && (pressed || gui.dragging_text && _left_down_on_during_frame(gui, widget)) && !isnan(x)
            # The character boundary nearest to the mouse.
            stops = text_pens!(gui.positions, window.gui.font, text, font_size_key(size))
            shift = _align_shift(last(stops), inner.width, align)
            nearest = _nearest_boundary(stops, x - inner.x + gui.text_offset - shift)
            if pressed
                if gui.click_count == 2
                    gui.anchor, gui.caret = _word_start(characters, nearest), _word_end(characters, nearest)
                elseif gui.click_count >= 3
                    gui.anchor, gui.caret = 0, length(characters)
                else
                    gui.caret = nearest
                    # Shift, as it was when the button went down, extends the selection.
                    _shift_held(gui.press_buttons) || (gui.anchor = nearest)
                end
                # Dragging extends a selection that a single click started.
                gui.dragging_text = gui.click_count == 1
            else
                gui.caret = nearest
            end
        end
        held || (gui.dragging_text = false)

        # The keyboard, in the order things were typed.
        for index in _key_event_indices_for(window, widget)
            event = window.frame_events[index]
            if event.tag === EventTags.text
                # Some systems also report a character for Ctrl or Cmd with a letter.
                editable && !_command_held(event.buttons) &&
                    (changed |= _insert_text!(gui, characters, event.text))
            elseif event.tag === EventTags.composition
                if editable
                    # What an input method composes takes the place of what is selected.
                    gui.composing = filter(!iscntrl, event.text)
                    isempty(gui.composing) || (changed |= _delete_selection!(gui, characters))
                end
            elseif event.tag === EventTags.button && event.pressed && !_is_application_shortcut(event)
                key = event.button
                shift, words = _shift_held(event.buttons), _word_held(event.buttons)
                from, to = minmax(gui.anchor, gui.caret)
                if _command_held(event.buttons) && key === Buttons.key_a
                    gui.anchor, gui.caret = 0, length(characters)
                elseif _command_held(event.buttons) &&
                       (key === Buttons.key_c || editable && key === Buttons.key_x)
                    if from != to
                        set_clipboard!(window, String(characters[from + 1:to]))
                        key === Buttons.key_x && (changed |= _delete_selection!(gui, characters))
                    end
                elseif editable && _command_held(event.buttons) && key === Buttons.key_v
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
                elseif editable && key === Buttons.key_backspace
                    if _delete_selection!(gui, characters)
                        changed = true
                    elseif gui.caret > 0
                        gui.anchor = words ? _word_start(characters, gui.caret) : gui.caret - 1
                        changed |= _delete_selection!(gui, characters)
                    end
                elseif editable && key === Buttons.key_delete
                    if _delete_selection!(gui, characters)
                        changed = true
                    elseif gui.caret < length(characters)
                        gui.anchor = words ? _word_end(characters, gui.caret) : gui.caret + 1
                        changed |= _delete_selection!(gui, characters)
                    end
                elseif (key === Buttons.key_enter || key === Buttons.key_kp_enter ||
                        key === Buttons.key_escape) && !event.repeat
                    focused && _set_focus!(gui, NO_ID)
                    focused = false
                    break                       # what follows is not for this widget
                end
            end
        end
        changed && (result = String(characters))
        leaving && _set_caret_state!(gui, now)
    end
    # Once the widget is left, the caret is forgotten: coming back by Tab starts
    # with everything selected again.
    if !focused && gui.caret_owner == widget
        gui.caret_owner = NO_ID
        gui.composing = ""          # and what was being composed is dropped
        gui.click_target == widget && (gui.click_target = NO_ID)    # and a later click is a first click
    end
    hovered && (gui.cursor = Cursors.text)
    return result, focused
end

# Draw the line of text of `_line_input!` in `inner`: with its selection and
# caret if it has focus, and in that case, if it is `editable`, telling the
# operating system where the caret is for text input.
function _draw_line!(window::Window, inner::PixelRect, text::String, focused::Bool; editable::Bool,
                     color::RGBA{Float32} = window.gui.style.text, align::Symbol = :left)
    gui = window.gui
    style = gui.style
    if !focused
        _draw_label!(window, text, inner, color; align)
        return
    end
    size = _font_px(window)
    # What an input method is composing is shown where the caret is, with the
    # caret after it; it is not part of the text yet.
    composed = editable ? length(gui.composing) : 0
    if composed > 0
        split = clamp(gui.caret, 0, length(text))
        text = string(first(text, split), gui.composing, chop(text; head = split, tail = 0))
    end
    # Where a caret position of the text is among those of what is shown.
    shown(position::Int) = position > gui.caret ? position + composed : position
    stops = text_pens!(gui.positions, window.gui.font, text, font_size_key(size))
    # Scroll just far enough to keep the caret inside the line.
    caret_x = _pen_at(stops, gui.caret + composed)
    offset = clamp(gui.text_offset, max(0.0, caret_x - inner.width), caret_x)
    offset = min(offset, max(0.0, last(stops) - inner.width))
    gui.text_offset = offset
    offset -= _align_shift(last(stops), inner.width, align)    # text that fits does not scroll
    metrics = font_metrics(gui.font, size)
    top = round(inner.y + (inner.height - metrics.line_height) / 2)
    left = _pen_at(stops, shown(min(gui.anchor, gui.caret)))
    right = _pen_at(stops, shown(max(gui.anchor, gui.caret)))
    if left != right
        push_clip!(window, inner)
        draw_rect!(window, PixelRect(round(inner.x + left - offset), top,
                                round(right - left), metrics.line_height), style.selection)
        pop_clip!(window)
    end
    _draw_label!(window, text, inner, color; offset)
    if composed > 0
        # Underlined, as text that is not finished is.
        from = _pen_at(stops, gui.caret)
        thickness = max(1.0, round(_px(window, 1)))
        push_clip!(window, inner)
        draw_rect!(window, PixelRect(round(inner.x + from - offset), top + metrics.line_height - thickness,
                                round(caret_x - from), thickness), color)
        pop_clip!(window)
    end
    caret = PixelRect(round(inner.x + caret_x - offset), top, max(1.0, _px(window, 1)),
                 metrics.line_height)
    draw_rect!(window, caret, color)
    if editable
        start_text_input!(window, caret)
        gui.started_text_input = true
        gui.text_field_active = true
    end
    return
end

"""
    use_text_field!(window, id::ID, text::String)

Use the text field `id` as a user would: in the next frame,
[`text_field!`](@ref) returns `text`, as if the user had put it in place of
what was there. See [`use_button!`](@ref) for what the `use_*!` functions have
in common.
"""
use_text_field!(window::Window, id::ID, text::String) =
    _use!(window, id, Use(:text_field; text))
