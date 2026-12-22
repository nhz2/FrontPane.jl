# Buttons, button sets, events, and the thread-safe inbox that carries events
# from wherever they are produced to the task that owns the window.

"""
    Button

A keyboard key or mouse button. The members are reached through the type:
`Buttons.key_a`, `Buttons.key_0`, `Buttons.key_space`, `Buttons.key_left_shift`,
`Buttons.key_f1`, `Buttons.key_kp_enter`, ..., `Buttons.mouse_left`,
`Buttons.mouse_right`, `Buttons.mouse_middle`, `Buttons.mouse_4` ...
`Buttons.mouse_8`. `Buttons.none` stands for "no button" in events that are not
about one. `instances(Button)` lists them all, and `Button.<TAB>` completes
them at the REPL.

Keys are named after the character they produce on a US keyboard layout, but
they identify a key position, not a character.

A `Button` wraps a small integer: `Int(button)` gives it and `Button(value)`
converts back. The values are an implementation detail and may change between
versions, so store names (`Symbol(button)`) rather than numbers in files.
"""
@namespaced_enum Button::UInt8 Buttons begin
    none = 0
    key_space; key_apostrophe; key_comma; key_minus; key_period; key_slash; key_0; key_1;
    key_2; key_3; key_4; key_5; key_6; key_7; key_8; key_9; key_semicolon; key_equal;
    key_a; key_b; key_c; key_d; key_e; key_f; key_g; key_h; key_i; key_j; key_k; key_l;
    key_m; key_n; key_o; key_p; key_q; key_r; key_s; key_t; key_u; key_v; key_w; key_x;
    key_y; key_z; key_left_bracket; key_backslash; key_right_bracket; key_grave_accent;
    key_world_1; key_world_2; key_escape; key_enter; key_tab; key_backspace; key_insert;
    key_delete; key_right; key_left; key_down; key_up; key_page_up; key_page_down;
    key_home; key_end; key_caps_lock; key_scroll_lock; key_num_lock; key_print_screen;
    key_pause; key_f1; key_f2; key_f3; key_f4; key_f5; key_f6; key_f7; key_f8; key_f9;
    key_f10; key_f11; key_f12; key_f13; key_f14; key_f15; key_f16; key_f17; key_f18;
    key_f19; key_f20; key_f21; key_f22; key_f23; key_f24; key_f25; key_kp_0; key_kp_1;
    key_kp_2; key_kp_3; key_kp_4; key_kp_5; key_kp_6; key_kp_7; key_kp_8; key_kp_9;
    key_kp_decimal; key_kp_divide; key_kp_multiply; key_kp_subtract; key_kp_add;
    key_kp_enter; key_kp_equal; key_left_shift; key_left_control; key_left_alt;
    key_left_super; key_right_shift; key_right_control; key_right_alt; key_right_super;
    key_menu;
    mouse_left; mouse_right; mouse_middle; mouse_4; mouse_5; mouse_6; mouse_7; mouse_8
end

# The codes GLFW uses for keys, which also fix the order of the key buttons.
const _KEY_CODES = Pair{Button,Int}[
    Buttons.key_space => 32, Buttons.key_apostrophe => 39, Buttons.key_comma => 44,
    Buttons.key_minus => 45, Buttons.key_period => 46, Buttons.key_slash => 47,
    Buttons.key_0 => 48, Buttons.key_1 => 49, Buttons.key_2 => 50, Buttons.key_3 => 51,
    Buttons.key_4 => 52, Buttons.key_5 => 53, Buttons.key_6 => 54, Buttons.key_7 => 55,
    Buttons.key_8 => 56, Buttons.key_9 => 57, Buttons.key_semicolon => 59,
    Buttons.key_equal => 61, Buttons.key_a => 65, Buttons.key_b => 66, Buttons.key_c => 67,
    Buttons.key_d => 68, Buttons.key_e => 69, Buttons.key_f => 70, Buttons.key_g => 71,
    Buttons.key_h => 72, Buttons.key_i => 73, Buttons.key_j => 74, Buttons.key_k => 75,
    Buttons.key_l => 76, Buttons.key_m => 77, Buttons.key_n => 78, Buttons.key_o => 79,
    Buttons.key_p => 80, Buttons.key_q => 81, Buttons.key_r => 82, Buttons.key_s => 83,
    Buttons.key_t => 84, Buttons.key_u => 85, Buttons.key_v => 86, Buttons.key_w => 87,
    Buttons.key_x => 88, Buttons.key_y => 89, Buttons.key_z => 90,
    Buttons.key_left_bracket => 91, Buttons.key_backslash => 92,
    Buttons.key_right_bracket => 93, Buttons.key_grave_accent => 96,
    Buttons.key_world_1 => 161, Buttons.key_world_2 => 162, Buttons.key_escape => 256,
    Buttons.key_enter => 257, Buttons.key_tab => 258, Buttons.key_backspace => 259,
    Buttons.key_insert => 260, Buttons.key_delete => 261, Buttons.key_right => 262,
    Buttons.key_left => 263, Buttons.key_down => 264, Buttons.key_up => 265,
    Buttons.key_page_up => 266, Buttons.key_page_down => 267, Buttons.key_home => 268,
    Buttons.key_end => 269, Buttons.key_caps_lock => 280, Buttons.key_scroll_lock => 281,
    Buttons.key_num_lock => 282, Buttons.key_print_screen => 283, Buttons.key_pause => 284,
    Buttons.key_f1 => 290, Buttons.key_f2 => 291, Buttons.key_f3 => 292, Buttons.key_f4 => 293,
    Buttons.key_f5 => 294, Buttons.key_f6 => 295, Buttons.key_f7 => 296, Buttons.key_f8 => 297,
    Buttons.key_f9 => 298, Buttons.key_f10 => 299, Buttons.key_f11 => 300,
    Buttons.key_f12 => 301, Buttons.key_f13 => 302, Buttons.key_f14 => 303,
    Buttons.key_f15 => 304, Buttons.key_f16 => 305, Buttons.key_f17 => 306,
    Buttons.key_f18 => 307, Buttons.key_f19 => 308, Buttons.key_f20 => 309,
    Buttons.key_f21 => 310, Buttons.key_f22 => 311, Buttons.key_f23 => 312,
    Buttons.key_f24 => 313, Buttons.key_f25 => 314, Buttons.key_kp_0 => 320,
    Buttons.key_kp_1 => 321, Buttons.key_kp_2 => 322, Buttons.key_kp_3 => 323,
    Buttons.key_kp_4 => 324, Buttons.key_kp_5 => 325, Buttons.key_kp_6 => 326,
    Buttons.key_kp_7 => 327, Buttons.key_kp_8 => 328, Buttons.key_kp_9 => 329,
    Buttons.key_kp_decimal => 330, Buttons.key_kp_divide => 331,
    Buttons.key_kp_multiply => 332, Buttons.key_kp_subtract => 333, Buttons.key_kp_add => 334,
    Buttons.key_kp_enter => 335, Buttons.key_kp_equal => 336, Buttons.key_left_shift => 340,
    Buttons.key_left_control => 341, Buttons.key_left_alt => 342,
    Buttons.key_left_super => 343, Buttons.key_right_shift => 344,
    Buttons.key_right_control => 345, Buttons.key_right_alt => 346,
    Buttons.key_right_super => 347, Buttons.key_menu => 348,
]

