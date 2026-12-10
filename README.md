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
[🔁 How a frame works](#-how-a-frame-works) · [🎛️ Building the interface](#️-building-the-interface) ·
[✏️ Drawing shapes, images and text](#️-drawing-shapes-images-and-text) ·
[🧊 Adding a 3D scene](#-adding-a-3d-scene) · [🖼️ Textures](#️-textures) ·
[🎚️ Render passes](#️-render-passes) · [🔧 Vulkan from Julia](#-vulkan-from-julia) ·
[🎮 Controlling the 3D view](#-controlling-the-3d-view) · [📨 Events](#-events) ·
[🧪 Testing and precompiling](#-testing-and-precompiling) · [💻 Platforms and threads](#-platforms-and-threads)

Two complete applications are in [`examples`](examples):
- A [TriangleDemo](examples/TriangleDemo) simple getting started demo.
- A [Gallery](examples/Gallery) of every widget and drawing function.

## 📦 Install

```
pkg> add https://github.com/nhz2/FrontPane.jl
```

## 🚀 Your first window

```julia
using FrontPane, Colors

function main()
    speed, paused = 1.0, false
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

**Pixels and `window.scale`.** Drawing functions and mouse positions are in
pixels from the window's top-left corner. `window.scale` is the display's
scale, 1 or 2 or in between; multiply sizes by it to keep their physical
size, as in `size = 14window.scale`. `open_window(size = (800, 600))` is in
the system's units, so at scale 2 `window.size` is `(1600, 1200)`.

**The window also has** `mouse` (`(x, y)`, `NaN` when outside), `buttons`
(held), `visible`, `focused`, `background` (assignable) and `gui` (`font`,
`style`). `open_window` also takes `maximized`, `background` and `font`.

## 🎛️ Building the interface

A widget is a function called every frame with an **`ID`**, a **`Rect`** and
its current value. It draws itself, reacts to this frame's input, and returns
what the user did.

```julia
const SPEED, PAUSED, RESET = ID(1, 1), ID(1, 2), ID(1, 3)   # your own numbering

speed = slider!(window, SPEED, rect, speed, 0:0.25:4; name = "Speed")[]
paused = checkbox!(window, PAUSED, rect2, "Paused", paused)[]
button!(window, RESET, rect3, "Reset") && reset!(camera)
```

### 📐 Layout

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

### 🧩 The widgets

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

### 📝 Text of many lines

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

### 📂 Choosing files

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

### 🫳 Drag and drop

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

## ✏️ Drawing shapes, images and text

Between `begin_drawing!` and the end of the frame, these draw in pixels, in
the order they are called, over the 3D scene. Colors are any `Colors.jl`
color, blended in linear light.

| | |
|---|---|
| `draw_rect!(window, rect, color; radius)` | A filled rectangle with rounded corners. |
| `draw_tri!(window, a, b, c)` | A triangle of `Vertex(x, y, u, v, color)`, or a vector of vertices. `u, v = 0, 0` for a plain color. |
| `draw_text!(window, text, x, y; size, color, font)` | One line of text, top-left at `(x, y)`. Returns its `(width, height)`. |
| `draw_image!(window, image, x, y; opacity)` | A matrix of colors, one element per pixel, copied for this frame only. |
| `draw_texture!(window, texture, rect; crop, opacity)` | A texture on the GPU, stretched over `rect`; see [Textures](#️-textures). |
| `push_clip!(window, rect)` / `pop_clip!(window)` | Nested clip rectangles. |
| `add_to_atlas!(window, image)` | Add a small image to the window's atlas; returns its `PixelRect`. |

**Which picture function?** `draw_image!` copies its image every frame, for
pictures that change. A picture that stays the same is cheaper as a
`GPUTexture`, made once and drawn with `draw_texture!`. `add_to_atlas!` is
for small images such as icons: it adds the image to the window's **atlas**,
which holds the glyphs too, so they are drawn together; use the rectangle it
returns as the `u, v` texel coordinates of `draw_tri!` vertices, whose color
multiplies it. Its colors have their alpha multiplied in, in linear light,
and are then sRGB-encoded (see [Colors](#-colors)); a white image with alpha
is a mask in the vertex color.

### 🔤 Text and fonts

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

An application with a scene ends the frame with `begin_commands!` instead of
`end_drawing!`. That returns the frame's **`Commands`**, whose
`command_buffer` takes any Vulkan command, and you decide which render passes
there are and where the interface is drawn:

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
const FRAGMENT_SHADER = @glsl_file "shaders/cube.frag"    # or in a file of its own

corners = GPUBuffer(window, CORNERS)                       # a Vector{Corner}, copied to the GPU
pipeline = GPUPipeline(window, VERTEX_SHADER, FRAGMENT_SHADER)
draw_pipeline!(commands.command_buffer, pipeline, Constants(transform, corners.address);
               vertices = length(CORNERS))                 # each frame, in a pass
```

| | |
|---|---|
| `compile_glsl(source, :vert)` | GLSL compiled to SPIR-V; in a `const`, with your code. The stage is `:vert`, `:frag`, `:comp`, `:geom`, `:tesc` or `:tese`. A mistake throws a `GLSLError`. |
| `@glsl_file "path.frag"` | A GLSL file, relative to the Julia file, compiled with your code; the extension is the stage. |
| `GPUBuffer(window, data)`, `GPUBuffer(window, bytes)` | A copy of an array of plain data, or empty. `buffer.address` goes to shaders. |
| `write_buffer!(buffer, data)` | New contents, read by the draws of the frame it is next submitted in; fine every frame. |
| `GPUPipeline(window, vertex, fragment; depth = true, blend = false)` | `depth`: nearer hides farther. `blend`: lay colors over what is there by their alpha, which must be multiplied in. |
| `draw_pipeline!(command_buffer, pipeline, constants; vertices, instances = 1)` | Draw `vertices` corners, three to a triangle. `constants`, up to 128 bytes, are the push constants of both shaders, which declare the same block. |

- **Memory layout.** With `std430`, a `vec4` starts at a multiple of 16
  bytes, so pad before one (as with `padding::UInt64` after an address).
  With `scalar` blocks (`GL_EXT_scalar_block_layout`), a block is laid out
  as Julia lays out the struct, a `vec3` being an `NTuple{3,Float32}`.
- **Coordinates.** Clip space has y pointing **down** and depth from 0
  (near) to 1 (far). A `mat4` is column-major, as a Julia matrix is.
  Fragment shaders write linear light. Both sides of a triangle are drawn.
- **Lifetime.** Buffers, pipelines and textures are destroyed with their
  window, or earlier with `close`. When `submit_commands!` returns, the GPU
  is done with the frame, so anything can be changed or closed.

## 🖼️ Textures

Every shader sees a window's **array of images**, its textures, and its
**array of samplers**. A texture is known by
its **`index`**, passed with the draw call; a shader
pairs it with a sampler. There is nothing to bind: both arrays are bound once
for the frame, whichever pipelines draw in it:

```glsl
#extension GL_EXT_nonuniform_qualifier : require
layout(set = 0, binding = 0) uniform texture2D images[];       // the window's textures
layout(set = 0, binding = 1) uniform sampler samplers[];       // ... and samplers
layout(push_constant) uniform Constants { mat4 transform; uint picture; } constants;
layout(location = 0) in vec2 in_uv;
layout(location = 0) out vec4 out_color;

void main() {
    out_color = texture(sampler2D(images[constants.picture], samplers[2]), in_uv);  // SAMPLER_ANISOTROPIC
}
```

```julia
wood = GPUTexture(window, load("wood.png"))     # any matrix of colors
draw_pipeline!(commands.command_buffer, pipeline, Constants(transform, wood.index); vertices = 36)
```

The index is a `UInt32` (`uint` in GLSL). `image[1, 1]` is the top-left
texel; texture coordinates run from `(0, 0)` there to `(1, 1)`. An index that
varies within one draw is written `images[nonuniformEXT(i)]`. The interface
draws any texture with `draw_texture!(window, texture, rect; sampler = SAMPLER_LINEAR)`.

| Sampler (index) | Looks up |
|---|---|
| `SAMPLER_NEAREST` (0) | The nearest texel: pixels that show, and integers |
| `SAMPLER_LINEAR` (1) | Texels mixed, mipmaps used: for pictures seen flat, as in the interface |
| `SAMPLER_ANISOTROPIC` (2) | The same, kept sharp where a surface is seen at a slant: for 3D scenes |
| `SAMPLER_NEAREST_REPEAT` (3), `SAMPLER_LINEAR_REPEAT` (4), `SAMPLER_ANISOTROPIC_REPEAT` (5) | The same three, repeating outside 0 to 1; the others clamp |
| `SAMPLER_SHADOW` (6) | Depths compared (`LESS_OR_EQUAL`), for `sampler2DShadow` |
| `SamplerSlot(window, my_vk_sampler).index` | Your own `VkSampler`: a border color, mirroring, ... |

There are two kinds of thing in the array. A **`GPUTexture`** is an image
that the window makes and destroys, with a view of the whole of it in the
array. A **`TextureSlot`** is a place in the array for an image view that you
made with Vulkan; a `SamplerSlot` is the same for a sampler.

| You have... | Use |
|---|---|
| A picture (a PNG, a `Matrix{<:Colorant}`) | `GPUTexture(window, image)` |
| Numbers: heights, lookup tables, simulation data | `GPUTexture(window, data)` with `Float16`, `Float32`, `UInt8`, ... elements |
| Data a shader reads by index, unmixed: tables, grids, structs | [`GPUBuffer(window, data)`](#which-formats-to-count-on) |
| Something the GPU should draw | `GPUTexture(window, width, height; format)` |
| An image view you made with Vulkan | `TextureSlot(window, view, width, height)` |

The `VK_FORMAT_...` constants come from `using FrontPane.LibVulkan`.

### Pictures

`GPUTexture(window, image; mipmaps = true, srgb = true, premultiplied = false, format)`
stores colors as 8-bit sRGB, and shaders get them in linear light with alpha
multiplied in. `srgb = false` is for pictures of numbers, such as normal
maps; `premultiplied = true` for images with alpha multiplied in (Cairo's).
`format` can also be `VK_FORMAT_R16G16B16A16_SFLOAT`
floats in linear light, not clamped to 1. `write_texture!(texture, image)`
replaces the contents; it waits for the GPU, so for a picture that changes
every frame use `draw_image!` or a texture that is drawn to.

### Numbers, and Float16 textures

A matrix of plain numbers, or of tuples of 2 or 4 of them, makes a texture
whose texels reach the shader bit for bit, with no mipmaps unless asked for
(`mipmaps = true`). The element type picks the format:

```julia
heights = GPUTexture(window, Float16.(terrain))                 # VK_FORMAT_R16_SFLOAT
flow    = GPUTexture(window, map(v -> Float16.((v[1], v[2])), field))   # VK_FORMAT_R16G16_SFLOAT
light   = GPUTexture(window, fill(Float16.((r, g, b, 1)), h, w)) # VK_FORMAT_R16G16B16A16_SFLOAT
ids     = GPUTexture(window, labels::Matrix{UInt32})            # VK_FORMAT_R32_UINT
write_texture!(heights, Float16.(new_terrain))                  # same size and element type
```

| Element type (or `NTuple{2,…}`, `NTuple{4,…}` of it) | Format | Read in GLSL with |
|---|---|---|
| `Float16`, `Float32` | `R16_SFLOAT`, `R32G32_SFLOAT`, ... | `texture2D` |
| `N0f8`, `N0f16` | `R8_UNORM`, `R16G16B16A16_UNORM`, ...: 0 to 1 | `texture2D` |
| `UInt8`, `UInt16`, `UInt32` | `R8_UINT`, ... | `utexture2D` |
| `Int8`, `Int16`, `Int32` | `R8_SINT`, ... | `itexture2D` |

There are no three-channel formats (devices rarely offer them): pad to four.
One- and two-channel textures read as `vec4(r, 0, 0, 1)` and
`vec4(r, g, 0, 1)`. Integers cannot be mixed: read them with
`SAMPLER_NEAREST`, from an array declared with their type at the same binding:

```glsl
layout(set = 0, binding = 0) uniform utexture2D uimages[];
uint id = texelFetch(usampler2D(uimages[constants.ids], samplers[0]), ivec2(x, y), 0).r;
```

`format` may name another format with texels of the elements' size, such as
`VK_FORMAT_B10G11R11_UFLOAT_PACK32` for `UInt32`s.

### Which formats to count on

Graphics devices differ in what they can do with a format, and the software
renderer that tests run on can do nearly everything. So a window takes a
format only for **what every device can do with it**, on every device
alike: what works in a test works on a user's GPU. Any other use is an
`ArgumentError` that says what to ask for.

| Format | Elements | In every window |
|---|---|---|
| `R8G8B8A8_SRGB`, `R8G8B8A8_UNORM`, `R8_UNORM`, `R8G8_UNORM`, `window.color_format` | Colors, `N0f8` | Everything: looked up, mixed, mipmaps, drawn to, blended |
| `R16_SFLOAT`, `R16G16_SFLOAT`, `R16G16B16A16_SFLOAT` | `Float16` | Everything |
| `R16_UNORM`, `R16G16_UNORM`, `R16G16B16A16_UNORM` | `N0f16` | Looked up unmixed, drawn to, blended |
| `R32_SFLOAT`, `R32G32_SFLOAT`, `R32G32B32A32_SFLOAT` | `Float32` | Looked up unmixed, drawn to |
| `R8_UINT`, ..., `R32G32B32A32_SINT` | `UInt8` to `Int32` | Looked up, drawn to (integers are never mixed or blended) |
| `window.depth_format` (`D32_SFLOAT`), `D16_UNORM` | | The depths of a pass; looked up unmixed, or compared with `SAMPLER_SHADOW` |
| Others, such as `R16_SNORM` or the three-channel `R8G8B8_UNORM` | | Nothing |

"Mixed" is `SAMPLER_LINEAR` and `SAMPLER_ANISOTROPIC`; "unmixed" is
`SAMPLER_NEAREST` and `texelFetch`. This is what Vulkan requires of every
device, and a little more that desktop GPUs and nearly all phones have, such
as `N0f16`; `?open_window` has the whole list. In practice:

- **Numbers that are mixed** (heights, fields, lookup tables read between
  texels): `Float16`, or `N0f8` where 256 steps do.
- **`Float32`**: make the texture with `mipmaps = false`, read it with
  `SAMPLER_NEAREST` or `texelFetch`, and draw to it with `blend = false`.
- **`N0f16`**: the same, but it can be blended into.
- **Depths**: `window.depth_format`, the same on every device.

Desktop GPUs mix `Float32` and `N0f16` and blend into `Float32`, so it works
on the machine the code is written on; many phones cannot. A window that
needs more than the table is opened for it, and then only a graphics device
that has it is used:

```julia
window = open_window(; device_formats = (
    VK_FORMAT_R32_SFLOAT => VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT,))   # single floats, mixed
```

What you make with Vulkan itself is held to the same under
`validation = true`: the validation layer is told that the device has no
more than the window's formats, so it reports an image, a pipeline or a
descriptor set of your own that goes beyond them, on the software renderer
too. One thing nobody checks: a shader of your own that looks a texture up
in the window's array with a sampler that mixes texels. Keep to the table there.

**Data that a shader reads by index needs no texture.** A
[`GPUBuffer`](#-adding-a-3d-scene) holds an array of any plain numbers or
structs, the same on every device, with no format to choose and nothing
mixed. `write_buffer!` is fine every frame, where `write_texture!` waits for
the GPU:

Keep textures for what only they do: mixing between texels, mipmaps,
repeating or clamping at the edges, being drawn to, and `draw_texture!`.

### Drawing to a texture: a 3D view in a panel

`GPUTexture(window, width, height)` makes a texture with nothing in it, and
`begin_pass!(commands, texture)` begins a render pass that draws to it;
after `end_pass!`, shaders and the interface can look it up. That puts a 3D
view in a panel:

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

`GPUTexture(window, width, height; format = window.color_format, usage)`
has the window's color format by default, so pipelines made for the window
draw to it too. The depth image of a pass is a texture as well, of the same
size and a depth format, given as `depth`; without one, the pass has none,
and its pipelines are made with `depth_format = VK_FORMAT_UNDEFINED`.
`draw_pipeline!` throws for a pipeline that was made for other formats than
those of the pass, and `draw_gui!` draws for the pass it is in.
`begin_pass!(commands, texture; depth, background)` clears to a color, by
default `window.background`, or with `nothing` keeps what is there; the
depths start at 1. Outside its passes a texture's image (`texture.handle`)
is in `VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL`. A pass must not read a
texture it draws to. To resize, `close` it and make another.

- **HDR, post-processing, data.** Give another format and make its pipelines
  with `GPUPipeline(...; color_format = texture.format)`: say, the scene to
  a `R16G16B16A16_SFLOAT` texture, then a pass to the window that reads
  `images[hdr.index]` and tone-maps it.
- **Depths.** After the pass, the depth texture is looked up like any other,
  in its red channel with `SAMPLER_NEAREST`, or compared with
  `sampler2DShadow(images[depth.index], samplers[6])`.
- **Other uses.** `usage` takes Vulkan's `VK_IMAGE_USAGE_...` flags for
  commands of your own, such as `VK_IMAGE_USAGE_STORAGE_BIT` for an image a
  compute shader writes; move it back to the layout above afterwards.

### Your own Vulkan images

For anything else (many samples per pixel, layers, a format with a stencil)
make the image with Vulkan ([example](#-vulkan-from-julia)) and give its view
an index with `TextureSlot(window, view, width, height)`. The same goes for
another view of a `GPUTexture`'s image (`texture.handle`), such as one of its
smaller copies. The image needs `VK_IMAGE_USAGE_SAMPLED_BIT` and must be in
`VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL` (or the `layout` you give) whenever
a shader reads it: you record the barriers. The view stays yours, as does a
`SamplerSlot`'s `VkSampler`: `close` frees only the index, so close the slot
first.

## 🎨 Colors

Colors come in three encodings. FrontPane converts between them for you
everywhere except in your own shaders and in images for the atlas:

- **sRGB-encoded, straight alpha** (alpha not multiplied in): what
  `Colors.jl` colors, color pickers, PNG files and hex codes hold. Steps in
  it look even to the eye, so it is how colors are chosen and stored.
- **Linear light, alpha multiplied in**: what shaders compute with. Light
  adds up and mixes correctly only here, so lighting, blending, filtering
  and mipmaps all work in it.
- **Alpha multiplied in, in linear light, then sRGB-encoded**: how 8-bit
  textures of colors store them: the window's atlas, with its glyphs and
  the images of `add_to_atlas!`, and a `GPUTexture` of colors. An sRGB
  texture format (`VK_FORMAT_R8G8B8A8_SRGB`) decodes the color channels and
  leaves alpha as it is, so a shader reads the second encoding, and filtering
  mixes texels correctly. Stored so, the dark colors that translucent edges
  have keep the 8-bit precision that sRGB gives them.

The third is not what Cairo, FreeType and most image libraries call
premultiplied: they multiply alpha into the sRGB-encoded values. Half
transparent pure red is, in each:

| Encoding | Half-transparent red |
|---|---|
| sRGB, straight alpha | `RGBA(1, 0, 0, 0.5)` |
| Linear light, alpha multiplied in | `(0.5, 0, 0, 0.5)` |
| Linear light, alpha multiplied in, then sRGB-encoded | `RGBA{N0f8}(0.737, 0, 0, 0.5)` |
| Cairo's: sRGB, then alpha multiplied in | `(0.5, 0, 0, 0.5)` |

An opaque color is the same in all of them but the second, and transparent
black is zeros in all four.

| Where the color is | What it is |
|---|---|
| `draw_rect!`, `draw_text!`, `Vertex`, `window.background`, `color_picker!`'s `color` | Any `Colors.jl` color, sRGB, straight alpha; FrontPane converts it |
| `draw_image!(window, image, x, y)` | A matrix of any `Colors.jl` colors, sRGB, straight alpha |
| What `color_picker!` returns, `screenshot(window)`, a `Vertex`'s `color`, the colors of `window.gui.style` | `RGBA{N0f8}`: sRGB, 8 bits a channel, straight alpha |
| `add_to_atlas!(window, image)` | `RGBA{N0f8}`: linear light, alpha multiplied in, then sRGB-encoded |
| The atlas, `FrontPane.GlyphBitmaps` | The same |
| `GPUTexture(window, image)` of colors | Converted from sRGB, straight alpha (Cairo's with `premultiplied = true`) to the same; a shader reads linear light, alpha multiplied in |
| `GPUTexture(window, data)` of numbers, or colors with `srgb = false` | The numbers as they are |
| What a fragment shader writes; a texture that is drawn to; `FrontPane.clear_value(r, g, b, a)` | Linear light, alpha multiplied in |
| Numbers you pass in push constants or buffers | Whatever you send: convert them |

**The interface's look** is a `Style` of `RGBA{N0f8}` colors, the type a
`Vertex` holds, assignable at any time with any `Colors.jl` color, which is
converted: `window.gui.style.accent = colorant"orange"`. Its fields are
`panel`, `widget`, `hover`, `accent`, `accent_hover`, `selection`, `field`,
`border`, `text` and `dim_text`.

## 🎚️ Render passes

Between `begin_commands!` and `submit_commands!` no render pass is in
progress unless you begin one, so a frame can hold anything: copies and
compute, shadow maps, passes to your own images, and a final pass of your
own to the window's image. Passes use Vulkan's dynamic rendering, so there
are no render pass or framebuffer objects.

| | |
|---|---|
| `begin_pass!(commands)` | The window's pass: its image and depth image, cleared to `window.background`. |
| `begin_pass!(commands, texture::GPUTexture; depth, background)` | A pass to a texture, with another for its depths. |
| `begin_pass!(commands, info)` | A pass of your own, from a `VkRenderingInfo` made with `@vkstruct`. |
| `end_pass!(commands)` | Needed between passes, and before commands that cannot be in one. `submit_commands!` ends the last. |
| `draw_gui!(commands; color_format, depth_format, samples)` | The interface, in the pass in progress. The keywords are for a pass of your own `VkRenderingInfo`; otherwise the formats are the pass's. |
| `GPUPipeline(...; color_format, depth_format, samples)` | A pipeline for a pass of other formats; `depth_format = VK_FORMAT_UNDEFINED` for none. |

`commands.image` and `commands.view` are the window's image, of
`window.color_format`, in `VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL`
throughout the frame; `commands.depth_view` is its depth image. They change
when the window is resized: remake what you made for their size when
`commands.width` or `commands.height` changes.

For example, four samples per pixel, resolved into the window's image:

```julia
using FrontPane: @vkstruct, clear_value

begin_pass!(commands, @vkstruct VkRenderingInfo(
    renderArea = VkRect2D(VkOffset2D(0, 0), VkExtent2D(commands.width, commands.height)), layerCount = 1,
    pColorAttachments = VkRenderingAttachmentInfo(imageView = my_multisampled_view,
        imageLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
        resolveMode = VK_RESOLVE_MODE_AVERAGE_BIT, resolveImageView = commands.view,
        resolveImageLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
        loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR, storeOp = VK_ATTACHMENT_STORE_OP_DONT_CARE,
        clearValue = clear_value(0, 0, 0))))
# A pass of your own sets no viewport or scissor: vkCmdSetViewport, vkCmdSetScissor.
# ... draws with pipelines made with `samples = VK_SAMPLE_COUNT_4_BIT, depth_format = VK_FORMAT_UNDEFINED` ...
draw_gui!(commands; depth_format = VK_FORMAT_UNDEFINED, samples = VK_SAMPLE_COUNT_4_BIT)
end_pass!(commands)
```

## 🔧 Vulkan from Julia

What FrontPane's helpers do not cover is done with Vulkan's C API directly.
`using FrontPane.LibVulkan` gives the `vk...` functions, `Vk...` structures
and `VK_...` constants of the Vulkan specification, so its documentation and
C tutorials apply. **Each function takes one extra first argument**, the
window or the frame's `Commands`, which says whose driver the call goes to:
`vkCmdDraw(commands, commands.command_buffer, 3, 1, 0, 0)`.

**The handles** are on the window (`instance`, `physical_device`, `device`,
`queue`, `queue_family_index`, `color_format`, `depth_format`), the frame
(`commands.command_buffer` and its images) and FrontPane's objects
(`buffer.handle`, `pipeline.handle`, `pipeline.layout`, `texture.handle`,
`texture.view`). What you create from `window.device` is not garbage
collected: destroy it before closing the window.

**Four macros** remove the repetition (`using FrontPane: @vkstruct, @vkout, @vkcheck, @vklist`):

```julia
# A structure from the fields that matter: the rest are zero, `sType` and the
# counts of arrays are filled in, and a misspelled field is a compile-time error.
info = @vkstruct VkBufferCreateInfo(size = 1024, usage = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT)
buffer = @vkout VkBuffer vkCreateBuffer(window, window.device, info, C_NULL)   # returned through the last argument
@vkcheck vkDeviceWaitIdle(window, window.device)                              # throws if it fails
devices = @vklist VkPhysicalDevice vkEnumeratePhysicalDevices(window, window.instance)   # a list
```

**Vulkan's types in Julia.** Handles (`VkBuffer`, ...) are typed:
`VkBuffer(C_NULL)` is null and `isnull(handle)` tests it. Enumerations and
flags are integers, combined with `|`. Plain structures (`VkExtent2D`,
`VkViewport`) are ordinary structs, passed by pointer as `Ref(x)`; their
fixed-size arrays are tuples. Structures with pointers or `sType` are made
with `@vkstruct`, which lays them out as C would with everything they point
at, as a `VkChain` to pass where Vulkan wants a pointer. In it, a pointer
field takes what to point at: a structure written in place
(`VkFoo(field = ...)`), a `Vector` or tuple for an array, a `String`, the
bytes of plain data for `pData`, structures for `pNext`, `nothing` for null.
`module` is spelled `_module`. What Vulkan writes into a chain is read
through it, chained structures by their type:
`features[VkPhysicalDeviceVulkan12Features].shaderFloat16`. Where a function
takes a count and an array separately, pass `length(array)` yourself.

**An image of your own**, here a Float16 image that a compute shader writes
and the scene then samples:

```julia
using FrontPane: @vkstruct, @vkout, @vkcheck
image = @vkout VkImage vkCreateImage(window, window.device, @vkstruct(VkImageCreateInfo(
    imageType = VK_IMAGE_TYPE_2D, format = VK_FORMAT_R16G16B16A16_SFLOAT,
    extent = VkExtent3D(w, h, 1), mipLevels = 1, arrayLayers = 1, samples = VK_SAMPLE_COUNT_1_BIT,
    tiling = VK_IMAGE_TILING_OPTIMAL, usage = VK_IMAGE_USAGE_STORAGE_BIT | VK_IMAGE_USAGE_SAMPLED_BIT)), C_NULL)
requirements = @vkout VkMemoryRequirements vkGetImageMemoryRequirements(window, window.device, image)
memory = @vkout VkDeviceMemory vkAllocateMemory(window, window.device, @vkstruct(VkMemoryAllocateInfo(
    allocationSize = requirements.size,
    memoryTypeIndex = FrontPane.memory_type(window, requirements.memoryTypeBits,
                                            VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT))), C_NULL)
@vkcheck vkBindImageMemory(window, window.device, image, memory, 0)
view = @vkout VkImageView vkCreateImageView(window, window.device, @vkstruct(VkImageViewCreateInfo(
    image = image, viewType = VK_IMAGE_VIEW_TYPE_2D, format = VK_FORMAT_R16G16B16A16_SFLOAT,
    subresourceRange = VkImageSubresourceRange(VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1))), C_NULL)
field = TextureSlot(window, view, w, h; layout = VK_IMAGE_LAYOUT_GENERAL)
# In the first frame, move it to VK_IMAGE_LAYOUT_GENERAL with a barrier.
# When done: close(field), then vkDestroyImageView, vkDestroyImage and vkFreeMemory.
```

**Pipelines of your own** (compute, vertex input, other state) take the
SPIR-V of `compile_glsl` as `@vkstruct VkShaderModuleCreateInfo(pCode = SHADER)`.
Made with `FrontPane.pipeline_layout(window)`, the one layout of every
`GPUPipeline` and of the interface, they see the window's textures and
samplers with nothing to bind: `begin_commands!` binds them once for the
frame, to draw and to compute. Its 128 bytes of push constants are for every
stage, so `vkCmdPushConstants` takes `VK_SHADER_STAGE_ALL`.

A pipeline with descriptor sets of its own has its own layout, which begins
as the window's does: then the window's set stays bound, and only yours are
bound, from set 1:

```julia
layout = @vkout VkPipelineLayout vkCreatePipelineLayout(window, window.device,
    @vkstruct(VkPipelineLayoutCreateInfo(
        pSetLayouts = (FrontPane.texture_set_layout(window), my_set_layout),   # the window's is set 0
        pPushConstantRanges = VkPushConstantRange(VK_SHADER_STAGE_ALL, 0, 128))), C_NULL)   # as the window's
vkCmdBindDescriptorSets(commands, commands.command_buffer, VK_PIPELINE_BIND_POINT_COMPUTE, layout,
                        1, 1, Ref(my_set), 0, C_NULL)   # in a frame
```

Binding sets with a layout that begins otherwise unbinds the window's: bind
`FrontPane.texture_set(window)` again, as set 0 with
`FrontPane.pipeline_layout(window)`, before the next `draw_pipeline!` or
`draw_gui!`.

**Device features.** Every device has Vulkan 1.3 with dynamic rendering,
`synchronization2`, buffer device addresses, `scalarBlockLayout`,
`timelineSemaphore`, `samplerAnisotropy` and descriptor indexing, and the
[formats above](#which-formats-to-count-on); a GPU without them is not used,
and an on-screen window is drawn by the software renderer instead, with a
warning. Ask for anything else in `open_window`, with `device_features`,
`device_extensions`, `device_formats`, or `configure_device`, which decides
once it sees the device:

```julia
open_window(; device_features = (@vkstruct(VkPhysicalDeviceVulkan12Features(shaderFloat16 = true)),),
    configure_device = (vk, physical_device) ->       # optional extras: `nothing` to do without
        "VK_EXT_mesh_shader" in FrontPane.device_extension_names(vk, physical_device) ?
        (extensions = ["VK_EXT_mesh_shader"],
         features = @vkstruct(VkPhysicalDeviceMeshShaderFeaturesEXT(meshShader = true))) : nothing)
```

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
logs problems with `@error`; turn it on while you write Vulkan code.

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

### ⚡ Precompiling

Without it, the first frame waits a second or more for the compiler. Make
the application a package, and if `main` is type-stable end the module with
`precompile(main, (Vector{String},))` which
compiles every call it can reach. Otherwise run it in a PrecompileTools `@compile_workload`, under the
scoped values above, using every control.

## 💻 Platforms and threads

| System | |
|---|---|
| 🐧 Linux | Wayland where the compositor draws title bars (KDE Plasma), X11 elsewhere (GNOME); `FRONTPANE_BACKEND=wayland` or `x11` chooses. |
| 🪟 Windows | Win32. |
| 🍎 macOS 11+ | AppKit. The GPU is used on Apple silicon with macOS 26+, or with the Vulkan SDK installed; otherwise the software renderer. |

All of FrontPane can be called from any task on any thread. The one rule:
**use a given window from one task at a time.**
