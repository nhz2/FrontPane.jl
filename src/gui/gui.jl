# The user-interface state that every window owns.

"""
    Style

How widgets look. Every window has one, `window.gui.style`, and its fields
can be assigned.

- `font_size` and `padding` (between a widget's edge and its text) are
  lengths in units that are multiplied by
  `window.scale`, so that widgets look the same on every display.
- `double_click`: two clicks less than this many nanoseconds apart count as a
  double click; `0` turns double clicks off.
- `scrollbar_width`: how wide the bar of a scroll area is, in the same units.
- Colors: `panel` (for backgrounds you draw behind groups of widgets),
  `widget`, `hover`, `accent`, `selection` (behind selected text), `field`,
  `border`, `text`, `dim_text`.
"""
Base.@kwdef mutable struct Style
    font_size::Float32 = 14
    padding::Float32 = 6
    scrollbar_width::Float32 = 10
    double_click::Int64 = 400_000_000
    panel::RGBA{Float32} = RGBA{Float32}(0.11, 0.12, 0.15, 0.94)
    widget::RGBA{Float32} = RGBA{Float32}(0.22, 0.24, 0.29, 1)
    hover::RGBA{Float32} = RGBA{Float32}(0.29, 0.32, 0.39, 1)
    accent::RGBA{Float32} = RGBA{Float32}(0.20, 0.44, 0.82, 1)
    selection::RGBA{Float32} = RGBA{Float32}(0.20, 0.44, 0.82, 0.55)
    field::RGBA{Float32} = RGBA{Float32}(0.06, 0.07, 0.09, 1)
    border::RGBA{Float32} = RGBA{Float32}(0.36, 0.39, 0.46, 1)
    text::RGBA{Float32} = RGBA{Float32}(0.93, 0.94, 0.96, 1)
    dim_text::RGBA{Float32} = RGBA{Float32}(0.62, 0.65, 0.71, 1)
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
    layer.visible = checkbox!(window, ID(SETTINGS, 2, i), rows[i], layer.name, layer.visible)
