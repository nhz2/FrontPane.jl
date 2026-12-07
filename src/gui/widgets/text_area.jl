# `text_area!`: text of many lines to edit, wrapped to the width, with a
# scroll bar and, if wanted, line numbers; and `selectable_text!`, the same
# without the editing. What they keep between frames, and how they find the
# lines of a text and wrap only those in view, is in `text_area_state.jl`.

const _NO_BYTES = UInt8[]

"""
    text_area!(window, id::ID, rect, area::TextArea; line_numbers = false, wrap = true,
               indent_with_tab = false, name = "", enabled = true) -> WidgetResult{Bool}

Text of many lines to edit, filling `rect`: wrapped to its width, with a
scroll bar on the right and, with `line_numbers = true`, the number of each
line on the left. With `wrap = false` a line is one row however long it is,
and the rows are scrolled sideways, with a second bar at the bottom.

`area` is a [`TextArea`](@ref), which the application makes and keeps: the
text, and with it the caret, the scrolling and the undo history. What the
user types goes into it. The value of the result says whether the user
changed the text in this frame; its `in_edit` and `edit_done` are those of a
[`text_field!`](@ref): it is in an edit while it has focus, done when it is
left after the text was changed.

```julia
notes = TextArea("Things to do:\\n")                 # kept by the application
...
result = text_area!(window, ID(NOTES), rect, notes; line_numbers = true, name = "Notes")
result.edit_done && write(path, notes.bytes)
```

A long text costs little: only the part in view is laid out and drawn,
however long the text or any line of it. An edit moves the bytes after it,
so typing in a text of a hundred megabytes takes a few milliseconds a key.

Click the text to put the caret there, or reach it with Tab. Then, as in a
[`text_field!`](@ref), and beyond it:

- Typing inserts at the caret, replacing what is selected. Enter starts a
  new line, indented like the one before it.
- The arrows move the caret; Home and End go to the ends of the row, Page Up
  and Page Down a page, and Ctrl+Home and Ctrl+End to the ends of the text.
  With Shift they select. With Ctrl (Option on macOS), Left, Right,
  Backspace and Delete work on whole words. On macOS, Cmd with an arrow goes
  to the end of the row or of the text.
- Dragging the mouse selects, scrolling when it leaves the text; a double
  click selects a word and a triple click a line.
- Ctrl+A selects everything, and Ctrl+C, Ctrl+X and Ctrl+V copy, cut and
  paste through the clipboard (Cmd on macOS).
- Ctrl+Z undoes, and Ctrl+Shift+Z or Ctrl+Y does again (Cmd on macOS). Words
  typed in a row are undone one at a time. While the text area has focus
  these are its own, not the application's (see [`shortcut_pressed`](@ref)).
- The wheel scrolls, and the bar can be dragged. Rows that are not wrapped
  are scrolled sideways by a wheel or a touchpad that scrolls that way, by
  the wheel with Shift, by the bar at the bottom, and by the caret, which
  stays in view.
- Escape, or a click elsewhere, ends the editing.

Tab moves the focus on, as from any widget. With `indent_with_tab = true` it
indents instead, by four spaces: at the caret, or every line of a selection
of several, and Shift+Tab takes the indentation away again. Ctrl+Tab and
Ctrl+Shift+Tab then move the focus.

Rows are broken after spaces, or, in a word too long for a row, where it is
full; the spaces at the end of a row are not seen. How high a row is, is the
style's `line_spacing` (see [`Style`](@ref)). With `wrap = false` a line is
one row however long it is, megabytes included, and only what is in view of
it is laid out; far along such a line, tab stops are no longer counted from
its start. Every kind of line break
ends a line; Enter types the kind the text already has around the caret,
`"\\r\\n"` or `"\\n"`. Text can be dropped on it from other programs, as on a
text field. `name` says what the text is for, for screen readers.

With `enabled = false` it is grayed out and its text cannot be changed:
it is a [`selectable_text!`](@ref), which can be scrolled, selected and
copied (see [`button!`](@ref) for what else not being enabled means).

See also [`selectable_text!`](@ref), for text that is only read, and
[`use_text_area!`](@ref).
"""
function text_area!(window::Window, id::ID, rect::Rect, area::TextArea; line_numbers::Bool = false,
                    wrap::Bool = true, indent_with_tab::Bool = false, name::String = "",
                    enabled::Bool = true)
    _check_drawing(window)
    gui = window.gui
    _begin_text_area!(area)
    use = _take_use!(gui, id, :text_area)
    if use !== nothing
        enabled || throw(_not_enabled(use, id))
        _edit!(area, 0, area.length, codeunits(use.text))
    end
    # What is dropped on it gives it the focus, as a click does, and goes in
    # where it is dropped. One that is not enabled takes nothing, and keeps
    # drops from what it covers.
    target = drop_target!(window, id, rect; text = enabled)
    enabled && push!(gui.drop_targets_taking_focus, id)
    # Not enabled, it is text to select, as `selectable_text!` is.
    _text_area!(window, id, pixel_rect(window, rect), area; editable = enabled, line_numbers, wrap,
                indent_with_tab, drop_hovering = target.hovering,
                text_color = enabled ? gui.style.text : gui.style.dim_text)
    # Selecting is not editing.
    in_edit = enabled && gui.focus == id
    edit_done = _edit_done!(gui, id; value_changed = area.changed, in_edit)
    return WidgetResult(area.changed, edit_done, in_edit)
