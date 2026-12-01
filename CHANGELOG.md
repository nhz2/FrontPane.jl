# Release Notes

All notable changes to this package will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## Unreleased

### Added

- `RenderTexture(window, width, height; format, depth, filter, repeat)`: a
  texture that render passes draw to, and `AbstractGPUTexture`, which it and
  `GPUTexture` are. Its `format` can be any color format the graphics device
  can draw to and look colors up in, checked when it is made, such as
  `VK_FORMAT_R16G16B16A16_SFLOAT` for colors brighter than white.
- `is_srgb(texture)`: whether a `GPUTexture` holds colors or numbers.
- `GPUTexture(window, image; premultiplied)` and `write_texture!(texture,
  image; srgb, premultiplied)` say what the image's colors are: with alpha
  apart (`Colors.jl`'s colors) or multiplied in (Cairo's), and sRGB-encoded
  or numbers.
- `hovered(window, id)`: whether the mouse is over the widget `id`, as the
  widget itself sees it, known before the widget is drawn in a frame as well
  as after. For tooltips, hints and highlighting what a widget stands for.
- `open_window(; maximized = true)` opens the window maximized. `size` is
  then the size it goes back to when restored. The Gallery opens so.
- `feed_drop!(window, paths_or_text, id)` drops on the drop target `id`, and
  `feed_drag!(window, id; text, paths)` drags over it, as `feed_click!` clicks
  a widget: at the middle of it.

### Changed

- A texture that is drawn to is a `RenderTexture`: `GPUTexture(window, width,
  height)` is now `RenderTexture(window, width, height)`, and
  `begin_pass!(commands, texture)` takes only a `RenderTexture`. A
  `GPUTexture` is made from an image only.
- Every texture holds colors with alpha multiplied in, in linear light, and
  shaders get them so; `draw_texture!` draws every texture so. A `GPUTexture`'s
  image is converted as it is copied. The smaller copies of a texture with
  mipmaps no longer darken its edges where it is transparent.
- `write_texture!` takes only a `GPUTexture`, of any colors, which it
  converts, and no longer copies what is given into a texture that is drawn
  to as if that held 8-bit RGBA.
- A headless window's `color_format` is `VK_FORMAT_B8G8R8A8_SRGB`, which most
  windows have, rather than `VK_FORMAT_R8G8B8A8_SRGB`. `screenshot` returns
  the same colors.
- `checkbox!`, `slider!`, `choice!`, `text_field!` and `color_picker!`
  return a `WidgetResult` instead of the value: `result[]` is the value, and
  `result.in_edit` and `result.edit_done` say whether the user is in the
  middle of changing it (holding a slider, typing in a text field) and
  whether they finished an edit that changed it in this frame, for undo
  steps and for work too slow to do while a slider is dragged. Add `[]` to keep the old behavior:
  `speed = slider!(...)[]`. `button!` still returns a `Bool`.
- `draw_image!(window, texture, rect)` is now `draw_texture!(window, texture,
  rect)`. `draw_image!` is only for a matrix of colors, drawn unscaled at
  `(x, y)`. `draw_texture!` takes a `crop`, the part of the texture to draw.

- `fit_text(window, text)` is now `text_box(window, text)`, which returns a
  `Rect` at `(0, 0)` instead of a `(width, height)` tuple, and whose
  `padding` is 0 unless given: pass `padding = window.gui.style.padding` for
  the old default.
- `default_font()` is now the constant `JULIAMONO`, like `DEJAVU_SANS`.
- `feed_drag!(window)`, with no place, is now `feed_drag_end!(window)`, as
  the event is `EventTags.drag_end`.
- The mouse functions say whether they are about the pointer's position or
  about how far a locked mouse moved: `feed_motion!` is now
  `feed_mouse_position!`, `feed_mouse_moved!` is `feed_locked_motion!`,
  `mouse_moved` is `locked_motion`, and `event.motion` is
  `event.locked_motion`.
- `done_drawing!` is now `end_drawing!`, to pair with `begin_drawing!` as
  `end_pass!` does with `begin_pass!` and `end_scroll!` with `begin_scroll!`.
- A rectangle in pixels is now a `PixelRect`, and `Rect` is one relative to
  the window, in fractions of its width and height. They were both `Rect`.
  The drawing functions (`draw_rect!`, `push_clip!`, `draw_image!`,
  `start_text_input!`) take a `PixelRect`, and `append_texture!` returns one.
  Widgets, `background!`, `block_mouse!`, `drop_target!` and scroll areas take
  a `Rect`. The layout functions (`inset`, `cut_*`, `split_*`, `Rows`) take
  either and give back the kind they were given; `Rows` is `Rows{R}`.
  `pixel_rect` takes only a `Rect` and `relative_rect` only a `PixelRect`.
