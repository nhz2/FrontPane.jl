# Release Notes

All notable changes to this package will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## Unreleased

### Changed

- No Vulkan loader comes with OpenWindows any more, and VulkanCore is no longer
  used. Vulkan's C API is `OpenWindows.LibVulkan`, made from Vulkan's registry
  when OpenWindows is precompiled. Its functions take the window as their first
  argument, `vkCmdDraw(window, command_buffer, 3, 1, 0, 0)`, and are called
  through that window's table of function pointers (`OpenWindows.VulkanFunctions`).
- The software renderer, Lavapipe, is used without a Vulkan loader, unless
  `validation = true` asks for the validation layers. It no longer needs a
  loader of version 1.3.234 or newer.
- Lavapipe is the headless build of Lavapipe_headless_jll, which links against
  no window-system libraries, so OpenWindows no longer depends on Expat_jll,
  Xorg_libxcb_jll, Xorg_libxshmfence_jll or Xorg_libXrandr_jll.
- The X11 backend uses the system's libX11, libXext, libXi and libXcursor, as
  the Wayland backend uses the system's libwayland, so OpenWindows no longer
  depends on Xorg_libX11_jll, Xorg_libXext_jll, Xorg_libXi_jll or
  Xorg_libXcursor_jll. `XLOCALEDIR` is no longer set.
- Vulkan's registry is an artifact of OpenWindows, the archive
  Vulkan_Headers_jll is built from, rather than that package, which brought
  Pkg (and libcurl, libgit2 and OpenSSL) into programs built with OpenWindows.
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
  `OpenWindows.VkChain`: the structure, everything it points at and the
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
  `@vkout` and `@vklist` give chains for such structures. `OpenWindows.VkCView`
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

### Added

- `OpenWindows.copy_to_mapped!` and `OpenWindows.copy_from_mapped!` copy arrays
  to and from memory Vulkan has mapped, keeping Julia's side alive as `ccall`
  would.
- `OpenWindows.memory_type` finds the index of a memory type for memory of an
  application's own.

### Removed

- `OpenWindows.RenderingAttachment`: write `VkRenderingAttachmentInfo(...)` in
  the `@vkstruct` of the `VkRenderingInfo`, or `@vkstruct VkRenderingAttachmentInfo(...)`.
