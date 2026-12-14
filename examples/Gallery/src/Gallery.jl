"""
    Gallery

One window that shows everything FrontPane does, a page at a time: every
widget, the drawing functions, what the window reports about input, and the
window itself. A cube drawn with Vulkan (`src/cube.jl`) turns behind it all,
and on the drawing page in a panel too, drawn to a texture.

Run it with `Gallery.main()`, or `julia --project=examples/Gallery -m Gallery`.
The pages are picked at the top; Escape or closing the window quits.

It is a package for the same reasons as [`TriangleDemo`](../TriangleDemo): it
precompiles, and it has tests, which drive a headless window.
"""
module Gallery

using Colors
using Colors: N0f8
using FrontPane
using FrontPane: @vkout
using FrontPane.LibVulkan
using Rotations: RotX, RotY
using StaticArrays: SA, SA_F32, SMatrix, SVector, @SMatrix, push

include("cube.jl")

const PAGES = (:widgets, :text, :drawing, :input, :drop, :files, :window)

# The window's icon: a disc in the red of the cube, drawn at three sizes so
# that the small ones are sharp. It is 15/16 of its picture across, and fades
# out over its outermost pixel so that its edge is smooth.
const ICON = [[RGBA{N0f8}(0.85, 0.29, 0.23, clamp(15side / 32 - hypot(x - (side + 1) / 2, y - (side + 1) / 2), 0, 1))
               for y in 1:side, x in 1:side] for side in (16, 32, 256)]

const FRUITS = (:apple, :pear, :plum)

# What the widgets on the left of the widgets page start with, and what its
# Reset button puts back.
const START = (; clicks = 0, checked = true, level = 3, amount = 0.5, fruit = :apple, name = "Type here",
               notes = "Tab moves between fields", color = RGBA{N0f8}(0.95, 0.55, 0.2, 0.8),
               opaque = RGBA{N0f8}(0.2, 0.55, 0.95, 1))

# What the text page starts with, to edit.
const ABOUT_TEXT = "Text to edit: Tab indents the selected lines, Enter keeps the indentation, and " *
                   "Ctrl+Z undoes. This note is text too, to select and copy, in a box as high as its rows."

const EDITED_TEXT = """
    # Text of many lines, to edit.
    function greet(names)
        for name in names
            println("Hello, ", name, "!")
        end
    end

    A line that is too long for the width is wrapped onto as many rows as it takes, between its words, and the number of the line stays beside the first of them.

    Select with the mouse or with Shift and the arrows. Tab indents the lines that are selected, and Ctrl+Z undoes.

    Emoji, in color when the system has a color emoji font: 😀 🎉 ❤️ 🇯🇵 👍🏽 👩‍💻
    """

# Where systems keep their color emoji font. Apple Color Emoji is not here: its
# images are in an 'sbix' table, which FrontPane does not read.
const EMOJI_FONTS = (
    "/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf",            # Debian, Ubuntu
    "/usr/share/fonts/noto/NotoColorEmoji.ttf",                     # Arch
    "/usr/share/fonts/google-noto-color-emoji-fonts/Noto-COLRv1.ttf",   # Fedora, since 2025
    "/usr/share/fonts/google-noto-color-emoji/NotoColorEmoji.ttf",  # Fedora, before
    joinpath(get(ENV, "WINDIR", raw"C:\Windows"), "Fonts", "seguiemj.ttf"),  # Windows: Segoe UI Emoji
)

"""
    emoji_font() -> Union{Font,Nothing}

The system's color emoji font, the first of `EMOJI_FONTS` there is, or
`nothing` when there is none.
"""
function emoji_font()
    for path in EMOJI_FONTS
        isfile(path) && return Font(path)
    end
    return nothing
end

# A text of `lines` lines for the text page to show: long enough that laying
# all of it out would be felt. Only what is in view is.
function long_text(lines::Int)
    io = IOBuffer()
    for line in 1:lines
        print(io, "Line ", line, " of ", lines, ':')
        for _ in 1:line % 6
            print(io, " the quick brown fox jumps over the lazy dog")
        end
        print(io, '\n')
    end
    return take!(io)
end