end

"""
    selectable_text!(window, id::ID, rect, area::TextArea; line_numbers = false, wrap = true)

Text of many lines that the user can select and copy, but not change,
filling `rect`: a log, the contents of a file, a long message. It is a
[`text_area!`](@ref) without the editing: wrapped to the width of `rect`,
or with `wrap = false` scrolled sideways, with a scroll bar and, with
`line_numbers = true`, the number of each line. Returns `nothing`.

```julia
console = TextArea()                                # kept by the application
...
append_text!(console, "Loaded \$name\\n")
selectable_text!(window, ID(CONSOLE), rect, console)
```

`area` is a [`TextArea`](@ref), which the application makes and keeps, as for
`text_area!`. As there, only the part in view is laid out and drawn, so a
long text costs little. While its end is in view, the view follows what
[`append_text!`](@ref) adds.

Click it to put the caret there, or reach it with Tab. The keys that move
the caret and select, the mouse and the wheel are those of `text_area!`;
Ctrl+A selects everything and Ctrl+C copies (Cmd on macOS). Enter or Escape,
or a click elsewhere, leaves it.

It has no `use_*!` function, as there is nothing for the user to change.
"""
function selectable_text!(window::Window, id::ID, rect::Rect, area::TextArea; line_numbers::Bool = false,
                          wrap::Bool = true)
    _check_drawing(window)
    _begin_text_area!(area)
    _take_use!(window.gui, id, :selectable_text)        # only to reject another widget's
    _text_area!(window, id, pixel_rect(window, rect), area; editable = false, line_numbers, wrap,
                indent_with_tab = false, drop_hovering = false, text_color = window.gui.style.text)
    return
end

# What a text area does first in a frame. If the application has changed
# the bytes itself, which it is told not to, it is at least not left with
# the pieces of a text of another length.
function _begin_text_area!(area::TextArea)
    area.changed = false
    length(area.bytes) == area.length || set_text!(area, area.bytes)
    return
end

"""
    use_text_area!(window, id::ID, text::String)

Use the text area `id` as a user would: in the next frame, the text of its
[`TextArea`](@ref) is `text`, as if the user had put it in place of what was
there, which Ctrl+Z then brings back. See [`use_button!`](@ref) for what the
`use_*!` functions have in common.
"""
use_text_area!(window::Window, id::ID, text::String) =
    _use!(window, id, Use(:text_area; text))

# Where the parts of a text area are, in pixels.
struct TextAreaParts
    gutter::PixelRect           # the line numbers; no width without them
    column::PixelRect           # from the gutter to the scroll bar, which the text is clipped to
    view::PixelRect             # where the rows of text go
    bar::PixelRect              # the scroll bar
    bottom_bar::PixelRect       # the one for scrolling sideways; no height if the text is wrapped
    line::Float64               # the height of a row
    text_top::Float64           # how far below the top of a row its text is drawn
    digit::Float64              # the width of a digit
end

function _text_area_parts(window::Window, field::PixelRect, area::TextArea, line_numbers::Bool, wrap::Bool)
    gui = window.gui
    size = _font_px(window)
    # Inside the outline, as wide as it gets (see `_draw_box!`).
    inner = inset(field, max(1.0, _px(window, 1.5)))
    padding = _px(window, gui.style.padding)
    bar_width = min(inner.width, max(1.0, _px(window, gui.style.scrollbar_width)))
    # Rows that are not wrapped have a bar under them too, as high as the other is wide.
    bottom = wrap ? 0.0 : min(inner.height, bar_width)
    bar = PixelRect(inner.x + inner.width - bar_width, inner.y, bar_width, inner.height - bottom)
    digit = layout_text(Returns(nothing), gui.font, "0", font_size_key(size))
    # Room for the number of the last line, and for two digits at least, so
    # that the text does not move when a tenth line is typed.
    gutter_width = line_numbers ?
        min(inner.width - bar_width, max(2, ndigits(area.lines)) * digit + 2 * padding) : 0.0
    gutter = PixelRect(inner.x, inner.y, gutter_width, inner.height)
    column = PixelRect(inner.x + gutter_width, inner.y, max(0.0, inner.width - gutter_width - bar_width),
                       inner.height - bottom)
    bottom_bar = PixelRect(column.x, column.y + column.height, column.width, bottom)
    view = inset(column, min(padding, column.width / 2), min(round(padding / 2), column.height / 2))
    # Rows are a whole number of pixels high, so that they are all the same,
    # with the text in the middle of what the spacing adds.
    font_line = font_metrics(gui.font, size).line_height
    spacing = gui.style.line_spacing
    line = max(1.0, round(font_line * (isfinite(spacing) ? spacing : 1.0)))
    return TextAreaParts(gutter, column, view, bar, bottom_bar, line, round((line - font_line) / 2), digit)