const _BUTTON_COUNT = length(instances(Button)) - 1   # all but `Buttons.none`
@assert collect(Int.(instances(Button))) == 0:_BUTTON_COUNT    # keys, then mouse buttons, no gaps
const _FIRST_MOUSE_BUTTON = Int(Buttons.mouse_left)
const _MOUSE_BUTTON_COUNT = _BUTTON_COUNT - _FIRST_MOUSE_BUTTON + 1
@assert Int.(first.(_KEY_CODES)) == 1:(_FIRST_MOUSE_BUTTON - 1)   # every key has a code

# The numbers a PC keyboard gives the keys of its main block ("scan codes").
# Windows reports keys by them, and Linux took them over as its key codes.
const PC_SCAN_CODES = Pair{Int,Button}[
    1 => Buttons.key_escape,
    (1 + i => getproperty(Buttons, Symbol(:key_, c)) for (i, c) in enumerate("1234567890"))...,
    12 => Buttons.key_minus, 13 => Buttons.key_equal, 14 => Buttons.key_backspace,
    15 => Buttons.key_tab,
    (15 + i => getproperty(Buttons, Symbol(:key_, c)) for (i, c) in enumerate("qwertyuiop"))...,
    26 => Buttons.key_left_bracket, 27 => Buttons.key_right_bracket, 28 => Buttons.key_enter,
    29 => Buttons.key_left_control,
    (29 + i => getproperty(Buttons, Symbol(:key_, c)) for (i, c) in enumerate("asdfghjkl"))...,
    39 => Buttons.key_semicolon, 40 => Buttons.key_apostrophe, 41 => Buttons.key_grave_accent,
    42 => Buttons.key_left_shift, 43 => Buttons.key_backslash,
    (43 + i => getproperty(Buttons, Symbol(:key_, c)) for (i, c) in enumerate("zxcvbnm"))...,
    51 => Buttons.key_comma, 52 => Buttons.key_period, 53 => Buttons.key_slash,
    54 => Buttons.key_right_shift, 55 => Buttons.key_kp_multiply, 56 => Buttons.key_left_alt,
    57 => Buttons.key_space, 58 => Buttons.key_caps_lock,
    (58 + n => getproperty(Buttons, Symbol(:key_f, n)) for n in 1:10)...,
    69 => Buttons.key_num_lock, 70 => Buttons.key_scroll_lock,
    71 => Buttons.key_kp_7, 72 => Buttons.key_kp_8, 73 => Buttons.key_kp_9,
    74 => Buttons.key_kp_subtract,
    75 => Buttons.key_kp_4, 76 => Buttons.key_kp_5, 77 => Buttons.key_kp_6, 78 => Buttons.key_kp_add,
    79 => Buttons.key_kp_1, 80 => Buttons.key_kp_2, 81 => Buttons.key_kp_3,
    82 => Buttons.key_kp_0, 83 => Buttons.key_kp_decimal,
]

# One bit for every value a `Button` can wrap: no value is ever out of range,
# and buttons can be added without the set changing size.
const _BUTTON_WORDS = 4
@assert 64 * _BUTTON_WORDS == 256 && fieldtype(Button, :value) === UInt8

