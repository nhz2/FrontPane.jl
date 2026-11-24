# Release Notes

All notable changes to this package will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## Unreleased

### Changed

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
