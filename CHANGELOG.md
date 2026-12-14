# Release Notes

All notable changes to this package will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## Unreleased

### Added

- `icon` keyword of `open_window` and `WindowSettings`: a matrix of colors, such as a `Matrix{RGBA{N0f8}}`
  with straight alpha, shown for the window in the taskbar and the window switcher in place of the
  desktop's placeholder. Under Wayland where the compositor has `xdg-toplevel-icon-v1` (KDE Plasma does),
  under X11 and Windows; under macOS it is the application's icon in the Dock. One that is not square is
  centered in a square. It is at most 1024 pixels on either side. It can also be a list of images of
  several sizes, such as 16×16, 32×32 and 256×256, which the desktop picks from.
- Environment variable `FRONTPANE_VALIDATION`: `open_window`'s `validation` defaults to
  `FrontPane.VALIDATION[]` or it. The README lists it with `FRONTPANE_BACKEND`, under Platforms.
- `WindowSettings(; kwargs...)`: the keywords of `open_window` but `configure_device`, in one value, opened with
  `open_window(settings; configure_device)` or `open_window(body, settings)`. One can open many windows alike.
- `write_png(filename_or_io, image)`: writes any matrix of colors, such as a `screenshot`, as a PNG file
  marked sRGB, with straight alpha, 8 bits a channel: RGB if every pixel is opaque, RGBA otherwise, so
  `FileIO.load` reads back the same colors as `RGB{N0f8}` or `RGBA{N0f8}`. Rows are filtered adaptively and
  compressed by zlib at its default level. The same image always makes the same bytes.
- `Style` color `accent_hover`: a checked checkbox is drawn in it, in place of `accent`, while the mouse is
  over it, so that it shows a click would uncheck it as an unchecked one shows a click would check it.
- `scrollbar` keyword of `text_area!` and `selectable_text!`: `:auto` (the default) for scroll bars only
  while there is something to scroll, `:always`, or `:never`.
- `overscroll` keyword of `text_area!` and `selectable_text!`: with `overscroll = true` the wheel and the
  scroll bar scroll past the ends of the text, until one row of it is left in view, so that any row can be
  read at the same place on the screen.
- `text_area_height(window, area, rect; line_numbers, wrap, scrollbar, min_rows, max_rows)`: how high a
  text area as wide as `rect` has to be to show all of its text, for a box of text that is as high as its
  rows, or an editor that grows with what is typed.
- `enabled` keyword on every widget the user can change. A disabled widget is grayed out (with the new
  `Style` color `disabled` in place of `accent`), ignores the mouse and keyboard, and returns its value
  unchanged, but still blocks clicks to what is behind it. The text of a disabled `text_field!` or
  `text_area!` can still be selected and copied. `use_*!` on a disabled widget throws.
- `GPUTexture(window, width, height; format, usage)`: a texture with nothing in it, for render passes to draw
  to, of a color format or of a depth format, or for a use of your own given as Vulkan's `usage` flags. The
  depths of a pass are now a texture too, which shaders look up afterwards like any other.
- `FrontPane.pipeline_layout(window)`: the one pipeline layout of every `GPUPipeline` and of the interface,
  for pipelines made with Vulkan itself, which then have nothing to bind either.
- `dragged(window, button)`: how far the scene was dragged with a mouse button other than the left one,
  such as `Buttons.mouse_right` to pan. Widgets under the mouse react as usual meanwhile; only a drag with
  the left button, which is what they are used with, keeps them from it.
- `open_window(; device_formats)`: uses of formats beyond those every window has, as pairs such as
  `VK_FORMAT_D32_SFLOAT => VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT`. Only a graphics device that has
  them is used. `configure_device` can return `formats` too.
- Color glyphs of fonts, such as emoji, which `draw_text!` draws in their own colors, at the opacity of
  the text's color: those made of layers in the colors of a palette ('COLR' version 0 and 'CPAL' tables),
  blended in linear light; graphs of paints, with linear, radial and sweep gradients, transforms, clip boxes
  and every way of compositing ('COLR' version 1, as in the Noto Color Emoji of Fedora and of Chrome),
  interpolated and composited in linear light, as the OpenType spec has it; and PNG images ('CBLC' and
  'CBDT' tables, as in the Noto Color Emoji of Debian and Ubuntu), of the size HarfBuzz would choose, scaled
  to the size of the text in linear light. Their boxes are known before they are rendered, as those of
  other glyphs are. `FrontPane.layout_text` tells `place` which glyphs are in color, and
  `FrontPane.render_glyphs!` renders them, as it renders plain ones. A glyph with a layer, or a paint, in
  the color of the text is not drawn in color, but as its own outline, and so is one whose graph of paints
  is damaged, has a cycle, or is too deep or too big to draw, or takes too long to check.