"""
    ButtonSet

An immutable set of [`Button`](@ref)s, used for the buttons that are held down.

```julia
Buttons.key_left_shift in event.buttons   # is left shift held?
collect(event.buttons)                   # every held button
```
"""
struct ButtonSet
    bits::NTuple{_BUTTON_WORDS,UInt64}
    global _button_set(bits::NTuple{_BUTTON_WORDS,UInt64}) = new(bits)
end

ButtonSet() = _button_set(ntuple(_ -> UInt64(0), _BUTTON_WORDS))

"""
    ButtonSet(buttons)

The set holding each of `buttons`, an iterable of [`Button`](@ref)s.
"""
function ButtonSet(buttons)
    set = ButtonSet()
    for button in buttons
        button === Buttons.none || (set = _with(set, Integer(button::Button), true))
    end
    return set
end

# `value` is `Integer(button)`, which is also the button's bit number.
function _with(set::ButtonSet, value::UInt8, pressed::Bool)
    word = (value >> 6) + 1
    mask = UInt64(1) << (value & 0x3f)
    bits = ntuple(_BUTTON_WORDS) do i
        i != word ? set.bits[i] : pressed ? set.bits[i] | mask : set.bits[i] & ~mask
    end
    return _button_set(bits)
end

# The buttons that are in both sets.
_both(a::ButtonSet, b::ButtonSet) = _button_set(map(&, a.bits, b.bits))

_has(set::ButtonSet, value::UInt8) = (set.bits[(value >> 6) + 1] >> (value & 0x3f)) & 1 == 1

Base.in(button::Button, set::ButtonSet) = button !== Buttons.none && _has(set, Integer(button))
# Without this, the generic fallback would search the set and quietly answer
# `false` for something that is not a button at all.
Base.in(other, ::ButtonSet) = throw(ArgumentError(
    "a ButtonSet holds `Button`s such as `Buttons.key_a`; got $(repr(other))"))
Base.length(set::ButtonSet) = sum(count_ones, set.bits)
Base.isempty(set::ButtonSet) = all(iszero, set.bits)
Base.eltype(::Type{ButtonSet}) = Button
Base.IteratorSize(::Type{ButtonSet}) = Base.HasLength()

function Base.iterate(set::ButtonSet, value::Int = 1)
    while value <= 255
        _has(set, value % UInt8) && return Button(value), value + 1
        value += 1
    end
    return nothing
end

function Base.show(io::IO, set::ButtonSet)
    print(io, "ButtonSet([")
    join(io, (repr(button) for button in set), ", ")
    print(io, "])")
end

"""
    Cursor

The shape of the mouse pointer over a window, for [`set_cursor!`](@ref):

- `Cursors.arrow`: the normal pointer.
- `Cursors.text`: the I-beam shown over text that can be selected or edited.
- `Cursors.hand`: the pointing hand shown over things that can be clicked.
- `Cursors.crosshair`: for picking a precise point.
- `Cursors.resize_horizontal`, `Cursors.resize_vertical`: for dragging an edge
  or divider left-right or up-down.
"""
@namespaced_enum Cursor::UInt8 Cursors begin
    arrow
    text
    hand
    crosshair
    resize_horizontal
    resize_vertical
end

"""
    ID(a, b = 0, c = 0, d = 0)

The identity of a widget: three integers that you choose, `a`, `b` and `c`.

A widget is a function call, not an object, so something has to say that the
slider drawn in this frame is the same one that was being dragged in the last
frame. That something is its `ID`. Every widget that reacts to input takes
one, and no two widgets drawn in the same frame may have the same.

How the three numbers are used is up to you. One workable scheme is a number
for the part of the interface, one for the widget in it, and the third for an
index when widgets are made in a loop:

```julia
const SETTINGS = 1
button!(window, ID(SETTINGS, 1), rect, "Reset")
for (i, layer) in enumerate(layers)
    layer.visible = checkbox!(window, ID(SETTINGS, 2, i), rows[i], layer.name, layer.visible)[]
end
```

The fourth number, `d`, is FrontPane's own: leave it 0. IDs whose `d` is not
0 are reserved for FrontPane, which uses them for the parts of widgets, such
as the inside of a color picker's popup, and for "no widget".
"""
struct ID
    a::Int64
    b::Int64
    c::Int64
    d::Int64
    ID(a::Integer, b::Integer = 0, c::Integer = 0, d::Integer = 0) = new(a, b, c, d)
end

# FrontPane's own IDs have a fourth number that is not 0: 1 for "no widget",
# and others in `gui.jl`.
const NO_ID = ID(0, 0, 0, 1)

Base.show(io::IO, id::ID) = print(io, "ID(", id.a, ", ", id.b, ", ", id.c, ", ", id.d, ")")

"""
    EventTag

The kind of an [`Event`](@ref): `EventTags.button`, `EventTags.text`,
`EventTags.motion`, `EventTags.scroll`, `EventTags.resize`, `EventTags.close`,
`EventTags.visibility`, `EventTags.focus`, `EventTags.composition`,
`EventTags.drag`, `EventTags.drag_end`, `EventTags.drop_text`,
`EventTags.drop_paths`, `EventTags.file_dialog` or `EventTags.frame_info`. See
[`Event`](@ref) for what each one means.

More tags will be added over time, so code that handles events should ignore
tags it does not know.
"""
@namespaced_enum EventTag::UInt8 EventTags begin
    button = 1
    resize
    close
    motion
    scroll
    text
    visibility
    focus
    composition
    drag
    drag_end
    drop_text
    drop_paths
    file_dialog
    frame_info
