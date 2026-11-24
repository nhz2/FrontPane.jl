# Release Notes

All notable changes to this package will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## Unreleased

### Changed

<<<<<<< HEAD
- `@vkstruct` returns a `VkStructRef`, a `Ref` to the structure that also holds
  what its pointer fields point at. Pass it to Vulkan directly, without
  `Ref(...)`, and read the structure with `[]`. Pointer fields take anything
  `ccall` would pass (a `Vector`, a `Ref`, a `String`, a `Vector{String}`,
  another `@vkstruct` or a vector of them); they are converted with
  `cconvert` and kept alive whenever the structure is passed to C, so no
  `GC.@preserve` is needed. An empty vector is no longer a null pointer.
- `begin_pass!(commands, info)` takes a `Ref{VkRenderingInfo}`, such as a
  `@vkstruct`, as well as a `VkRenderingInfo`.
- A `Ref` to a `RenderingAttachment`, or a vector of them, can be passed where
  Vulkan takes a pointer to `VkRenderingAttachmentInfo`s.
=======
- No Vulkan loader comes with OpenWindows any more, and VulkanCore is no longer
  used. Vulkan's C API is `OpenWindows.LibVulkan`, made from Vulkan's registry
  when OpenWindows is precompiled. Its functions take the window as their first
  argument, `vkCmdDraw(window, command_buffer, 3, 1, 0, 0)`, and are called
  through that window's table of function pointers (`OpenWindows.VulkanFunctions`).
- The software renderer, Lavapipe, is used without a Vulkan loader, unless
  `validation = true` asks for the validation layers. It no longer needs a
  loader of version 1.3.234 or newer.
- On macOS without the Vulkan SDK, MoltenVK is used without a loader.
- `configure_device` is called with the instance's Vulkan functions and the
  physical device, and `device_extension_names` takes the two.
- Unions such as `VkClearValue` are aligned as in C, so structures that hold one,
  such as `VkRenderingAttachmentInfo`, can be used as they are.
>>>>>>> origin/worktree-no-bundled-loader