end

# The text area `id` in `field`, for `text_area!` and `selectable_text!`,
# which have made sure that `area` has the text given: its input, and
# drawing it, its text in `text_color`. `area.changed` says whether the
# user changed the text.
function _text_area!(window::Window, id::ID, field::PixelRect, area::TextArea; editable::Bool,
                     line_numbers::Bool, wrap::Bool, indent_with_tab::Bool, drop_hovering::Bool,
                     text_color::RGBA{Float32})
    gui = window.gui
    hovered, held, _ = _interact!(window, id, field; focus_on_click = true,
                                  takes_tab = editable && indent_with_tab, takes_enter = editable,
                                  takes_undo = editable, takes_wheel = true)
    focused = gui.focus == id
    parts = _text_area_parts(window, field, area, line_numbers, wrap)
    view, line = parts.view, parts.line
    view_rows = view.height / line
    _set_wrapping!(area, gui.font, font_size_key(_font_px(window)), view.width, wrap)
    wrap || (area.caret_ends_row = false)       # no row ends where another starts
    # Rows that are not wrapped are scrolled sideways, within how wide they are.
    scroll_across!() = (area.scroll_x = wrap ? 0.0 :
        clamp(area.scroll_x, 0.0, max(0.0, _rows_width(area, parts.digit) - view.width)))
    # What an input method is composing is shown while it can go in.
    composing = focused && editable
    composing || (area.composing = "")

    # The wheel, while the mouse is over it: three rows a notch, and as far
    # sideways. With Shift it scrolls sideways, as a mouse with one wheel has to.
    if _wheel_owner_at(window, gui.mouse) == id
        for event in window.frame_events
            (event.tag === EventTags.scroll && !event.locked) || continue
            across, up = event.scroll
            !wrap && _shift_held(event.buttons) && ((across, up) = (across - up, 0.0))
            area.top_row -= 3 * up
            area.scroll_x += 3 * line * across
        end
    end
    scroll_across!()
    _lay_out_view!(area, view_rows; composing)

    # The left button (see `_fold_left_button!`): on the scroll bar, or on
    # the text, which is decided where it goes down.
    mouse = gui.mouse
    pressed = _left_pressed_on(gui, id)
    down = _left_down_on_during_frame(gui, id)
    pressed && (area.held_bar = _contains(parts.bar, mouse) ? :down :
                                _contains(parts.bottom_bar, mouse) ? :across : :none)
    if down && area.held_bar === :down
        _text_area_bar_input!(area, parts.bar, view_rows, mouse[2], pressed)
    elseif down && area.held_bar === :across
        _text_area_bottom_bar_input!(area, parts.bottom_bar, view.width, _rows_width(area, parts.digit),
                                     mouse[1], pressed)
        scroll_across!()
    elseif down && (pressed || area.selecting) && !isnan(mouse[1])
        # Dragging past an edge scrolls, faster the farther past.
        seconds = min(window.dt / 1.0e9, 0.1)
        past = mouse[2] < view.y ? mouse[2] - view.y : max(0.0, mouse[2] - (view.y + view.height))
        if !pressed && past != 0
            area.top_row += sign(past) * (10 + 10 * abs(past) / line) * seconds
            _lay_out_view!(area, view_rows; composing)
        end
        past = mouse[1] < view.x ? mouse[1] - view.x : max(0.0, mouse[1] - (view.x + view.width))
        if !pressed && past != 0 && !wrap
            area.scroll_x += sign(past) * (10 * parts.digit + 10 * abs(past)) * seconds
            scroll_across!()
        end
        offset, ends_row = _offset_at_point!(gui.positions, area, mouse[1] - view.x + area.scroll_x,
                                             (mouse[2] - view.y) / line)
        if !pressed
            area.caret, area.caret_ends_row = offset, ends_row
        elseif gui.click_count == 2
            area.anchor, area.caret = _word_start_offset(area, offset), _word_end_offset(area, offset)
            area.caret_ends_row = false
        elseif gui.click_count >= 3
            area.anchor, area.caret = _line_offsets(area, offset)
            area.caret_ends_row = false
        else
            area.caret, area.caret_ends_row = offset, ends_row
            # Shift, as it was when the button went down, extends the selection.
            _shift_held(gui.press_buttons) || (area.anchor = offset)
        end
        # Dragging extends a selection that a single click started.
        pressed && (area.selecting = gui.click_count == 1)
        area.goal_x = NaN
        area.joins_typing = false
    end
    held || (area.selecting = false)

    # Its keys (see `_fold_keyboard!`) and, if it is edited, what is dropped
    # on it, in the order they came.
    events = window.frame_events
    keys = _key_event_indices_for(window, id)
    dropped = editable && any(event -> event.tag === EventTags.drop_text && event.target == id, events)
    for index in (dropped ? (1:length(events)) : keys)
        event = events[index]
        if event.tag === EventTags.drop_text
            if event.target == id && editable
                # It goes in where it is dropped, with the caret after it.
                _lay_out_view!(area, view_rows; composing)
                x, y = event.position
                area.caret, _ = _offset_at_point!(gui.positions, area, x - view.x + area.scroll_x,
                                                  (y - view.y) / line)
                area.anchor = area.caret
                _insert_text!(area, event.text)
            end
        elseif !(index in keys)
            continue
        elseif event.tag === EventTags.text
            # Text that comes with a shortcut is not typed (see `_is_shortcut_text`).
            editable && !_is_shortcut_text(event) && _insert_text!(area, event.text; kind = :typing)
        elseif event.tag === EventTags.composition
            if editable
                # What an input method composes takes the place of what is selected.
                area.composing = filter(!iscntrl, event.text)
                from, to = minmax(area.anchor, area.caret)
                isempty(area.composing) || _edit!(area, from, to, _NO_BYTES)
                area.reveal_caret = true
            end
        elseif event.tag === EventTags.button && event.pressed && !_is_application_shortcut(gui, index, event)
            _text_area_key!(window, area, event, view_rows; editable, indent_with_tab)
        end
    end

    if area.reveal_caret
        _lay_out_view!(area, view_rows; composing)       # for what is being composed, and where the top is
        _reveal_caret!(area, view_rows)
        area.reveal_caret = false
        if !wrap
            # And sideways, with a little of the row on either side of it.
            _lay_out_view!(area, view_rows; composing)
            x = _caret_x!(gui.positions, area)
            area.widest_seen = max(area.widest_seen, x)
            margin = min(2 * parts.digit, view.width / 4)
            area.scroll_x = clamp(area.scroll_x, x - view.width + margin, max(0.0, x - margin))
        end
    end
    scroll_across!()
    _lay_out_view!(area, view_rows; composing)
    over_bar = !hovered ? :none : _contains(parts.bar, mouse) ? :down :
               _contains(parts.bottom_bar, mouse) ? :across : :none
    hovered && over_bar === :none && (gui.cursor = Cursors.text)
    _draw_text_area!(window, id, field, area, parts; focused, editable, line_numbers, wrap,
                     outlined = focused || drop_hovering, hovered, over_bar, text_color)
    return