end

"""
    FrameInfo

When a frame was presented; see [`request_frame_info!`](@ref).

- `frame::Int`: its `window.frame`.
- `shown::Bool`: `false` if it never was, as when a newer one replaced it. The
  times are then 0.
- `time::Int64`: when, on the window's clock, in nanoseconds.
- `refresh::Int64`: nanoseconds from `time` to the display's next refresh; 0 if
  not known, as with a variable refresh rate.
"""
struct FrameInfo
    frame::Int
    shown::Bool
    time::Int64
    refresh::Int64
end

# The `frame_info` of every event that is not about a frame.
const _NO_FRAME_INFO = FrameInfo(0, false, 0, 0)

"""
    Event

Something that happened to a window. Every kind of event is this one concrete
type; `tag` says which kind it is and which other fields are meaningful.

# Fields
- `tag::EventTag`: the kind of event (see below).
- `time::Int64`: when the event was received, in nanoseconds on the window's
  clock (see [`Window`](@ref)).
- `button::Button`: for `EventTags.button` events, the [`Button`](@ref) that changed;
  `Buttons.none` otherwise.
- `pressed::Bool`: for `EventTags.button` events, `true` if the button went down and
  `false` if it was released.
- `repeat::Bool`: for `EventTags.button` events, `true` if this press was
  generated automatically because a key is being held down. A held key gives
  one press with `repeat = false`, then presses with `repeat = true` at the
  rate set in the user's keyboard settings, then one release. Text fields act
  on every press; shortcuts and game-like controls should ignore repeats.
- `buttons::ButtonSet`: an estimate of every button that is held down after
  this event. It is an estimate because presses and releases that happen
  while the window does not have input focus are not seen.
- `mouse::Tuple{Float64,Float64}`: `(x, y)` of the mouse after this event, in
  the same pixel coordinates that [`Vertex`](@ref) uses: the origin is the
  top-left corner of the window, `x` grows to the right and `y` grows
  downward. Every event carries this, so a button press says where it
  happened. Both are `NaN` while the mouse is not over the window, including
  before it first moves; comparisons with `NaN` are false, so with
  `x, y = event.mouse` a hit test such as `left <= x < right` then fails
  without a special case. While a mouse
  button is held, the position keeps being reported as the mouse is dragged
  outside the window, and can then be negative or exceed `window.size`.
  While the mouse is locked (see [`lock_mouse!`](@ref)), it stays where it
  was when the lock was asked for.
- `locked_motion::Tuple{Float64,Float64}`: for `EventTags.motion` events
  while the mouse is locked, the `(x, y)` amount the mouse moved in this one
  event, in about pixels, without the system's acceleration where the system
  can say that (not on macOS); `(0, 0)` otherwise. The pointer does not move
  meanwhile, so this is not a change in `mouse`. Like `scroll`, add them up.
- `scroll::Tuple{Float64,Float64}`: for `EventTags.scroll` events, the `(x, y)`
  amount the user scrolled in this one event; `(0, 0)` otherwise. One notch of
  a mouse wheel is 1.0, and touchpads and smooth wheels send many small
  fractional amounts. Positive `y` is the wheel turning away from the user,
  which conventionally moves the view toward the top of a document; positive
  `x` is toward the right. The direction already includes the user's system
  setting for "natural" scrolling.
- `text::String`: for `EventTags.text` events, the text the user entered; for
  `EventTags.composition` events, the text being composed; for
  `EventTags.drop_text` events, the text that was dropped; empty otherwise.
- `visible::Bool`: whether any of the window can be seen after this event,
  see `EventTags.visibility`.
- `focused::Bool`: whether the window has the keyboard after this event, see
  `EventTags.focus`.
- `locked::Bool`: whether the mouse was locked when this event happened (see
  [`lock_mouse!`](@ref)). A motion event that is locked is an amount
  (`locked_motion`); one that is not is a position (`mouse`).
- `paths::Vector{String}`: for `EventTags.drop_paths` events, the absolute
  path of each file or folder that was dropped, in the order the window system
  gives them; never empty for those. For `EventTags.file_dialog` events, the
  absolute path of each file or folder chosen in the system's file dialog;
  empty if it was closed without choosing. Empty otherwise. The empty vector
  is shared by every event, so copy it before changing it.
- `target::ID`: for `EventTags.drag` events, the drop target (see
  [`drop_target!`](@ref)) that what is dragged would be dropped on; for
  `EventTags.drop_text` and `EventTags.drop_paths` events, the one it was
  dropped on; for `EventTags.file_dialog` events, the file dialog (see
  [`open_file_dialog!`](@ref) and [`file_picker!`](@ref)) it was for.
  `FrontPane.NO_ID`, which no widget has, for none and otherwise.
- `position::Tuple{Float64,Float64}`: for `EventTags.drag`, `EventTags.drop_text`
  and `EventTags.drop_paths` events, where in the window what is dragged is,
  or was dropped, in pixels like `mouse`; `NaN`s otherwise. It is not the
  mouse's position: `mouse` stays what it was while something is dragged over
  the window from another program.
- `frame_info::FrameInfo`: for `EventTags.frame_info` events, the
  [`FrameInfo`](@ref); its `frame` is 0 otherwise.

# Tags
- `EventTags.button`: a keyboard key or mouse button was pressed or released,
  or a held key repeated (see `repeat`).
- `EventTags.text`: the user entered `text`, usually one character, possibly
  more when it comes from an input method. This is what a text field should
  insert. It already accounts for the keyboard layout, Shift, dead keys and
  compose sequences, none of which can be worked out from button events.
  Typing a letter produces both a button event for the key and a text event
  for the character.
- `EventTags.motion`: the mouse moved; `mouse` is its new position. When it
  leaves the window, one last motion event with `NaN` coordinates is sent.
  While the mouse is locked, `locked_motion` is how far it moved instead, and
  `mouse` does not change.
- `EventTags.scroll`: the user turned the mouse wheel or scrolled on a touchpad
  by `scroll`. These are amounts, not a position: add them up.
- `EventTags.resize`: the window should be redrawn, usually because its drawable size
  or scale changed. The new size is picked up by the next
  [`begin_drawing!`](@ref). This is the first event of every new window, so a
  loop that waits for events before drawing draws at once.
- `EventTags.visibility`: the window can no longer be seen at all (`visible`
  is `false`), because it was minimized, or, where the window system says so,
  completely covered or moved to another desktop; or it can be seen again.
  There is no point in drawing a window that cannot be seen, and
  [`end_drawing!`](@ref) does not.
- `EventTags.focus`: the window got the keyboard (`focused` is `true`), or
  another window took it. While the mouse is locked, losing the keyboard
  releases the mouse until it comes back, and the click that brings it back
  is not reported: this event says what happened.
- `EventTags.composition`: an input method is composing text, and `text` is
  all of what it has so far; it is empty when the composing ends. This is
  not text the user has entered yet: show it at the caret, marked as
  unfinished (underlined, usually), and forget it at the next composition
  event. What comes of it arrives as an `EventTags.text` event. These only
  come while text is being entered (see [`start_text_input!`](@ref)), and only
  where the application has to show the text being composed itself, which is
  on Wayland; elsewhere the input method shows it in a window of its own.
- `EventTags.drag`: something is being dragged over the window from another
  program: files from a file manager, say, or text or a link from a browser.
  One comes when it enters the window and one each time it moves. `position`
  is where it is, and `target` the drop target there that would take it, or
  `FrontPane.NO_ID` if none would; letting go then does nothing, and the
  pointer shows as much. The window takes drops on the drop targets of the
  last frame drawn (see [`drop_target!`](@ref)), as they were when the drag
  got to where it is: the last one given that has the pointer in it, if it
  takes what is dragged, and none while the mouse is locked (see
  [`lock_mouse!`](@ref)). A link is on offer as files are, since what is
  dragged is only known once dropped.
- `EventTags.drag_end`: what was dragged over the window has left it, was
  given up, or was dropped; a drop's event comes first.
- `EventTags.drop_paths`: files or folders were dropped on `target`, at
  `position`; `paths` lists them. Only local files are listed: a target that
  takes only paths gets nothing for a link to anything else.
- `EventTags.drop_text`: text was dropped on `target`, at `position`; it is
  `text`, which may be empty. A target that takes text but not paths gets
  dropped files as text too, their paths one per line, and a link as its URL.
- `EventTags.file_dialog`: the user answered the system's file dialog that the
  file dialog `target` had open (see [`open_file_dialog!`](@ref)): chose
  `paths` in it, or, if that is empty, closed it without choosing. The file
  dialog returns the answer in the next frame; this event is what wakes a loop that
  waits for events while the dialog is open.
- `EventTags.frame_info`: `frame_info` says when a frame was presented, or that
  it never will be. Only comes for frames that
  [`request_frame_info!`](@ref) was called for.
- `EventTags.close`: the user asked for the window to be closed. This also makes
  [`should_close`](@ref) return `true`. Nothing else happens unless the application
  responds, typically by leaving its loop and calling `close(window)`.

More tags will be added over time, so code that handles events should ignore
tags it does not know.
"""
struct Event
    tag::EventTag
    time::Int64
    button::Button
    pressed::Bool
    repeat::Bool
    buttons::ButtonSet
    mouse::Tuple{Float64,Float64}
    locked_motion::Tuple{Float64,Float64}
    scroll::Tuple{Float64,Float64}
    text::String
    visible::Bool
    focused::Bool
    locked::Bool
    paths::Vector{String}
    target::ID
    position::Tuple{Float64,Float64}
    frame_info::FrameInfo
