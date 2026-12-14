# The user-interface state that every window owns.

"""
    Style

How widgets look. Every window has one, `window.gui.style`, and its fields
can be assigned.

- `font_size` and `padding` (between a widget's edge and its text) are
  lengths in units that are multiplied by
  `window.scale`, so that widgets look the same on every display.
  [`font_px`](@ref) is the font size in pixels, for drawing text that
  matches the widgets'.
- `scrollbar_width`: how wide the bar of a scroll area is, in the same units.
- `button_radius`: how much the corners of buttons are rounded, in the same
  units; also those of the buttons that open a color picker or a file
  picker. A slider's are rounded more, by a quarter of its height, and
  other widgets have square corners.
- `line_spacing`: how high a row of text of many lines is (see
  [`text_area!`](@ref)), as a multiple of the font's line height: 1 for rows
  as close as the font has them, which is close for reading, as in a
  terminal; 1.2 unless it is assigned, which is about what editors have.
- Colors: `panel` (for backgrounds you draw behind groups of widgets),
  `widget`, `hover`, `accent`, `accent_hover` (in place of `accent` under the
  mouse, as on a checked checkbox), `selection` (behind selected text),
  `field`, `border`, `border_hover`, `focus`, `halo`, `text`, `dim_text`. A widget
  given `enabled = false` draws its text in `dim_text`, and `disabled` where
  it would use `accent`. Each is an `RGBA{N0f8}`, 8-bit sRGB with straight
  alpha, as a [`Vertex`](@ref) holds its color, so widgets draw them as they
  are; any `Colors.jl` color assigned is converted to one.
- Every widget's box has two lines around it, so that it stands out on any
  background, light or dark: `halo` outside, and `border` inside it. The
  inner line is wider, and `focus`, when the widget has keyboard focus or
  something can be dropped on it, or `border_hover` under the mouse. Keep
  `halo` far from the other three, one dark and the others light, and
  `text` far from `accent`, which is behind text on a held button or a
  chosen option.
"""
Base.@kwdef mutable struct Style
    font_size::Float64 = 14
    padding::Float64 = 6
    scrollbar_width::Float64 = 10
    button_radius::Float64 = 4
    line_spacing::Float64 = 1.2
    panel::RGBA{N0f8} = RGBA{N0f8}(0.11, 0.12, 0.15, 0.94)
    widget::RGBA{N0f8} = RGBA{N0f8}(0.22, 0.24, 0.29, 1)
    hover::RGBA{N0f8} = RGBA{N0f8}(0.29, 0.32, 0.39, 1)
    accent::RGBA{N0f8} = RGBA{N0f8}(0.18, 0.40, 0.74, 1)
    accent_hover::RGBA{N0f8} = RGBA{N0f8}(0.19, 0.42, 0.77, 1)
    selection::RGBA{N0f8} = RGBA{N0f8}(0.20, 0.44, 0.82, 0.55)
    field::RGBA{N0f8} = RGBA{N0f8}(0.06, 0.07, 0.09, 1)
    border::RGBA{N0f8} = RGBA{N0f8}(0.53, 0.56, 0.63, 1)
    border_hover::RGBA{N0f8} = RGBA{N0f8}(0.84, 0.87, 0.93, 1)
    focus::RGBA{N0f8} = RGBA{N0f8}(0.36, 0.60, 0.98, 1)
    halo::RGBA{N0f8} = RGBA{N0f8}(0.02, 0.02, 0.03, 1)
    text::RGBA{N0f8} = RGBA{N0f8}(0.93, 0.94, 0.96, 1)
    dim_text::RGBA{N0f8} = RGBA{N0f8}(0.62, 0.65, 0.71, 1)
    disabled::RGBA{N0f8} = RGBA{N0f8}(0.33, 0.36, 0.43, 1)
end

# A color assigned to a field is converted as a `Vertex` converts its color:
# clamped to 0 to 1 and rounded to 8 bits.
Base.setproperty!(style::Style, name::Symbol, color::Colorant) = setfield!(style, name, _rgba8(color))

