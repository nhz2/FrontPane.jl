# Release Notes

All notable changes to this package will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## Unreleased

### Added

- `enabled` keyword on every widget the user can change. A disabled widget is grayed out (with the new
  `Style` color `disabled` in place of `accent`), ignores the mouse and keyboard, and returns its value
  unchanged, but still blocks clicks to what is behind it. The text of a disabled `text_field!` or
  `text_area!` can still be selected and copied. `use_*!` on a disabled widget throws.
- `GPUTexture(window, width, height; format, usage)`: a texture with nothing in it, for render passes to draw
  to, of a color format or of a depth format, or for a use of your own given as Vulkan's `usage` flags. The
  depths of a pass are now a texture too, which shaders look up afterwards like any other.
- `FrontPane.pipeline_layout(window)`: the one pipeline layout of every `GPUPipeline` and of the interface,
  for pipelines made with Vulkan itself, which then have nothing to bind either.

### Changed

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