end

# How wide the rows of a text area that is not wrapped are, in pixels, with
# room for the caret after the longest: as wide as the longest line is taken
# to be from its bytes (see `byte_width`), or as far as the rows that have
# been drawn went, whichever is more. It is what the bar at the bottom goes by.
_rows_width(area::TextArea, digit::Float64) =
    max(area.longest_line * area.byte_width, area.widest_seen) + digit

# How far right of the start of `row`, a row in view, the place `place` in
# what its piece shows is, in pixels (see `_caret_in_view`). `pens` is
# scratch space.
function _pen_in_shown_row!(pens::Vector{Float64}, area::TextArea, row::TextRow, place::Int)
    bytes, start, _, _ = _shown_piece!(area, row.piece)
    text_pens!(pens, _wrapping_font(area), _text_between(bytes, start + row.from, start + row.to), area.size_key)
    return _pen_at(pens, length(_text_between(bytes, start + row.from, start + place)))
end

# The left button on the scroll bar of a text area, as on that of a scroll
# area (see `begin_scroll!`): the thumb follows the mouse, at `at`, and a
# press above or below it scrolls a page.
function _text_area_bar_input!(area::TextArea, bar::PixelRect, view_rows::Float64, at::Float64, pressed::Bool)
    isnan(at) && return
    content = Float64(area.total_rows)
    limit = max(0.0, content - view_rows)
    offset = clamp(_rows_before(area, area.top_piece) + area.top_row, 0.0, limit)
    top, thumb = _scroll_thumb(bar, view_rows, content, offset, limit)
    if pressed
        if top <= at < top + thumb
            area.bar_grab = at - top
        else
            area.top_row += at < top ? -view_rows : view_rows
            area.bar_grab = NaN
        end
    elseif !isnan(area.bar_grab) && bar.height > thumb
        # By the estimates of the rows, which is all there is for where the
        # thumb has not been yet.
        _scroll_to_row!(area, (at - area.bar_grab - bar.y) / (bar.height - thumb) * limit)
    end
    return