- The package is now called FrontPane (it was OpenWindows). The environment
  variables are renamed to match: `FRONTPANE_BACKEND`, `FRONTPANE_TEST_DISPLAY`,
  `FRONTPANE_TEST_VALIDATION` and `FRONTPANE_TEST_MAIN_THREAD_DRIVER`. The
  Wayland app ID and X11 window class are now `frontpane`.
- No Vulkan loader comes with FrontPane any more, and VulkanCore is no longer
  used. Vulkan's C API is `FrontPane.LibVulkan`, made from Vulkan's registry
  when FrontPane is precompiled. Its functions take the window as their first
  argument, `vkCmdDraw(window, command_buffer, 3, 1, 0, 0)`, and are called
  through that window's table of function pointers (`FrontPane.VulkanFunctions`).
- The software renderer, Lavapipe, is used without a Vulkan loader, unless
  `validation = true` asks for the validation layers. It no longer needs a
  loader of version 1.3.234 or newer.
- Lavapipe is the headless build of Lavapipe_headless_jll, which links against
  no window-system libraries, so FrontPane no longer depends on Expat_jll,
  Xorg_libxcb_jll, Xorg_libxshmfence_jll or Xorg_libXrandr_jll.
- The X11 backend uses the system's libX11, libXext, libXi and libXcursor, as
  the Wayland backend uses the system's libwayland, so FrontPane no longer
  depends on Xorg_libX11_jll, Xorg_libXext_jll, Xorg_libXi_jll or
  Xorg_libXcursor_jll. `XLOCALEDIR` is no longer set.
- Vulkan's registry is an artifact of FrontPane, the archive
  Vulkan_Headers_jll is built from, rather than that package, which brought
  Pkg (and libcurl, libgit2 and OpenSSL) into programs built with FrontPane.
- On macOS without the Vulkan SDK, MoltenVK is used without a loader.
- `configure_device` is called with the instance's Vulkan functions and the
  physical device, and `device_extension_names` takes the two.
- Each Vulkan handle is a type of its own, a struct around the driver's
  pointer: a `VkImage` given where a `VkBuffer` belongs is an error. A null
  handle is written `VkBuffer(C_NULL)`, and `isnull(handle)` tells one.
- Vulkan's enumerations and flags are integers, as in C, and their values are
  integer constants: `VkFormat` is `UInt32`, `VkResult` is `Int32`, and 64-bit
  flags such as `VkAccessFlags2` are `UInt64`.
- Vulkan structures that point at anything or have an `sType` are abstract
  types with no Julia values, laid out by `@vkstruct`. It returns an
  `FrontPane.VkChain`: the structure, everything it points at and the
  structures chained to it, copied into one block of memory, whose addresses
  are written when it is passed to Vulkan. So nothing needs `GC.@preserve`,
  and the type of the result has only the structure in it, whatever it points
  at. Plain structures (`VkExtent2D`, `VkPhysicalDeviceFeatures`) are Julia
  structs as before, and `@vkstruct` returns them as they are.
- `@vkstruct` fills in the count of every array given, checks a count given
  with it, and checks that what is given to `pNext` extends the structure.
  Structures it points at, or that are chained to it, are written in place,
  `pNext = VkPhysicalDeviceVulkan12Features(...)`.
- What Vulkan writes into a chain is read through it: `chain.field`, and
  `chain[VkPhysicalDeviceVulkan12Features].field` for one chained to it.
  `@vkout` and `@vklist` give chains for such structures. `FrontPane.VkCView`
  reads structures in Vulkan's own memory, as in a callback.
- `begin_pass!(commands, info)` takes a `VkChain{VkRenderingInfo}`.
- Names that Vulkan writes into fixed-size `char` arrays, such as
  `deviceName` and `extensionName`, read as `String`s. String parameters of
  Vulkan functions are C strings, checked for NULs.
- `@vkstruct` sets bit fields of plain structures by name, such as the `mask`
  of a `VkAccelerationStructureInstanceKHR`.
- Inside `@vkstruct`, arrays of structures can be comprehensions,
  `pBindings = [VkDescriptorSetLayoutBinding(binding = i, ...) for i in 0:2]`,
  and unions are written with the member meant, `VkClearValue(color = ...)`.
- Positions, lengths and amounts are `Float64` instead of `Float32`:
  `Event`'s `mouse`, `motion` and `scroll`, `window.mouse`, `window.scale`, the
  fields of `Rect` and `Rows`, `Style`'s `font_size`, `padding` and
  `scrollbar_width`, `FontMetrics`, and what `measure_text`, `draw_text!`,
  `scrolled`, `dragged` and `mouse_moved` return. `Vertex` and colors stay
  `Float32`, as the GPU reads them.