"""
    State

Everything that changes while the gallery runs, apart from the windows.
"""
Base.@kwdef mutable struct State
    page::Symbol = :widgets
    show_scene::Bool = true
    angle::Float64 = 0.0
    time::Float64 = 0.0
    # The widgets page.
    clicks::Int = START.clicks
    checked::Bool = START.checked
    level::Int = START.level
    amount::Float64 = START.amount
    fruit::Symbol = START.fruit
    name::String = START.name
    notes::String = START.notes
    color::RGBA{N0f8} = START.color         # as color pickers return colors: 8-bit sRGB, straight alpha
    opaque::RGBA{N0f8} = START.opaque
    widgets_enabled::Bool = true            # the widgets on the left can be used
    row_clicked::Int = 0
    list_offset::Float64 = 0
    font_size::Int = 14
    # The text page. A `TextArea` is a text with its caret, its scrolling and
    # its undo history: the application keeps one for each text.
    edited::TextArea = TextArea(EDITED_TEXT)
    shown::TextArea = TextArea(long_text(200_000))
    about::TextArea = TextArea(ABOUT_TEXT)
    overscroll::Bool = false                # the text to read is scrolled past its ends
    line_numbers::Bool = true
    wrap::Bool = true
    editable::Bool = true                   # the text to edit is enabled
    line_spacing::Float64 = 1.2
    text_changes::Int = 0                   # frames in which the user changed the text to edit
    text_edits::Int = 0                     # edits that were finished
    added_lines::Int = 0
    # The drawing page.
    radius::Float64 = 12.0
    text_size::Float64 = 28.0
    opacity::Float64 = 1.0
    # The input page.
    log::Vector{String} = String[]
    log_offset::Float64 = 0
    moves::Int = 0
    scrolled::Tuple{Float64,Float64} = (0.0, 0.0)
    typed::String = ""
    cursor::Cursor = Cursors.crosshair
    clipboard::String = "Copy me"
    # The drop page.
    drop_kind::Symbol = :none               # :paths, :text or :clipboard: what is listed
    drop_paths::Vector{String} = String[]
    drop_text::String = ""
    drop_on::String = ""                    # the name of the place it was dropped on
    drop_at::Tuple{Float64,Float64} = (NaN, NaN)
    drop_time::Float64 = -Inf               # `time` of the last drop, for its marker
    drops::Int = 0
    drop_field::String = "Drop text here too"
    drop_offset::Float64 = 0
    drag_status::String = ""                # where the drag is, from the drag events; "" for no drag
    drag_log::Vector{String} = String[]     # the drag and drop events, newest last
    # The files page.
    pick_kind::Symbol = :file               # what the file picker asks for: one of PICK_KINDS
    pick_title::String = ""                 # "" for the title that goes with what is asked for
    pick_folder::String = ""                # where it starts; "" for where the system's dialog was last
    pick_name::String = "gallery.txt"       # the name it starts with, when saving
    pick_filters::Bool = true               # offer the kinds of file in PICK_FILTERS
    opening::Bool = false                   # the file dialog of Ctrl+O is open
    picked::Vector{String} = String[]       # what was chosen last
    picked_offset::Float64 = 0
    # The window page.
    red::Float64 = 0.02
    green::Float64 = 0.02
    blue::Float64 = 0.04
    frames::Int = 0
    dropped::Int = 0
    frame_time::Float64 = 0.016
end

"""
    App(window)

The gallery running in `window`: the window, the scene behind it and the
[`State`](@ref). The scene, the checkerboard and the texture the cube is drawn
to belong to the window and are freed with it; the second window, while it is open, is closed with
[`close_other!`](@ref).
"""
mutable struct App
    const window::Window
    const scene::Scene                      # the cube
    const state::State
    const texture::PixelRect                # where the checkerboard is in the window's atlas
    const plasma::Matrix{RGBA{N0f8}}        # an image that is made anew every frame
    const view::GPUTexture                  # the cube, for the panel on the drawing page
    const view_depth::GPUTexture            # the depths of the pass that draws it
    const device_name::String
    other::Union{Nothing,Window}            # the second window, while it is open
end

function App(window::Window)
    # An image for the atlas: added once, drawn as often as wanted. Opaque
    # colors go in as they are (a translucent one would need its alpha
    # multiplied in; see `add_to_atlas!`).
    light, dark = RGBA{N0f8}(1, 1, 1, 1), RGBA{N0f8}(0.25, 0.45, 0.6, 1)
    checker = [(isodd(row ÷ 8 + column ÷ 8) ? light : dark) for row in 0:63, column in 0:63]
    texture = add_to_atlas!(window, checker)
    # The system's emoji, after the window's own font: a character is drawn
    # with the first font of the list that has it.
    emoji = emoji_font()
    emoji === nothing || (window.gui.font = Font(window.gui.font, emoji))
    # Vulkan's C API, with the handles the window exposes.
    properties = @vkout VkPhysicalDeviceProperties vkGetPhysicalDeviceProperties(window, window.physical_device)
    name = String(UInt8[c % UInt8 for c in properties.deviceName if c != 0])
    # A texture to draw the cube to. It is drawn in the interface smaller than
    # it is, which smooths the cube's edges, and it keeps its size when the
    # panel changes size: it is only stretched.
    view = GPUTexture(window, 512, 512)
    view_depth = GPUTexture(window, 512, 512; format = window.depth_format)
    return App(window, Scene(window), State(), texture,
               fill(RGBA{N0f8}(0, 0, 0, 1), 96, 96), view, view_depth, name, nothing)
end

"""
    main() -> 0

Run the gallery until its window is closed. `@main` makes this the entry point
of `julia -m Gallery`, which passes the command-line arguments and takes the
result as the exit code.
"""
function (@main)(arguments = String[])
    open_window(; title = "FrontPane gallery", size = (1000, 700), maximized = true, icon = ICON,
                background = RGB(0.02, 0.02, 0.04)) do window          # closed when this ends
        app = App(window)
        try
            while !should_close(window)
                step!(app)
                # A hidden window draws nothing, so nothing paces the loop: rest
                # until something happens, or 50 ms at most.
                window.visible || wait_events!(window, window.time + 50_000_000)
            end
        finally
            close_other!(app)
        end
    end
    return 0
end

# --- Layout. Widgets are placed in fractions of the window's width and height.

# Text does not shrink with the window, so a row is at least as high as a line of text.
row_height(window::Window) = max(0.05, text_box(window, ""; padding = window.gui.style.padding).height)

# A row split into a name on the left and the place for a control. Returns
# the place and the name, which the control is given too, for screen readers.
function named(window::Window, rows::Rows, name::String)
    label, control = cut_left(row!(rows), 0.13; gap = 0.01)
    label!(window, label, name)
    return control, name
end