end

# The same for the bar at the bottom of a text area that is not wrapped,
# which scrolls its rows sideways: they are `content` pixels wide, `view` of
# which are seen, and the mouse is at `at`.
function _text_area_bottom_bar_input!(area::TextArea, bar::PixelRect, view::Float64, content::Float64, at::Float64,
                                      pressed::Bool)
    isnan(at) && return
    limit = max(0.0, content - view)
    # `_scroll_thumb` is for a bar that goes down: this one, turned.
    left, thumb = _scroll_thumb(PixelRect(bar.y, bar.x, bar.height, bar.width), view, content,
                                clamp(area.scroll_x, 0.0, limit), limit)
    if pressed
        if left <= at < left + thumb
            area.bar_grab = at - left
        else
            area.scroll_x += at < left ? -view : view
            area.bar_grab = NaN
        end
    elseif !isnan(area.bar_grab) && bar.width > thumb
        area.scroll_x = (at - area.bar_grab - bar.x) / (bar.width - thumb) * limit
    end
    return
end

# The offset in the text of the place in view nearest to `x` pixels right of
# the start of the rows and `y` rows below the top of the view, and whether
# it is the end of a row that is wrapped. `pens` is scratch space.
function _offset_at_point!(pens::Vector{Float64}, area::TextArea, x::Float64, y::Float64)
    shown = area.shown
    isempty(shown) && return area.caret, area.caret_ends_row
    # Above the start of the text is its start, and below its end, its end.
    top, bottom = shown[1], shown[end]
    y < top.y && top.piece == 1 && top.number == 1 && return 0, false
    last_piece = area.wraps ? bottom.piece : _line_last_piece(area, bottom.piece)
    y >= bottom.y + 1 && last_piece == _piece_count(area) && bottom.number == bottom.count &&
        return area.length, false
    # The row that the point is in: above the first in view is that one. And
    # of the pieces of a line that is not wrapped, the one it is in or right of.
    index = 1
    for (i, row) in enumerate(shown)
        row.y <= y && (row.y != shown[index].y || row.x <= x) && (index = i)
    end
    row = shown[index]
    bytes, start, _, _ = _shown_piece!(area, row.piece)
    text = _text_between(bytes, start + row.from, start + row.to)
    text_pens!(pens, area.joined, _wrapping_font(area), text, area.size_key)
    place = row.from + _bytes_of_characters(text, _nearest_boundary(pens, area.joined, x - row.x))
    ends_row = area.wraps && place == row.to && row.to > row.from &&
               (row.number < row.count || !_ends_line(area, row.piece))
    return _text_offset(area, row.piece, place), ends_row
end

# The offsets where the line that `offset` is in starts, and where it ends,
# after its line break: what a triple click selects.
function _line_offsets(area::TextArea, offset::Int)
    piece = _piece_at(area, offset)
    return _piece_start(area, _line_first_piece(area, piece)), _piece_stop(area, _line_last_piece(area, piece))
end

# Whether a text area takes `character` when it is typed, pasted or dropped:
# not control characters other than line breaks and tabs, which would not be
# seen at all.
_is_text_to_keep(character::Char) =
    !isvalid(character) || !iscntrl(character) || islinebreak(character) || character == '\t'

# Put `text` in place of what is selected, with the caret after it.
function _insert_text!(area::TextArea, text::String; kind::Symbol = :other)
    from, to = minmax(area.anchor, area.caret)
    all(_is_text_to_keep, text) || (text = filter(_is_text_to_keep, text))
    return _edit!(area, from, to, codeunits(text); kind)
end

# Move the caret to `offset`, with the selection if `selecting`: to the
# nearest place to it that the caret can be at, unless it is known to be one
# (`exact`), which saves finding the clusters around it.
function _move_caret!(area::TextArea, offset::Int, selecting::Bool; ends_row::Bool = false,
                      keeps_goal::Bool = false, exact::Bool = false)
    area.caret = exact ? offset : _caret_offset(area, offset)
    selecting || (area.anchor = area.caret)
    area.caret_ends_row = ends_row
    keeps_goal || (area.goal_x = NaN)
    area.reveal_caret = true
    area.joins_typing = false
    return
end

