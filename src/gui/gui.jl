# The user-interface state that every window owns.

"""
    Style

How widgets look. Every window has one, `window.gui.style`, and its fields
can be assigned.

- `font_size`, `radius` (of rounded corners) and `padding` (between a widget's
  edge and its text) are lengths in units that are multiplied by
  `window.scale`, so that widgets look the same on every display.
- `double_click`: two clicks less than this many nanoseconds apart count as a
  double click; `0` turns double clicks off.
- Colors: `panel` (for backgrounds you draw behind groups of widgets),
  `widget`, `hover`, `accent`, `selection` (behind selected text), `field`,
  `border`, `text`, `dim_text`.
"""
Base.@kwdef mutable struct Style
    font_size::Float32 = 14
    radius::Float32 = 5
    padding::Float32 = 6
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

The identity of a widget: four integers that you choose.

A widget is a function call, not an object, so something has to say that the
slider drawn in this frame is the same one that was being dragged in the last
frame. That something is its `ID`. Every widget that reacts to input takes
one, and no two widgets drawn in the same frame may have the same.

How the four numbers are used is up to you. One workable scheme is a number
for the part of the interface, one for the widget in it, and the remaining
two for indices when widgets are made in loops:

```julia
const SETTINGS = 1
button!(window, ID(SETTINGS, 1), rect, "Reset")
for (i, layer) in enumerate(layers)
    layer.visible = checkbox!(window, ID(SETTINGS, 2, i), rows[i], layer.name, layer.visible)
end
```

`ID(0, 0, 0, 0)` is reserved: it stands for "no widget".
"""
struct ID
    a::Int64
    b::Int64
    c::Int64
    d::Int64
    ID(a::Integer, b::Integer = 0, c::Integer = 0, d::Integer = 0) = new(a, b, c, d)
end

const NO_ID = ID(0, 0, 0, 0)

Base.show(io::IO, id::ID) = print(io, "ID(", id.a, ", ", id.b, ", ", id.c, ", ", id.d, ")")

"""
    Gui

The user-interface state of a window, reached as `window.gui`.

- `font::Font`: the font text is drawn with when none is given. Assignable.
- `style::Style`: how widgets look. Assignable, as are its fields.

The rest is internal: which widget is being pressed, which has focus, where
the widgets of the last frame were, and the window's glyph atlas.
"""
mutable struct Gui
    font::Font
    style::Style
    const atlas::GlyphAtlas

    # Input: what the widgets make of `window.frame_events`.
    mouse::Tuple{Float32,Float32}
    mouse_down::Bool
    mouse_pressed::Bool         # the left button went down since the last frame
    mouse_released::Bool
    press_taken::Bool           # a widget has claimed this frame's press
    scroll::Float32             # vertical scrolling since the last frame, not yet used
    keyboard_taken::Bool        # a widget had keyboard focus at some point in this frame

    # Dragging the scene: from a press of the left button that is not on the
    # interface to its release.
    scene_drag::Bool
    drag::Tuple{Float32,Float32}            # how far it was dragged in this frame's events

    # Widgets are known by the `ID` they are given.
    const drawn::Set{ID}        # the ids used so far in this frame
    active::ID                  # the widget the mouse button is held on, or NO_ID
    focus::ID                   # the widget that has keyboard focus, or NO_ID
    seen_active::Bool           # the active / focused widget was drawn this frame
    seen_focus::Bool
    const focusable::Vector{ID}             # in the order drawn, for Tab
    const focusable_before::Vector{ID}      # the same for the last frame

    # Where the interface is: the rectangle of every widget and of everything
    # given to `block_mouse!`, in the order drawn. What the mouse is over is the
    # topmost of last frame's that contains it, so that it is known before
    # anything is drawn, and something drawn later covers what is underneath.
    # A region of `block_mouse!` has NO_ID.
    const regions::Vector{Tuple{ID,Rect}}
    const regions_before::Vector{Tuple{ID,Rect}}
    hovered::ID
    wants_mouse::Bool
    wants_keyboard::Bool
    const scrolls::Dict{ID,Float32}         # how far each scroll area is scrolled

    # The text field that has focus.
    caret_owner::ID
    caret::Int                  # the caret is after this many characters
    anchor::Int                 # the other end of the selection; equal to `caret` if none
    dragging_text::Bool         # the mouse is extending the selection
    click_widget::ID            # for double and triple clicks
    click_time::Int64
    click_x::Float32
    click_count::Int
    text_offset::Float32        # how far the text is scrolled to the left
    text_field_active::Bool     # a focused text field was drawn this frame
    started_text_input::Bool

    cursor::Cursor              # the pointer shape the frame's widgets ask for
    requested_cursor::Union{Nothing,Cursor}   # what `set_cursor!` asked for during the frame
    used::Bool                  # any widget was drawn this frame
    const positions::Vector{Float32}    # scratch: pen positions in a string
    const shape::Vector{Vertex}         # scratch: one rounded rectangle
end

Gui(font::Font) = Gui(font, Style(), GlyphAtlas(),
    (NaN32, NaN32), false, false, false, false, 0.0f0, false,
    false, (0.0f0, 0.0f0),
    Set{ID}(), NO_ID, NO_ID, false, false, ID[], ID[],
    Tuple{ID,Rect}[], Tuple{ID,Rect}[], NO_ID, false, false, Dict{ID,Float32}(),
    NO_ID, 0, 0, false, NO_ID, 0, 0.0f0, 0, 0.0f0, false, false,
    Cursors.arrow, nothing, false, Float32[], Vertex[])

_contains(rect::Rect, (x, y)::Tuple{Float32,Float32}) =
    rect.x <= x < rect.x + rect.width && rect.y <= y < rect.y + rect.height

function _set_focus!(gui::Gui, id::ID)
    gui.focus = id
    id == NO_ID || (gui.keyboard_taken = true)
    return
end
