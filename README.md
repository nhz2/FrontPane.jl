# FrontPane

> [!NOTE]
> This package was vibe coded with [Claude Code](https://claude.com/claude-code).
>
> It has not been released yet, so the API may still change a lot.

A small hardware and platform layer for Julia desktop applications that put a
2D user interface on top of their own Vulkan 3D scene.

It does four things, and tries to do them well:

- **Opens a window with Vulkan ready to use**, or a headless, software-rendered
  one for tests and precompilation.
- **Draws textured, colored, clipped triangles** — the primitive an
  immediate-mode GUI is built from — over whatever the application renders.
- **Draws text** with any TrueType or OpenType font; a default one is included.
- **Delivers input events** without the application ever having to care which
  thread it is on.

Widgets built on these (buttons, sliders, text fields) are part of the
package, with their state owned by the window.

```julia
using FrontPane, Colors

function main()
    open_window(title = "Hello", size = (800, 600)) do window    # closed when this ends
        while !should_close(window)               # true once the user closes the window
            wait_events!(window)                  # sleep until something happens
            begin_drawing!(window)                # takes in the input, fixes window.size
            pressed(window, Buttons.key_escape) && should_close!(window, true)
            width, height = window.size
            top = Buttons.mouse_left in window.buttons ? colorant"white" : colorant"red"
            draw_tri!(window,
                Vertex(width / 2, 0, 0, 0, top),
                Vertex(width, height, 0, 0, colorant"green"),
                Vertex(0, height, 0, 0, colorant"blue"))
            end_drawing!(window)
        end
    end
end

main()
```

## Drawing

Everything between `begin_drawing!(window)` and `end_drawing!(window)` is one
frame. Calling `begin_drawing!` again discards an unfinished frame. An
application that also draws with Vulkan ends the frame differently; see
[Your 3D scene](#your-3d-scene).

| | |
|---|---|
| `begin_drawing!(window)` | Start a frame. |
| `append_texture!(window, image)` | Add a grayscale image to the window's texture; returns the `PixelRect` of texels it occupies. |
| `draw_image!(window, image, x, y)` | Draw a color image. |
| `draw_texture!(window, texture, rect; crop)` | Draw a `GPUTexture` or a `RenderTexture`. |
| `draw_rect!(window, rect, color; radius)` | A filled rectangle with rounded corners. |
| `push_clip!(window, PixelRect(x, y, w, h))` / `pop_clip!(window)` | Nested clip rectangles. |
| `draw_tri!(window, a, b, c)` | A triangle of `Vertex(x, y, u, v, color)`. Also accepts a vector of vertices. |
| `end_drawing!(window)` | Hand the frame to the GPU and wait for it to be drawn or displayed. Returns `false` if it was dropped (minimized, or resized mid-frame). |

Positions are pixels from the top-left corner, and rectangles are
`PixelRect(x, y, width, height)`, `(x, y)` their top-left corner. Colors are any `Colors.jl` color
and are blended in linear light. For shapes in a plain color, use texture
coordinates `(0, 0)`.

A window has a grayscale atlas that it manages itself, whose value
scales the opacity of the vertex color. Text is drawn from it, and
`append_texture!(window, image)` adds an image of your own (icons, your own glyphs), indexed `image[row, column]`. It returns the rectangle
of texels the image occupies, which is what you use for texture coordinates.
Add an image once and keep its rectangle; everything in the atlas can be drawn
in the same frame.

`draw_image!(window, image, x, y)` is for color pictures: a matrix of any
`Colors.jl` colors, drawn one element per pixel with its top-left corner at
`(x, y)`, blended by its alpha channel, in order with everything else. The
image is copied when the call is made and the copy is kept only for that
frame, so nothing accumulates: call it in every frame that should show the
picture. That suits pictures that change, such as a camera image or a plot
rendered elsewhere.

## Text

```julia
begin_drawing!(window)
scale = window.scale
width, height = draw_text!(window, "Hello, world\nαβγ ∫∂x ≤ ∞", 20scale, 20scale;
                           size = 18scale, color = colorant"white")
end_drawing!(window)
```

| | |
|---|---|
| `draw_text!(window, text, x, y; size, color, font)` | Draw text with its top-left corner at `(x, y)`. Returns its `(width, height)`. |
| `measure_text(font, text; size)` | The same `(width, height)` without drawing, and without a window. |
| `measure_ink(font, text; size)` | The `PixelRect` the glyphs actually cover, relative to where the text is drawn. |
| `font_metrics(font, size)` | `ascent`, `descent` and `line_height` in pixels. |
| `JULIAMONO` | JuliaMono, a monospaced font that also covers Greek, Cyrillic and many math symbols. |
| `DEJAVU_SANS` | DejaVu Sans, a proportional font with the same coverage, also bundled. |
| `Font(path; index = 0)` | Any TrueType or OpenType file, or a face of a collection (`.ttc`). |
| `Font(fonts...)` | Fonts combined: each character is drawn with the first face that has it. |
| `clear_atlas!(window)` | Empty the window's atlas of glyphs, which otherwise only grows. |

Every window has a default font, `window.gui.font`, chosen with
`open_window(font = ...)` and assignable afterwards. A `Font` is plain data:
the font files' bytes and the tables layout needs, read once. It needs no
closing and can be shared between windows and tasks. To cover characters a
font lacks, combine it with others:

```julia
font = Font(Font("Inter.ttf"), Font("NotoSansCJK.ttc"; index = 2), JULIAMONO)
```

Glyphs are rasterized by FreeType as coverage bitmaps at exactly the pixel size
they are drawn at, the first time they are needed, and kept in the window's
glyph atlas. Text is therefore sharp at every size. Glyphs sit on whole pixels
and a string is the same pixels wherever it is drawn. Sizes are in pixels;
multiply by `window.scale` for text that should look the same size on every
display.

Text is drawn and measured one line at a time; splitting text into lines,
and wrapping it, is left to the caller (`text_area!` and `selectable_text!`
do both for their text). The text is a `String`, or a `StringView` from
StringViews.jl, for a line that is part of a longer text, without a copy of
it. Layout is deliberately simple:
characters go left to right using the faces' advances and kerning, combining
marks go where the fonts' `GPOS` tables attach them (kerning and mark
positions agree with HarfBuzz's), line breaks are drawn as spaces, a tab
moves to the next stop (every four spaces), and other control characters are
invisible. There is no shaping (substituting glyphs), so ligatures,
right-to-left text and scripts that need contextual forms are not handled.
The default font comes from a package artifact, straight
from JuliaMono's release archive. It is read when the package is
precompiled and stored with the compiled code, so nothing looks for the
file when a program runs.

## Events

An application that draws frames usually needs none of this section:
`begin_drawing!` takes in what has arrived, the widgets react to it, and
`pressed(window, key)`, `scrolled(window)` and `dragged(window)` give the
application the rest (see "Sharing input with a 3D view" below).
`begin_drawing!` polls, and moves everything in `window.events` to
`window.frame_events`, the events of the frame, leaving the queue empty. The
widgets read `window.frame_events`, so do not empty the queue yourself in an
application with widgets: go through `window.frame_events` instead.

`poll_events!(window)` appends whatever has arrived to `window.events` and
returns. `wait_events!(window, deadline)` does the same but first waits, as a
normal yielding Julia wait, until there is an event or the window's clock (see
below) reaches `deadline`. `sleep_until(window, deadline)` waits for the clock
whatever happens, and leaves what arrives for the next poll. Both return at
once when `should_close(window)` is true. Nothing else touches
`window.events` but `begin_drawing!`, so it needs no lock: read it and remove
from it as you like.

Every event is the same concrete `Event` type with a `tag`, an `EventTag`:

- `EventTags.button` — a key or mouse button changed, or a held key repeated
  (`event.repeat`). `event.button` says which
  (`Buttons.key_a`, `Buttons.key_left_shift`, `Buttons.mouse_left`, ...; see
  `instances(Button)`), `event.pressed` says which way, and `event.buttons`
  is the set of everything held down after the change.
- `EventTags.text` — the user entered `event.text`, a `String`. This is what a
  text field should insert: it accounts for the keyboard layout, Shift, dead
  keys and input methods, which button events cannot.
- `EventTags.motion` — the mouse moved: to `event.mouse`, or, while it is
  locked, by `event.locked_motion` (see "Locking the mouse" below).
- `EventTags.scroll` — the wheel or touchpad scrolled by `event.scroll`, an
  `(x, y)` amount. One wheel notch is 1.0; touchpads send small fractions.
  These are amounts, so add them up.
- `EventTags.resize` — the size or scale changed; draw again. A new window starts with
  one of these queued, so an event-driven loop draws its first frame at once.
- `EventTags.close` — the user asked to close the window. `should_close(window)` turns
  true at the same moment, so most loops can test that and ignore the event.
- `EventTags.visibility` — the window can no longer be seen at all, typically
  because it was minimized, or can be seen again; `window.visible` says which.
  Frames are not drawn while it is `false`: `end_drawing!` returns `false`
  at once. A loop that animates can wait for events instead of spinning:

  ```julia
  window.visible || wait_events!(window)
  ```
- `EventTags.focus` — the window got the keyboard or lost it; `window.focused`
  says which.
- `EventTags.composition` — an input method is composing `event.text`, which
  is not entered yet; empty when the composing ends. On Wayland the
  application shows this at the caret itself (`text_field!` does); other
  systems show it in a window of their own and do not send these.
- `EventTags.drag`, `EventTags.drag_end`, `EventTags.drop_text`,
  `EventTags.drop_paths` — something is being dragged over the window from
  another program, or was dropped on it: see [Drag and drop](#drag-and-drop).
- `EventTags.file_dialog` — the user answered the system's file dialog that a
  file dialog had open, with `event.paths`, or closed it, with none: see
  [Choosing files](#choosing-files).

Every event also carries `event.mouse`, the `(x, y)` of the mouse in pixels
after that event, so a button press says where it happened. Both are `NaN`
while the mouse is not over the window, which makes hit tests fail on their
own.

For code that only needs the current state, `window.buttons` and
`window.mouse` hold the held buttons and `(x, y)`, and `window.visible`
whether the window can be seen, as of the newest event that
has been polled.

`feed_button!(window, Buttons.key_a, true)`, `feed_text!(window, "a")`,
`feed_composition!(window, "にほ")`,
`feed_mouse_position!(window, x, y)`, `feed_scroll!(window, dx, dy)`,
`feed_close!(window)`, `feed_visible!(window, false)`, `feed_focus!(window, false)`
and `feed_locked_motion!(window, dx, dy)` inject events from any thread, which
is how tests drive a headless window.

**Locking the mouse.** A first-person camera needs how far the mouse moved,
not where the pointer is, which stops at the edge of the screen.
`lock_mouse!(window, true)` hides the pointer and keeps it in place, and from
the next events taken in, motion events carry an amount, `event.locked_motion`,
instead of a position. `locked_motion(window)` adds up a frame's amounts:

```julia
begin_drawing!(window)
pressed(window, Buttons.key_e) && lock_mouse!(window, !window.mouse_locked)
dx, dy = locked_motion(window)
yaw += 0.003dx
```

`lock_mouse!(window, false)` lets go, and the pointer is back where it was
locked, which is where `window.mouse` says it is. The lock is a setting, not a
state to look after: when another window takes the keyboard, the mouse is let
go, and when this one gets it back, it is locked again; the click that brings
it back is not reported. While locked, the widgets take no input, neither the
mouse nor the keyboard, so every key and button is the application's.
Amounts are without the system's acceleration, except on macOS. On Wayland
this needs a compositor with the pointer-constraints and relative-pointer
protocols, as the common ones have.

## Time

Every window has a clock: nanoseconds since it was opened, as an `Int64`.
Every time in FrontPane is on it, and in nanoseconds:

| | |
|---|---|
| `window.time` | The clock when the frame began; set by `begin_drawing!`. |
| `window.dt` | Since the previous frame began. `window.dt / 1e9` is in seconds. |
| `event.time` | When the event arrived. |
| `wait_events!(window, deadline)`, `sleep_until(window, deadline)` | Wait until the clock reaches `deadline`. |
| `window.gui.double_click_time` | How close two clicks must be to make a double click: the user's setting, from the OS. |

```julia
begin_drawing!(window)
angle += speed * window.dt / 1e9                       # animate in seconds
...
sleep_until(window, window.time + 16_666_667)          # at most 60 frames a second
wait_events!(window, window.time + 1_000_000_000)      # then input, or a second
```

An on-screen window's clock is real time. A headless window's clock stands
still until `feed_time!(window, nanoseconds)` moves it, so tests decide
exactly when everything happens, waits included:

```julia
waiting = @async wait_events!(window, 1_000_000_000)
feed_time!(window, 999_999_999)         # still waiting
feed_time!(window, 1)                   # the deadline: it returns
```

## Widgets

Widgets are functions that are called every frame. Each is given an identity
and the rectangle it occupies, draws itself, reacts to the input of that frame,
and returns what the user did. There is nothing to create or destroy, and the
values stay in your own variables.

Widget rectangles are **relative to the window**: a `Rect` has `x` and `width`
in fractions of the window's width, `y` and `height` in fractions of its
height. An interface laid out this way keeps its arrangement when the window is
resized. `Rect` and `PixelRect` are different types, so one cannot be given
where the other is meant by mistake: widgets take only a `Rect`, and the
drawing functions only a `PixelRect`.

```julia
const CONTROLS = 1                           # first number of these widgets' IDs

begin_drawing!(window)
area = Rect(0.02, 0.02, 0.35, 0.22)          # top-left corner, 35% wide, 22% high
background!(window, area)                    # a surface for the widgets to sit on
area = inset(area, 0.01, 0.015)

row, area = cut_top(area, 0.05; gap = 0.012) # take a row off the top
name, control = cut_left(row, 0.1; gap = 0.01)
label!(window, name, "Speed")
speed = slider!(window, ID(CONTROLS, 1), control, speed, 0:0.25:4; name = "Speed")[]

row, area = cut_top(area, 0.05; gap = 0.012)
paused = checkbox!(window, ID(CONTROLS, 2), row, "Paused", paused)[]

row, area = cut_top(area, 0.05; gap = 0.012)
button!(window, ID(CONTROLS, 3), row, "Reset") && reset!(camera)
end_drawing!(window)
```

| | |
|---|---|
| `label!(window, rect, text; align)` | Text in a rectangle. |
| `selectable_label!(window, id, rect, text; align)` | Text like a label's that can be selected and copied, but not changed. |
| `button!(window, id, rect, label)` | `true` in the frame it is clicked. |
| `checkbox!(window, id, rect, label, checked)` | On or off. |
| `slider!(window, id, rect, value, range; name)` | `range` is a range (the result is one of its elements) or `(low, high)`. |
| `choice!(window, id, rect, value, options; name)` | One of a few options, all visible. |
| `text_field!(window, id, rect, text; name)` | One line of editable text, with selection and the clipboard. |
| `text_area!(window, id, rect, area; line_numbers, wrap, indent_with_tab, name)` | Text of many lines to edit: wrapped to the width, or scrolled sideways, with undo and, if wanted, line numbers. `area` is a `TextArea`, which the application keeps. See [Text of many lines](#text-of-many-lines). |
| `selectable_text!(window, id, rect, area; line_numbers, wrap)` | The same without the editing: a log or a file to read, select and copy. |
| `color_picker!(window, id, rect, color; name)` | A swatch that opens a popup with a color wheel (a ring of hues around a saturation/value square) and a hex field. |
| `file_picker!(window, id, rect, label, paths; save, folders, multiple, ...)` | A button that asks for files: a panel over the window to drop them on or type a path into, and the system's file dialog beside it. Files can be dropped on the button too, unless it is for saving. See [Choosing files](#choosing-files). |
| `push_overlay!(window)` / `pop_overlay!(window)` | What is drawn between them goes over the rest of the frame, for the eye and the mouse: for popups, menus and tooltips. Overlays nest. |
| `background!(window, rect)` | A rounded surface behind a group of widgets; the mouse on it belongs to the interface. |
| `scroll!(window, id, area, offset) do rows ... end` | Content of any height, laid out in `rows`, with a bar to drag and the wheel to scroll it. Returns the new offset. `begin_scroll!` / `end_scroll!` do the same without a function. |

**Name what has no label.** A button or checkbox shows what it is for, but a
slider shows its value, not "Speed". Widgets like it take a `name`, which says
what the `label!` beside them says to the eye. It is for screen readers, which
FrontPane does not support yet; naming widgets now makes an interface ready
for when it does.

**Layout is yours.** Nothing is placed automatically; these only compute
rectangles, of either kind, and give back the kind they were given:
`inset(rect, amount)`, `cut_top` / `cut_bottom` / `cut_left` /
`cut_right(rect, size; gap)`, which return the piece and the rest,
`split_columns` / `split_rows(rect, count; gap)`, and `Rows(area, height; gap)`,
from which `row!(rows)` hands out rows from the top.

**Except in a scroll area.** Content that can be any height is not worth
planning: a scroll area hands out rows, as many as you take, and works out
from them how high its content is. The offset is yours to keep, like a
slider's value:

```julia
state.offset = scroll!(window, ID(LIST), area, state.offset; name = "Files") do rows
    for (i, file) in enumerate(files)
        button!(window, ID(LIST, i), row!(rows), file)
    end
    name, control = cut_left(row!(rows), 0.1; gap = 0.01)  # a row splits like any rectangle
end
```

The wheel over the area scrolls it, the bar can be dragged, and Tab to a
widget out of view scrolls it into view. `row!(rows, height)` takes a row of
another height, for anything you draw yourself.

**Text keeps its size.** Rectangles follow the window, but text is always
`style.font_size` (times `window.scale`), so that it stays readable. In a small
window a rectangle can become too small for its text, which is then cut off.
`text_box(window, text; padding = 0)` returns the room a text needs as a
`Rect` at `(0, 0)`, in the same relative units, so that a rectangle can be made
to fit, and `ink_box(window, text)` the part its glyphs actually cover:

```julia
padding = window.gui.style.padding                         # what buttons leave around text
row_height = max(0.05, text_box(window, ""; padding).height)   # never lower than a line of text
label = text_box(window, "Reset view"; padding)            # a button the size of its label
```

**Pixels when you want them.** `relative_rect(window, rect)` converts a
`PixelRect` to a `Rect`, for a widget with a fixed size (multiply by
`window.scale` for the same physical size on every display), and
`pixel_rect(window, rect)` goes the other way, for drawing something with
`draw_rect!`, `draw_text!` or `push_clip!` exactly where a widget is:

```julia
s = window.scale
button!(window, ID(TOOLS, 1), relative_rect(window, PixelRect(16s, 16s, 120s, 28s)), "Reset")
draw_rect!(window, inset(pixel_rect(window, area), -2), colorant"gold")   # a frame around `area`
```

**Identity is yours too.** A widget is a function call, so something must say
that the slider in this frame is the one that was being dragged in the last.
That is its `ID`: four integers of your choosing, for example a number for the
group, one for the widget, and two left for loop indices. Two widgets in one
frame may not share an `ID`.

**What widgets return.** A button returns `true` in the frame it is
clicked. The widgets with a value, from the checkbox to the color picker,
return a `WidgetResult`: `result[]` is the new value, and two fields say how
the user is changing it. `in_edit` is `true` while the user is in the middle
of a change that takes several frames: holding a slider, typing in a text
field that has focus, choosing in a color picker's open popup. `edit_done`
is `true` in the frame such an edit ends, if it changed the value: a slider
let go after being moved, a text field left after typing, a popup closed
after choosing. A change made in one step, such as a click on a checkbox or
choice or an arrow key on a slider, is done in the frame it is made. A
slider being dragged returns a new value in every frame; `edit_done` is the
moment to record an undo step, or to do something too slow to do in every
frame:

```julia
result = slider!(window, ID(MESH, 1), row, resolution, 8:8:256; name = "Resolution")
resolution = result[]
result.edit_done && rebuild_mesh!(scene, resolution)
```

**Sharing input with a 3D view.** During a frame, these give the application
the input the interface does not take:

```julia
begin_drawing!(window)
pressed(window, Buttons.key_space) && (paused = !paused)   # not while typing into a text field
shortcut_pressed(window, Buttons.key_s; command = true) && save(scene)   # Ctrl+S, Cmd+S on macOS
_, dy = scrolled(window)                                   # not over a scroll area or a text area
dx, _ = dragged(window)                                    # from a press that was not on it
```

`pressed` ignores modifiers; `shortcut_pressed` asks for exactly the ones
given (`command`, which is Ctrl or Cmd on macOS, `shift`, `alt`, `control`,
`super`), as held when the key went down. A shortcut with Ctrl (Cmd) reaches
the application even while a text field is being typed into, unless text
fields use it (select all, copy, cut, paste, and moving by words). While a
text area has focus, undo and redo (Ctrl+Z, Ctrl+Shift+Z, Ctrl+Y) are its
own as well; the rest of the time they are the application's.

The interface is the widgets, backgrounds, scroll areas and rectangles given
to `block_mouse!`; of these, only scroll areas and text areas take the wheel. For going through `window.events` yourself,
`over_gui(window, event.mouse)` says whether an event landed on it, and
`wants_mouse(window)` and `wants_keyboard(window)` whether the interface is
using them as of the last frame. Widgets drawn later are on
top of earlier ones where they overlap. `hovered(window, id)` says whether
the mouse is over the widget `id`, before or after it is drawn, for a
tooltip or for highlighting what it stands for in the scene.

**Keyboard.** Tab and Shift+Tab move the focus; Escape leaves the widget that
has it, and Enter a text field (in a text area it starts a new line). Enter
or Space clicks a button
or checkbox, Left and Right change a slider or choice. Clicking with the mouse
only gives keyboard focus to widgets with text to type or select, so that an
application's own shortcuts keep working after a button or slider has been used.

**Text fields** support selecting with the mouse or Shift and the arrow keys,
double and triple clicks, moving and deleting by words, and copy, cut and paste
(Ctrl+C, Ctrl+X, Ctrl+V and Ctrl+A; Cmd on macOS). Selectable labels do the
same, without the editing.

**Looks.** `window.gui.style` has the colors, the font size, and the line
spacing of text of many lines.

Not there yet: drop-down lists, and undo in text fields.

### Text of many lines

`text_area!` is an editor for text of many lines, and `selectable_text!` the
same for text that is only read. The text, with its caret, how far it is
scrolled and its undo history, is a `TextArea`, which the application makes
and keeps, and gives to the widget in every frame:

```julia
notes = TextArea(read(path, String))            # once
...
result = text_area!(window, ID(NOTES), rect, notes; line_numbers = true, name = "Notes")
result[] && (unsaved = true)                    # the user changed the text in this frame
result.edit_done && write(path, notes.bytes)    # ... and has now left it

console = TextArea()
append_text!(console, "Loaded $path\n")         # the view follows the end while it is in view
selectable_text!(window, ID(CONSOLE), rect, console)
```

| | |
|---|---|
| `TextArea(text = "")` | A text for a text area, from a `String` or from UTF-8 bytes in a `Vector{UInt8}`. |
| `area.bytes` | The text as it is now, as UTF-8: `String(copy(area.bytes))`, or `StringView(area.bytes)` without a copy. Not to be changed directly. |
| `set_text!(area, text)` | Another text, from the program rather than the user; the undo history is forgotten. |
| `append_text!(area, text)` | Text added at the end, as to a log, without going through what is there again. |

Rows are wrapped to the width between words; a line too long for one row
has its number beside the first. With `wrap = false` a line stays on one
row, and the rows are scrolled sideways: by a touchpad, by the wheel with
Shift, by a second bar at the bottom, and by the caret as it moves. `window.gui.style.line_spacing` is how high
a row is, as a multiple of the font's line height: 1.2 unless it is assigned,
and 1 for rows as close as a terminal has them. In the editor, Enter keeps the indentation
of the line it leaves, and with `indent_with_tab = true` Tab and Shift+Tab
indent and unindent, a selection of several lines at once. Ctrl+Z undoes,
and Ctrl+Shift+Z or Ctrl+Y does again (Cmd on macOS), a typed word at a
time. Line breaks are kept as they are, `"\r\n"` included, and Enter types
the kind the text has.

Long texts are what they are made for. The lines are found by going through
the text once, when the `TextArea` is made. After that a frame lays out and
draws the rows in view and nothing else, wherever they are in the text and
however long it or any single line of it is: the scroll bar goes by an
estimate of the rows that have not been looked at yet. A frame of a text
area with a hundred megabytes in it takes what one with a page in it takes,
and typing in it a few milliseconds a key, for moving the bytes after the
caret.

## Pixels and `window.scale`

The drawing functions (`draw_tri!`, `draw_text!`, `draw_image!`,
`draw_texture!`, `draw_rect!`, `push_clip!`) and the mouse positions in events are in pixels of the window's
drawable area. Widgets are the exception, as described above.

`window.scale` is how many pixels the operating system uses for one unit of
length in its own, display-independent measure: 1 on an ordinary display, 2 on
a typical high-DPI ("Retina") display, and sometimes a fraction such as 1.5.
It matters for anything sized in pixels: text that is 14 pixels high is a
comfortable size at scale 1 and half that size, physically, at scale 2. To make
something the same physical size on every display, choose its size for scale 1
and multiply by `window.scale`. Widgets do this themselves for their text
and caret. Both `window.size` and `window.scale` can change
while the program runs, for instance when the window is moved to another
display; they are updated by `begin_drawing!`.

The size given to `open_window` is in the operating system's units, so the
window you get may have more pixels than you asked for: `size = (800, 600)` on
a display with scale 2 gives a `window.size` of `(1600, 1200)`.

## Clipboard

`get_clipboard(window)` returns the text on the operating system's clipboard
(`""` if there is none) and `set_clipboard!(window, text)` replaces it. Headless
windows never touch the real clipboard: they share a private one, so tests can
copy and paste.

Files and folders, as a file manager copies them, are on the clipboard as
their paths. `get_clipboard_paths(window)` returns the absolute paths of the
local ones (empty if there are none), and `set_clipboard_paths!(window, paths)`
puts files there, so that pasting in a file manager copies them. They also go
on the clipboard as text, one path per line, for programs that only take text.

## Drag and drop

Text, such as a selection or a link from a browser, and files and folders,
such as from a file manager, can be dragged from other programs and dropped on
a window. Say where, and what each place takes, with `drop_target!` in every
frame; the targets of the last frame drawn are where the window takes drops:

```julia
target = drop_target!(window, ID(FILES, 1), area; paths = true)     # or text = true, or both
draw_rect!(window, pixel_rect(window, area), target.hovering ? style.hover : style.panel)
for drop in target.drops
    append!(files, drop.paths)                                      # absolute paths, never empty
end
```

`target.hovering` says that something it takes is being dragged over it.
`target.drops` is what was dropped on it since the last frame, nearly always
nothing or one drop, each with `drop.paths` or `drop.text` and the
`drop.position` it was dropped at: files go to a target that takes paths as
paths, and to one that takes only text as their paths, one per line. A drop
target is not a widget: it draws nothing, does not take the mouse, and can
have the ID of the widget it belongs to. Where targets overlap, the one given
last counts, and if it does not take what is dragged, nothing can be dropped
there. `text_field!` is one: text dropped on it goes in where it was dropped.
Things are only ever taken as a copy, so a file manager never takes a drop as
a move and deletes the files.

A link from a browser comes as files do, on every system: what is dragged is
only known once it is dropped. So a target that takes paths shows `hovering`
for a link too, and gets nothing for it unless it is a local file, or the
target also takes text, when it gets the URL. While the mouse is locked,
nothing can be dropped.

The window system is told at once whether a drop would be taken, from the
drop targets of the last frame drawn, when what is dragged gets somewhere,
and not again until it moves. A drop comes in the frame after, to the target
with the ID it was dropped on, wherever that is by then.

Underneath, the window gets an `EventTags.drag` event when a drag enters and
each time it moves, with `event.position` and `event.target`, the ID of the
target that would take it, and an `EventTags.drag_end` event when it leaves,
is given up or is dropped. A drop is an `EventTags.drop_text` event with
`event.text`, or an `EventTags.drop_paths` event with `event.paths`. None of
them moves `window.mouse`. Tests feed them with `feed_drag!`,
`feed_drag_end!` and `feed_drop!(window, paths_or_text, x, y)`, or drop on a
drop target by its ID with `feed_drop!(window, paths_or_text, id)`, and drag
over one with `feed_drag!(window, id; paths = true)`.

## Choosing files

`file_picker!` asks the user for a file to open, for several, for a folder,
or for where to save. It is a button, with the label it is given, and
returns a `WidgetResult` like the other widgets: its value is the paths it
was given, or in the frame the user chose, what was chosen, which is then
`edit_done` (even if the same files were chosen again). Clicking it opens a
file dialog, which stays open, frame after frame, until it is answered or
canceled; it is `in_edit` meanwhile. Files dropped on the button itself are
chosen at once, if they are what is asked for; a button for saving takes no
drops, as a file dropped on it would be one to replace.

```julia
label = isempty(state.image) ? "Choose an image…" : basename(only(state.image))
state.image = file_picker!(window, ID(FILES, 1), rect, label, state.image;
                           filters = ["Images" => ["*.png", "*.jpg"], "All files" => ["*"]])[]

opened = file_picker!(window, ID(FILES, 2), rect2, "Open…", String[])  # a command: nothing kept
opened.edit_done && load_scene!(state, only(opened[]))
```

What has no button to click, such as a shortcut or a menu, calls
`open_file_dialog!`, which is the same dialog, open for as long as it is
called:

```julia
shortcut_pressed(window, Buttons.key_o; command = true) && (state.opening = true)   # Ctrl+O
if state.opening
    picked = open_file_dialog!(window, ID(FILES, 3); title = "Open a scene")
    picked.chosen && load_scene!(state, only(picked.paths))
    state.opening = picked.open     # false once something was chosen, or it was canceled
end
```

While a file dialog is open, the user has two ways to answer, and whichever
comes first counts:

- **A panel over the window**, by default most of it (pass a `Rect` after
  the ID of `open_file_dialog!` for another place). Files dragged from other programs can be dropped on
  it, as can text that names them; and it has a field to type or paste a path
  into, with Enter or a button to take it and Escape or a button to cancel.
  The rest of the window is dimmed and gets no input meanwhile.
- **The system's file dialog**, in a window of its own, where there is one:
  on Windows, on macOS, and on Linux through the XDG desktop portal, which
  shows the desktop's own dialog (and works from inside a sandbox).

Nothing waits for the dialog. Frames go on being drawn while it is open, the
window stays in use, and its answer comes as an `EventTags.file_dialog` event,
which also wakes a loop sleeping in `wait_events!`. Stop calling
`open_file_dialog!`, or drawing the `file_picker!` that opened it, and both
the panel and the dialog go away; so they do when the window is closed. A
window has one file dialog open at a time.

`open_file_dialog!` returns a `FileDialogResult`: `chosen` in the frame the
user chose, with the absolute `paths`; `canceled` in the frame the user gave
up; `open` in every other frame. Keywords, the same for both, say what is
asked for: `save = true` for where
to save a file (the user is asked before an existing one is chosen),
`folders = true`, `multiple = true`, a `title`, the `folder` to start in, the
`name` to start with when saving, and `filters`, the kinds of file the dialog
offers to show. What is typed or dropped is checked against what is asked for
(a file that exists, a folder, only one), and the panel says so if it does
not fit; filters are not a check, so look at what you get.

On a headless window there is no dialog, and everything else works, which
makes file choosing testable and usable without a screen:
`use_file_picker!(window, id, path)` makes a file picker return a path (or
several), and `use_file_dialog!(window, id, path)` an open
`open_file_dialog!`, either of them canceling with `nothing`;
`feed_file_dialog!(window, path)` answers as the system's dialog would, event
and all; and `feed_drop!(window, [path], id)` drops on the panel, whose drop
target has the ID it was opened with, or on a file picker's button.

Like every widget, the file dialog is compiled the first time it is opened,
which is when the user first asks for a file, and takes about a
second. An application that opens one on a headless window in its own
`PrecompileTools` workload does not have that pause.

## Cursor and text input

`set_cursor!(window, Cursors.text)` changes the mouse pointer: `Cursors.arrow`,
`Cursors.text` (the I-beam), `Cursors.hand`, `Cursors.crosshair`,
`Cursors.resize_horizontal` and `Cursors.resize_vertical`. Calling it every frame
is fine; nothing happens unless the shape changes.

`start_text_input!(window, PixelRect(x, y, width, height))` tells the operating
system that text is being entered and where the caret is, so that an input
method can put its composition and candidate windows there;
`stop_text_input!(window)` ends it. On X11 this reaches input methods that can be told where the caret is, and on
Windows the system's input method; on macOS it does nothing yet. Text events arrive either
way.

## Your 3D scene

`end_drawing!` draws the interface and nothing else. An application with a
scene of its own records the frame itself instead: `begin_commands!` returns the
frame, with a command buffer that takes any Vulkan command, and `submit_commands!`
hands it over. In between, the application decides what is drawn and where the
interface goes.

Three things are enough for a scene: memory on the GPU, a pipeline made from
two shaders, and a call that draws with it.

```julia
struct Corner                        # as `Vertex` in the vertex shader
    position::NTuple{4,Float32}
    color::NTuple{4,Float32}
end
struct Constants                     # as `Constants` in the vertex shader
    transform::NTuple{16,Float32}
    corners::UInt64
end

const VERTEX_SHADER = glsl"""
    #version 450
    #extension GL_EXT_buffer_reference : require
    struct Vertex { vec4 position; vec4 color; };
    layout(buffer_reference, std430) readonly buffer Vertices { Vertex vertex[]; };
    layout(push_constant) uniform Constants { mat4 transform; Vertices vertices; } constants;
    layout(location = 0) out vec4 out_color;

    void main() {
        Vertex v = constants.vertices.vertex[gl_VertexIndex];
        gl_Position = constants.transform * v.position;
        out_color = v.color;
    }
    """vert
const FRAGMENT_SHADER = @glsl_file "shaders/cube.frag"    # or in a file of its own

corners = GPUBuffer(window, Corner[...])                   # copies the data to the GPU
pipeline = GPUPipeline(window, VERTEX_SHADER, FRAGMENT_SHADER)

begin_drawing!(window)
# ... the interface: widgets, text, triangles ...
commands = begin_commands!(window)             # `nothing` if the frame is dropped
if commands !== nothing
    begin_pass!(commands)                   # the window's render pass, cleared
    draw_pipeline!(commands.command_buffer, pipeline, Constants(transform, corners.address);
                   vertices = 36)
    draw_gui!(commands)                     # the interface, over the scene
    submit_commands!(commands)              # ends the pass; to the GPU and the display
end
```

There is no vertex layout to describe and nothing to bind. A buffer has an
address, the address goes to the shaders with the draw call, and the vertex
shader reads the corner it is working on from it, `gl_VertexIndex` counting
the corners.

- `glsl"""..."""vert` and `@glsl_file "path.frag"` compile GLSL to SPIR-V
  when the code that uses them is compiled: while a package precompiles, or
  when a script is loaded. A mistake in a shader is an error there, with its
  line. The suffix or the extension says the kind of shader: `vert`, `frag`,
  `comp`, `geom`, `tesc` or `tese`. `@glsl_file` paths are relative to the file
  that uses it, and a package is precompiled again when the file changes.
  Nothing is compiled, or read from a file, when the program runs.
- `GPUBuffer(window, data)` holds a copy of an array of plain data;
  `write_buffer!(buffer, data)` replaces it, which can be done every frame.
- `GPUPipeline(window, vertex, fragment; depth = true, blend = false)` takes
  the two shaders as SPIR-V.
- `draw_pipeline!` passes up to 128 bytes of constants to the shaders and
  draws `vertices` corners, three to a triangle.

Pictures work the same way. `GPUTexture(window, image)` copies a matrix of
colors to the GPU, and its `index` goes to the shaders with the draw call,
which look it up in the one array that holds every texture of the window:

```julia
const FRAGMENT_SHADER = glsl"""
    #version 450
    #extension GL_EXT_nonuniform_qualifier : require
    layout(set = 0, binding = 0) uniform sampler2D textures[];
    layout(push_constant) uniform Constants { mat4 transform; uint picture; } constants;
    layout(location = 0) in vec2 in_uv;
    layout(location = 0) out vec4 out_color;

    void main() {
        out_color = texture(textures[constants.picture], in_uv);
    }
    """frag

wood = GPUTexture(window, image)             # any matrix of colors, such as FileIO's `load` gives
draw_pipeline!(commands.command_buffer, pipeline, Constants(transform, wood.index); vertices = 36)
```

- `GPUTexture(window, image; filter = :linear, repeat = false, mipmaps = true, srgb = true, premultiplied = false)`:
  `:nearest` shows the pixels, `repeat` tiles the picture, `mipmaps` keeps it
  from flickering where it is drawn small, and `srgb = false` is for pictures
  that hold numbers rather than colors. The texture holds 8 bits per channel.
- `write_texture!(texture, image; srgb, premultiplied)` replaces the picture
  with one of the same size, of any colors.

Shaders get every texture's colors with alpha multiplied in, in linear light.
Images are converted to that as they are copied: `Colors.jl` colors keep alpha
apart, and `premultiplied = true` is for images that already have it
multiplied in, such as Cairo's.

A `RenderTexture` is drawn to instead. `RenderTexture(window, width, height)`
makes an empty one, and `begin_pass!(commands, texture)` begins a render pass
that draws to it instead of to the window. Afterwards it is looked up like a
`GPUTexture`: by a shader of a later pass, or by the interface, where
`draw_texture!(window, texture, rect)` shows it. That puts a 3D view in a panel:

```julia
view = RenderTexture(window, 512, 512)              # once

begin_drawing!(window)
draw_texture!(window, view, PixelRect(20, 20, 512, 512))   # where it goes in the interface
commands = begin_commands!(window)
if commands !== nothing
    begin_pass!(commands, view)                     # the scene, to the texture
    draw_pipeline!(commands.command_buffer, pipeline, constants; vertices = 36)
    end_pass!(commands)
    begin_pass!(commands)                           # the window, with the interface
    draw_gui!(commands)
    submit_commands!(commands)
end
```

A `RenderTexture` has the window's color format, `window.color_format`, and a
depth image, so the pipelines made for the window draw to it too.
`format` and `depth = false` make other kinds, such as
`VK_FORMAT_R16G16B16A16_SFLOAT` for colors brighter than white, with pipelines
made for them.

Buffers, pipelines and textures are destroyed with their window, or earlier by `close`.
When `submit_commands!` returns, the GPU has finished the frame, so a buffer can
be given new contents right away.

### Going further with Vulkan

Whatever these do not cover is done with Vulkan itself; the objects expose
their handles (`buffer.handle`, `pipeline.handle`, `pipeline.layout`), and
`commands.command_buffer` takes any command. Vulkan is used
through its C API, as `FrontPane.LibVulkan` declares it (`using
FrontPane.LibVulkan`): the `vk...` functions, `Vk...` structures and `VK_...`
constants, with the names and arguments of the Vulkan specification, so its
documentation and any C tutorial apply as they are. Each function takes one
more argument, first: the window, whose driver the call goes to. A
`Commands` (inside a frame) or the Vulkan functions given to
`configure_device` do as well.

```julia
vkCmdDraw(window, commands.command_buffer, 3, 1, 0, 0)
```

That is because FrontPane brings no Vulkan loader. It uses the system's
where there is one, and a driver on its own where that is all a window needs:
Lavapipe, the software renderer, and MoltenVK on macOS. Different windows can
then be drawn by different drivers, so a call has to say which.

The window exposes the handles needed: `instance`, `physical_device`,
`device`, `queue`, `queue_family_index`, `color_format` and `depth_format`.

The window's render pass is a convenience, not a requirement. Between
`begin_commands!` and `submit_commands!` no render pass is in progress unless you begin
one, so a frame can hold whatever it needs: copies and compute, shadow maps
and other passes to images of your own, and a final pass of your own to
`commands.view`, with more samples per pixel or other attachments.

Render passes are begun with the images they draw to (Vulkan's dynamic
rendering); there are no render pass or framebuffer objects to make, or to
make again when the window is resized. `begin_pass!(commands, info)` begins one
of your own from a `VkRenderingInfo`, and `GPUPipeline` and `draw_gui!` take
the formats and the samples per pixel of the pass they are to draw in:

```julia
using FrontPane: @vkstruct, clear_value

# Four samples per pixel, resolved into the frame's image.
begin_pass!(commands, @vkstruct VkRenderingInfo(
    renderArea = VkRect2D(VkOffset2D(0, 0), VkExtent2D(commands.width, commands.height)), layerCount = 1,
    pColorAttachments = VkRenderingAttachmentInfo(imageView = my_multisampled_view,
        imageLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
        resolveMode = VK_RESOLVE_MODE_AVERAGE_BIT, resolveImageView = commands.view,
        resolveImageLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
        loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR, storeOp = VK_ATTACHMENT_STORE_OP_DONT_CARE,
        clearValue = clear_value(0, 0, 0))))
# ... your draws, with pipelines made for these formats and samples ...
draw_gui!(commands; depth_format = VK_FORMAT_UNDEFINED, samples = VK_SAMPLE_COUNT_4_BIT)
end_pass!(commands)
```

`end_pass!` is needed between passes, and before commands that cannot be in
one. The last pass of a frame can be left to `submit_commands!`, which ends it.

`commands.image` is in the layout `VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL` from
`begin_commands!` to `submit_commands!`, with nothing in it at the start.

Any feature of the graphics device can be turned on when the window is
opened. `device_features` takes the feature structures of Vulkan,
`device_extensions` the names of extensions, and `configure_device` a function
that is shown the device first, with the Vulkan functions it can be asked
with, and decides then:

```julia
open_window(;
    device_features = (@vkstruct(VkPhysicalDeviceFeatures(samplerAnisotropy = true)),
                       @vkstruct(VkPhysicalDeviceVulkan12Features(descriptorIndexing = true))),
    configure_device = (vk, physical_device) -> begin
        names = FrontPane.device_extension_names(vk, physical_device)
        "VK_EXT_mesh_shader" in names || return nothing     # do without it
        (extensions = ["VK_EXT_mesh_shader"],
         features = @vkstruct(VkPhysicalDeviceMeshShaderFeaturesEXT(meshShader = true)))
    end)
```

On a machine with more than one GPU, the separate, faster one is used.

Some of Vulkan needs no asking. Only a graphics device with Vulkan 1.3 and
these features is used, and they are always on:

- dynamic rendering and `synchronization2`;
- the addresses of buffers, which `GPUBuffer` is built on;
- `scalarBlockLayout`: a block declared `scalar` in a shader is laid out like
  the Julia structure it is filled from, a `vec3` being an `NTuple{3,Float32}`;
- `timelineSemaphore` and `samplerAnisotropy`;
- descriptor indexing: arrays of textures of any length, which a shader
  indexes with any number.

`open_window`'s documentation has the exact list. Everything else, such as
geometry shaders, ray tracing or mesh shaders, is asked for as above.

Vulkan objects that you create yourself from `window.device` are not garbage
collected. Destroy them before closing the window.

The C API is repetitive, and FrontPane has four macros for the repetition.
They are not exported; write `using FrontPane: @vkcheck, @vkout, @vklist, @vkstruct`.

```julia
# A structure from the fields that matter. The rest are zero, `sType` and the
# counts of arrays are filled in, and a misspelled field is an error when the
# code is compiled.
info = @vkstruct VkBufferCreateInfo(size = 1024, usage = VK_BUFFER_USAGE_VERTEX_BUFFER_BIT)

# A function that returns what it makes through its last argument.
buffer = @vkout VkBuffer vkCreateBuffer(window, window.device, info, C_NULL)

# A function that can fail: throws an error naming the function and the code.
@vkcheck vkDeviceWaitIdle(window, window.device)

# A function that fills a list.
devices = @vklist VkPhysicalDevice vkEnumeratePhysicalDevices(window, window.instance)
```

### Vulkan's types in Julia

`FrontPane.LibVulkan` has four kinds of types:

- **Handles**, `VkBuffer`, `VkDevice` and the rest: a struct each, around the
  driver's pointer. `VkBuffer(C_NULL)` is a null one, `isnull(handle)` tells
  whether a handle is null, and a `VkImage` given where a `VkBuffer` belongs
  is an error.
- **Enumerations and flags**, `VkFormat`, `VkBufferUsageFlags` and the rest:
  integers, as in C, with their values as integer constants. `VkFormat` is a
  `UInt32`, `VkResult` an `Int32`, and 64-bit flags such as `VkAccessFlags2`
  are `UInt64`. Bits combine with `|` and are tested with `&`:
  `properties.propertyFlags & VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT != 0`.
  `VkBool32` is a `UInt32` too, `VK_TRUE` or `VK_FALSE`: `true` can be given
  for one, and one is read as `== VK_TRUE`.
- **Plain structures**, with no pointers and no `sType` (`VkExtent2D`,
  `VkViewport`, `VkPhysicalDeviceFeatures`): ordinary Julia structs. Pass one
  where Vulkan takes a pointer to it as `Ref(x)`, as for any value. Names that
  Vulkan writes into them, such as `deviceName` and `extensionName`, read as
  `String`s, and bit fields read by their names; `@vkstruct` sets both. Other
  fixed-size arrays are tuples, indexed from 1: `memoryTypes[index + 1]`.
- **Every other structure** (`VkBufferCreateInfo`, `VkGraphicsPipelineCreateInfo`):
  an abstract type with no Julia values, which `@vkstruct` lays out in memory
  as C would, together with everything it points at. The result is a
  `VkChain`, which is passed to Vulkan where a function takes a pointer to
  the structure; the addresses in it are written when it is passed, so nothing
  needs `GC.@preserve`.

A pointer field of `@vkstruct` takes what to point at, and copies it in:

```julia
info = @vkstruct VkGraphicsPipelineCreateInfo(
    # Structures it points at, and the one chained to it, are written in place.
    pNext = VkPipelineRenderingCreateInfo(pColorAttachmentFormats = window.color_format),
    pStages = (VkPipelineShaderStageCreateInfo(stage = VK_SHADER_STAGE_VERTEX_BIT,
                                               _module = vertex, pName = "main"),        # a C string
               VkPipelineShaderStageCreateInfo(stage = VK_SHADER_STAGE_FRAGMENT_BIT,
                                               _module = fragment, pName = "main")),     # stageCount = 2
    pVertexInputState = VkPipelineVertexInputStateCreateInfo(
        pVertexAttributeDescriptions = attributes),           # a Vector of plain structures
    pDynamicState = VkPipelineDynamicStateCreateInfo(
        pDynamicStates = (VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR)),
    layout = layout)                                          # ... and the rest of the state
pipeline = @vkout VkPipeline vkCreateGraphicsPipelines(window, window.device, VkPipelineCache(C_NULL), 1, info, C_NULL)
```

- Arrays: a `Vector`, a tuple, a `Ref`, or one value. Strings: a `String`, or
  a vector of them for an array of C strings. Data with no type (`pData`):
  the bytes of any array or value of plain data.
- Structures: written in place as `VkFoo(field = value, ...)`, or a `VkChain`
  made before; a tuple, vector or comprehension of them for an array,
  `pBindings = [VkDescriptorSetLayoutBinding(binding = i, ...) for i in 0:2]`.
  Unions are written with the member meant, `VkClearValue(color = ...)`.
- An array that Vulkan fills, inside a structure, is given at the length
  wanted and read back through the chain, as Vulkan sets its count. A vector of
  `VkChain`s, such as the `VkWriteDescriptorSet`s for `vkUpdateDescriptorSets`,
  is passed to a function as an array, whatever each points at.
- `pNext` takes the structures to chain, one or a tuple. Each must be one that
  extends the structure, or the macro says so.
- `nothing` is a null pointer, and a `Ptr` is taken as it is, for memory that
  C owns. Fields that Vulkan keeps past the call, such as `pUserData`, only
  take such addresses.
- The count of each array given is filled in, in bytes where Vulkan counts
  bytes (`codeSize`, `dataSize`). A count given as well must agree with the
  array; one given with no array stays, such as the `descriptorCount` of a
  `VkDescriptorSetLayoutBinding`. An array given as a `Ptr` needs its count.
- Zero is not always "none": barriers take `VK_QUEUE_FAMILY_IGNORED` for the
  queue families they do not transfer between, and `basePipelineIndex` is
  `-1` for none.
- The field `module` is named `_module`, as `module` is a word of Julia's.

What a chain points at is read back as copies, and what Vulkan wrote into it
is read through it:

```julia
features = @vkstruct VkPhysicalDeviceFeatures2(pNext = (
    VkPhysicalDeviceVulkan12Features(), VkPhysicalDeviceVulkan13Features()))
vkGetPhysicalDeviceFeatures2(window, window.physical_device, features)
features.features.samplerAnisotropy                                 # the structure's own field
features[VkPhysicalDeviceVulkan12Features].bufferDeviceAddress     # one chained to it
info.pStages[1].pName                                               # "main"
```

`@vkout` and `@vklist` give a `VkChain` for such structures, with `sType` set,
for Vulkan to fill in. In a callback, where Vulkan hands you its own memory,
`FrontPane.VkCView{T}(pointer)` reads it the same way.

The `vk...` functions are `ccall`s: where they take a pointer, they take a
`VkChain`, a `Ref` or a `Vector`, and where they take a C string, a `String`.
Those that can wait, for the GPU, the display or a shader compiler, let other
threads collect garbage meanwhile.

```julia
vkCmdPushConstants(commands, commands.command_buffer, layout, VK_SHADER_STAGE_VERTEX_BIT,
                   0, sizeof(constants), Ref(constants))
vkUpdateDescriptorSets(window, window.device, length(writes), writes, 0, C_NULL)
```

Where a function takes a count and an array as two arguments, as
`vkUpdateDescriptorSets` does, the count is not checked against the array:
pass `length(writes)`.

Julia's memory is never given to C as a raw address, as from `pointer(x)`:
nothing would keep `x` alive while C uses it. A `Ptr` is only for what C owns:
function pointers, memory Vulkan has mapped. Copy to and from such memory with
`copy_to_mapped!` and `copy_from_mapped!`, which do it the way `ccall` does:
`cconvert` the Julia side, and keep the result alive with `GC.@preserve`
while its address is used.

```julia
using FrontPane: copy_to_mapped!, copy_from_mapped!
mapped = @vkout Ptr{Cvoid} vkMapMemory(window, window.device, memory, 0, sizeof(data), 0)
copy_to_mapped!(mapped, data)                                 # data::Vector{Float32}
# ... after the GPU has written it:
result = copy_from_mapped!(Vector{Float32}(undef, length(data)), mapped)
```

`GPUBuffer` and `write_buffer!` do this for you. To allocate memory of your
own, `FrontPane.memory_type(window, requirements.memoryTypeBits, properties)`
finds the index of a memory type.
[`examples/TriangleDemo`](examples/TriangleDemo) is a complete application.

## Testing and precompiling

In tests and precompile workloads, open a window that needs no display and no
GPU:

```julia
window = open_window(headless = true, software = true, size = (400, 300))   # (width, height)
```

- `headless = true`: there is no window on the screen. Frames are drawn to an
  image, which `screenshot(window)` returns. The only input is what the test
  feeds in, and the clock stands still until `feed_time!(window, nanoseconds)`
  moves it forward by that much.
- `software = true`: frames are drawn on the CPU by Lavapipe, a Vulkan driver
  that comes with FrontPane. Nothing has to be installed. The driver is used
  for that window only: no environment variable is set, and other code that
  uses Vulkan in the same process is not affected.

The two do not depend on each other, and everything else about the window is
the same as on screen.

`validation = true` works with both, and with a window on screen that a GPU
draws (on macOS, for now, only where the Vulkan SDK is installed; without it
a warning is logged and such a window opens without validation). It runs the
window under the Vulkan validation layer
(`VK_LAYER_KHRONOS_validation`), which checks every Vulkan call that the
application and FrontPane make. What is wrong is logged with
`@error "Vulkan validation"`, with the rule that was broken, and what is only
doubtful with `@warn`; a call that is wrong often fails silently otherwise.
The layer comes with FrontPane, as Lavapipe does: nothing has to be installed
for it, not the Vulkan SDK and not a Vulkan loader. It can be told what else
to check as its
[documentation](https://github.com/KhronosGroup/Vulkan-ValidationLayers/blob/main/docs/khronos_validation_layer.md)
describes, with environment variables such as `VK_LAYER_VALIDATE_SYNC=1`, or
a `vk_layer_settings.txt` file that `VK_LAYER_SETTINGS_PATH` names.

### Writing a test

A test repeats three steps: say what the user does, run one frame of the
application, and check the result. For that, keep one frame of the
application in a function of its own, here `step!`:

```julia
using FrontPane, Colors, Test

const SPEED, RESET = ID(1, 1), ID(1, 2)

mutable struct App
    window::Window
    speed::Float64
end

function step!(app::App)                    # one frame
    window = app.window
    begin_drawing!(window)
    app.speed = slider!(window, SPEED, Rect(0.1, 0.1, 0.8, 0.2), app.speed, 0:0.5:4; name = "Speed")[]
    button!(window, RESET, Rect(0.1, 0.4, 0.8, 0.2), "Reset") && (app.speed = 1.0)
    end_drawing!(window)
end

function main()
    open_window() do window
        app = App(window, 1.0)
        while !should_close(window)
            step!(app)
        end
    end
    return 0
end

@testset "speed" begin
    window = open_window(headless = true, software = true, size = (400, 300))
    app = App(window, 1.0)
    step!(app)                              # draw once, so the widgets exist

    use_slider!(window, SPEED, 2.5)         # 1. what the user does
    step!(app)                              # 2. one frame
    @test app.speed == 2.5                  # 3. the result

    feed_click!(window, RESET)              # a click of the mouse; `use_button!` would do too
    step!(app)
    @test app.speed == 1.0

    image = screenshot(window)              # Matrix{RGBA{N0f8}}, image[row, column]
    @test size(image) == (300, 400)
    @test image[1, 1] == RGBA(0, 0, 0, 1)   # the background, where nothing is drawn
    close(window)
end
```

What the user does takes effect in the **next** frame, so run a frame between
a `use_*!` or `feed_*!` call and the check. Do one thing per frame, as a user
would: a frame after each call. A widget can only be used or clicked if it
could be seen in the last frame drawn, which is why the test starts with a
frame. Otherwise the functions that take an ID (`use_*!`, `feed_click!`, `feed_drop!`) throw an
`ArgumentError`.

There are two ways to say what the user does.

**`use_*!` sets what a widget returns.** Every widget that returns a value the
user can change has one, named after it. The widget is found by its ID, so the
test does not need to know where it is or how it works inside:

```julia
use_button!(window, RESET)                      # button! returns true
use_checkbox!(window, PAUSED, true)
use_slider!(window, SPEED, 2.0)
use_choice!(window, MODE, :pan)
use_text_field!(window, TITLE, "Hello")
use_text_area!(window, NOTES, "Dear all,\n")    # in place of the text there; Ctrl+Z brings it back
use_color_picker!(window, COLOR, colorant"teal")
use_scroll!(window, LIST, 0.3)                  # or `by = 0.05` from where it is
use_file_picker!(window, FILES, "/data/scene.json")     # `nothing` cancels its open dialog
use_file_dialog!(window, OPENING, "/data/scene.json")   # an open `open_file_dialog!`
```

**`feed_*!` feeds input,** as it would come from the mouse, the keyboard and
the window system. Use it to test the input handling itself, and for whatever
is not a widget:

| | |
|---|---|
| `feed_click!(window, id)` | A click of the left button in the middle of a widget. |
| `feed_key!(window, key; holding)` | A key pressed and released, with others held: `feed_key!(window, Buttons.key_a; holding = Buttons.key_left_control)`. |
| `feed_button!(window, button, pressed)` | A key or mouse button going down or up. |
| `feed_mouse_position!(window, x, y)`, `feed_scroll!(window, dx, dy)` | The mouse, in pixels, and the wheel. |
| `feed_text!(window, text)` | Typed text. |
| `feed_drop!(window, paths_or_text, id)` | Files or text dropped on a drop target; `feed_drop!(window, paths_or_text, x, y)` drops at a place. |
| `feed_file_dialog!(window, paths)` | The answer of the system's file dialog; `nothing` cancels. |
| `feed_time!(window, nanoseconds)` | Time passing. |
| `feed_close!(window)` | The user closing the window. |

[Events](#events), [Time](#time), [Drag and drop](#drag-and-drop) and
[Choosing files](#choosing-files) have the rest.

### Running a whole application in a test

An application's `main` opens its own window, on screen, and loops until the
window is closed. Three scoped values change the defaults of `open_window`
from outside, so `main` needs no keywords for testing:

| Keyword of `open_window` | Scoped value | Default |
|---|---|---|
| `headless` | `FrontPane.HEADLESS` | `false` |
| `software` | `FrontPane.SOFTWARE` | `false` |
| `frame_limit` | `FrontPane.FRAME_LIMIT` | `nothing`: no limit |

After `frame_limit` frames, `should_close(window)` turns `true`, so the
application's loop ends. A keyword passed to `open_window` wins over a scoped
value. The test has no hold of the window, so this only checks that `main`
runs; test the behavior through `step!`, as above.

```julia
using Base.ScopedValues: @with
@test (@with FrontPane.HEADLESS => true FrontPane.SOFTWARE => true FrontPane.FRAME_LIMIT => 3 main()) == 0
```

### Precompiling

Without precompilation, the first frame of an application waits for the
compiler, for a second or more. FrontPane precompiles what every application
uses: opening a window, events, and drawing. The widgets and the
application's own code are not precompiled unless the application does one of
the two things below. Both need the application to be a package, since a
script is not precompiled.

**If `main` is type-stable, ask for it to be compiled.** Nothing is run. The
compiler follows every call it can resolve, including the ones that only run
when a control is used. This is the last line of both
[examples](examples):

```julia
precompile(main, (Vector{String},))     # for `main(args::Vector{String})`; `precompile(main, ())` for `main()`
```

`@code_warntype` and JET's `@report_opt` show where a type is not known to the
compiler.

**Otherwise, run the application in a `PrecompileTools` workload.** Only what
runs is compiled, so use every control. The window must be headless, since
opening a window on screen while precompiling throws an error, and
software-rendered, since the machine that precompiles may have no GPU:

```julia
using PrecompileTools: @compile_workload

@compile_workload begin
    window = open_window(headless = true, software = true)
    app = App(window, 1.0)
    step!(app)                          # draw once, so the widgets exist
    use_slider!(window, SPEED, 2.5)
    step!(app)
    feed_click!(window, RESET)
    step!(app)
    close(window)
end
```

To compile `main` and its loop as well, call it in the workload with the
scoped values: `@with FrontPane.HEADLESS => true FrontPane.SOFTWARE => true
FrontPane.FRAME_LIMIT => 2 main()`.

## How threads are handled

Wherever the window system allows it, its work is done by the task that draws:
`poll_events!` and `wait_events!` look at the window system themselves, and
opening or closing a window happens on the task that asks. Events and frames
then come in one order, which is what makes resizing smooth. Vulkan has no
thread affinity, so rendering runs on the calling task too; the calls that
block on the GPU or the display are marked GC-safe so they do not stall other
threads.

- On **Linux** (Wayland and X11) any thread may do this, one at a time. Nothing
  runs on a schedule: a task waiting in `wait_events!` is woken when the
  connection to the window system has something to read.
- On **macOS** only the thread the process started on may touch windows. A
  loop running there does the work itself; from another thread, that thread
  is asked to. While waiting for events it looks every few milliseconds.
- On **Windows** a window belongs to the thread that created it, and a Julia
  task does not stay on one thread, so FrontPane keeps a native thread of
  its own that sleeps in the window system and hands events over through a
  small locked inbox.

The one rule for applications: use a given window from one task at a time.

## Window systems

- **Linux: Wayland**, through the system's libwayland, where the session is a
  Wayland one and the compositor draws title bars for programs (KDE Plasma
  does; GNOME does not, and gets the X11 backend below). Keyboard layouts,
  dead keys and compose sequences are handled with libxkbcommon, held keys
  repeat at the rate the compositor asks for, touchpads scroll in fractions
  of a notch, and fractional display scales are drawn at their true
  resolution. Resizing does not flicker: a window only takes a new size
  together with a frame drawn for it. Input methods are not supported yet.
- **Linux: X11**, spoken to directly through the system's Xlib, with no window
  library in between, where there is no such compositor. Text input goes
  through the X input method, so keyboard layouts, dead keys and compose
  sequences work, and an input method that can be told where the caret is gets
  told by `start_text_input!`. Mouse input comes through the XInput extension,
  so touchpads and high-resolution wheels scroll in fractions of a notch.
- **Windows: Win32**, directly through `user32`. Held keys report repeats,
  touchpads and fine wheels scroll in fractions of a notch, and the input
  method is told where the caret is. While the user drags the edge of a
  window, Windows runs a loop of its own; frames keep being drawn and requests
  keep being served throughout. The same goes for the file dialog, which is
  Windows's own (`IFileOpenDialog`, `IFileSaveDialog`).
- **macOS: Cocoa**, directly through AppKit and the Objective-C runtime, for
  macOS 11 and later. Held keys report repeats, trackpads scroll in fractions
  of a notch, and the input method is given the caret that
  `start_text_input!` was told. A program started from a terminal gets the
  usual menu bar, with Quit and Hide.

On Linux, setting `FRONTPANE_BACKEND` to `wayland` or `x11` picks the backend
instead of leaving it to the session. The file dialog on Linux is the XDG
desktop portal's (`org.freedesktop.portal.FileChooser`), asked for over
D-Bus with no library in between; without a portal, a file dialog is its
panel alone.
