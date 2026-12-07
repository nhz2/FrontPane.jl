# Release Notes

All notable changes to this package will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## Unreleased

### Added

- `enabled` keyword on every widget the user can change. A disabled widget is grayed out (with the new
  `Style` color `disabled` in place of `accent`), ignores the mouse and keyboard, and returns its value
  unchanged, but still blocks clicks to what is behind it. The text of a disabled `text_field!` or
  `text_area!` can still be selected and copied. `use_*!` on a disabled widget throws.
- `FrontPane.pipeline_layout(window)`: the one pipeline layout of every `GPUPipeline` and of the interface,
  for pipelines made with Vulkan itself, which then have nothing to bind either.

### Changed

- The window's arrays of textures and samplers are bound once for a frame, by `begin_commands!`, for drawing
  and for compute, rather than by every `draw_pipeline!` and `draw_gui!`. Every `GPUPipeline` now has the
  same `layout`, the window's, whose push constants are for every stage: a `vkCmdPushConstants` of your own
  with it takes `VK_SHADER_STAGE_ALL`. A layout of your own keeps the window's set bound if it begins the
  same: `FrontPane.texture_set_layout(window)` as set 0 and
  `VkPushConstantRange(VK_SHADER_STAGE_ALL, 0, 128)`. After binding sets with any other layout, bind
  `FrontPane.texture_set(window)` again before `draw_pipeline!` or `draw_gui!`.