# FrontPane's own IDs (see `ID`, in `events.jl`) have a fourth number that is
# not 0: 1 for "no widget", 2 for the parts of popups.
const _POPUP = 2
_in_popup(id::ID) = id.d == _POPUP

# What a `use_*!` function asks of a widget in the next frame: the kind of
# widget it is for (`:slider` for `use_slider!`), and the value, in the field
# that kind of widget uses.
struct Use
    kind::Symbol
    number::Float64             # a slider's value
    flag::Bool                  # a checkbox's state; whether a file dialog is given paths, rather than canceled
    text::String                # a text field's or text area's text, a choice's option (its `string`)
    color::RGBA{N0f8}           # a color picker's color
    paths::Vector{String}       # a file dialog's or file picker's paths
end

Use(kind::Symbol; number::Real = 0.0, flag::Bool = false, text::String = "",
    color::RGBA{N0f8} = RGBA{N0f8}(0, 0, 0, 1), paths::Vector{String} = _NO_PATHS) =
    Use(kind, number, flag, text, color, paths)

"""
    WidgetResult{T}

What a widget returns: the `value` it now has, `result[]` for short, and
how the user is changing it.

- `value`: the widget's new value: what it was given, or what the user made
  of it in this frame.
- `in_edit`: the user is in the middle of changing it, over several frames:
  holding a slider, typing in a text field that has focus, choosing in a
  color picker's open popup. The value may still change.
- `edit_done`: in this frame, the user finished an edit that changed the
  value.
```julia
result = slider!(window, ID(MESH, 1), row, resolution, 8:8:256; name = "Resolution")
resolution = result[]
result.edit_done && rebuild_mesh!(scene, resolution)    # not in every frame of a drag
```
"""
struct WidgetResult{T}
    value::T
    edit_done::Bool
    in_edit::Bool
end

Base.getindex(result::WidgetResult) = result.value

# A scroll area that was begun and not yet ended (see `begin_scroll!`).
struct ScrollFrame
    id::ID
    area::PixelRect                  # in pixels
    bar::PixelRect                   # in pixels
    view_height::Float64        # relative, like the area it was given
    top::Float64                # where the content starts when not scrolled, relative
    layer::Int32                # the overlay it was begun in
    clips::Int                  # how many clips there were, its own included
    rows::Rows{Rect}
    offset::Float64             # what the user and the application asked for, not yet clamped
    drawn::Float64              # the offset the content is drawn at
    hovered::Bool               # the mouse is over the bar
end

# Where the interface takes the mouse in a frame (see `Gui`'s
# `mouse_taking_regions`).
struct MouseTakingRegion
    id::ID                      # the widget's, or NO_ID for one of no widget, such as `block_mouse!`'s
    rect::PixelRect             # the part of it that shows, in pixels
    wheel_owner::ID             # the scroll area the wheel over it goes to (see `begin_scroll!`), or NO_ID
    focus_on_click::Bool        # a press on it gives its widget the focus (see `_interact!`)
end

# The caret of the line of text that has it (see `_line_input!`), as far as
# its keys change it: for keeping it as it was when the frame began.
struct CaretState
    owner::ID
    caret::Int
    anchor::Int
    composing::String
end

# What the open popup's widget keeps between frames. Each widget with a popup
# defines a subtype in its own file, such as `PickerPopup` in
# `widgets/color_picker.jl`, stores it in `gui.popup_state` when the popup
# opens, and reads it back with a type assertion (`gui.popup_state::PickerPopup`),
# which keeps its code free of dynamic dispatch.
abstract type PopupState end
struct NoPopup <: PopupState end