- Emoji that are sequences of characters, such as flags, keycaps, skin tones and those joined by zero-width
  joiners, are drawn as the one glyph a face has for the sequence, from the face's 'GSUB' ligatures, as
  HarfBuzz matches them, and are one character to the caret. U+FE0F after a character asks for it in color,
  from the first face that has it so, and U+FE0E asks for it plain.
- Characters that Unicode has be invisible unless something knows what to do with them
  (Default_Ignorable_Code_Point), such as variation selectors, zero-width joiners and spaces, soft hyphens
  and the tags of flags, draw nothing and take no room, in any face, as in HarfBuzz.
- `FrontPane.LayoutOptions`, which `FrontPane.layout_text` and `FrontPane.text_pens!` take, for how text is
  laid out. With `color = false`, for what cannot draw color glyphs, a face whose glyph for a character is
  in color is taken not to have it, so that a later face's plain glyph, or the missing glyph box, is used.

### Changed

- The JuliaMono and DejaVu artifacts hold only the fonts the package uses, JuliaMono Regular and DejaVu
  Sans, with their licenses: 1.8 MB to download, not 27 MB, and 4 MB installed, not 57 MB. They are made
  by `font-artifacts/make.jl` from the fonts' releases and kept on this repository's `artifacts` release.
- `headless`, `software`, `validation` and `frame_limit` of `open_window` default to `nothing`, which is the
  scoped value where the window is opened. No frame limit is `frame_limit = typemax(Int)`, and
  `FrontPane.FRAME_LIMIT` is a `ScopedValue{Int}` that is `typemax(Int)` where it is not set.
- `FrontPane.layout_text` calls `place(face, glyph, color, x, y, width, height)`, with whether the glyph is
  in color.
- The window's atlas holds colors: `RGBA{N0f8}` with alpha multiplied in, in linear light, then
  sRGB-encoded, as a `VK_FORMAT_R8G8B8A8_SRGB` texture holds them. `add_to_atlas!` takes such an image,
  not a grayscale one: a white image with alpha is a mask in the vertex color, as a grayscale one was.
  `FrontPane.render_glyphs!` renders into `FrontPane.GlyphBitmaps` of such pixels, a plain glyph in white
  with its coverage as alpha.
- Only the rows of the atlas that have changed are uploaded, not all of it whenever a glyph is added.
- A `Vertex`'s `color` is an `RGBA{N0f8}`, 8-bit sRGB with straight alpha, not an `RGBA{Float32}`: a vertex is
  20 bytes, not 32, and the vertex shader decodes the color. `Vertex` still takes any `Colors.jl` color; its
  channels are clamped to 0 to 1 and rounded to 8 bits.
- The colors of `Style` are `RGBA{N0f8}`, as a `Vertex`'s is, not `RGBA{Float32}`. Any `Colors.jl` color can still
  be assigned to them; it is converted as `Vertex` converts it.
- A face's glyph that has nothing to draw for a character other than a space is passed over for a later
  face that draws the character. The blank digits that emoji fonts have for keycaps no longer hide those of
  the faces after them, so that digits after an emoji are seen.
- A color glyph does not change the face of the text: the spaces, punctuation and symbols after an emoji
  are those of the text before it, not the emoji font's.
- Pictographs from U+1F000 on, which are most emoji, no longer stay in the face of the text around them,
  but are the first face's that has them, as in browsers, so that a text font's plain smiley does not hide
  an emoji font's listed before it.
- `text_area!` and `selectable_text!` have their scroll bars only while there is something to scroll, and
  wrapped text then has the width of the bar too; `scrollbar = :always` is what they did before. While
  everything fits, the wheel over one is no longer its own: it scrolls the scroll area it is in, or is
  reported by `scrolled`.