end
```

The fourth number, `d`, is OpenWindows's own: leave it 0. IDs whose `d` is not
0 are reserved for OpenWindows, which uses them for the parts of widgets, such
as the inside of a color picker's popup, and for "no widget".
"""
struct ID
    a::Int64
    b::Int64
    c::Int64
    d::Int64
    ID(a::Integer, b::Integer = 0, c::Integer = 0, d::Integer = 0) = new(a, b, c, d)
end

# OpenWindows's own IDs have a fourth number that is not 0 (see `ID`): 1 for
# "no widget", 2 for the parts of popups.
const NO_ID = ID(0, 0, 0, 1)
const _POPUP = 2
_in_popup(id::ID) = id.d == _POPUP

Base.show(io::IO, id::ID) = print(io, "ID(", id.a, ", ", id.b, ", ", id.c, ", ", id.d, ")")

# What a `use_*!` function asks of a widget in the next frame: the kind of
# widget it is for (`:slider` for `use_slider!`), and the value, in the field
# that kind of widget uses.
struct Use
    kind::Symbol
    number::Float64             # a slider's value
    flag::Bool                  # a checkbox's state
    text::String                # a text field's text, a choice's option (its `string`)
    color::RGB{Float32}         # a color picker's color
end

Use(kind::Symbol; number::Real = 0.0, flag::Bool = false, text::String = "",
    color::RGB{Float32} = RGB{Float32}(0, 0, 0)) = Use(kind, number, flag, text, color)

# What the open popup's widget keeps between frames. Each widget with a popup
# defines a subtype in its own file, such as `PickerPopup` in
# `widgets/color_picker.jl`, stores it in `gui.popup_state` when the popup
# opens, and reads it back with a type assertion (`gui.popup_state::PickerPopup`),
# which keeps its code free of dynamic dispatch.
# A scroll area that was begun and not yet ended (see `begin_scroll!`).
struct ScrollFrame
    id::ID
    area::Rect                  # in pixels
    bar::Rect                   # in pixels
    view_height::Float32        # relative, like the area it was given
    top::Float32                # where the content starts when not scrolled, relative
    layer::Int32                # the overlay it was begun in
    clips::Int                  # how many clips there were, its own included
    rows::Rows
    offset::Float32             # what the user and the application asked for, not yet clamped
    drawn::Float32              # the offset the content is drawn at
    hovered::Bool               # the mouse is over the bar
end

abstract type PopupState end
struct NoPopup <: PopupState end

"""
    Gui

The user-interface state of a window, reached as `window.gui`.

- `font::Font`: the font text is drawn with when none is given. Assignable.
- `style::Style`: how widgets look. Assignable, as are its fields.

The rest is internal: which widget is being pressed, which has focus, where
the widgets of the last frame were, and the window's glyph atlas.
"""
Base.@kwdef mutable struct Gui
    # Each field has its starting value here; a new one needs nothing else.
    font::Font
    style::Style = Style()
    const atlas::GlyphAtlas = GlyphAtlas()

    # Input: what the widgets make of `window.frame_events`.
    mouse::Tuple{Float32,Float32} = (NaN32, NaN32)
    mouse_down::Bool = false
    mouse_pressed::Bool = false         # the left button went down since the last frame
    mouse_released::Bool = false
    press_taken::Bool = false           # a widget has claimed this frame's press
    keyboard_taken::Bool = false        # a widget had keyboard focus at some point in this frame

    # Dragging the scene: from a press of the left button that is not on the
    # interface to its release.
    scene_drag::Bool = false
    drag::Tuple{Float32,Float32} = (0, 0)   # how far it was dragged in this frame's events

    # Widgets are known by the `ID` they are given.
    const drawn::Set{ID} = Set{ID}()    # the ids used so far in this frame
    active::ID = NO_ID                  # the widget the mouse button is held on, or NO_ID
    focus::ID = NO_ID                   # the widget that has keyboard focus, or NO_ID
    seen_active::Bool = false           # the active / focused widget was drawn this frame
    seen_focus::Bool = false
    const focusable::Vector{ID} = ID[]          # in the order drawn, for Tab
    const focusable_before::Vector{ID} = ID[]   # the same for the last frame

    # Where the interface is: the rectangle of every widget and of everything
    # given to `block_mouse!`, in the order drawn. What the mouse is over is the
    # topmost of last frame's that contains it, so that it is known before
    # anything is drawn, and something drawn later covers what is underneath.
    # A region of `block_mouse!` has NO_ID. Add to them with `_add_region!`.
    # The third ID is the scroll area that the wheel over the region goes to
    # (see `begin_scroll!`), or NO_ID.
    const regions::Vector{Tuple{ID,Rect,ID}} = Tuple{ID,Rect,ID}[]
    const regions_before::Vector{Tuple{ID,Rect,ID}} = Tuple{ID,Rect,ID}[]
    hovered::ID = NO_ID
    wants_mouse::Bool = false
    wants_keyboard::Bool = false
    tabbed::Bool = false                # Tab moved the focus at the start of this frame

    # Scroll areas: those begun and not yet ended (see `begin_scroll!`), and
    # how high each one's content was in the last frame it was drawn.
    const scroll_stack::Vector{ScrollFrame} = ScrollFrame[]
    const scroll_heights::Dict{ID,Float32} = Dict{ID,Float32}()
    scroll_focus::Rect = Rect(0, 0, 0, 0)   # where the focused widget was drawn, in pixels,
    scroll_focus_owner::ID = NO_ID          # ... in this scroll area, in this frame
    scroll_grab::Float32 = 0            # where on the thumb it is being dragged, in pixels

    # The text field or selectable label that has focus.
    caret_owner::ID = NO_ID
    caret::Int = 0                      # the caret is after this many characters
    anchor::Int = 0                     # the other end of the selection; equal to `caret` if none
    dragging_text::Bool = false         # the mouse is extending the selection
    click_widget::ID = NO_ID            # for double and triple clicks
    click_time::Int64 = 0
    click_x::Float32 = 0
    click_count::Int = 0
    text_offset::Float32 = 0            # how far the text is scrolled to the left
    composing::String = ""              # what an input method is composing at the caret
    text_field_active::Bool = false     # a focused text field was drawn this frame
    started_text_input::Bool = false

    # Overlays (see `push_overlay!`): the layers of this frame, which form a
    # tree. Layer 1 is the frame itself; each other was pushed from its parent.
    # Batches and regions note their layer, and are put in the order of the
    # tree at the end of the frame.
    const layer_parents::Vector{Int32} = Int32[0]       # of each layer; 0 for layer 1
    const layer_stack::Vector{Int32} = Int32[1]         # pushed and not yet popped, from layer 1
    const region_layers::Vector{Int32} = Int32[]        # the layer of each of `regions`
    const saved_clips::Vector{NTuple{4,Int32}} = NTuple{4,Int32}[]  # the clips of the layers below
    const saved_clip_counts::Vector{Int} = Int[]        # ... how many each has
    # Scratch space for putting the frame in order.
    const layer_ranks::Vector{Int32} = Int32[]
    const order::Vector{Int} = Int[]
    const new_firsts::Vector{Int32} = Int32[]
    const sorted_vertices::Vector{Vertex} = Vertex[]
    const sorted_batches::Vector{Batch} = Batch[]
    const sorted_regions::Vector{Tuple{ID,Rect,ID}} = Tuple{ID,Rect,ID}[]

    # The open popup: one at a time, of any widget (see `_open_popup!`).
    popup::ID = NO_ID                   # the widget whose popup is open, or NO_ID
    popup_seen::Bool = false            # ... and it was drawn this frame
    popup_restore_focus::Bool = false   # opened from the keyboard: give the focus back on closing
    popup_state::PopupState = NoPopup() # what that widget keeps (see `PopupState`)

    # What `use_*!` functions asked of widgets: for the next frame, and what
    # this frame took in, by widget. A widget takes out what is for it.
    next_uses::Dict{ID,Use} = Dict{ID,Use}()
    uses::Dict{ID,Use} = Dict{ID,Use}()

    cursor::Cursor = Cursors.arrow      # the pointer shape the frame's widgets ask for
    requested_cursor::Union{Nothing,Cursor} = nothing   # what `set_cursor!` asked for during the frame
    used::Bool = false                  # any widget was drawn this frame
    const positions::Vector{Float32} = Float32[]    # scratch: pen positions in a string
    const shape::Vector{Vertex} = Vertex[]          # scratch: one rounded rectangle
end

Gui(font::Font) = Gui(; font)

_contains(rect::Rect, (x, y)::Tuple{Float32,Float32}) =
    rect.x <= x < rect.x + rect.width && rect.y <= y < rect.y + rect.height

function _set_focus!(gui::Gui, id::ID)
    gui.focus = id
    id == NO_ID || (gui.keyboard_taken = true)
    return
end