"""
    layout(window) -> (; tabs, panel, left, right)

Where the parts every page shares go. Drawing uses this and so do the tests.
"""
function layout(window::Window)
    height = row_height(window)
    tabs = Rect(0.03, 0.03, 0.62, height)
    panel = Rect(0.03, 0.05 + height, 0.94, 0.92 - height)
    left, right = split_columns(inset(panel, 0.015, 0.02), 2; gap = 0.03)
    return (; tabs, panel, left, right)
end

# --- The pages. The first number of a widget's ID is its page.

# Whether a widget on the left of the widgets page is not as it started.
widgets_changed(state::State) =
    (state.clicks, state.checked, state.level, state.amount, state.fruit, state.name, state.notes, state.color,
     state.opaque) != values(START)

function reset_widgets!(state::State)
    (; clicks, checked, level, amount, fruit, name, notes, color, opaque) = START
    state.clicks, state.checked, state.level, state.amount = clicks, checked, level, amount
    state.fruit, state.name, state.notes, state.color, state.opaque = fruit, name, notes, color, opaque
    return
end

function widgets_page!(app::App, at)
    window, state = app.window, app.state
    rows = Rows(at.left, row_height(window); gap = 0.012)
    label!(window, row!(rows), "Every kind of widget. Tab and Shift+Tab move between them."; color = window.gui.style.dim_text)
    # Every widget the user can use takes `enabled`; given `false`, it is
    # grayed out and does nothing (see the checkbox on the right).
    enabled = state.widgets_enabled

    # A button as wide as its text, sized with `text_box`, and a label next to it.
    row = row!(rows)
    width = text_box(window, "Click me"; padding = window.gui.style.padding).width
    button, rest = cut_left(row, width; gap = 0.01)
    button!(window, ID(1, 1), button, "Click me"; enabled) && (state.clicks += 1)
    label!(window, rest, "clicked $(state.clicks) times")

    state.checked = checkbox!(window, ID(1, 2), row!(rows), "A checkbox", state.checked; enabled)[]
    # A slider shows its value, not what it is for: that is the label beside
    # it, and the `name` given to it for screen readers.
    place, name = named(window, rows, "Whole steps")
    state.level = slider!(window, ID(1, 3), place, state.level, 0:10; name, enabled)[]
    place, name = named(window, rows, "Any value")
    state.amount = slider!(window, ID(1, 4), place, state.amount, (0.0, 1.0);
                           format = value -> "$(round(Int, 100 * value)) %", name, enabled)[]
    place, name = named(window, rows, "One of")
    state.fruit = choice!(window, ID(1, 5), place, state.fruit, FRUITS; name, enabled)[]
    place, name = named(window, rows, "Text")
    state.name = text_field!(window, ID(1, 6), place, state.name; name, enabled)[]
    place, name = named(window, rows, "More text")
    state.notes = text_field!(window, ID(1, 7), place, state.notes; name, enabled)[]
    # A swatch that opens a color wheel in a popup, over everything else,
    # with a bar for alpha; and one for a color that stays opaque.
    place, name = named(window, rows, "Color")
    state.color = color_picker!(window, ID(1, 10), place, state.color; name, enabled)[]
    place, name = named(window, rows, "Opaque color")
    state.opaque = color_picker!(window, ID(1, 13), place, state.opaque; name, enabled, alpha = false)[]

    # The style is a property of the window and can be changed at any time.
    place, name = named(window, rows, "Font size")
    state.font_size = slider!(window, ID(1, 8), place, state.font_size, 10:22; name, enabled)[]
    window.gui.style.font_size = state.font_size

    place, _ = named(window, rows, "Read only")
    selectable_label!(window, ID(1, 9), place, "Select and copy me, but no editing")

    row = row!(rows)
    for (place, align) in zip(split_columns(row, 3; gap = 0.01), (:left, :center, :right))
        background!(window, place; color = window.gui.style.field)
        label!(window, place, string(align); align)
    end

    rows = Rows(at.right, row_height(window); gap = 0.012)
    state.widgets_enabled = checkbox!(window, ID(1, 11), row!(rows), "Enable the widgets on the left",
                                      state.widgets_enabled)[]
    # A button that can only be used when there is something for it to do.
    # Not enabled, it still tells `hovered` that the mouse is over it, to say why.
    row = row!(rows)
    width = text_box(window, "Reset"; padding = window.gui.style.padding).width
    button, rest = cut_left(row, width; gap = 0.01)
    changed = widgets_changed(state)
    button!(window, ID(1, 12), button, "Reset"; enabled = changed) && reset_widgets!(state)
    hint = changed ? "Puts the left side back" :
           hovered(window, ID(1, 12)) ? "Change something first" : "Nothing to reset yet"
    label!(window, rest, hint; color = changed ? window.gui.style.text : window.gui.style.dim_text)

    # A scroll area lays its content out in rows, as many as there are.
    label!(window, row!(rows), state.row_clicked == 0 ? "A list that scrolls. Drag the bar or use the wheel." :
                                                         "Row $(state.row_clicked) was clicked.")
    state.list_offset = scroll!(window, ID(1, 100), rows.area, state.list_offset; name = "Rows") do list
        for index in 1:40
            button!(window, ID(1, 100, index), row!(list), "Row $index") && (state.row_clicked = index)
        end
    end
    return
end

# A number from 0 to 1 as one of the 256 levels of a color channel.
byte(level::Real) = reinterpret(N0f8, round(UInt8, 255 * clamp(level, 0, 1)))