- A window now uses a format only for what every graphics device can do with it, on every device alike,
  so that what works on the software renderer, in a test, works on a user's GPU. The formats and their uses
  are those Vulkan requires of every device, and a few more that desktop GPUs and nearly all phones have
  (`N0f16` looked up, drawn to and blended into, and depths of `VK_FORMAT_D32_SFLOAT`), listed in
  `open_window`'s documentation; a device without them is not used. `GPUTexture`, `GPUPipeline`, `draw_gui!` and `draw_texture!` throw an
  `ArgumentError` for any other use, which says what to open the window with (`device_formats`) to use it.
  What this changes:
  - Mixing the texels of `Float32` and `N0f16` textures, which is `SAMPLER_LINEAR`, mipmaps, and
    `draw_texture!` without `sampler = SAMPLER_NEAREST`, and blending into `Float32`, need `device_formats`:
    desktop GPUs can do both, many phones cannot. A picture of `VK_FORMAT_R32G32B32A32_SFLOAT` is made with
    `mipmaps = false`.
  - Textures of formats such as `VK_FORMAT_R16_SNORM`, `VK_FORMAT_X8_D24_UNORM_PACK32` depths, and storage
    images of formats other than those Vulkan requires, need `device_formats`.
  - A texture of depths is drawn by `draw_texture!` with `SAMPLER_NEAREST`.
  - `draw_texture!` throws for a texture of integers, and for `SAMPLER_SHADOW`.
  - `GPUTexture(window, width, height; usage)` takes only the usages of a texture; for others, make the
    image with Vulkan.
- A texture of numbers, `GPUTexture(window, data)`, has no mipmaps unless asked for with `mipmaps = true`. It
  had them unless its elements were integers. A picture still has them unless told otherwise.
- In a render pass that `begin_pass!` began for the window or for a texture, `draw_gui!` draws for the formats
  of that pass unless told, where its defaults were the window's formats whatever the pass; and `draw_gui!`
  and `draw_pipeline!` throw an `ArgumentError` for a pipeline that was made for other formats. The usual
  case: a pass to a texture without `depth` has no depths, and a pipeline that draws in it is made with
  `depth_format = VK_FORMAT_UNDEFINED`. Vulkan does not allow another, and neither the software renderer nor
  the validation layer said so.
- `window.depth_format` is `VK_FORMAT_D32_SFLOAT` on every device, where it was the most precise depth format
  the device had.
- With `validation = true`, the validation layer checks against a device that has no more formats than the
  window has, whatever the device at hand can do: it reports an image, a view, a pipeline or a descriptor set
  made with Vulkan itself that uses a format for more, also on the software renderer. Format queries made
  through the window once it is open (`vkGetPhysicalDeviceFormatProperties` and the like) answer the same;
  `configure_device` sees the device as it is.
- There are two kinds of thing in the window's array of textures, in place of three types of texture: a
  `GPUTexture`, an image that the window makes and destroys, and a `TextureSlot`, a place for an image view
  of your own. `RenderTexture` is removed: `RenderTexture(window, w, h)` is now `GPUTexture(window, w, h)`
  with a second `GPUTexture(window, w, h; format = window.depth_format)` for its depths, given to the pass as
  `begin_pass!(commands, texture; depth)`. A pass without `depth` has no depth image.
- `ViewTexture` is renamed `TextureSlot`, and `CustomSampler` is renamed `SamplerSlot`, whose `VkSampler` is
  its field `sampler`, not `handle`. `AbstractGPUTexture` is removed: `draw_texture!` takes a `GPUTexture` or
  a `TextureSlot`.
- The window's arrays of textures and samplers are bound once for a frame, by `begin_commands!`, for drawing
  and for compute, rather than by every `draw_pipeline!` and `draw_gui!`. Every `GPUPipeline` now has the
  same `layout`, the window's, whose push constants are for every stage: a `vkCmdPushConstants` of your own
  with it takes `VK_SHADER_STAGE_ALL`. A layout of your own keeps the window's set bound if it begins the
  same: `FrontPane.texture_set_layout(window)` as set 0 and
  `VkPushConstantRange(VK_SHADER_STAGE_ALL, 0, 128)`. After binding sets with any other layout, bind
  `FrontPane.texture_set(window)` again before `draw_pipeline!` or `draw_gui!`.