end

# The `paths` of every event that is not a drop.
const _NO_PATHS = String[]

function Base.show(io::IO, event::Event)
    print(io, "Event(", event.tag)
    if event.tag === EventTags.button
        print(io, ", ", event.button,
              event.repeat ? " repeated" : event.pressed ? " pressed" : " released")
    elseif event.tag === EventTags.motion
        event.locked ? print(io, ", moved ", event.locked_motion[1], ", ", event.locked_motion[2]) :
                       print(io, ", ", event.mouse[1], ", ", event.mouse[2])
    elseif event.tag === EventTags.text || event.tag === EventTags.composition
        print(io, ", ", repr(event.text))
    elseif event.tag === EventTags.scroll
        print(io, ", ", event.scroll[1], ", ", event.scroll[2])
    elseif event.tag === EventTags.visibility
        print(io, event.visible ? ", visible" : ", hidden")
    elseif event.tag === EventTags.focus
        print(io, event.focused ? ", focused" : ", unfocused")
    elseif event.tag === EventTags.drag
        print(io, ", ", event.position[1], ", ", event.position[2], ", ", event.target)
    elseif event.tag === EventTags.drop_text
        print(io, ", ", repr(event.text), ", ", event.target)
    elseif event.tag === EventTags.drop_paths || event.tag === EventTags.file_dialog
        # As a vector of strings shows itself, which it does by dynamic dispatch.
        print(io, isempty(event.paths) ? ", String[" : ", [")
        for (index, path) in enumerate(event.paths)
            index > 1 && print(io, ", ")
            show(io, path)
        end
        print(io, "], ", event.target)
    elseif event.tag === EventTags.frame_info
        info = event.frame_info
        print(io, ", ", info.frame, info.shown ? " shown" : " not shown")
    end
    print(io, ")")