- A `Font` is plain Julia data, read from the font file once, and holds no
  FreeType objects: it needs no closing (`close(font)` and `isopen(font)` are
  gone) and can be shared between windows and tasks. FreeType is used only to
  render glyphs that are not in a window's atlas yet, and nothing of it is
  kept between calls.
- `measure_text(font, text; size)` takes the font instead of the window, and
  needs no window: layout is done in Julia from the font's own tables.
- `default_font()` returns the same `Font` every time.
- The default font is JuliaMono Regular (version 0.63.2), a monospaced font,
  instead of DejaVu Sans. Text in the default font is wider than it was, and
  its line height is 18 pixels at 14 pixels rather than 17. DejaVu Sans is
  still bundled, as `DEJAVU_SANS`.
- `font_metrics` rounds the ascent, descent and line height itself; the line
  height is never less than the ascent plus the descent, as it was at most
  sizes before (13 + 4 > 16 for DejaVu Sans at 14 pixels).
- The atlas keeps glyphs by face, identified by a SHA-256 of the font file and
  the face's index, rather than by `Font` object: fonts made again from the same
  file share glyphs, and the atlas keeps no font alive. A new `Font` each frame
  no longer fills the atlas until it is full.
- Bitmaps embedded in fonts are not used; glyphs are always rendered from
  their outlines.
- Text that is not valid UTF-8 is drawn with "missing glyph" boxes where it
  used to throw.
- `draw_text!` and `measure_text` lay text out on one line: `'\n'`, `'\r'`,
  `"\r\n"` (as one) and Unicode's other line breaks (`'\v'`, `'\f'`, U+0085,
  U+2028, U+2029) are laid out as spaces, and the height is always the line
  height. Splitting text into lines is up to the caller. Widgets draw their
  text this way, so a label or text field given text with line breaks in it
  stays one line high. A tab moves to the next tab stop, four spaces apart, and
  other control characters take no room; these all used to be drawn as
  "missing glyph" boxes, and `'\n'` started a new line.
- Text fields keep pasted line breaks and tabs, where they used to turn them
  into spaces.

### Added

- `measure_ink(font, text; size) -> PixelRect` and `ink_box(window, text) -> Rect`:
  the box the glyphs of a text actually cover, relative to where it is drawn,
  for centering text by how it looks or framing it tightly.
- `get_clipboard_paths(window)` and `set_clipboard_paths!(window, paths)`:
  files and folders on the clipboard, as a file manager copies and pastes
  them, on Windows, macOS, X11 and Wayland.
- Drag and drop from other programs: text and files can be dropped on a
  window, on Windows, macOS, X11 and Wayland. `drop_target!(window, id, rect;
  text, paths)` says where each frame, and returns whether something it takes
  is being dragged over it and the drops on it since the last frame.
  `text_field!` takes dropped text. Underneath are the new event tags
  `EventTags.drag`, `EventTags.drag_end`, `EventTags.drop_text` and
  `EventTags.drop_paths`, and the new `Event` fields `paths`, `target` and
  `position`. `feed_drag!` and `feed_drop!` feed them, as for tests.
- `Font(fonts::Font...)` combines fonts into one whose faces are tried in turn
  for each character, so that later faces fill in what earlier ones lack.
  Spaces, punctuation, numbers, symbols and combining marks stay in the face of
  the text around them.
- `Font(path; index)` reads a face of a font collection (`.ttc`).
- `clear_atlas!(window)` empties the window's atlas, which otherwise only grows.
- `DEJAVU_SANS`, the bundled DejaVu Sans, for proportional text.
- Kerning and combining marks from OpenType's `GPOS` table: pair kerning, and
  marks attached to letters and stacked on other marks, chosen by script and
  applied with their lookup flags as HarfBuzz does. An accent typed after a
  capital now sits on it instead of in it, and fonts that kern only in `GPOS`
  (most recent ones) are kerned.

- `FrontPane.copy_to_mapped!` and `FrontPane.copy_from_mapped!` copy arrays
  to and from memory Vulkan has mapped, keeping Julia's side alive as `ccall`
  would.
- `FrontPane.memory_type` finds the index of a memory type for memory of an
  application's own.

### Fixed

- A frame that was ended with `begin_commands!` and then dropped by the next
  `begin_drawing!` no longer loses the glyphs added in it: the atlas is
  uploaded again with the next frame.
- Making a texture no longer fails `juliac --trim`'s verification: the error
  for a `filter` other than `:linear` or `:nearest` called `repr`.

### Removed

- `FrontPane.RenderingAttachment`: write `VkRenderingAttachmentInfo(...)` in
  the `@vkstruct` of the `VkRenderingInfo`, or `@vkstruct VkRenderingAttachmentInfo(...)`.
