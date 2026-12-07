# FrontPane

> [!NOTE]
> This package was vibe coded with [Claude Code](https://claude.com/claude-code).
>
> It has not been released yet, so the API may still change a lot.

FrontPane is for Julia desktop applications that draw a **3D scene with
Vulkan** and put a **2D user interface** over it. It gives you:

- 🪟 **A window with Vulkan ready to use** on Linux (Wayland and X11), Windows
  and macOS, or a headless, software-rendered one for tests.
- 🎛️ **Immediate-mode widgets**: buttons, sliders, and more.
  Each is a function you call every frame.
- ✏️ **2D drawing and text**: rectangles, triangles, images, and text in any
  TrueType or OpenType font, over whatever the application renders.
- 🧊 **A small 3D layer**: GPU buffers, pipelines from GLSL, textures, render
  passes to textures, and Vulkan's whole C API beneath them.
- 🖱️ **Input** from any thread: keyboard, mouse, input methods, clipboard,
  drag and drop, file dialogs.

**Contents:** [📦 Install](#-install) · [🚀 Your first window](#-your-first-window) ·
[🔁 How a frame works](#-how-a-frame-works) · [🎛️ Building the interface](#️-building-the-interface) ·
[✏️ Drawing shapes, images and text](#️-drawing-shapes-images-and-text) ·
[🧊 Adding a 3D scene](#-adding-a-3d-scene) · [🖼️ Textures](#️-textures) ·
[🎮 Controlling the 3D view](#-controlling-the-3d-view) · [🎚️ Render passes](#️-render-passes) ·
[🔧 Vulkan from Julia](#-vulkan-from-julia) · [📨 Events](#-events) ·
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

            area = Rect(0.02, 0.02, 0.4, 0.2)    # x, y, w, h in fractions of the window size
            background!(window, area)
            rows = Rows(inset(area, 0.01), 0.05; gap = 0.01)
            speed = slider!(window, ID(1), row!(rows), speed, 0:0.25:4; name = "Speed")[]
            paused = checkbox!(window, ID(2), row!(rows), "Paused", paused)[]
            button!(window, ID(3), row!(rows), "Reset") && (speed = 1.0)

            draw_text!(window, "Speed: $speed", 20, window.size[2] - 40; size = 18window.scale)
            end_drawing!(window)                 # draw the frame and show it
        end
    end
end

main()
```

## 🔁 How a frame works

1. `begin_drawing!(window)` takes in the input that has arrived and updates
   `window.size`, `window.scale`, `window.time` and `window.dt`.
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
| `text_area!(window, id, rect, area; line_numbers, wrap, indent_with_tab, name)` | An editor for text of many lines; see below. |
| `selectable_text!(window, id, rect, area; line_numbers, wrap)` | The same, read-only: a log or a file to read and copy. |
| `color_picker!(window, id, rect, color; name)` | A swatch that opens a popup with a color wheel and a hex field. |
| `file_picker!(window, id, rect, label, paths; save, folders, multiple, filters)` | A button that asks for files; see below. |
| `scroll!(window, id, area, offset) do rows ... end` | Content of any height, in rows, with a scroll bar; returns the new offset. Or `begin_scroll!` / `end_scroll!`. |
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
state.offset = scroll!(window, ID(LIST), area, state.offset; name = "Files") do rows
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
| `add_to_atlas!(window, image)` | Add a grayscale image to the window's atlas; returns its `PixelRect`. |

**Which picture function?** `draw_image!` copies its image every frame, for
pictures that change. A picture that stays the same is cheaper as a
`GPUTexture`, made once and drawn with `draw_texture!`. `add_to_atlas!` is
for one-channel masks such as icons: it adds the image to the window's
grayscale **atlas**, which holds the glyphs too; use the rectangle it returns
as the `u, v` texel coordinates of `draw_tri!` vertices, whose color it masks.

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
**array of samplers**, which say how to look one up. A texture is known by
its **`index`**, passed with the draw call as a buffer's address; a shader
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
| `CustomSampler(window, my_vk_sampler).index` | Your own `VkSampler`: a border color, mirroring, ... |

**Which texture do I want?**

| You have... | Use |
|---|---|
| A picture (a PNG, a `Matrix{<:Colorant}`) | `GPUTexture(window, image)` |
| Numbers: heights, lookup tables, simulation data | `GPUTexture(window, data)` with `Float16`, `Float32`, `UInt8`, ... elements |
| Something the GPU should draw | `RenderTexture(window, width, height; format)` |
| An image you made with Vulkan | `ViewTexture(window, view, width, height)` |

The `VK_FORMAT_...` constants come from `using FrontPane.LibVulkan`.

### Pictures

`GPUTexture(window, image; mipmaps = true, srgb = true, premultiplied = false, format)`
stores colors as 8-bit sRGB, and shaders get them in linear light with alpha
multiplied in. `srgb = false` is for pictures of numbers, such as normal
maps; `premultiplied = true` for images with alpha multiplied in (Cairo's).
`format` can also be `VK_FORMAT_R16G16B16A16_SFLOAT` or `_R32G32B32A32_SFLOAT`,
floats in linear light, not clamped to 1. `write_texture!(texture, image)`
replaces the contents; it waits for the GPU, so for a picture that changes
every frame use `draw_image!` or a `RenderTexture`.

### Numbers, and Float16 textures

A matrix of plain numbers, or of tuples of 2 or 4 of them, makes a texture
whose texels reach the shader bit for bit. The element type picks the format:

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
`VK_FORMAT_B10G11R11_UFLOAT_PACK32` for `UInt32`s. If the device cannot use
a format as asked (some cannot mix 32-bit floats), an `ArgumentError` says so.

### Drawing to a texture: a 3D view in a panel

`begin_pass!(commands, texture)` begins a render pass to a `RenderTexture`;
after `end_pass!`, shaders and the interface can look it up. That puts a 3D
view in a panel:

```julia
view = RenderTexture(window, 512, 512)                       # once

begin_drawing!(window)
draw_texture!(window, view, PixelRect(20, 20, 512, 512))     # where it goes in the interface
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

`RenderTexture(window, width, height; format = window.color_format, depth = true)`
has a depth image and the window's color format by default, so pipelines
made for the window draw to it too. `begin_pass!(commands, texture; background)`
clears to a color, by default `window.background`, or with `nothing` keeps
what is there. Outside its passes the image (`texture.handle`) is in
`VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL`. For HDR, post-processing or data,
give another format and make its pipelines with `GPUPipeline(...;
color_format = texture.format)`: say, the scene to a `R16G16B16A16_SFLOAT`
texture, then a pass to the window that reads `images[hdr.index]` and
tone-maps it. A pass must not read the texture it draws to. To resize,
`close` it and make another.

### Your own Vulkan images

For anything else (a texture a compute shader writes, a shadow map, a format
of your choosing) make the image with Vulkan ([example](#-vulkan-from-julia))
and give its view an index with `ViewTexture(window, view, width, height)`.
A shadow map is then read with `sampler2DShadow(images[i], samplers[6])`.
The image needs `VK_IMAGE_USAGE_SAMPLED_BIT` and must be in
`VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL` (or the `layout` you give) whenever
a shader reads it: you record the barriers. The view stays yours, as does a
`CustomSampler`'s `VkSampler`: `close` frees only the index, so close first.

## 🎨 Colors

Colors come in two encodings, and FrontPane converts between them for you
everywhere except in your own shaders:

- **sRGB-encoded, straight alpha**: what `Colors.jl` colors, color pickers,
  PNG files and hex codes hold. Steps in it look even to the eye, so it is
  how colors are chosen and stored.
- **Linear light, alpha multiplied in**: what shaders compute with. Light
  adds up and mixes correctly only here, so lighting, blending, filtering
  and mipmaps all work in it.

| Where the color is | What it is |
|---|---|
| `draw_rect!`, `draw_text!`, `Vertex`, `window.background`, `window.gui.style` | A `Colors.jl` color; FrontPane converts it |
| `draw_image!(window, image, x, y)`, `screenshot(window)` | `Colors.jl` colors, sRGB, straight alpha |
| `color_picker!`'s color | `RGB{Float32}`, sRGB |
| `GPUTexture(window, image)` of colors | Stored as sRGB; a shader reads linear light, alpha multiplied in |
| `GPUTexture(window, data)` of numbers, or colors with `srgb = false` | The numbers as they are |
| What a fragment shader writes; a `RenderTexture`; `FrontPane.clear_value(r, g, b, a)` | Linear light, alpha multiplied in |
| Numbers you pass in push constants or buffers | Whatever you send: convert them |

The window's image has an sRGB format, so the GPU encodes what shaders
write, and interface colors are blended over the scene in linear light.

**A color for a shader**, from a `Colors.jl` color, as a `vec4`:

```julia
using Colors
linear(x) = x <= 0.04045f0 ? x / 12.92f0 : ((x + 0.055f0) / 1.055f0)^2.4f0
function shader_color(color::Colorant)          # -> NTuple{4,Float32}, a vec4
    c = convert(RGBA{Float32}, color)
    return (linear(c.r) * c.alpha, linear(c.g) * c.alpha, linear(c.b) * c.alpha, c.alpha)
end

struct Constants
    transform::NTuple{16,Float32}               # mat4
    tint::NTuple{4,Float32}                     # vec4
end
draw_pipeline!(commands.command_buffer, pipeline,
               Constants(transform, shader_color(state.tint)); vertices = 36)
```

Light in the shader, then write the result as it is. With `blend = true`,
write the color with its alpha multiplied in:

```glsl
vec3 lit = constants.tint.rgb * max(dot(normal, light), 0.0) + 0.05;
out_color = vec4(lit * opacity, opacity);
```

Pictures in shaders need no converting: `texture(...)` of a color
`GPUTexture` gives linear light. A normal map or other picture of numbers is
made with `srgb = false` and read as it was stored.

**A color map**, for heights, temperatures or any number: a row of colors
in a texture, looked up with `SAMPLER_LINEAR`, which mixes neighbors in
linear light:

```julia
colormap = GPUTexture(window, permutedims(range(colorant"navy", colorant"gold"; length = 256));
                      mipmaps = false)
```

```glsl
float t = clamp((height - constants.low) / (constants.high - constants.low), 0.0, 1.0);
vec4 color = texture(sampler2D(images[constants.colormap], samplers[1]), vec2(t, 0.5));
```

**Brighter than white.** The window holds colors from 0 to 1; anything
brighter is clipped. For HDR, draw the scene to a `RenderTexture` with
`format = VK_FORMAT_R16G16B16A16_SFLOAT`, then in the window's pass draw a
full-screen triangle that reads it and maps it into range:

```glsl
vec3 hdr = texture(sampler2D(images[constants.scene], samplers[0]), in_uv).rgb * constants.exposure;
out_color = vec4(hdr / (1.0 + hdr), 1.0);                    // Reinhard's tone mapping
```

**The interface's look** is a `Style` of `Colors.jl` colors, assignable at
any time: `window.gui.style.accent = colorant"orange"`. Its fields are
`panel`, `widget`, `hover`, `accent`, `selection`, `field`, `border`, `text`
and `dim_text`.

## 🎮 Controlling the 3D view

During a frame, these give the application the input that the interface did
not take, so a click on a button does not also turn the camera:

```julia
pressed(window, Buttons.key_space) && (paused = !paused)   # keys and mouse buttons; not while typing
shortcut_pressed(window, Buttons.key_s; command = true) && save(scene)   # Ctrl+S, Cmd+S on macOS
_, dy = scrolled(window)                                   # not over a scroll area or text area
dx, _ = dragged(window)                                    # from a press not on the interface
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

## 🎚️ Render passes

Between `begin_commands!` and `submit_commands!` no render pass is in
progress unless you begin one, so a frame can hold anything: copies and
compute, shadow maps, passes to your own images, and a final pass of your
own to the window's image. Passes use Vulkan's dynamic rendering, so there
are no render pass or framebuffer objects.

| | |
|---|---|
| `begin_pass!(commands)` | The window's pass: its image and depth image, cleared to `window.background`. |
| `begin_pass!(commands, texture::RenderTexture; background)` | A pass to a `RenderTexture`. |
| `begin_pass!(commands, info)` | A pass of your own, from a `VkRenderingInfo` made with `@vkstruct`. |
| `end_pass!(commands)` | Needed between passes, and before commands that cannot be in one. `submit_commands!` ends the last. |
| `draw_gui!(commands; color_format, depth_format, samples)` | The interface, in the pass in progress, whatever its formats. |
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
field = ViewTexture(window, view, w, h; layout = VK_IMAGE_LAYOUT_GENERAL)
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
`timelineSemaphore`, `samplerAnisotropy` and descriptor indexing. Ask for
anything else in `open_window`, with `device_features`, `device_extensions`,
or `configure_device`, which decides once it sees the device:

```julia
open_window(; device_features = (@vkstruct(VkPhysicalDeviceVulkan12Features(shaderFloat16 = true)),),
    configure_device = (vk, physical_device) ->       # optional extras: `nothing` to do without
        "VK_EXT_mesh_shader" in FrontPane.device_extension_names(vk, physical_device) ?
        (extensions = ["VK_EXT_mesh_shader"],
         features = @vkstruct(VkPhysicalDeviceMeshShaderFeaturesEXT(meshShader = true))) : nothing)
```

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
`precompile(main, ())` (or `(Vector{String},)` for `main(args)`), which
compiles every call it can reach. Otherwise run it in a PrecompileTools `@compile_workload`, under the
scoped values above or with a headless, software window, using every control.

## 💻 Platforms and threads

| System | |
|---|---|
| 🐧 Linux | Wayland where the compositor draws title bars (KDE Plasma), X11 elsewhere (GNOME); `FRONTPANE_BACKEND=wayland` or `x11` chooses. Input methods through text-input v3 on Wayland, XIM on X11. File dialogs through the XDG desktop portal. |
| 🪟 Windows | Win32, with the system's input method and file dialog. |
| 🍎 macOS 11+ | AppKit. The GPU is used on Apple silicon with macOS 26+, or with the Vulkan SDK installed; otherwise the software renderer. |

All of FrontPane can be called from any task on any thread. The one rule:
**use a given window from one task at a time.**