# The drawing functions work in pixels, with the origin at the top left.
function drawing_page!(app::App, at)
    window, state = app.window, app.state
    rows = Rows(at.left, row_height(window); gap = 0.012)
    label!(window, row!(rows), "Triangles, rectangles, text and images, placed in pixels."; color = window.gui.style.dim_text)
    place, name = named(window, rows, "Corners")
    state.radius = slider!(window, ID(2, 1), place, state.radius, (0.0, 40.0); name)[]
    place, name = named(window, rows, "Text size")
    state.text_size = slider!(window, ID(2, 2), place, state.text_size, (8.0, 72.0); name)[]
    place, name = named(window, rows, "Opacity")
    state.opacity = slider!(window, ID(2, 3), place, state.opacity, (0.0, 1.0); name)[]

    area = pixel_rect(window, rows.area)
    x, y, unit = area.x, area.y + 8, min(area.width / 4, area.height / 3)
    # A triangle with a color at each corner. Texture coordinates (0, 0) mean plain color.
    draw_tri!(window, Vertex(x, y + unit, 0, 0, colorant"red"),
              Vertex(x + unit / 2, y, 0, 0, colorant"lime"), Vertex(x + unit, y + unit, 0, 0, colorant"blue"))
    # Rectangles with rounded corners; colors may be translucent.
    draw_rect!(window, PixelRect(x + 1.2unit, y, unit, unit), RGBA(0.9, 0.6, 0.1, 1); radius = state.radius)
    draw_rect!(window, PixelRect(x + 1.6unit, y + 0.3unit, unit, unit), RGBA(0.2, 0.6, 0.9, 0.6); radius = state.radius)
    # The checkerboard from the atlas, tinted: two triangles with texture coordinates.
    t, tint = app.texture, RGBA(1, 0.8, 0.9, 1)
    left, top, right, bottom = x + 2.9unit, y, x + 3.9unit, y + unit
    a, b = Vertex(left, top, t.x, t.y, tint), Vertex(right, top, t.x + t.width, t.y, tint)
    c, d = Vertex(right, bottom, t.x + t.width, t.y + t.height, tint), Vertex(left, bottom, t.x, t.y + t.height, tint)
    draw_tri!(window, a, b, c)
    draw_tri!(window, a, c, d)

    # Text at any size, and its measured size as a box behind it.
    y += 1.5unit
    width, height = measure_text(window.gui.font, "Text AVATAR ∫∂x"; size = state.text_size)
    draw_rect!(window, PixelRect(x, y, width, height), RGBA(1, 1, 1, 0.12))
    draw_text!(window, "Text AVATAR ∫∂x", x, y; size = state.text_size, color = colorant"white")
    # Emoji keep their own colors: of the text's color they take only its opacity.
    draw_text!(window, "Emoji 😀🎉❤️🇯🇵👍🏽", x, y + height + 4; size = state.text_size,
               color = RGBA(1, 1, 1, state.opacity))

    # A color image made anew every frame, drawn pixel for pixel.
    rows = Rows(at.right, row_height(window); gap = 0.012)
    label!(window, row!(rows), "Images, clipping, and a 3D view in a texture.")
    area = pixel_rect(window, rows.area)
    plasma, time = app.plasma, state.time
    for column in axes(plasma, 2), row in axes(plasma, 1)
        value = sin(row / 9 + time) + sin(column / 7 - 1.3time) + sin((row + column) / 11 + 0.7time)
        plasma[row, column] = RGBA{N0f8}(byte(0.5 + 0.5sin(value)), byte(0.5 + 0.5sin(value + 2)),
                                         byte(0.5 + 0.5sin(value + 4)), byte(1))
    end
    draw_image!(window, plasma, area.x, area.y + 8; opacity = state.opacity)
    draw_image!(window, plasma, area.x + 110, area.y + 8; opacity = state.opacity / 2)

    # Clipping: stripes that only show through a rectangle that moves.
    stripes = PixelRect(area.x, area.y + 130, min(area.width, 360), 90)
    hole = PixelRect(stripes.x + (0.5 + 0.5sin(time)) * (stripes.width - 120), stripes.y + 10, 120, 70)
    draw_rect!(window, stripes, RGBA(1, 1, 1, 0.08))
    push_clip!(window, hole)
    for index in 0:17
        draw_rect!(window, PixelRect(stripes.x + 20index, stripes.y, 10, stripes.height), colorant"gold")
    end
    pop_clip!(window)

    # A panel with the cube in it: drawn to a texture with Vulkan (see
    # `step!`), and shown here in the order of the interface, so that it is
    # clipped and faded like the rest of it.
    top = stripes.y + stripes.height + 20
    side = min(area.width, area.y + area.height - top)
    if side > 32
        panel = PixelRect(area.x, top, side, side)
        draw_texture!(window, app.view, panel; opacity = state.opacity)
    end
    return
end