# A key of a text area: `event` is a press that is its own.
function _text_area_key!(window::Window, area::TextArea, event::Event, view_rows::Float64; editable::Bool,
                         indent_with_tab::Bool)
    pens = window.gui.positions
    key, buttons = event.button, event.buttons
    shift, words, command = _shift_held(buttons), _word_held(buttons), _shortcut_held(buttons)
    # On macOS, Cmd with an arrow goes to the end of the row or of the text.
    to_end = Sys.isapple() && command
    from, to = minmax(area.anchor, area.caret)
    selected = from != to
    if command && key === Buttons.key_a
        area.anchor, area.caret = 0, area.length
        area.caret_ends_row, area.goal_x, area.joins_typing = false, NaN, false
    elseif command && (key === Buttons.key_c || editable && key === Buttons.key_x)
        if selected
            set_clipboard!(window, String(area.bytes[from + 1:to]))
            key === Buttons.key_x && _edit!(area, from, to, _NO_BYTES)
        end
    elseif editable && command && key === Buttons.key_v
        _insert_text!(area, get_clipboard(window))
    elseif editable && command && (key === Buttons.key_z || key === Buttons.key_y)
        key === Buttons.key_y || shift ? _redo!(area) : _undo!(area)
    elseif (key === Buttons.key_left || key === Buttons.key_right) && !to_end
        # Without Shift, a selection collapses to its near end.
        left = key === Buttons.key_left
        if !shift && selected
            _move_caret!(area, left ? from : to, shift; exact = true)
        elseif words
            _move_caret!(area, left ? _word_start_offset(area, area.caret) : _word_end_offset(area, area.caret), shift)
        else
            _move_caret!(area, left ? _offset_before(area, area.caret) : _offset_after(area, area.caret), shift;
                         exact = true)
        end
    elseif key === Buttons.key_home || key === Buttons.key_end || key === Buttons.key_left ||
           key === Buttons.key_right
        # The ends of the row; with Ctrl, of the text.
        start = key === Buttons.key_home || key === Buttons.key_left
        if command && !to_end
            _move_caret!(area, start ? 0 : area.length, shift)
        else
            row_from, row_to, is_wrapped = _caret_row_span!(area)
            _move_caret!(area, start ? row_from : row_to, shift;
                         ends_row = !start && row_to > row_from && is_wrapped)
        end
    elseif (key === Buttons.key_up || key === Buttons.key_down) && to_end
        _move_caret!(area, key === Buttons.key_up ? 0 : area.length, shift)
    elseif key === Buttons.key_up || key === Buttons.key_down || key === Buttons.key_page_up ||
           key === Buttons.key_page_down
        # Up and down keep the caret as far right as it was when they began.
        piece, row = _caret_row!(area)
        isnan(area.goal_x) && (area.goal_x = _caret_x!(pens, area))
        page = key === Buttons.key_page_up || key === Buttons.key_page_down
        by = page ? max(1, floor(Int, view_rows) - 1) : 1
        up = key === Buttons.key_up || key === Buttons.key_page_up
        offset, ends_row = _offset_rows_away!(pens, area, piece, row, up ? -by : by, area.goal_x)
        _move_caret!(area, offset, shift; ends_row, keeps_goal = true)
    elseif editable && key === Buttons.key_backspace
        if selected
            _edit!(area, from, to, _NO_BYTES)
        elseif area.caret > 0
            start = words ? _word_start_offset(area, area.caret) : _character_before(area, area.caret)
            _edit!(area, start, area.caret, _NO_BYTES; kind = words ? :other : :backspace)
        end
    elseif editable && key === Buttons.key_delete
        if selected
            _edit!(area, from, to, _NO_BYTES)
        elseif area.caret < area.length
            stop = words ? _word_end_offset(area, area.caret) : _offset_after(area, area.caret)
            _edit!(area, area.caret, stop, _NO_BYTES; kind = words ? :other : :delete)
        end
    elseif editable && (key === Buttons.key_enter || key === Buttons.key_kp_enter)
        _edit!(area, from, to, _new_line(area, from))
    elseif editable && indent_with_tab && key === Buttons.key_tab && !command
        _indent!(area, shift)
    end
    # Escape leaves it, as a move of the focus (see `_fold_keyboard!`).
    return
end

# What Enter types at `offset`: a line break, of the kind the line there
# ends with, or the line before it, if that is "\r\n", and the spaces and
# tabs that the line starts with, as far as `offset`.
function _new_line(area::TextArea, offset::Int)
    bytes = area.bytes
    first = _line_first_piece(area, _piece_at(area, offset))
    last = _line_last_piece(area, first)
    last == _piece_count(area) && first > 1 && (last = first - 1)      # the last line has no line break
    typed = _line_break_width(bytes, area.starts[last], _piece_stop(area, last)) == 2 &&
            bytes[_piece_stop(area, last)] == 0x0a ? UInt8[0x0d, 0x0a] : UInt8[0x0a]
    at = _piece_start(area, first)
    while at < offset && (bytes[at + 1] == 0x20 || bytes[at + 1] == 0x09)
        push!(typed, bytes[at + 1])
        at += 1
    end
    return typed
end