end

# ---------------------------------------------------------------------------
# Waking a task from another thread.
#
# A `Waker` lets one task sleep until any thread, including the platform
# thread, wakes it. The whole state is one atomic field:
#
# - `nothing`: nobody is waiting and no wake is stored;
# - a `Task`: that task is waiting, or about to;
# - `true`: a wake is stored. A wake that arrives while nobody waits is kept
#   for the next `_wait!`; several of them count as one.
#
# `_notify!` is one compare-and-swap and at most one `schedule`: it takes no
# lock, never yields and never blocks, so the platform thread may call it. It
# does not go through libuv, so there is no handle to close either.
mutable struct Waker
    @atomic state::Union{Nothing,Bool,Task}
    Waker() = new(nothing)
end

function _notify!(waker::Waker)
    while true
        state = @atomic waker.state
        if state === nothing
            (@atomicreplace waker.state nothing => true).success && return nothing
        elseif state isa Task
            if (@atomicreplace waker.state state => true).success
                try
                    # Fine even if the task has not reached its `wait()` yet:
                    # it is queued, and runs again as soon as it does.
                    schedule(state)
                catch err
                    # The task is already queued, because something else is
                    # interrupting it. It will find the stored wake or drop it.
                    err isa ErrorException || rethrow()
                end
                return nothing
            end
        else
            return nothing      # a wake is already stored
        end
    end
end

# Sleep until `_notify!`. Only one task may wait on a `Waker` at a time.
function _wait!(waker::Waker)
    task = current_task()
    while true
        state = @atomic waker.state
        if state === nothing
            (@atomicreplace waker.state nothing => task).success && break
        elseif state === true
            (@atomicreplace waker.state true => nothing).success && return nothing
        else
            throw(ArgumentError("another task is already waiting here"))
        end
    end
    try
        while true
            wait()
            # Woken for some other reason if the field still holds the task.
            (@atomicreplace waker.state true => nothing).success && return nothing
        end
    catch
        # Interrupted: leave the waker usable, and drop a wake that came with it.
        @atomicreplace waker.state task => nothing
        @atomicreplace waker.state true => nothing
        rethrow()
    end
end

# A place in a window where things dragged from other programs can be dropped
# (see `drop_target!`): which kinds of thing, and where, in pixels.
struct DropTarget
    id::ID
    rect::NTuple{4,Float64}     # x, y, width, height
    text::Bool
    paths::Bool
end

const _NO_TARGET = DropTarget(NO_ID, (0.0, 0.0, 0.0, 0.0), false, false)