function input_page!(app::App, at)
    window, state = app.window, app.state
    rows = Rows(at.left, row_height(window); gap = 0.012)
    label!(window, row!(rows), "What the window reports. Type, click and scroll."; color = window.gui.style.dim_text)
    x, y = window.mouse
    label!(window, row!(rows), isnan(x) ? "Mouse: not over the window" :
                                          "Mouse: $(round(Int, x)), $(round(Int, y)) px   ($(state.moves) moves)")
    held = join((Symbol(button) for button in window.buttons), ", ")
    label!(window, row!(rows), "Held: " * (isempty(held) ? "nothing" : held))
    label!(window, row!(rows), "Scrolled: $(round(state.scrolled[1]; digits = 1)), $(round(state.scrolled[2]; digits = 1))")
    label!(window, row!(rows), "Typed: " * state.typed)
    label!(window, row!(rows), "Interface wants mouse: $(wants_mouse(window))   keyboard: $(wants_keyboard(window))")

    # The pointer shape, chosen here and shown over the pad below. Widgets pick
    # their own shape where the mouse is over them.
    state.cursor = choice!(window, ID(3, 1), row!(rows), state.cursor,
                           (Cursors.arrow, Cursors.text, Cursors.hand, Cursors.crosshair,
                            Cursors.resize_horizontal, Cursors.resize_vertical);
                           format = cursor -> cursor === Cursors.resize_horizontal ? "↔" :
                                              cursor === Cursors.resize_vertical ? "↕" : string(Symbol(cursor)),
                           name = "Pointer")[]
    pad = row!(rows)
    background!(window, pad; color = window.gui.style.field)
    label!(window, pad, "Move the mouse here to see the pointer"; align = :center)
    place = pixel_rect(window, pad)
    over_pad = place.x <= x < place.x + place.width && place.y <= y < place.y + place.height
    set_cursor!(window, over_pad ? state.cursor : Cursors.arrow)

    # The clipboard, shared with every other program.
    buttons, field = cut_right(row!(rows), 0.16; gap = 0.01)
    state.clipboard = text_field!(window, ID(3, 2), field, state.clipboard; name = "Clipboard")[]
    copy, paste = split_columns(buttons, 2; gap = 0.006)
    button!(window, ID(3, 3), copy, "Copy") && set_clipboard!(window, state.clipboard)
    button!(window, ID(3, 4), paste, "Paste") && (state.clipboard = get_clipboard(window))

    # The newest events, newest first, as many as fit.
    rows = Rows(at.right, row_height(window); gap = 0.0)
    label!(window, row!(rows), "Events (mouse moves are only counted)")
    state.log_offset = scroll!(window, ID(3, 100), rows.area, state.log_offset;
                               height = rows.height * 0.8, gap = 0, name = "Events") do list
        for text in Iterators.reverse(state.log)
            label!(window, row!(list), text)
        end
    end
    return
end

function text_page!(app::App, at)
    window, state = app.window, app.state
    style = window.gui.style
    height = row_height(window)
    gap = 0.012

    # Text to edit. What is typed goes into the `TextArea`; the result says
    # whether it changed in this frame, and when an edit is finished.
    rows = Rows(at.left, height; gap)
    # A note that can be selected and copied, in a box as high as its text,
    # whatever the width wraps it to: it has no scroll bar then.
    note = row!(rows, text_area_height(window, state.about, rows.area))
    selectable_text!(window, ID(7, 9), note, state.about)
    numbers, wrap, editable = split_columns(row!(rows), 3; gap = 0.01)
    state.line_numbers = checkbox!(window, ID(7, 1), numbers, "Line numbers", state.line_numbers)[]
    # Without wrapping, a line is one row, and the rows are scrolled sideways.
    state.wrap = checkbox!(window, ID(7, 6), wrap, "Wrap", state.wrap)[]
    # Not enabled, the text is grayed out and cannot be edited, but can still be selected and copied.
    state.editable = checkbox!(window, ID(7, 7), editable, "Editable", state.editable)[]
    # How high a row of text is belongs to the style, like the font size.
    place, name = named(window, rows, "Line spacing")
    state.line_spacing = slider!(window, ID(7, 5), place, state.line_spacing, (1.0, 2.0); name)[]
    style.line_spacing = state.line_spacing
    status, place = cut_bottom(rows.area, height; gap)
    result = text_area!(window, ID(7, 2), place, state.edited; line_numbers = state.line_numbers,
                        wrap = state.wrap, indent_with_tab = true, name = "Text to edit",
                        enabled = state.editable)
    result[] && (state.text_changes += 1)
    result.edit_done && (state.text_edits += 1)
    label!(window, status, "$(length(state.edited.bytes)) bytes   $(state.text_changes) changes   " *
                           "$(state.text_edits) edits done")

    # Text to read and copy, and to add to. It is megabytes long, and costs
    # no more than a page of it does.
    rows = Rows(at.right, height; gap)
    megabytes = round(length(state.shown.bytes) / 1e6; digits = 1)
    label!(window, row!(rows), "Text to read and copy: $megabytes MB."; color = style.dim_text)
    if button!(window, ID(7, 3), row!(rows), "Add a line at the end")
        state.added_lines += 1
        # While the end is in view, the view follows what is added.
        append_text!(state.shown, "Added line $(state.added_lines)\n")
    end
    # Scrolled past its ends, any row of it, the first and the last too, can
    # be brought to where the reader looks.
    state.overscroll = checkbox!(window, ID(7, 8), row!(rows), "Scroll past the ends", state.overscroll)[]
    selectable_text!(window, ID(7, 4), rows.area, state.shown; line_numbers = state.line_numbers,
                     wrap = state.wrap, overscroll = state.overscroll)
    return
end

# The places on the drop page that take drops: an ID, a name, and what each
# takes. The last is drawn inside the third, and after it, so it is on top.
const DROP_ZONES = ((ID(5, 1), "Files only", (text = false, paths = true)),
                    (ID(5, 2), "Text only", (text = true, paths = false)),
                    (ID(5, 3), "Files or text", (text = true, paths = true)),
                    (ID(5, 4), "Text, on top", (text = true, paths = false)))