"""
    Gui

The user-interface state of a window, reached as `window.gui`.

- `font::Font`: the font text is drawn with when none is given. Assignable.
- `style::Style`: how widgets look. Assignable, as are its fields.
- `double_click_time::Int64`: two clicks less than this many nanoseconds
  apart count as a double click; `0` turns double clicks off. Assignable.
- `double_click_distance::Float64`: ... and no farther apart than this, in
  each direction, in units multiplied by `window.scale`. Assignable.

A window on the screen starts with the user's settings for these, as the
window system has them when it opens: the double-click time and distance on
Windows, the double-click time on macOS, the XSETTINGS `Net/DoubleClickTime`
and `Net/DoubleClickDistance` on X11, and on Wayland the
`org.gnome.desktop.peripherals.mouse` `double-click` time, read through the
XDG desktop portal (Plasma keeps it in step with its own). Whatever is not
known, and everything for a headless window, is 400 ms and 4 units.

The rest is internal: which widget is being pressed, which has focus, where
the widgets of the last frame were, and the window's glyph atlas.
"""
Base.@kwdef mutable struct Gui
    # Each field has its starting value here; a new one needs nothing else.
    font::Font
    style::Style = Style()
    double_click_time::Int64 = DOUBLE_CLICK_TIME
    double_click_distance::Float64 = DOUBLE_CLICK_DISTANCE
    const atlas::GlyphAtlas = GlyphAtlas()

    # Input: what the widgets make of `window.frame_events`.
    mouse::Tuple{Float64,Float64} = (NaN, NaN)
    mouse_down::Bool = false
    # The left button: what it did in this frame's input, all where the mouse
    # is (see `_fold_left_button!`).
    # The widget held as the frame began, if a release before any press let go of it.
    released_hold::ID = NO_ID
    left_pressed::Bool = false                  # it went down after that
    left_released_after_press::Bool = false     # ... and came up after that press
    pressed_widget::ID = NO_ID                  # what the press was on, or NO_ID
    press_buttons::ButtonSet = ButtonSet()      # the buttons held after the press, for its modifiers
    mouse_held_by_widget::Bool = false          # a widget was held, or pressed, in this frame
    # Double and triple clicks: 2 if the last press was soon after another on
    # the same thing and near it, in this frame or an earlier one, 3 if that
    # one was also, and so on; 1 otherwise. Of the last press seen, which may
    # be in an earlier frame, with where and when it was, and on what.
    click_count::Int = 0
    click_target::ID = NO_ID
    click_time::Int64 = 0
    click_at::Tuple{Float64,Float64} = (NaN, NaN)

    # The keyboard: where this frame's keys go (see `_fold_keyboard!`).
    focus_before::ID = NO_ID            # what had the focus when the frame began
    key_widget::ID = NO_ID               # the widget the keys go to; NO_ID for the application
    key_run::UnitRange{Int} = 1:0       # ... the indices in `window.frame_events` of those keys
    # The last key that moved the focus away from a widget to none, Escape or
    # Enter (see `_leaves_focus`), and the widget it was moved from: NO_ID and
    # `Buttons.none` if none did in this frame.
    focus_left_from::ID = NO_ID
    focus_left_by::Button = Buttons.none
    popup_open_at_start::Bool = false   # a popup was open when the frame began: it has the keyboard
    # What the interface leaves to the application (see `_fold_application_presses!`).
    application_presses::ButtonSet = ButtonSet()   # the buttons that went down for it
    const application_key_presses::Vector{Tuple{Button,ButtonSet}} = Tuple{Button,ButtonSet}[]  # ... keys, with the buttons held

    # Dragging the scene, with each mouse button: from a press of it that is
    # not on the interface to its release.
    scene_drags::ButtonSet = ButtonSet()    # the buttons it is being dragged with
    # How far each dragged it in this frame's events, the left button first.
    drags::NTuple{_MOUSE_BUTTON_COUNT,Tuple{Float64,Float64}} = ntuple(_ -> (0.0, 0.0), _MOUSE_BUTTON_COUNT)

    # Widgets are known by the `ID` they are given.
    const drawn::Set{ID} = Set{ID}()    # the ids used so far in this frame
    active::ID = NO_ID                  # the widget the mouse button is held on, or NO_ID
    focus::ID = NO_ID                   # the widget that has keyboard focus, or NO_ID
    seen_active::Bool = false           # the active / focused widget was drawn this frame
    seen_focus::Bool = false
    const focusable::Vector{ID} = ID[]          # in the order drawn, for Tab
    const focusable_before::Vector{ID} = ID[]   # the same for the last frame
    const tab_takers::Vector{ID} = ID[]         # those that keep Tab for themselves (see `_interact!`)
    const tab_takers_before::Vector{ID} = ID[]  # the same for the last frame
    const enter_takers::Vector{ID} = ID[]       # those that keep Enter, which leaves the other lines of text
    const enter_takers_before::Vector{ID} = ID[]
    const undo_takers::Vector{ID} = ID[]        # those that keep the shortcuts for undo (see `_UNDO_SHORTCUT_KEYS`)
    const undo_takers_before::Vector{ID} = ID[]
    # The indices in `window.frame_events` of the presses of those shortcuts
    # that are such a widget's, not the application's (see `_fold_keyboard!`).
    const undo_shortcut_events::Vector{Int} = Int[]
    # The drop targets whose widget takes the focus with what is dropped on
    # them, as a text field does, in this frame and the last.
    const drop_targets_taking_focus::Vector{ID} = ID[]
    const drop_targets_taking_focus_before::Vector{ID} = ID[]

    # Where the interface is: a `MouseTakingRegion` for every widget and
    # everything given to `block_mouse!`, in the order drawn. What the mouse
    # is over is the topmost of last frame's that contains it, so that it is
    # known before anything is drawn, and something drawn later covers what
    # is underneath. Add to them with `_add_region!`.
    const mouse_taking_regions::Vector{MouseTakingRegion} = MouseTakingRegion[]
    const mouse_taking_regions_before::Vector{MouseTakingRegion} = MouseTakingRegion[]
    # The topmost region under the mouse, or nothing: of last frame's during
    # a frame, of the frame just drawn between frames (see `hovered`).
    hovered::Union{Nothing,MouseTakingRegion} = nothing
    wants_mouse::Bool = false
    wants_keyboard::Bool = false
    tabbed::Bool = false                # Tab moved the focus at the start of this frame

    # Scroll areas: those begun and not yet ended (see `begin_scroll!`), and
    # how high each one's content was in the last frame it was drawn.
    const scroll_stack::Vector{ScrollFrame} = ScrollFrame[]
    const scroll_heights::Dict{ID,Float64} = Dict{ID,Float64}()
    scroll_focus::PixelRect = PixelRect(0, 0, 0, 0)   # where the focused widget was drawn, in pixels,
    scroll_focus_owner::ID = NO_ID          # ... in this scroll area, in this frame
    scroll_grab::Float64 = 0            # where on the thumb it is being dragged, in pixels

    # The text field or selectable label that has focus.
    caret_owner::ID = NO_ID
    caret::Int = 0                      # the caret is after this many characters
    anchor::Int = 0                     # the other end of the selection; equal to `caret` if none
    dragging_text::Bool = false         # the mouse is extending the selection
    text_offset::Float64 = 0            # how far the text is scrolled to the left
    composing::String = ""              # what an input method is composing at the caret
    text_field_active::Bool = false     # a focused text field was drawn this frame
    caret_before::CaretState = CaretState(NO_ID, 0, 0, "")   # as the frame began (see `_fold_keyboard!`)
    started_text_input::Bool = false

    # Overlays (see `push_overlay!`): the layers of this frame, which form a
    # tree. Layer 1 is the frame itself; each other was pushed from its parent.
    # Batches and regions note their layer, and are put in the order of the
    # tree at the end of the frame.
    const layer_parents::Vector{Int32} = Int32[0]       # of each layer; 0 for layer 1
    const layer_stack::Vector{Int32} = Int32[1]         # pushed and not yet popped, from layer 1
    const mouse_taking_region_layers::Vector{Int32} = Int32[]        # the layer of each of `mouse_taking_regions`
    const saved_clips::Vector{NTuple{4,Int32}} = NTuple{4,Int32}[]  # the clips of the layers below
    const saved_clip_counts::Vector{Int} = Int[]        # ... how many each has
    # Scratch space for putting the frame in order.
    const layer_ranks::Vector{Int32} = Int32[]
    const order::Vector{Int} = Int[]
    const new_firsts::Vector{Int32} = Int32[]
    const sorted_vertices::Vector{Vertex} = Vertex[]
    const sorted_batches::Vector{Batch} = Batch[]
    const sorted_mouse_taking_regions::Vector{MouseTakingRegion} = MouseTakingRegion[]

    # Drags from other programs (see `drop_target!`): the drop targets of
    # this frame, in the order given, with their layers, like
    # `mouse_taking_regions`; the one that what is being dragged over the
    # window would be dropped on; and the drops of this frame.
    const drop_targets::Vector{DropTarget} = DropTarget[]
    const drop_layers::Vector{Int32} = Int32[]
    const sorted_drop_targets::Vector{DropTarget} = DropTarget[]
    drop_hovered::ID = NO_ID
    const drops::Vector{Event} = Event[]

    # The open popup: one at a time, of any widget (see `_open_popup!`).
    popup::ID = NO_ID                   # the widget whose popup is open, or NO_ID
    popup_seen::Bool = false            # ... and it was drawn this frame
    popup_restore_focus::Bool = false   # opened from the keyboard: give the focus back on closing
    popup_state::PopupState = NoPopup() # what that widget keeps (see `PopupState`)

    # The open file dialog's panel (see `widgets/file_picker.jl`): that of
    # `open_file_dialog!`, or of a `file_picker!` whose button opened it; one
    # at a time. It is an overlay that takes all input, as a popup does, and
    # is open for as long as it is drawn. It goes through the popup's fields
    # for that; what it keeps itself is here.
    file_picker::ID = NO_ID             # the ID it was opened with, or NO_ID
    file_picker_seen::Bool = false      # ... and it was drawn this frame
    file_picker_text::String = ""       # what is typed in its field
    file_picker_message::String = ""    # what it says about a path it did not take
    file_picker_replacing::String = ""  # the existing file that Save asked about replacing, if it just did
    # The system's file dialog that is open with it, or that waits for an
    # answer in its place on a headless window (see `_open_system_dialog!`).
    file_dialog::Union{Nothing,FileDialog} = nothing

    # What `use_*!` functions asked of widgets: for the next frame, and what
    # this frame took in, by widget. A widget takes out what is for it.
    next_uses::Dict{ID,Use} = Dict{ID,Use}()
    uses::Dict{ID,Use} = Dict{ID,Use}()

    # Edits (see `WidgetResult`): a widget is in an edit while it can change
    # over several frames: a slider held, a text field with focus, a color
    # picker with its popup open. `value_changed_in_edit` has a key for each
    # widget in an edit, whose value is whether the widget's value has
    # changed at some point during it.
    const value_changed_in_edit::Dict{ID,Bool} = Dict{ID,Bool}()

    cursor::Cursor = Cursors.arrow      # the pointer shape the frame's widgets ask for
    requested_cursor::Union{Nothing,Cursor} = nothing   # what `set_cursor!` asked for during the frame
    used::Bool = false                  # any widget was drawn this frame
    const positions::Vector{Float64} = Float64[]    # scratch: pen positions in a string
    const joined::Vector{Bool} = Bool[]             # scratch: its characters that are part of the one before
    const shape::Vector{Vertex} = Vertex[]          # scratch: one rounded rectangle
end

Gui(font::Font) = Gui(; font)

_contains(rect::PixelRect, (x, y)::Tuple{Float64,Float64}) =
    rect.x <= x < rect.x + rect.width && rect.y <= y < rect.y + rect.height

_caret_state(gui::Gui) = CaretState(gui.caret_owner, gui.caret, gui.anchor, gui.composing)

function _set_caret_state!(gui::Gui, state::CaretState)
    gui.caret_owner, gui.caret, gui.anchor, gui.composing = state.owner, state.caret, state.anchor, state.composing
    return
end

function _set_focus!(gui::Gui, id::ID)
    gui.focus = id
    return
end
