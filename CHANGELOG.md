# Release Notes

All notable changes to this package will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## Unreleased

### Added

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

### Changed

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