# Tab in a text area that indents with it: spaces up to the next stop, which
# are `TAB_SPACES` characters apart, where the caret is; or, with several
# lines selected, `TAB_SPACES` spaces at the start of each that is not empty.
# With `out`, Shift+Tab: take as many spaces, or a tab, from the start of
# each line that the selection or the caret is in.
function _indent!(area::TextArea, out::Bool)
    bytes = area.bytes
    from, to = minmax(area.anchor, area.caret)
    first = _line_first_piece(area, _piece_at(area, from))
    last = _piece_at(area, to)
    # A selection that ends at the start of a line does not take that line in.
    to > from && to == _piece_start(area, last) && !area.continues[last] && (last -= 1)
    last = _line_last_piece(area, last)
    if !out && _line_first_piece(area, last) == first
        column = length(_text_between(bytes, _piece_start(area, first), from))
        _edit!(area, from, to, fill(0x20, TAB_SPACES - column % TAB_SPACES))
        return
    end
    # The lines from the start of the first to the end of the last, with
    # their indentation changed, in place of what they were; and where the
    # caret and the other end of the selection are in them then.
    block_from, block_to = _piece_start(area, first), _piece_text_stop(area, last)
    block = UInt8[]
    caret, anchor = area.caret, area.anchor
    copied = block_from
    for piece in first:last
        area.continues[piece] && piece > first && continue
        start = _piece_start(area, piece)
        append!(block, view(bytes, copied + 1:start))
        copied = start
        if out
            taken = 0
            if start < block_to && bytes[start + 1] == 0x09
                taken = 1
            else
                while taken < TAB_SPACES && start + taken < block_to && bytes[start + taken + 1] == 0x20
                    taken += 1
                end
            end
            copied += taken
            area.caret > start && (caret -= min(taken, area.caret - start))
            area.anchor > start && (anchor -= min(taken, area.anchor - start))
        elseif _piece_text_stop(area, _line_last_piece(area, piece)) > start
            append!(block, ntuple(Returns(0x20), TAB_SPACES))
            # The start of the selection stays at the start of its line.
            area.caret > start && (caret += TAB_SPACES)
            area.anchor > start && (anchor += TAB_SPACES)
        end
    end
    append!(block, view(bytes, copied + 1:block_to))
    block == view(bytes, block_from + 1:block_to) && return
    _edit!(area, block_from, block_to, block; caret, anchor)
    return
end

# Write `number` in decimal to `digits`, and return it as text.
function _number_text!(digits::Vector{UInt8}, number::Int)
    count = ndigits(number)
    resize!(digits, count)
    for i in count:-1:1
        number, digit = divrem(number, 10)
        digits[i] = UInt8('0') + digit % UInt8
    end
    return _text_between(digits, 0, count)
end