const DROP_FIELD = ID(5, 5)

function drop_zone_name(id::ID)
    id == DROP_FIELD && return "the text field"
    for (zone, name, _) in DROP_ZONES
        zone == id && return name
    end
    return "nothing that takes it"
end

# A place to drop things on: highlighted while something it takes is over it.
function drop_zone!(app::App, place::Rect, (id, name, takes))
    window, state = app.window, app.state
    style = window.gui.style
    target = drop_target!(window, id, place; takes...)
    box = pixel_rect(window, place)
    draw_rect!(window, box, target.hovering ? style.accent : style.border; radius = 6)
    draw_rect!(window, inset(box, 2, 2), target.hovering ? style.hover : style.field; radius = 5)
    kinds = takes.text && takes.paths ? "files or text" : takes.paths ? "files" : "text, and files as their paths"
    label!(window, place, target.hovering ? "Let go to drop" : "$name: takes $kinds"; align = :center,
           color = target.hovering ? style.text : style.dim_text)
    for drop in target.drops
        state.drop_kind = drop.tag === EventTags.drop_paths ? :paths : :text
        state.drop_paths = copy(drop.paths)
        state.drop_text = drop.text
        state.drop_on, state.drop_at, state.drop_time = name, drop.position, state.time
        state.drops += 1
        state.drop_offset = 0
    end
    return target
end

# What is known about a dropped path, without failing on one that is odd.
function describe_path(path::String)
    kind = try
        isdir(path) ? "folder" : isfile(path) ? "file, $(filesize(path)) bytes" :
        ispath(path) ? "other" : "does not exist"
    catch
        "cannot be looked at"
    end
    return (isvalid(path) ? path : repr(path)) * "   ($kind)"
end

function drop_page!(app::App, at)
    window, state = app.window, app.state
    style = window.gui.style
    height = row_height(window)
    rows = Rows(at.left, height; gap = 0.012)
    label!(window, row!(rows), "Drag files or text here from other programs."; color = style.dim_text)
    label!(window, row!(rows), isempty(state.drag_status) ? "Nothing is being dragged over the window" :
                                                            state.drag_status)
    # The text field takes dropped text where it is let go, and files as their paths.
    place, name = named(window, rows, "Field")
    state.drop_field = text_field!(window, DROP_FIELD, place, state.drop_field; name)[]

    # The places to drop on, filling what is left; the last is inside the third.
    first, second, third = split_rows(rows.area, 3; gap = 0.015)
    drop_zone!(app, first, DROP_ZONES[1])
    drop_zone!(app, second, DROP_ZONES[2])
    drop_zone!(app, third, DROP_ZONES[3])
    corner, _ = cut_right(third, third.width * 0.4)
    corner, _ = cut_bottom(corner, third.height * 0.42)
    drop_zone!(app, inset(corner, 0.01, 0.012), DROP_ZONES[4])

    # Where the last drop landed, for a moment.
    x, y = state.drop_at
    if state.time - state.drop_time < 1.5 && !isnan(x)
        arm, thick = 10 * window.scale, max(1.0, 2 * window.scale)
        draw_rect!(window, PixelRect(x - arm, y - thick / 2, 2arm, thick), style.text)
        draw_rect!(window, PixelRect(x - thick / 2, y - arm, thick, 2arm), style.text)
    end

    # What was dropped, and the clipboard's files.
    rows = Rows(at.right, height; gap = 0.012)
    label!(window, row!(rows), state.drop_kind === :none ? "Nothing has been dropped yet" :
        state.drop_kind === :clipboard ? "The files on the clipboard: $(length(state.drop_paths))" :
        "Drop $(state.drops): $(state.drop_kind === :paths ? "$(length(state.drop_paths)) paths" : "text") " *
        "on $(state.drop_on) at $(round(Int, x)), $(round(Int, y)) px")
    copy, paste, clear = split_columns(row!(rows), 3; gap = 0.006)
    button!(window, ID(5, 10), copy, "Copy files") && !isempty(state.drop_paths) &&
        set_clipboard_paths!(window, state.drop_paths)
    if button!(window, ID(5, 11), paste, "Paste files")
        state.drop_kind, state.drop_paths, state.drop_text = :clipboard, get_clipboard_paths(window), ""
        state.drop_offset = 0
    end
    if button!(window, ID(5, 12), clear, "Clear")
        state.drop_kind, state.drop_paths, state.drop_text = :none, String[], ""
        empty!(state.drag_log)
    end

    # The drag and drop events, newest first, below what was dropped.
    log_area, list_area = cut_bottom(rows.area, rows.area.height * 0.35; gap = 0.012)
    lines = state.drop_kind === :text ? split(state.drop_text, '\n') :
            (describe_path(path) for path in state.drop_paths)
    state.drop_offset = scroll!(window, ID(5, 100), list_area, state.drop_offset;
                                height = height * 0.8, gap = 0, name = "Dropped") do list
        state.drop_kind === :text && isempty(state.drop_text) && label!(window, row!(list), "(empty text)")
        for line in lines
            label!(window, row!(list), String(line))
        end
    end
    log = Rows(log_area, height * 0.8)
    label!(window, row!(log), "Drag and drop events"; color = style.dim_text)
    for line in Iterators.reverse(state.drag_log)
        log.area.height < log.height && break
        label!(window, row!(log), line)
    end
    return
end

