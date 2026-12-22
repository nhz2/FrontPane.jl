# FrontPane

> [!NOTE]
> This package was vibe coded with [Claude Code](https://claude.com/claude-code).
>
> It has not been released yet, so the API may still change a lot.

FrontPane is for Julia desktop applications that draw a **3D scene with
Vulkan** and put a **2D user interface** over it. It gives you:

- **A window with Vulkan ready to use** on Linux (Wayland and X11), Windows
  and macOS, or a headless, software-rendered one for tests.
- **Immediate-mode widgets**: buttons, sliders, and more.
  Each is a function you call every frame.
- **2D drawing and text**: rectangles, triangles, images, and text in any
  TrueType or OpenType font, over whatever the application renders.
- **A small 3D layer**: GPU buffers, pipelines from GLSL, textures, render
  passes to textures, and Vulkan's whole C API beneath them.
- **Input** from any thread: keyboard, mouse, input methods, clipboard,
  drag and drop, file dialogs.

**Contents:** [📦 Install](#-install) · [🚀 Your first window](#-your-first-window) ·
[🔁 How a frame works](#-how-a-frame-works) · [🧰 Building the interface](#-building-the-interface) ·
[🔺 Drawing shapes, images and text](#-drawing-shapes-images-and-text) ·
[🧊 Adding a 3D scene](#-adding-a-3d-scene) · [🌄 Textures](#-textures) ·
[🎨 Colors](#-colors) · [🎬 Render passes](#-render-passes) · [🔧 Vulkan from Julia](#-vulkan-from-julia) ·
[🎮 Controlling the 3D view](#-controlling-the-3d-view) · [📨 Events](#-events) ·
[🧪 Testing and precompiling](#-testing-and-precompiling) · [💻 Platforms and threads](#-platforms-and-threads)

Two complete applications are in [`examples`](examples):
- [TriangleDemo](examples/TriangleDemo), a simple getting-started demo.
- A [Gallery](examples/Gallery) of every widget and drawing function.

This guide covers the application workflow. For full signatures, options
and examples, use Julia's help mode (`?GPUTexture`, for example), or
`@doc GPUTexture` in a script or REPL tool.

## 📦 Install

```
pkg> add https://github.com/nhz2/FrontPane.jl
```

## 🚀 Your first window

```julia
using FrontPane, Colors

function main()
    speed = 1.0
    open_window(title = "Hello", size = (800, 600)) do window    # closed when this ends
        while !should_close(window)              # true once the user closes the window
            wait_events!(window)                 # sleep until something happens
            begin_drawing!(window)               # start a frame: take in the input
            pressed(window, Buttons.key_escape) && should_close!(window, true)

            area = Rect(0.02, 0.02, 0.4, 0.13)    # x, y, w, h in fractions of the window size
            background!(window, area)
            rows = Rows(inset(area, 0.01), 0.05; gap = 0.01)
            speed = slider!(window, ID(1), row!(rows), speed, 0:0.25:4; name = "Speed")[]
            button!(window, ID(2), row!(rows), "Reset") && (speed = 1.0)

            label_text = "Speed: $speed"
            old_size = window.gui.style.font_size
            window.gui.style.font_size = old_size*3
            text_size = text_box(window, label_text; window.gui.style.padding)
            text_rect = Rect(0.02, 1.0 - text_size.height, text_size.width, text_size.height)
            selectable_label!(window, ID(3), text_rect, label_text)
            window.gui.style.font_size = old_size
            end_drawing!(window)                 # draw the frame and show it
        end
    end
end

main()
```

## 🔁 How a frame works

1. `begin_drawing!(window)` takes in the input that has arrived and updates
   `window.size`, `window.scale`, `window.time` and `window.dt`.
   This also aborts any previous partial frames.
2. Your code calls widgets and drawing functions, which react to this
   frame's input as they are called.
3. `end_drawing!(window)` draws the frame and waits for it to be shown, which
   holds the loop to the display's rate. It returns `false` if the frame was
   dropped (the window is minimized, or was resized meanwhile). With a 3D
   scene, the frame ends differently; see [Adding a 3D scene](#-adding-a-3d-scene).

**Waiting or animating.** A loop that only changes on input calls
`wait_events!(window)` before each frame. A loop that animates draws
continuously, resting while hidden: `window.visible || wait_events!(window, window.time + 50_000_000)`.

**Time.** Every window has a clock in nanoseconds (`Int64`). `window.time` is
the clock when the frame began, `window.dt` the time since the previous
frame. `wait_events!(window, deadline)` waits for an event or the deadline,
`sleep_until(window, deadline)` for the deadline only.

```julia
angle += speed * window.dt / 1e9                       # animate in seconds
sleep_until(window, window.time + 16_666_667)          # at most 60 frames a second
```

On Wayland, `request_frame_info!(window)` asks for an event that tells when a
frame was presented.

**Pixels and `window.scale`.** Drawing functions and mouse positions are in
pixels from the window's top-left corner. `window.scale` is the display's
scale, 1 or 2 or in between; multiply sizes by it to keep their physical
size, as in `size = 14window.scale`. `open_window(size = (800, 600))` is in
the system's units, so at scale 2 `window.size` is `(1600, 1200)`.

**The window also has** `mouse` (`(x, y)`, `NaN` when outside), `buttons`
(held), `visible`, `focused`, `background` (assignable) and `gui` (`font`,
`style`). `open_window` also takes `maximized`, `icon` (an image for the
taskbar), `background` and `font`.

## 🧰 Building the interface

A widget is a function called every frame with an **`ID`**, a **`Rect`** and
its current value. It draws itself, reacts to this frame's input, and returns
what the user did.

```julia
const SPEED, PAUSED, RESET = ID(1, 1), ID(1, 2), ID(1, 3)   # your own numbering

speed = slider!(window, SPEED, rect, speed, 0:0.25:4; name = "Speed")[]
paused = checkbox!(window, PAUSED, rect2, "Paused", paused)[]
button!(window, RESET, rect3, "Reset") && reset!(camera)
```

### Layout

Widget rectangles are **relative to the window**: `Rect(x, y, width, height)`
in fractions of the window's width and height, so the layout follows a
resize. Drawing functions take a `PixelRect`, in pixels; the two types
cannot be mixed up. Nothing is placed automatically; these compute
rectangles of either kind:

| | |
|---|---|
| `inset(rect, amount)`, `inset(rect, dx, dy)` | Smaller on every side. |
| `cut_top(rect, size; gap)`, `cut_bottom`, `cut_left`, `cut_right` | A piece off one side, and the rest: `row, rest = cut_top(area, 0.05)`. |
| `split_columns(rect, n; gap)`, `split_rows(rect, n; gap)` | `n` equal pieces. |
| `Rows(area, height; gap)`, `row!(rows)` | Rows handed out from the top; `row!(rows, height)` for one of another height. |
| `text_box(window, text; padding)` | The `Rect` a text needs, at `(0, 0)`. `ink_box` is what its glyphs cover. |
| `pixel_rect(window, rect)`, `relative_rect(window, pixel_rect)` | Convert between the two. |

```julia
area = Rect(0.02, 0.02, 0.35, 0.3)
background!(window, area)                         # a panel; the mouse on it belongs to the interface
row, area = cut_top(inset(area, 0.01), 0.05; gap = 0.012)
name, control = cut_left(row, 0.1; gap = 0.01)
label!(window, name, "Speed")
speed = slider!(window, SPEED, control, speed, 0:0.25:4; name = "Speed")[]
```

**Text keeps its size** while rectangles follow the window, so size rows to
it: `max(0.05, text_box(window, ""; padding = window.gui.style.padding).height)`.

### The widgets

| | |
|---|---|
| `label!(window, rect, text; align)` | Text in a rectangle. |
| `selectable_label!(window, id, rect, text; align)` | Text that can be selected and copied. |
| `button!(window, id, rect, label)` | `true` in the frame it is clicked. |
| `checkbox!(window, id, rect, label, checked)` | On or off. |
| `slider!(window, id, rect, value, range; name)` | `range` is a range (the result is one of its elements) or `(low, high)`. |
| `choice!(window, id, rect, value, options; name)` | One of a few options, all visible: `options` is a tuple or vector such as `(:pan, :zoom)`, and the result is one of them. |
| `text_field!(window, id, rect, text; name)` | One line of editable text. |
| `text_area!(window, id, rect, area; line_numbers, wrap, scrollbar, overscroll, indent_with_tab, name)` | An editor for text of many lines; see below. |
| `selectable_text!(window, id, rect, area; line_numbers, wrap, scrollbar, overscroll)` | The same, read-only. |
| `color_picker!(window, id, rect, color; name, alpha)` | A swatch that opens a popup with a color wheel, a bar for alpha and a hex field. The result is an `RGBA{N0f8}` (see [Colors](#-colors)); `alpha = false` drops the bar and keeps the alpha it is given. |
| `file_picker!(window, id, rect, label, paths; save, folders, multiple, filters)` | A button that asks for files; see below. |
| `scroll!(window, id, rect, offset) do rows ... end` | Content of any height, in rows, with a scroll bar; returns the new offset. Or `begin_scroll!` / `end_scroll!`. |
| `background!(window, rect)` | A rounded panel behind a group of widgets. |
| `push_overlay!(window)` / `pop_overlay!(window)` | What is drawn between them goes over the rest, for popups, menus and tooltips. |
| `hovered(window, id)` | Whether the mouse is over a widget, for a tooltip. |

**IDs** say that this frame's slider is the one dragged in the last. An `ID`
is up to four integers of your choosing, such as a group, a widget and two
loop indices: `ID(LIST, i)`. Two widgets in one frame may not share one.

**Results.** Widgets with a value return a `WidgetResult`: `result[]` is the
new value, `result.in_edit` is `true` while a change is in progress (a slider
held), and `result.edit_done` in the frame it ends, the moment for slow work:

```julia
result = slider!(window, ID(MESH, 1), row, resolution, 8:8:256; name = "Resolution")
resolution = result[]
result.edit_done && rebuild_mesh!(scene, resolution)
```

**Scroll areas** hand out rows, as many as you take; the offset is yours:

```julia
state.offset = scroll!(window, ID(LIST), rect, state.offset; name = "Files") do rows
    for (i, file) in enumerate(files)
        button!(window, ID(LIST, i), row!(rows), file)
    end
end
```

**Disabling.** With `enabled = false`, a widget is grayed out and returns
its value unchanged. Clicks on it still don't reach what is behind it, and
`hovered` still works, to say why it is disabled. Text in a disabled text
field or text area can still be selected and copied.

```julia
button!(window, ID(FILE, 1), row, "Save"; enabled = document.changed) && save(document)
```

**Names** (`name = "Speed"`) are for screen readers (not supported yet);
give them to widgets that show a value rather than a label. **Keyboard:**
Tab moves the focus, Enter or Space clicks, arrows change sliders; text
fields have selection and the clipboard. **Looks:** assign the fields of
`window.gui.style`: colors (`panel`, `widget`, `hover`, `accent`, `text`,
...), `font_size`, `padding`, `line_spacing`.

### Text of many lines

The text of a `text_area!` or `selectable_text!`, with its caret, scrolling
and undo history, is a `TextArea` that you make once and keep:

```julia
notes = TextArea(read(path, String))            # once
result = text_area!(window, ID(NOTES), rect, notes; line_numbers = true, name = "Notes")
result.edit_done && write(path, notes.bytes)    # changed, and the user has left it
append_text!(console, "Loaded $path\n")         # a log, shown with selectable_text!
```

`area.bytes` is the text as UTF-8; `set_text!(area, text)` replaces it. Only
the rows in view are laid out, so huge texts are cheap.

A scroll bar is there while there is something to scroll (`scrollbar = :auto`;
or `:always`, or `:never`). With `overscroll = true` the text scrolls past its
ends, until one row is left in view, so that any row can be read at the same
place on the screen. For a box as high as its text, which then has no bar,
`text_area_height` says how high that is:

```julia
height = text_area_height(window, message, box; max_rows = 10)   # as wide as `box`
selectable_text!(window, ID(MESSAGE), Rect(box.x, box.y, box.width, height), message)
```

### Choosing files

`file_picker!` is a button that asks for files, a folder (`folders = true`)
or where to save (`save = true`). Its value is the paths it was given, or in
the frame the user chose, what was chosen (`edit_done`):

```julia
label = isempty(state.image) ? "Choose an image…" : basename(only(state.image))
state.image = file_picker!(window, ID(FILES, 1), rect, label, state.image;
                           filters = ["Images" => ["*.png", "*.jpg"], "All files" => ["*"]])[]
```

Without a button, as for Ctrl+O, call `open_file_dialog!(window, id; title, ...)`
in every frame while it should be open; its result has `chosen`, `paths`,
`canceled` and `open`. The user answers in the system's dialog or in a panel
over the window. Nothing waits: frames go on being drawn.

### Drag and drop

Say where files or text from other programs can be dropped, every frame:

```julia
target = drop_target!(window, ID(FILES, 1), area; paths = true)     # or text = true, or both
draw_rect!(window, pixel_rect(window, area), target.hovering ? style.hover : style.panel)
for drop in target.drops
    append!(files, drop.paths)                                      # or drop.text; drop.position
end
```

A drop target draws nothing and can share its widget's ID; the last one
given wins where they overlap.

## 🔺 Drawing shapes, images and text

Between `begin_drawing!` and the end of the frame, these draw in pixels, in
the order they are called, over the 3D scene. Colors are any `Colors.jl`
color, blended in linear light.

| | |
|---|---|
| `draw_rect!(window, rect, color; radius)` | A filled rectangle with rounded corners. |
| `draw_tri!(window, a, b, c)` | A triangle of `Vertex(x, y, u, v, color)`, or a vector of vertices. `u, v = 0, 0` for a plain color. |
| `draw_text!(window, text, x, y; size, color, font)` | One line of text, top-left at `(x, y)`. Returns its `(width, height)`. |
| `draw_image!(window, image, x, y; opacity)` | A matrix of colors, one element per pixel, copied for this frame only. |
| `draw_texture!(window, texture, rect; crop, opacity)` | A texture on the GPU, stretched over `rect`; see [Textures](#-textures). |
| `push_clip!(window, rect)` / `pop_clip!(window)` | Nested clip rectangles. |
| `add_to_atlas!(window, image)` | Add a small image to the window's atlas; returns its `PixelRect`. |

**Which picture function?** `draw_image!` copies an image every frame.
For a picture that stays the same, make a `GPUTexture` once and use
`draw_texture!`. For small icons drawn together with text, `add_to_atlas!`
adds them to the font atlas; its docstring explains the color encoding and
how to use the returned coordinates with `draw_tri!`.

### Text and fonts

```julia
w, h = draw_text!(window, "Hello, αβγ ∫∂x ≤ ∞", 20, 20; size = 18window.scale, color = colorant"white")
```

| | |
|---|---|
| `measure_text(font, text; size)` | `(width, height)` without drawing. |
| `measure_ink(font, text; size)` | The `PixelRect` the glyphs actually cover. |
| `font_metrics(font, size)` | `ascent`, `descent` and `line_height` in pixels. |
| `JULIAMONO`, `DEJAVU_SANS` | Bundled monospaced and proportional fonts with Greek, Cyrillic and math. |
| `Font(path; index = 0)` | Any TrueType or OpenType file, or a face of a `.ttc`. |
| `Font(fonts...)` | Fallbacks: each character from the first font that has it. |

`window.gui.font` is the default, for the widgets too:
`window.gui.font = Font(Font("Inter.ttf"), JULIAMONO)`. There is no shaping,
so ligatures and right-to-left scripts are not supported.

## 🧊 Adding a 3D scene

For a scene, replace `end_drawing!` with the command sequence below.
`begin_commands!` returns the frame's **`Commands`**, whose `command_buffer`
takes any Vulkan command. You choose the render passes and where the
interface is drawn; `submit_commands!` finishes the frame:

```julia
begin_drawing!(window)
# ... widgets, text and shapes, as before ...
commands = begin_commands!(window)          # `nothing` if the frame is dropped
if commands !== nothing
    begin_pass!(commands)                   # the window's render pass, cleared to the background
    draw_pipeline!(commands.command_buffer, pipeline, constants; vertices = 36)
    draw_gui!(commands)                     # the interface, over the scene
    submit_commands!(commands)              # ends the pass; to the GPU and the display
end
```

A scene needs memory on the GPU (`GPUBuffer`), a pipeline made from two
shaders (`GPUPipeline`), and a call that draws with it (`draw_pipeline!`).
There is no vertex layout and nothing to bind: a buffer has an **address**,
which goes to the shaders with the draw call as a push constant, and the
vertex shader reads its corner from it, `gl_VertexIndex` counting corners.

```julia
struct Corner                        # as `Vertex` in the vertex shader
    position::NTuple{4,Float32}
    color::NTuple{4,Float32}
end
struct Constants                     # as `Constants` in the shaders
    transform::NTuple{16,Float32}    # a mat4, column by column
    corners::UInt64                  # a GPUBuffer's address
end

const VERTEX_SHADER = compile_glsl("""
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
    """, :vert)
const FRAGMENT_SHADER = compile_glsl("""
    #version 450
    layout(location = 0) in vec4 in_color;
    layout(location = 0) out vec4 out_color;
    void main() { out_color = in_color; }
    """, :frag)

corners = GPUBuffer(window, CORNERS)                       # a Vector{Corner}, copied to the GPU
pipeline = GPUPipeline(window, VERTEX_SHADER, FRAGMENT_SHADER)
draw_pipeline!(commands.command_buffer, pipeline, Constants(transform, corners.address);
               vertices = length(CORNERS))                 # each frame, in a pass
```

| | |
|---|---|
| `compile_glsl(source, :vert)` | GLSL compiled to SPIR-V; use `:vert` for a vertex shader and `:frag` for a fragment shader. |
| `@glsl_file "path.frag"` | A GLSL file, relative to the Julia file, compiled with your code; the extension is the stage. |
| `GPUBuffer(window, data)`, `GPUBuffer(window, bytes)` | Memory in the GPU's own memory, for shaders: a copy of an array of plain data, or empty. `buffer.address` goes to shaders. The CPU does not see it. |
| `CPUBuffer(window, data)`, `CPUBuffer(window, bytes)` | Memory the CPU reads and writes, mapped at `buffer.pointer`: where data for a `GPUBuffer` is put, and where data from one is copied back to. Shaders do not use it. |
| `write_buffer!(cpu_buffer, data; offset = 0)`, `read_buffer!(data, cpu_buffer; offset = 0)`, `read_buffer(cpu_buffer, T)` | Copy into or out of all or part of a `CPUBuffer`, on the CPU. |
| `copy_buffer!(commands, dst, src; dst_offset, src_offset, bytes)` | A copy between two buffers of either kind, made by the GPU as a command of the frame, outside render passes: the commands after it see the copy. |
| `fill_buffer!(commands, dst, value::UInt32; offset, bytes)` | Fill all or part of a buffer with a `UInt32`, such as `UInt32(0)`, as a command of the frame; reinterpret other 4-byte values. |
| `GPUPipeline(window, vertex, fragment; depth = true, blend = false)` | `depth`: nearer hides farther. `blend`: lay colors over what is there by their alpha, which must be multiplied in. |
| `draw_pipeline!(command_buffer, pipeline, constants; vertices, instances = 1)` | Draw `vertices` corners, three to a triangle. `constants`, up to 128 bytes, must match the push-constant layout declared by the shaders that use them. |

- **Memory layout.** With `std430`, a `vec4` starts at a multiple of 16
  bytes, so pad before one (as with `padding::UInt64` after an address).
  With `scalar` blocks (`GL_EXT_scalar_block_layout`), a block is laid out
  as Julia lays out the struct, a `vec3` being an `NTuple{3,Float32}`.
- **Coordinates.** Clip space has y pointing **down** and depth from 0
  (near) to 1 (far). A `mat4` is column-major, as a Julia matrix is.
  Fragment shaders write linear light. Both sides of a triangle are drawn.
- **Getting data in and out.** As in any Vulkan program, the CPU writes
  into a `CPUBuffer` and the frame copies that into a `GPUBuffer`, before
  the commands that use it; to read what a shader wrote, the frame copies
  it into a `CPUBuffer`, read once `submit_commands!` has returned. The GPU
  uses a `CPUBuffer` only during `submit_commands!`, so one can be written
  and copied from every frame. `GPUBuffer(window, data)` makes such a copy
  by itself, and waits for it: for what a buffer starts out with.
- **Lifetime.** Buffers, pipelines and textures are destroyed with their
  window, or earlier with `close`. When `submit_commands!` returns, the GPU
  is done with the frame, so anything can be changed or closed.

## 🌄 Textures

Make a `GPUTexture` once for an image that stays on the GPU, then draw it
in the interface or sample it in a shader:

```julia
picture = GPUTexture(window, image)             # once; a matrix of Colors.jl colors
# Each frame, between begin_drawing! and the end of the frame:
draw_texture!(window, picture, PixelRect(20, 20, 256, 256))
```

Shaders use `texture.index`, a `UInt32` passed as a push constant, to look
up the window's arrays of images and samplers. There is nothing to bind.
See `?GPUTexture` for the GLSL declarations and sampling example.

| You need... | Use |
|---|---|
| A picture | `GPUTexture(window, image)` |
| Filtered data, such as heights or a simulation field | `GPUTexture(window, data)`; prefer `Float16` for portable filtering |
| Data read by index, such as an array of structs | `GPUBuffer(window, data)`; no texture format restrictions |
| A render target | `GPUTexture(window, width, height; format)`; see [Render passes](#-render-passes) |
| An image view or sampler you made with Vulkan | `TextureSlot` or `SamplerSlot`; you retain ownership of the Vulkan object |

`write_texture!` replaces a texture's contents but waits for the GPU.
For an image that changes every frame, use `draw_image!`; for an array of
shader data, write it into a `CPUBuffer` and `copy_buffer!` it to a
`GPUBuffer` in the frame, which is suitable every frame.

Texture formats differ in whether they support filtering, blending and
rendering. FrontPane enforces a portable baseline on every device, including
the software renderer. `?GPUTexture` explains the data types and conversions;
`?SAMPLER_LINEAR` lists the samplers; `?open_window` lists format capabilities
and how to request more with `device_formats`.

## 🎨 Colors

Widgets, drawing functions and `window.background` take `Colors.jl` colors:
sRGB with straight alpha. FrontPane converts them for rendering. Screenshots,
widget styles and color-picker results use `RGBA{N0f8}`, where `N0f8` is
`Colors.N0f8`, an 8-bit fixed-point number from 0 to 1.

Your fragment shaders work in **linear light**, with alpha multiplied into
the color for blending. A `GPUTexture` made from colors supplies that
encoding automatically; numbers passed in buffers or push constants do not
get converted. `add_to_atlas!` also expects a specific encoding: alpha
multiplied in linear light, then sRGB-encoded. See `?GPUTexture` and
`?add_to_atlas!` for conversion options and examples.

## 🎬 Render passes

A frame can contain multiple passes, with copies or compute between them.
`begin_commands!` starts outside a pass; `end_pass!` ends one before another
begins, and `submit_commands!` ends the last. `draw_gui!` draws the interface
in the pass in progress.

To put a 3D view in a panel, render to a texture before drawing the window:

```julia
view = GPUTexture(window, 512, 512)                                   # once
depth = GPUTexture(window, 512, 512; format = window.depth_format)   # the depths of its passes

begin_drawing!(window)
draw_texture!(window, view, PixelRect(20, 20, 512, 512))     # where it goes in the interface
commands = begin_commands!(window)
if commands !== nothing
    begin_pass!(commands, view; depth)              # the scene, to the texture
    draw_pipeline!(commands.command_buffer, pipeline, constants; vertices = 36)
    end_pass!(commands)
    begin_pass!(commands)                           # the window, with the interface
    draw_gui!(commands)
    submit_commands!(commands)
end
```

The default texture format matches the window, so the same pipeline draws
to both. For another format, make the pipeline with matching `color_format`
and `depth_format`; a pass without a depth texture needs
`depth_format = VK_FORMAT_UNDEFINED`. A pass must not sample a texture it
is drawing to. To resize a texture, close it and make another.

For clearing or preserving contents, depth textures and custom attachments,
see `?begin_pass!`. For multisampling or a custom Vulkan pass, see
`?GPUPipeline` and `?draw_gui!` for the matching formats and sample count.

## 🔧 Vulkan from Julia

For compute or rendering beyond the helpers, `FrontPane.LibVulkan` exposes
Vulkan's C API. Each function takes one extra first argument, the window or
frame's `Commands`, which selects the driver:

```julia
using FrontPane.LibVulkan
vkCmdDraw(commands, commands.command_buffer, 3, 1, 0, 0)
```

Vulkan handles are available on the window, commands and GPU objects.
**Destroy objects you create with Vulkan before closing the window**;
they are not garbage collected.

| For... | Read the docstring |
|---|---|
| C types and handles in Julia | `?FrontPane.LibVulkan` |
| Structures, pointer fields and chains | `?FrontPane.@vkstruct` |
| Output arguments, errors and enumeration | `?FrontPane.@vkout`, `?FrontPane.@vkcheck`, `?FrontPane.@vklist` |
| Pipeline layouts, additional descriptor sets and rebinding | `?FrontPane.pipeline_layout` |
| Registering your own images and samplers | `?TextureSlot`, `?SamplerSlot` |
| Device features, extensions and format capabilities | `?open_window` |

## 🎮 Controlling the 3D view

During a frame, these give the application the input that the interface did
not take, so a click on a button does not also turn the camera:

```julia
pressed(window, Buttons.key_space) && (paused = !paused)   # keys and mouse buttons; not while typing
shortcut_pressed(window, Buttons.key_s; command = true) && save(scene)   # Ctrl+S, Cmd+S on macOS
_, dy = scrolled(window)                                   # not over a scroll area or text area
dx, _ = dragged(window)                                    # from a press not on the interface
pan = pan .+ dragged(window, Buttons.mouse_right)          # with another mouse button
distance *= 0.9^dy
yaw += 0.01dx
```

`shortcut_pressed` wants exactly the modifiers given: `command` (Ctrl, or
Cmd on macOS), `shift`, `alt`, `control`, `super`. The interface is the
widgets, `background!` panels, scroll areas and the rectangles given to
`block_mouse!(window, rect)`: mark a panel you draw yourself with it so that
clicks on it do not reach the scene. `wants_mouse(window)`,
`wants_keyboard(window)` and `over_gui(window, (x, y))` say whether the
interface is using the input.

**Mouse look.** A first-person camera needs how far the mouse moved, not
where the pointer is. `lock_mouse!(window, true)` hides and holds the
pointer, and `locked_motion(window)` adds up the frame's motion:

```julia
pressed(window, Buttons.key_e) && lock_mouse!(window, !window.mouse_locked)
dx, dy = locked_motion(window)
yaw += 0.003dx
```

While the mouse is locked the widgets take no input.

## 📨 Events

Widgets, `pressed`, `scrolled` and `dragged` cover most input. For anything
else, go through `window.frame_events`, the events of this frame:

```julia
for event in window.frame_events
    if event.tag == EventTags.button && event.pressed && event.button == Buttons.mouse_right
        open_menu!(state, event.mouse)
    end
end
```

Every `Event` has a `tag`, a `time`, and `mouse`, the `(x, y)` after it:

| Tag | Fields | |
|---|---|---|
| `EventTags.button` | `button`, `pressed`, `repeat`, `buttons` | A key or mouse button (`Buttons.key_a`, `Buttons.mouse_left`, ...; `instances(Button)`) went down or up. |
| `EventTags.text` | `text` | Typed text, after keyboard layout and input methods. Insert this, not keys. |
| `EventTags.motion` | `locked_motion` | The mouse moved. |
| `EventTags.scroll` | `scroll` | `(x, y)`; a wheel notch is 1.0, touchpads send fractions. |
| `EventTags.resize`, `close`, `visibility`, `focus` | | See `window.size`, `should_close`, `window.visible`, `window.focused`. |
| `EventTags.drag`, `drag_end`, `drop_text`, `drop_paths` | `position`, `target`, `text`, `paths` | Drag and drop from another program. |
| `EventTags.file_dialog` | `paths` | The system's file dialog was answered. |

**Clipboard:** `get_clipboard(window)`, `set_clipboard!(window, text)`;
`get_clipboard_paths`, `set_clipboard_paths!` for files. **Cursor:**
`set_cursor!(window, Cursors.hand)` (`arrow`, `text`, `crosshair`,
`resize_horizontal`, `resize_vertical`), fine every frame.

## 🧪 Testing and precompiling

In tests and precompile workloads, open a window that needs no display and
no GPU:

```julia
window = open_window(headless = true, software = true, size = (400, 300))
```

`headless = true` draws to an image, at scale 1, that `screenshot(window)`
returns (`Matrix{RGBA{N0f8}}`, `image[row, column]`); the only input is what the test
feeds, and the clock stands still until `feed_time!` moves it.
`write_png("frame.png", screenshot(window))` saves it, to look at.
`software = true` draws on the CPU, with no GPU needed.
`validation = true` checks every Vulkan call with the validation layer and
logs problems with `@error`; turn it on while you write Vulkan code, or for a
whole program with [`FRONTPANE_VALIDATION=true`](#environment-variables).

### Writing a test

Keep one frame of the application in a function, here `step!`. A test then
repeats: say what the user does, run a frame, check.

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

@testset "speed" begin
    app = App(open_window(headless = true, software = true, size = (400, 300)), 1.0)
    step!(app)                              # draw once, so the widgets exist
    use_slider!(app.window, SPEED, 2.5)     # 1. what the user does
    step!(app)                              # 2. one frame
    @test app.speed == 2.5                  # 3. the result
    feed_click!(app.window, RESET)
    step!(app)
    @test app.speed == 1.0
    @test screenshot(app.window)[1, 1] == RGBA(0, 0, 0, 1)
    close(app.window)
end
```

What the user does takes effect in the **next** frame, and a widget can only
be used if it was drawn in the last one. Do one thing per frame.

- **`use_*!` sets what a widget returns**, found by its ID:
  `use_button!(window, id)`, and `use_checkbox!`, `use_slider!`, `use_choice!`,
  `use_text_field!`, `use_text_area!`, `use_color_picker!`, `use_scroll!`,
  `use_file_picker!`, `use_file_dialog!`, each `(window, id, value)`.
- **`feed_*!` feeds raw input**, for input handling and what is not a widget:
  `feed_click!(window, id)`, `feed_key!(window, key; holding)`,
  `feed_button!(window, button, pressed)`, `feed_mouse_position!(window, x, y)`,
  `feed_scroll!(window, dx, dy)`, `feed_locked_motion!`, `feed_text!(window, text)`,
  `feed_drop!(window, paths_or_text, id)`, `feed_file_dialog!(window, paths)`,
  `feed_time!(window, nanoseconds)`, `feed_close!`, `feed_visible!`, `feed_focus!`.

**Running `main` in a test.** Scoped values set `open_window`'s defaults
from outside, and after `FRAME_LIMIT` frames `should_close` turns true:

```julia
using Base.ScopedValues: @with
@with FrontPane.HEADLESS => true FrontPane.SOFTWARE => true FrontPane.FRAME_LIMIT => 3 main()
```

### Precompiling

Without it, the first frame waits a second or more for the compiler. Make
the application a package, and if `main` is type-stable end the module with
`precompile(main, (Vector{String},))` which
compiles every call it can reach. Otherwise run it in a PrecompileTools `@compile_workload`, under the
scoped values above, using every control.

## 💻 Platforms and threads

| System | |
|---|---|
| 🐧 Linux | Wayland where the compositor draws title bars (KDE Plasma), X11 elsewhere (GNOME); `FRONTPANE_BACKEND` chooses. |
| 🪟 Windows | Win32. |
| 🍎 macOS 11+ | AppKit. The GPU is used on Apple silicon with macOS 26+, or with the Vulkan SDK installed; otherwise the software renderer. |

All of FrontPane can be called from any task on any thread. The one rule:
**use a given window from one task at a time.**

### Environment variables

| Variable | Effect |
|---|---|
| `FRONTPANE_VALIDATION=true` | Turns on the Vulkan validation layer, unless the program passes `validation = false`. |
| `FRONTPANE_BACKEND=wayland` or `x11` | Linux only: picks the window system instead of detecting it. Read once, when the first window appears on screen. |