# Draw a text area: its box, the line numbers, the rows in view with the
# selection and the caret, and the scroll bars. `over_bar` is the bar that
# the mouse is over, as `held_bar` has them. The rows are drawn in `text_color`.
function _draw_text_area!(window::Window, id::ID, field::PixelRect, area::TextArea, parts::TextAreaParts;
                          focused::Bool, editable::Bool, line_numbers::Bool, wrap::Bool, outlined::Bool,
                          hovered::Bool, over_bar::Symbol, text_color::RGBA{Float32})
    gui = window.gui
    style = gui.style
    pens = gui.positions
    font, size = gui.font, _font_px(window)
    view, line = parts.view, parts.line
    shown = area.shown
    _draw_box!(window, field, style.field; focused = outlined, outline = hovered ? style.hover : style.border)
    row_top(row::TextRow) = round(view.y + row.y * line)
    # Where the lines start: left of the view by as much as they are scrolled.
    lines_left = view.x - round(area.scroll_x)

    if line_numbers && parts.gutter.width > 0
        gutter = parts.gutter
        padding = _px(window, style.padding)
        thin = max(1.0, _px(window, 1))
        draw_rect!(window, PixelRect(gutter.x + gutter.width - thin, gutter.y, thin, gutter.height), style.border)
        push_clip!(window, PixelRect(gutter.x, view.y, gutter.width - thin, view.height))
        caret_line = _line_first_piece(area, _piece_at(area, area.caret))
        number = isempty(shown) ? 0 : _line_number(area, shown[1].piece)
        piece = isempty(shown) ? 0 : shown[1].piece
        line_first = isempty(shown) ? 0 : _line_first_piece(area, piece)
        numbered = NaN                  # where the last number was drawn
        for row in shown
            # The lines that start from the row before to this one, which is
            # more than one piece on where pieces are out of view sideways.
            for started in piece + 1:row.piece
                area.continues[started] && continue
                number += 1
                line_first = started
            end
            piece = row.piece
            # A line's number is beside its first row; or its only row, which
            # may not start with its first piece.
            (wrap ? row.number == 1 && piece == line_first : row.y != numbered) || continue
            numbered = row.y
            text = _number_text!(area.digits, number)
            width = layout_text(Returns(nothing), font, text, area.size_key)
            draw_text!(window, text, gutter.x + gutter.width - thin - padding - width,
                       row_top(row) + parts.text_top; size,
                       color = focused && line_first == caret_line ? style.text : style.dim_text)
        end
        pop_clip!(window)
    end

    # The rows, on their selection. Scrolled sideways, they stop short of
    # the line numbers, where the view starts; on the right they go as far
    # as the scroll bar, as the spaces that a wrapped row ends with do.
    push_clip!(window, PixelRect(view.x, view.y, parts.column.x + parts.column.width - view.x, view.height))
    from, to = minmax(area.anchor, area.caret)
    highlight = focused ? style.selection :
                RGBA{Float32}(style.selection.r, style.selection.g, style.selection.b, style.selection.alpha / 2)
    # A selected line break is shown as wide as a digit.
    for row in shown
        bytes, start, _, _ = _shown_piece!(area, row.piece)
        text = _text_between(bytes, start + row.from, start + row.to)
        y = row_top(row)
        ends_piece = row.number == row.count
        # What is selected of the row, and whether the line break after it is.
        first, last = _shown_offset(area, row.piece, from), _shown_offset(area, row.piece, to)
        breaks = ends_piece && row.piece < _piece_count(area) && _ends_line(area, row.piece) &&
                 first <= row.to < last
        first, last = clamp(first, row.from, row.to), clamp(last, row.from, row.to)
        if from < to && (first < last || breaks)
            text_pens!(pens, font, text, area.size_key)
            left = _pen_at(pens, length(_text_between(bytes, start + row.from, start + first)))
            right = _pen_at(pens, length(_text_between(bytes, start + row.from, start + last)))
            # The spaces that a wrapped row ends with reach past the edge, where they are not shown.
            wrap && (right = min(right, view.width))
            right += breaks ? parts.digit : 0.0
            left = min(left, right)
            draw_rect!(window, PixelRect(lines_left + row.x + left, y, right - left, line), highlight)
        end
        width, _ = draw_text!(window, text, lines_left + row.x, y + parts.text_top; size, color = text_color)
        area.widest_seen = max(area.widest_seen, row.x + width)
        if row.piece == area.composing_piece
            # What is being composed is underlined, as text that is not finished is.
            first = clamp(area.composing_at, row.from, row.to)
            last = clamp(area.composing_at + ncodeunits(area.composing), row.from, row.to)
            if first < last
                text_pens!(pens, font, text, area.size_key)
                left = _pen_at(pens, length(_text_between(bytes, start + row.from, start + first)))
                right = _pen_at(pens, length(_text_between(bytes, start + row.from, start + last)))
                thin = max(1.0, _px(window, 1))
                under = y + parts.text_top + font_metrics(font, size).line_height - thin
                draw_rect!(window, PixelRect(lines_left + row.x + left, under, right - left, thin), style.text)
            end
        end
    end

    # The caret, and for the operating system where it is, for input methods.
    if focused
        index, place = _caret_in_view(area)
        caret = PixelRect(view.x, view.y, max(1.0, _px(window, 1)), line)
        if index > 0
            row = shown[index]
            x = _pen_in_shown_row!(pens, area, row, place)
            # Spaces at the end of a wrapped row reach past the edge: the caret stays in sight.
            wrap && (x = min(x, view.width))
            caret = PixelRect(lines_left + row.x + x, row_top(row), caret.width, line)
            draw_rect!(window, caret, style.text)
        end
        if editable
            start_text_input!(window, caret)
            gui.started_text_input = true
            gui.text_field_active = true
        end
    end
    pop_clip!(window)

    # The scroll bar, as a scroll area draws its own, by the rows.
    bar = parts.bar
    view_rows = view.height / line
    content = Float64(area.total_rows)
    limit = max(0.0, content - view_rows)
    offset = clamp(_rows_before(area, area.top_piece) + area.top_row, 0.0, limit)
    top, thumb = _scroll_thumb(bar, view_rows, content, offset, limit)
    bar_color(which::Symbol) = gui.active == id && area.held_bar === which ? style.accent :
                               over_bar === which ? style.hover : style.widget
    margin = min(_px(window, 2), floor(bar.width / 4))
    draw_rect!(window, inset(PixelRect(bar.x, top, bar.width, thumb), margin), bar_color(:down))
    # And the one for scrolling sideways, by the pixels.
    bar = parts.bottom_bar
    if bar.height > 0
        content = _rows_width(area, parts.digit)
        limit = max(0.0, content - view.width)
        left, thumb = _scroll_thumb(PixelRect(bar.y, bar.x, bar.height, bar.width), view.width, content,
                                    clamp(area.scroll_x, 0.0, limit), limit)
        draw_rect!(window, inset(PixelRect(left, bar.y, thumb, bar.height), margin), bar_color(:across))
    end
    return
end