# What the files page can ask for, and the kinds of file it can offer to show.
const PICK_KINDS = (:file, :files, :folder, :save)
const PICK_FILTERS = ["Text" => ["*.txt", "*.md", "*.toml"], "Images" => ["*.png", "*.jpg", "*.jpeg"],
                      "All files" => ["*"]]
const FILE_PICKER = ID(6, 10)           # the button
const SHORTCUT_DIALOG = ID(6, 11)       # the file dialog that Ctrl+O opens
const OPEN_SHORTCUT = Sys.isapple() ? "Cmd+O" : "Ctrl+O"
# What is said under the button, made here, once: `juliac --trim` fails on
# the `string` call that makes them from `OPEN_SHORTCUT` in a frame.
const SHORTCUT_HINT_SAVING = "$OPEN_SHORTCUT opens one file, whatever is above."
const SHORTCUT_HINT = "Or drop files on it. $OPEN_SHORTCUT opens one file."

pick_kind_name(kind::Symbol) = kind === :file ? "File" : kind === :files ? "Files" :
                               kind === :folder ? "Folder" : "Save"

function files_page!(app::App, at)
    window, state = app.window, app.state
    style = window.gui.style
    height = row_height(window)
    rows = Rows(at.left, height; gap = 0.012)
    label!(window, row!(rows), "Ask for files, as an Open or Save command would."; color = style.dim_text)
    place, name = named(window, rows, "Ask for")
    state.pick_kind = choice!(window, ID(6, 1), place, state.pick_kind, PICK_KINDS;
                              format = pick_kind_name, name)[]
    place, name = named(window, rows, "Title")
    state.pick_title = text_field!(window, ID(6, 2), place, state.pick_title; name)[]
    place, name = named(window, rows, "Start in")
    state.pick_folder = text_field!(window, ID(6, 3), place, state.pick_folder; name)[]
    place, name = named(window, rows, "Name")
    state.pick_name = text_field!(window, ID(6, 4), place, state.pick_name; name)[]
    state.pick_filters = checkbox!(window, ID(6, 5), row!(rows), "Offer kinds of file: text, images, all",
                                   state.pick_filters)[]
    # The button opens a file dialog for what is asked for above, and keeps
    # it open until it is answered: a panel over the window, and the system's
    # file dialog beside it. What it asks for is taken when it opens. Files
    # dropped on the button are chosen without one, unless it is for saving.
    kind = state.pick_kind
    picked = file_picker!(window, FILE_PICKER, row!(rows), kind === :save ? "Save…" : "Open…", state.picked;
                          save = kind === :save, folders = kind === :folder, multiple = kind === :files,
                          title = state.pick_title, folder = state.pick_folder, name = state.pick_name,
                          filters = state.pick_filters ? PICK_FILTERS : empty(PICK_FILTERS))
    if picked.edit_done
        state.picked, state.picked_offset = picked[], 0.0
    end
    label!(window, row!(rows), kind === :save ? SHORTCUT_HINT_SAVING : SHORTCUT_HINT; color = style.dim_text)
    label!(window, row!(rows), "Then drop files on the panel, type a path,"; color = style.dim_text)
    label!(window, row!(rows), "or answer in the system's file dialog."; color = style.dim_text)
    label!(window, row!(rows), "The cube keeps turning: nothing waits."; color = style.dim_text)

    # Ctrl+O asks for one file to open, with no button: the file dialog is
    # open for as long as it is called. Not with the button's: one is open
    # at a time.
    shortcut_pressed(window, Buttons.key_o; command = true) && !picked.in_edit && (state.opening = true)
    if state.opening
        answer = open_file_dialog!(window, SHORTCUT_DIALOG)
        if answer.chosen
            state.picked, state.picked_offset = answer.paths, 0.0
        end
        state.opening = answer.open
    end

    # What was chosen last.
    rows = Rows(at.right, height; gap = 0.012)
    label!(window, row!(rows), picked.in_edit || state.opening ? "A file dialog is open" :
                               isempty(state.picked) ? "Nothing chosen yet" : "Chosen: $(length(state.picked))")
    state.picked_offset = scroll!(window, ID(6, 100), rows.area, state.picked_offset;
                                  height = height * 0.8, gap = 0, name = "Chosen") do list
        for path in state.picked
            label!(window, row!(list), describe_path(path))
        end
    end
    return
end

function window_page!(app::App, at)
    window, state = app.window, app.state
    rows = Rows(at.left, row_height(window); gap = 0.012)
    label!(window, row!(rows), "The window itself. Resize it, minimize it."; color = window.gui.style.dim_text)
    label!(window, row!(rows), "Size: $(window.size[1]) × $(window.size[2]) px   scale: $(window.scale)")
    label!(window, row!(rows), "Frames: $(state.frames)   dropped: $(state.dropped)   " *
                               "$(round(Int, 1 / max(state.frame_time, 1e-4))) per second")
    label!(window, row!(rows), "Graphics device: " * app.device_name)
    label!(window, row!(rows), "Visible: $(window.visible)")

    # The background color can be assigned at any time.
    place, name = named(window, rows, "Red")
    state.red = slider!(window, ID(4, 1), place, state.red, (0.0, 1.0); name)[]
    place, name = named(window, rows, "Green")
    state.green = slider!(window, ID(4, 2), place, state.green, (0.0, 1.0); name)[]
    place, name = named(window, rows, "Blue")
    state.blue = slider!(window, ID(4, 3), place, state.blue, (0.0, 1.0); name)[]
    window.background = RGBA{Float32}(state.red, state.green, state.blue, 1)
    state.show_scene = checkbox!(window, ID(4, 4), row!(rows), "Draw the 3D scene behind", state.show_scene)[]

    # More than one window can be open; each has its own events and frames.
    first, second = split_columns(row!(rows), 2; gap = 0.01)
    if app.other === nothing
        button!(window, ID(4, 5), first, "Open a second window") &&
            (app.other = open_window(; title = "A second window", size = (360, 200)))
    else
        button!(window, ID(4, 6), first, "Close the second window") && close_other!(app)
    end
    button!(window, ID(4, 7), second, "Quit") && should_close!(window, true)
    return
