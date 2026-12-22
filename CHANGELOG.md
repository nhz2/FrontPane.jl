# Release Notes

All notable changes to this package will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## Unreleased

## [v0.2.0](https://github.com/nhz2/FrontPane.jl/tree/v0.2.0) - 2026-12-22

### Breaking

- `GPUBuffer` is in the GPU's own memory, which the CPU does not see; it no
  longer has a `pointer`, and `write_buffer!` no longer takes one. It can
  also hold the arguments of indirect draws and dispatches.
- `CPUBuffer` is memory the CPU reads and writes, mapped at `buffer.pointer`,
  which shaders do not use. `write_buffer!(buffer, data; offset)`,
  `read_buffer!(data, buffer; offset)` and `read_buffer(buffer, T; offset, count)`
  copy into and out of all or part of one.
- `copy_buffer!(commands, dst, src; dst_offset, src_offset, bytes)` records a
  copy between buffers of either kind in the frame, and
  `fill_buffer!(commands, dst, value::UInt32; offset, bytes)` a fill of one.
- Every frame ends with a barrier that makes what it wrote visible to the CPU.

### Added

- `request_frame_info!(window)` asks for an `EventTags.frame_info` event that
  tells when the current frame was presented, on Wayland. `feed_frame_info!`
  feeds one, for tests.
- `window.frame` is the number of the current frame.

## [v0.1.0](https://github.com/nhz2/FrontPane.jl/tree/v0.1.0) - 2026-12-17

- Initial release