# Events are produced on the platform thread and by `feed_*!` calls, possibly
# concurrently, and consumed by the single task that owns the window. The
# inbox is the only state those parties share.
#
# The lock is a spin lock because the platform thread is not a Julia-managed
# thread and must never block in the Julia scheduler. Critical sections are a
# few instructions long. Wakeups go through a `Waker`.
mutable struct Inbox
    const lock::Threads.SpinLock
    const pending::Vector{Event}
    const wake::Waker
    buttons::ButtonSet          # guarded by `lock`
    mouse::Tuple{Float64,Float64}   # guarded by `lock`; in pixels
    visible::Bool               # guarded by `lock`: some of the window can be seen
    focused::Bool               # guarded by `lock`: the window has the keyboard
    closed::Bool                # guarded by `lock`
    # Locking the mouse. `want_lock` and `lock_at` are the application's
    # request, like `cursor` below; `locked` is whether the lock is in effect,
    # which the backend reports with `_set_locked!`. `swallowed` holds mouse
    # buttons whose press was not reported, so that their release is not either.
    want_lock::Bool             # guarded by `lock`
    lock_at::Tuple{Float64,Float64}     # guarded by `lock`: where the mouse stays, in pixels
    locked::Bool                # guarded by `lock`
    swallowed::ButtonSet        # guarded by `lock`
    # Dragging from other programs: where in the window things can be
    # dropped, as of the last frame drawn, in the order given; and the drag
    # last reported, with the drop target that was found for it there.
    const drop_targets::Vector{DropTarget}  # guarded by `lock`
    dragging::Bool                          # guarded by `lock`
    drag_at::Tuple{Float64,Float64}         # guarded by `lock`; in pixels
    drag_target::DropTarget                 # guarded by `lock`
    # The system's file dialog (see "File dialogs" in platform.jl): the number
    # of the one whose answer the window waits for, 0 for none, and the file
    # picker that asked.
    file_dialog::UInt64                     # guarded by `lock`
    file_dialog_target::ID                  # guarded by `lock`
    # What the application has asked of the OS window. Written under `lock`
    # by the owner, which then raises `requests_pending`; the platform thread
    # applies it the next time it runs.
    cursor::Cursor
    text_input::Bool
    text_caret::NTuple{4,Float64}   # x, y, width, height of the caret, in pixels
    @atomic requests_pending::Bool
    # The window's size in the window system's own units, which mouse
    # positions arrive in. Platform thread only.
    logical_width::Int32
    logical_height::Int32
    applied_cursor::Cursor          # platform thread only
    applied_lock::Bool              # platform thread only: what the backend was last told
    @atomic framebuffer::UInt64 # width << 32 | height, in pixels
    @atomic scale::Float64
    @atomic should_close::Bool  # see `should_close(window)`
    # The size of the newest frame that was handed over for display, packed
    # like `framebuffer`; zero before the first. Written by the task that draws.
    @atomic presented::UInt64
    @atomic frames::UInt64          # how many frames have been handed over
    # The window's clock: real time since `opened`, or, for a headless window,
    # only the time fed to it with `feed_time!`.
    const opened::UInt64            # `time_ns()` when the window was opened
    const headless::Bool
    @atomic fed::Int64              # nanoseconds fed to a headless window
end

function Inbox(width::Integer, height::Integer, headless::Bool)
    # A window is taken to be visible until the window system says otherwise,
    # and to be without the keyboard until it says so: window systems may not
    # give it to a new window (KDE's focus stealing prevention, for one).
    # A headless window has nothing to share the keyboard with.
    return Inbox(Threads.SpinLock(), Event[], Waker(), ButtonSet(), (NaN, NaN),
                 true, headless, false, false, (NaN, NaN), false, ButtonSet(),
                 DropTarget[], false, (NaN, NaN), _NO_TARGET, UInt64(0), NO_ID,
                 Cursors.arrow, false, (0.0, 0.0, 0.0, 0.0), false,
                 width, height, Cursors.arrow, false, _pack_size(width, height), 1.0, false,
                 UInt64(0), UInt64(0), time_ns(), headless, Int64(0))
end

# The window's clock now, in nanoseconds since it was opened.
_clock(inbox::Inbox) = inbox.headless ? (@atomic inbox.fed) : Int64(time_ns() - inbox.opened)

_pack_size(width::Integer, height::Integer) =
    (UInt64(max(width, 0) % UInt32) << 32) | UInt64(max(height, 0) % UInt32)
_unpack_size(packed::UInt64) = (Int(packed >> 32), Int(packed % UInt32))

# Does not allocate except when `pending` grows, and never yields; safe to call
# from the platform thread. `x` and `y` are the new mouse position for a
# motion event, the amount moved for one that is `relative`, and the amount
# scrolled for a scroll event; `text` is the text of a text or composition event; `state` is
# the new state for a visibility or focus event, which is only posted if that
# is a change. Drag and drop events are at `x`, `y`, which is not the mouse's
# position, and have a `target`; a drop has `text` or `paths`. The end of a
# drag is only posted if a drag was. (See "Dragging and dropping" in
# platform.jl, which is what posts these.)
#
# While the mouse is locked, positions are not posted, and while it is not,
# amounts are not: a backend may report both and leave the choice to this. While
# the lock is asked for but not in effect, the press of a mouse button is
# not posted, nor its release: that is the click that gives the window back
# the keyboard, after which the lock takes effect again.
function _post!(inbox::Inbox, tag::EventTag; button::Int = 0, pressed::Bool = false,
                repeat::Bool = false, x::Real = NaN, y::Real = NaN,
                text::String = "", state::Bool = false, relative::Bool = false,
                paths::Vector{String} = _NO_PATHS, target::DropTarget = _NO_TARGET,
                frame_info::FrameInfo = _NO_FRAME_INFO)
    button_index = button
    posted = false
    lock(inbox.lock)
    try
        unchanged = (tag === EventTags.visibility && inbox.visible == state) ||
                    (tag === EventTags.focus && inbox.focused == state) ||
                    (tag === EventTags.motion && relative != inbox.locked) ||
                    (tag === EventTags.drag_end && !inbox.dragging) ||
                    _swallow!(inbox, tag, button_index, pressed)
        if !inbox.closed && !unchanged
            tag === EventTags.visibility && (inbox.visible = state)
            tag === EventTags.focus && (inbox.focused = state)
            # Set before the event can be seen, so whoever handles a `EventTags.close`
            # event finds the flag already up.
            tag === EventTags.close && (@atomic inbox.should_close = true)
            which = Buttons.none
            if button_index != 0
                inbox.buttons = _with(inbox.buttons, button_index % UInt8, pressed)
                which = Button(button_index)
            end
            scroll = motion = (0.0, 0.0)
            position = (NaN, NaN)
            amount = (Float64(x), Float64(y))
            if tag === EventTags.motion
                relative ? (motion = amount) : (inbox.mouse = amount)
            elseif tag === EventTags.drag
                position = amount
                inbox.dragging, inbox.drag_at, inbox.drag_target = true, amount, target
            elseif tag === EventTags.drag_end
                inbox.dragging, inbox.drag_at, inbox.drag_target = false, (NaN, NaN), _NO_TARGET
            elseif tag === EventTags.drop_text || tag === EventTags.drop_paths
                position = amount
            elseif tag === EventTags.scroll
                scroll = amount
            end
            push!(inbox.pending, Event(tag, _clock(inbox), which, pressed, repeat, inbox.buttons,
                                       inbox.mouse, motion, scroll, text, inbox.visible,
                                       inbox.focused, inbox.locked, paths, target.id, position, frame_info))
            posted = true
        end
    finally
        unlock(inbox.lock)
    end
    posted && _wake(inbox)
    return posted