end

"Close the second window, if it is open."
function close_other!(app::App)
    other = app.other
    other === nothing || close(other)
    app.other = nothing
    return
end

# One frame of the second window, which has an interface of its own.
function step_other!(app::App)
    other = app.other
    other === nothing && return
    poll_events!(other)                     # to see whether it was asked to close
    if should_close(other)
        close_other!(app)
        return
    end
    begin_drawing!(other)
    area = inset(Rect(0, 0, 1, 1), 0.06, 0.1)
    top, bottom = split_rows(area, 2; gap = 0.1)
    label!(other, top, "Frame $(app.state.frames) of the main window"; align = :center)
    closing = button!(other, ID(9, 1), bottom, "Close me")
    end_drawing!(other)
    closing && close_other!(app)
    return
end

# --- The application.

# Go through the frame's events, which `begin_drawing!` took in, for the input
# page. An application that only wants the input the interface leaves calls
# `pressed`, `scrolled` and `dragged` instead, as `step!` does for Escape.
function handle_events!(app::App)
    window, state = app.window, app.state
    for event in window.frame_events
        if event.tag === EventTags.motion
            state.moves += 1
            continue
        end
        push!(state.log, sprint(show, event))
        length(state.log) > 200 && popfirst!(state.log)
        if event.tag in (EventTags.drag, EventTags.drag_end, EventTags.drop_text, EventTags.drop_paths)
            # For the drop page. A drag event says where the drag is and what
            # would take it, until another says it is over.
            if event.tag === EventTags.drag
                x, y = event.position
                state.drag_status =
                    "Dragging at $(round(Int, x)), $(round(Int, y)) px, over $(drop_zone_name(event.target))"
                line = "drag over $(drop_zone_name(event.target))"
            elseif event.tag === EventTags.drag_end
                state.drag_status = ""
                line = "drag over"
            else
                what = event.tag === EventTags.drop_text ? "text, $(length(event.text)) characters" :
                                                           "$(length(event.paths)) paths"
                line = "drop of $what on $(drop_zone_name(event.target))"
            end
            # Moving within one place is not worth another line.
            isempty(state.drag_log) || last(state.drag_log) != line ? push!(state.drag_log, line) : nothing
            length(state.drag_log) > 50 && popfirst!(state.drag_log)
        elseif event.tag === EventTags.scroll
            state.scrolled = state.scrolled .+ event.scroll
        elseif event.tag === EventTags.text
            # Text that no text field is taking.
            wants_keyboard(window) || (state.typed = last(state.typed * event.text, 24))
        end
    end
    return
end

"""
    step!(app) -> Bool

Do one frame: take in the input, advance by the time since the last frame and
draw. Returns `false` if the frame was dropped.
"""
function step!(app::App)
    window, state = app.window, app.state
    begin_drawing!(window)              # takes in the input, and sets `window.dt`, in nanoseconds
    handle_events!(app)
    # Escape quits, unless it is for the interface: leaving a text field, or
    # canceling a file dialog, which have the keyboard.
    pressed(window, Buttons.key_escape) && should_close!(window, true)
    elapsed = window.dt / 1e9
    state.time += elapsed
    state.angle += 0.6 * elapsed
    state.frame_time = 0.9 * state.frame_time + 0.1 * elapsed

    at = layout(window)
    state.page = choice!(window, ID(0, 1), at.tabs, state.page, PAGES;
                         format = page -> uppercasefirst(string(page)), name = "Page")[]
    background!(window, at.panel)
    page = state.page
    page === :widgets ? widgets_page!(app, at) :
    page === :text ? text_page!(app, at) :
    page === :drawing ? drawing_page!(app, at) :
    page === :input ? input_page!(app, at) :
    page === :drop ? drop_page!(app, at) :
    page === :files ? files_page!(app, at) : window_page!(app, at)

    # The frame: the cube, and the interface over it. On the drawing page the
    # cube is also drawn to a texture first, which the interface shows in a panel.
    commands = begin_commands!(window)
    shown = commands !== nothing           # dropped: the window is hidden, or was just resized
    if commands !== nothing
        if page === :drawing
            begin_pass!(commands, app.view; depth = app.view_depth, background = RGB(0.1, 0.1, 0.16))
            draw_scene(app.scene, app.view.width, app.view.height, commands.command_buffer, state.angle)
            end_pass!(commands)
        end
        begin_pass!(commands)
        state.show_scene &&
            draw_scene(app.scene, window.size..., commands.command_buffer, state.angle)
        draw_gui!(commands)
        submit_commands!(commands)
    end
    state.frames += 1
    shown || (state.dropped += 1)
    step_other!(app)
    return shown
end

# Compile `main` while the package precompiles, so the first frame does not
# wait for the compiler. Nothing is run.
precompile(main, (Vector{String},))

end # module Gallery