end

# The system's file dialog numbered `serial` was answered: with `paths`, or,
# if there are none, by closing it without choosing. Posts the event for it,
# unless the window no longer waits for that dialog, and returns whether it
# did. A dialog is answered once: the window then waits for none. Like
# `_post!`, safe to call from the platform thread, and from any other.
function _answer_file_dialog!(inbox::Inbox, serial::UInt64, paths::Vector{String})
    posted = false
    lock(inbox.lock)
    try
        if !inbox.closed && serial != 0 && inbox.file_dialog == serial
            inbox.file_dialog = 0
            push!(inbox.pending, Event(EventTags.file_dialog, _clock(inbox), Buttons.none, false, false,
                                       inbox.buttons, inbox.mouse, (0.0, 0.0), (0.0, 0.0), "", inbox.visible,
                                       inbox.focused, inbox.locked, paths, inbox.file_dialog_target, (NaN, NaN),
                                       _NO_FRAME_INFO))
            posted = true
        end
    finally
        unlock(inbox.lock)
    end
    posted && _wake(inbox)
    return posted
end

# Whether a mouse button event is the click that brings back a window whose
# mouse is to be locked, and so not to be posted. Called with `inbox.lock` held.
function _swallow!(inbox::Inbox, tag::EventTag, button_index::Int, pressed::Bool)
    (tag === EventTags.button && button_index >= _FIRST_MOUSE_BUTTON) || return false
    index = button_index % UInt8
    if pressed && inbox.want_lock && !inbox.locked
        inbox.swallowed = _with(inbox.swallowed, index, true)
        return true
    elseif !pressed && _has(inbox.swallowed, index)
        inbox.swallowed = _with(inbox.swallowed, index, false)
        return true
    end
    return false
end

# The backend reports that the lock of the mouse took effect or ended. Either
# way the mouse is where the application last knew it, `lock_at`: while locked
# it does not move, and on release the backend puts the pointer back there.
# Safe to call from the platform thread.
function _set_locked!(inbox::Inbox, locked::Bool)
    lock(inbox.lock)
    try
        if inbox.locked != locked
            inbox.locked = locked
            inbox.mouse = inbox.lock_at
        end
    finally
        unlock(inbox.lock)
    end
    return
end

# The application's request, as the backend reads it: whether the mouse is
# to be locked, and where it stays.
function _lock_request(inbox::Inbox)
    lock(inbox.lock)
    request = (inbox.want_lock, inbox.lock_at)
    unlock(inbox.lock)
    return request
end

_wake(inbox::Inbox) = _notify!(inbox.wake)

# Give a new window its first events, the same on every system: a request to
# be drawn and, if it cannot be seen, that. Window systems differ in what they
# report while a window is being made and in what order, so whatever arrived
# until now is replaced. The state it led to is kept, and what happens from
# here on is reported as it comes.
function _start_events!(inbox::Inbox)
    lock(inbox.lock)
    try
        inbox.closed && return
        pending = inbox.pending
        empty!(pending)
        now = _clock(inbox)
        start(tag::EventTag, visible::Bool) = Event(tag, now, Buttons.none, false, false,
            inbox.buttons, inbox.mouse, (0.0, 0.0), (0.0, 0.0), "", visible,
            inbox.focused, inbox.locked, _NO_PATHS, NO_ID, (NaN, NaN), _NO_FRAME_INFO)
        push!(pending, start(EventTags.resize, true))
        inbox.visible || push!(pending, start(EventTags.visibility, false))
    finally
        unlock(inbox.lock)
    end
    _wake(inbox)
    return
end

# Move everything that is pending into `events`. Only called by the owner.
# Whether events wait to be taken.
function _has_pending(inbox::Inbox)
    lock(inbox.lock)
    try
        return !isempty(inbox.pending)
    finally
        unlock(inbox.lock)
    end
end

function _drain!(events::Vector{Event}, inbox::Inbox)
    lock(inbox.lock)
    try
        append!(events, inbox.pending)
        empty!(inbox.pending)
    finally
        unlock(inbox.lock)
    end
    return events
end
