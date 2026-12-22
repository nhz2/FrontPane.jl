# What an application needs to draw a scene of its own under the interface:
# memory on the GPU, a way to copy data into it, a pipeline made from two
# shaders, and a call that draws with it.
#
# These are deliberately few and plain. They do not rebuild the older style of
# graphics API, where the vertex layout is described to the pipeline and
# buffers and textures are bound before every draw. Here a shader is simply
# told where its data is: a `GPUBuffer` has an address, the address goes to
# the shader with the draw call, and the shader reads what it wants from it.
# Anything these do not cover is done with Vulkan's C API directly, on the
# handles that the objects and the window expose.
#
# Data gets to and from the GPU as in any Vulkan program: the CPU reads and
# writes memory that it sees (a `CPUBuffer`), and the GPU copies between
# that and its own memory (a `GPUBuffer`) with copy commands recorded in a
# frame (`copy_buffer!`).

"""
    GPUBuffer(window, bytes::Integer) -> GPUBuffer
    GPUBuffer(window, data::AbstractArray) -> GPUBuffer

A buffer in the GPU's own memory, which shaders read and write: `bytes` bytes
whose contents are not defined yet, or a copy of `data`.

The CPU does not see this memory. Data gets into it and out of it as copies
made by the GPU, recorded in a frame with [`copy_buffer!`](@ref), from and to
a [`CPUBuffer`](@ref), which the CPU does see:

- to give shaders data, write it into a `CPUBuffer` with [`write_buffer!`](@ref),
  and copy that into the `GPUBuffer` with `copy_buffer!` before the commands
  that use it;
- to get back what a shader wrote, copy the `GPUBuffer` into a `CPUBuffer`
  with `copy_buffer!`, and read that with [`read_buffer!`](@ref) once
  [`submit_commands!`](@ref) has returned.

`GPUBuffer(window, data)` makes the buffer and copies `data` into it
straight away, through staging memory of its own: it submits that copy to the
GPU by itself, apart from any frame, and returns once the GPU has made it.
That is for data a buffer starts out with; data that changes goes the way
above, in the frames that use it. A buffer can be made at any time, also
while a frame is being recorded.

A shader gets at the memory through its address, `buffer.address`, which is
passed along with a draw call ([`draw_pipeline!`](@ref)). In GLSL the address
is declared as a reference to a block that says what is stored there:

```glsl
#extension GL_EXT_buffer_reference : require
struct Vertex { vec4 position; vec4 color; };
layout(buffer_reference, std430) readonly buffer Vertices { Vertex vertex[]; };
layout(push_constant) uniform Constants { mat4 transform; Vertices vertices; } constants;

void main() {
    Vertex v = constants.vertices.vertex[gl_VertexIndex];
    gl_Position = constants.transform * v.position;
}
```

The elements of `data` must be laid out as the shader expects them. With
`std430` that is the case for `Float32`, `Int32`, `UInt32` and for structures
of them whose size is a multiple of 16 bytes, such as two `NTuple{4,Float32}`.
With `scalar` in its place, and `#extension GL_EXT_scalar_block_layout : require`,
a block is laid out as Julia lays out a structure of numbers and tuples of
numbers, so a `vec3` is an `NTuple{3,Float32}` and nothing has to be padded.

# Fields
- `address::UInt64`: where shaders see the memory.
- `size::Int`: in bytes.
- `handle::VkBuffer`: for use with Vulkan's C API. The buffer can also be used
  as a vertex, index, uniform or storage buffer, hold the arguments of an
  indirect draw or dispatch (`vkCmdDrawIndirect`, `vkCmdDispatchIndirect`),
  and be copied to and from.

The buffer is destroyed by `close(buffer)`, or with its window.
"""
GPUBuffer(window::Window, bytes::Integer) = _gpu_buffer!(_open_graphics(window), bytes)

# A `GPUBuffer` of `g`'s window, which is added to its list of buffers.
function _gpu_buffer!(g::Graphics, bytes::Integer)
    usage = VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT | VK_BUFFER_USAGE_STORAGE_BUFFER_BIT |
            VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT | VK_BUFFER_USAGE_VERTEX_BUFFER_BIT |
            VK_BUFFER_USAGE_INDEX_BUFFER_BIT | VK_BUFFER_USAGE_INDIRECT_BUFFER_BIT |
            VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT
    return _make_buffer(g, bytes, usage) do requirements
        kind = _memory_type(g, g.physical_device, requirements.memoryTypeBits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT)
        flags = @vkstruct VkMemoryAllocateFlagsInfo(flags = VK_MEMORY_ALLOCATE_DEVICE_ADDRESS_BIT)
        return kind, flags
    end
end

function GPUBuffer(window::Window, data::AbstractArray{T}) where {T}
    _check_plain(T)
    buffer = _gpu_buffer!(_open_graphics(window), length(data) * sizeof(T))
    try
        _upload!(buffer, data)
    catch
        close(buffer)
        rethrow()
    end
    return buffer
end

"""
    CPUBuffer(window, bytes::Integer) -> CPUBuffer
    CPUBuffer(window, data::AbstractArray) -> CPUBuffer

A buffer that the CPU reads and writes, `bytes` bytes whose contents are not
defined yet, or a copy of `data`: in the computer's main memory, which stays
mapped at `buffer.pointer` for as long as the buffer lives. It is where data
for a [`GPUBuffer`](@ref) is put, and where data from one is copied back to,
by the copies of [`copy_buffer!`](@ref), which the GPU makes.
[`write_buffer!`](@ref) and [`read_buffer!`](@ref) copy into it and out of it
on the CPU, as does anything that writes to or reads from `buffer.pointer`.
Shaders do not use it.

The GPU uses the memory only while [`submit_commands!`](@ref) runs, which
returns once the GPU has finished the frame. At any other time the CPU may
read and write it, also while the frame is recorded, as the frame's commands
do not run until it is submitted. So a copy recorded in a frame copies what is
in the buffer when the frame is submitted, not when the copy is recorded, and
one `CPUBuffer` can be written and copied from every frame.

Where the GPU has it, the memory is cached by the CPU, so that reading it is
as fast as reading any other memory.

Code of your own that writes to `buffer.pointer` with non-temporal stores,
which are not ordered as other writes are, must end them with a fence
(`sfence` on x86) before the frame is submitted, as Vulkan asks. A `memcpy`
that uses them, as `write_buffer!` may for large copies, does so itself.

# Fields
- `pointer::Ptr{Cvoid}`: where the CPU sees the memory.
- `size::Int`: in bytes.
- `handle::VkBuffer`: for use with Vulkan's C API. The buffer can be copied to
  and from.

The buffer is destroyed by `close(buffer)`, or with its window.
"""
CPUBuffer(window::Window, bytes::Integer) = _cpu_buffer!(_open_graphics(window), bytes)
CPUBuffer(window::Window, data::AbstractArray) = _cpu_buffer!(_open_graphics(window), data)

# A `CPUBuffer` of `g`'s window, of `bytes` bytes or a copy of `data`, which is
# added to its list of buffers.
function _cpu_buffer!(g::Graphics, bytes::Integer)
    usage = VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT
    return _make_buffer(g, bytes, usage) do requirements
        # Coherent, so that nothing has to be flushed; cached if it can be.
        coherent = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT
        kind = something(
            _find_memory_type(g, g.physical_device, requirements.memoryTypeBits,
                              coherent | VK_MEMORY_PROPERTY_HOST_CACHED_BIT),
            _memory_type(g, g.physical_device, requirements.memoryTypeBits, coherent))
        return kind, nothing
    end
end

function _cpu_buffer!(g::Graphics, data::AbstractArray{T}) where {T}
    _check_plain(T)
    buffer = _cpu_buffer!(g, length(data) * sizeof(T))
    try
        _copy_to_mapped!(buffer.pointer, data)
    catch
        close(buffer)
        rethrow()
    end
    return buffer
end

function _open_graphics(window::Window)
    window.open || throw(ArgumentError("the window is closed"))
    return window.graphics
end

# A buffer of `bytes` bytes for `usage`, in the memory type that
# `memory(requirements)` gives, with what goes in the `pNext` of its
# allocation.
function _make_buffer(memory::F, g::Graphics, bytes::Integer, usage) where {F}
    bytes > 0 || throw(ArgumentError("a buffer needs a size of at least one byte"))
    device = g.device
    info = @vkstruct VkBufferCreateInfo(size = bytes, usage = usage, sharingMode = VK_SHARING_MODE_EXCLUSIVE)
    handle = @vkout VkBuffer vkCreateBuffer(g, device, info, C_NULL)
    allocation = VkDeviceMemory(C_NULL)
    try
        requirements = @vkout VkMemoryRequirements vkGetBufferMemoryRequirements(g, device, handle)
        kind, next = memory(requirements)
        info = next === nothing ?
            @vkstruct(VkMemoryAllocateInfo(allocationSize = requirements.size, memoryTypeIndex = kind)) :
            @vkstruct(VkMemoryAllocateInfo(allocationSize = requirements.size, memoryTypeIndex = kind, pNext = next))
        allocation = @vkout VkDeviceMemory vkAllocateMemory(g, device, info, C_NULL)
        @vkcheck vkBindBufferMemory(g, device, handle, allocation, 0)
        vk = g.vk::VulkanFunctions
        if next === nothing
            pointer = @vkout Ptr{Cvoid} vkMapMemory(g, device, allocation, 0, bytes, 0)
            buffer = CPUBuffer(handle, allocation, pointer, Int(bytes), device, vk, g.cpu_buffers, g, true)
            push!(g.cpu_buffers, buffer)
        else
            address = vkGetBufferDeviceAddress(g, device, @vkstruct(VkBufferDeviceAddressInfo(buffer = handle)))
            buffer = GPUBuffer(handle, allocation, Int(bytes), UInt64(address), device, vk, g.buffers, g, true)
            push!(g.buffers, buffer)
        end
        return buffer
    catch
        vkDestroyBuffer(g, device, handle, C_NULL)
        vkFreeMemory(g, device, allocation, C_NULL)
        rethrow()
    end
end

# Copy `data` into the whole of a new `buffer`, by a copy of the GPU's of its
# own, and wait for it.
function _upload!(buffer::GPUBuffer, data::AbstractArray)
    bytes = buffer.size
    g = buffer.graphics::Graphics
    staging = _cpu_buffer!(g, data)
    try
        _run_commands(g) do cmd
            vkCmdCopyBuffer(g, cmd, staging.handle, buffer.handle, 1, Ref(VkBufferCopy(0, 0, bytes)))
        end
    finally
        close(staging)
    end
    return
end

"""
    write_buffer!(buffer::CPUBuffer, data::AbstractArray; offset = 0) -> buffer

Copy `data`, an array of plain data, into the buffer, `offset` bytes from its
start, leaving the rest of the buffer as it was. To copy part of an array,
pass a view of it, such as `view(data, 5:8)`.

This is a copy on the CPU, done when it returns. For a frame to give the data
to shaders, it copies it on to a [`GPUBuffer`](@ref) with
[`copy_buffer!`](@ref).

`data`'s elements must be laid out in memory as those of an `Array` of
the same size are: one after another, in column-major order, as in an
`Array`, a `Memory`, or a contiguous view or reinterpretation of one. Its
memory is reached as `ccall` reaches it, with `Base.cconvert(Ptr{T}, data)`.
"""
function write_buffer!(buffer::CPUBuffer, data::AbstractArray{T}; offset::Integer = 0) where {T}
    _check_plain(T)
    bytes = length(data) * sizeof(T)
    _check_range(buffer, offset, bytes)
    bytes == 0 || _copy_to_mapped!(buffer.pointer + offset, data)
    return buffer
end

"""
    read_buffer!(data::AbstractArray, buffer::CPUBuffer; offset = 0) -> data

Copy `length(data)` elements' worth of bytes from the buffer, starting
`offset` bytes from its start, into `data`, an array of plain data. To fill
part of an array, pass a view of it.

This is a copy on the CPU, done when it returns. What a frame copied into the
buffer, with [`copy_buffer!`](@ref), is there once
[`submit_commands!`](@ref) has returned.

`data` must be laid out as [`write_buffer!`](@ref) describes.
"""
function read_buffer!(data::AbstractArray{T}, buffer::CPUBuffer; offset::Integer = 0) where {T}
    _check_plain(T)
    bytes = length(data) * sizeof(T)
    _check_range(buffer, offset, bytes)
    bytes == 0 && return data
    return _copy_from_c!(data, buffer.pointer + offset)
end

"""
    read_buffer(buffer::CPUBuffer, T = UInt8; offset = 0, count) -> Vector{T}

Copy `count` elements of type `T` from the buffer, starting `offset` bytes
from its start, into a new vector, as [`read_buffer!`](@ref) does: by default
as many as fit between `offset` and the end of the buffer, so
`read_buffer(buffer, Float32)` is the whole buffer as `Float32`s.
"""
function read_buffer(buffer::CPUBuffer, ::Type{T} = UInt8; offset::Integer = 0,
                     count::Union{Nothing,Integer} = nothing) where {T}
    _check_plain(T)
    sizeof(T) > 0 || throw(ArgumentError("`$T` takes no bytes, so there is nothing to read"))
    count = something(count, max(buffer.size - offset, 0) ÷ sizeof(T))
    count >= 0 || throw(ArgumentError("cannot read $count elements"))
    return read_buffer!(Vector{T}(undef, count), buffer; offset)
end

"""
    copy_buffer!(commands::Commands, dst, src;
                 dst_offset = 0, src_offset = 0, bytes = src.size - src_offset) -> dst

Record a copy of `bytes` bytes from `src`, starting `src_offset` bytes from
its start, to `dst`, starting `dst_offset` bytes from its start, as a command
of the frame. Each is a [`GPUBuffer`](@ref) or a [`CPUBuffer`](@ref) of the
frame's window; by default the copy is of the rest of `src`, from
`src_offset` on.

The GPU makes the copy when it runs the frame, in [`submit_commands!`](@ref):
what the frame's commands before it do with `dst`, they do with what was
there, and those after it see the copy. It is recorded outside render passes,
as Vulkan copies are: between [`begin_commands!`](@ref) and the first
[`begin_pass!`](@ref), or after an [`end_pass!`](@ref). Within one buffer, the
two ranges may not overlap.

To give shaders new data each frame, keep a `CPUBuffer` beside the
`GPUBuffer`, write the data into it, and copy it on before the render pass:

```julia
vertices = GPUBuffer(window, sizeof(data))      # once
staging = CPUBuffer(window, sizeof(data))

write_buffer!(staging, data)                    # each frame
commands = begin_commands!(window)
if commands !== nothing
    copy_buffer!(commands, vertices, staging)
    begin_pass!(commands)
    draw_pipeline!(commands.command_buffer, pipeline, Constants(transform, vertices.address);
                   vertices = length(data))
    draw_gui!(commands)
    submit_commands!(commands)
end
```

To read what a shader wrote, copy it into a `CPUBuffer` after the commands
that wrote it, and read that once the frame is over:

```julia
copy_buffer!(commands, readback, results)
submit_commands!(commands)
read_buffer(readback, Float32)
```
"""
function copy_buffer!(commands::Commands, dst::Union{GPUBuffer,CPUBuffer}, src::Union{GPUBuffer,CPUBuffer};
                      dst_offset::Integer = 0, src_offset::Integer = 0,
                      bytes::Union{Nothing,Integer} = nothing)
    _check_transfer(commands, dst, src)
    if bytes === nothing
        _check_range(src, src_offset, 0, "the source")
        bytes = src.size - src_offset
    end
    bytes >= 0 || throw(ArgumentError("cannot copy $bytes bytes"))
    _check_range(src, src_offset, bytes, "the source")
    _check_range(dst, dst_offset, bytes, "the destination")
    dst === src && bytes > 0 && src_offset < dst_offset + bytes && dst_offset < src_offset + bytes &&
        throw(ArgumentError("the ranges copied from and to overlap"))
    bytes == 0 && return dst            # Vulkan copies at least a byte
    g = commands.window.graphics
    cmd = commands.command_buffer
    _before_transfer!(g, cmd)
    vkCmdCopyBuffer(g, cmd, src.handle, dst.handle, 1, Ref(VkBufferCopy(src_offset, dst_offset, bytes)))
    _after_transfer!(g, cmd)
    return dst
end

"""
    fill_buffer!(commands::Commands, dst, value::UInt32; offset = 0, bytes = dst.size - offset) -> dst

Record a command of the frame that fills `bytes` bytes of `dst`, a
[`GPUBuffer`](@ref) or a [`CPUBuffer`](@ref), from `offset` bytes from its
start, with `value` over and over. `fill_buffer!(commands, counters, UInt32(0))`
zeroes a buffer; for another type of 4 bytes, reinterpret it:
`fill_buffer!(commands, depths, reinterpret(UInt32, 1.0f0))` sets every
`Float32` of one to 1.

Vulkan fills whole 4-byte words, so `offset` and `bytes` must be multiples
of 4. Like [`copy_buffer!`](@ref), the fill comes after the frame's commands
before it and before those after it, and is recorded outside render passes.
"""
function fill_buffer!(commands::Commands, dst::Union{GPUBuffer,CPUBuffer}, value::UInt32;
                      offset::Integer = 0, bytes::Union{Nothing,Integer} = nothing)
    _check_transfer(commands, dst)
    if bytes === nothing
        _check_range(dst, offset, 0, "the buffer")
        bytes = dst.size - offset
    end
    bytes >= 0 || throw(ArgumentError("cannot fill $bytes bytes"))
    _check_range(dst, offset, bytes, "the buffer")
    offset % 4 == 0 && bytes % 4 == 0 || throw(ArgumentError(
        "Vulkan fills whole 4-byte words, so the offset, $offset, and the bytes, $bytes, must be multiples of 4"))
    bytes == 0 && return dst
    g = commands.window.graphics
    cmd = commands.command_buffer
    _before_transfer!(g, cmd)
    vkCmdFillBuffer(g, cmd, dst.handle, offset, bytes, value)
    _after_transfer!(g, cmd)
    return dst
end

# What Vulkan asks of a copy or fill recorded with `commands`, so that a
# mistake is an error here rather than undefined behavior.
function _check_transfer(commands::Commands, buffers::Union{GPUBuffer,CPUBuffer}...)
    _check_frame(commands)
    window = commands.window
    for buffer in buffers
        buffer.open || throw(ArgumentError("the buffer is closed"))
        buffer.graphics === window.graphics || throw(ArgumentError("the buffer belongs to another window"))
    end
    window.in_pass && throw(ArgumentError(
        "a render pass is in progress, and copies and fills are recorded outside them; end it with `end_pass!` first"))
    return
end

# Around a copy or fill: after what the commands before it do with the
# buffers, so that what they wrote is what is copied and what they read is
# read before it is written over; and before what the commands after it do.
_before_transfer!(g, cmd) =
    _memory_barrier!(g, cmd, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, VK_ACCESS_MEMORY_WRITE_BIT,
                     VK_PIPELINE_STAGE_TRANSFER_BIT, VK_ACCESS_TRANSFER_READ_BIT | VK_ACCESS_TRANSFER_WRITE_BIT)
_after_transfer!(g, cmd) =
    _memory_barrier!(g, cmd, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_ACCESS_TRANSFER_WRITE_BIT,
                     VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_MEMORY_WRITE_BIT)

_check_plain(::Type{T}) where {T} =
    isbitstype(T) || throw(ArgumentError("only plain data can be copied to and from the GPU, not $T"))

# `what` names the buffer in the message.
function _check_range(buffer::Union{GPUBuffer,CPUBuffer}, offset::Integer, bytes::Integer,
                      what::String = "the buffer")
    buffer.open || throw(ArgumentError("$what is closed"))
    offset >= 0 || throw(ArgumentError("the offset into $what, $offset, is negative"))
    offset <= buffer.size || throw(ArgumentError(
        "the offset into $what, $offset, is past its end, at $(buffer.size) bytes"))
    offset + bytes <= buffer.size || throw(ArgumentError(
        "$bytes bytes from an offset of $offset do not fit in $what, of $(buffer.size) bytes"))
    return
end

"""
    GPUTexture(window, image::AbstractMatrix{<:Colorant}; format, srgb = true, premultiplied = false,
               mipmaps = true) -> GPUTexture
    GPUTexture(window, data::AbstractMatrix; format, mipmaps = false) -> GPUTexture
    GPUTexture(window, width, height; format = window.color_format, usage) -> GPUTexture

A picture on the GPU that shaders can look up: an image that the window makes
and destroys. It is made from a matrix on the CPU, as a copy of `image` or
`data`, `[1, 1]` being its top-left texel, which [`write_texture!`](@ref)
replaces; or with nothing in it, of `width` by `height` texels, for the GPU
to draw to (see "Drawn to" below). An image of your own made with Vulkan, or
another view of this one, is given a place among the textures by
[`TextureSlot`](@ref).

A shader gets at the texture through its number, `texture.index`, which is
passed along with a draw call ([`draw_pipeline!`](@ref)) as the address of a
[`GPUBuffer`](@ref) is. Every texture of the window is an
element of one array of images, and next to it is an array of samplers,
which say how to look an image up: between texels or not, repeating or not
(see [`SAMPLER_LINEAR`](@ref)). A shader combines one of each as it looks up.
A [`GPUPipeline`](@ref)'s shaders declare the two arrays, in GLSL:

```glsl
#extension GL_EXT_nonuniform_qualifier : require
layout(set = 0, binding = 0) uniform texture2D images[];
layout(set = 0, binding = 1) uniform sampler samplers[];
layout(push_constant) uniform Constants { mat4 transform; uint picture; } constants;

void main() {
    out_color = texture(sampler2D(images[constants.picture], samplers[2]), in_uv);   // SAMPLER_ANISOTROPIC
}
```

There is nothing to bind. Texture coordinates run from `(0, 0)` at the
top-left corner of the picture to `(1, 1)` at the bottom-right. An index that
differs from one pixel or one vertex to the next, rather than from one draw to
the next, is written `images[nonuniformEXT(index)]`.

# Colors

A matrix of `Colors.jl` colors makes a texture of colors. A shader gets them
in linear light with their alpha multiplied in, whatever `image` held: the
picture is stored so.

- `format`: how a texel is stored.
  - `VK_FORMAT_R8G8B8A8_SRGB`, the default: 8 bits a channel, sRGB-encoded,
    for pictures.
  - `VK_FORMAT_R8G8B8A8_UNORM`, the default with `srgb = false`: 8 bits a
    channel as they are.
  - `VK_FORMAT_R16G16B16A16_SFLOAT` or `VK_FORMAT_R32G32B32A32_SFLOAT`:
    half or single precision floats in linear light, not clamped to 1, for
    colors brighter than white, such as an environment map. Half floats
    take half the memory, and can be mixed in every window; single floats
    are made with `mipmaps = false` and looked up with `SAMPLER_NEAREST`,
    unless the window was opened for mixing them (see below).
- `srgb = true`: `image` holds sRGB-encoded colors, as `Colors.jl` colors are,
  and they are decoded to linear light. With `false` the numbers in it are
  taken as they are, for pictures that hold something else, such as
  directions. [`is_srgb`](@ref) tells which a texture was made with.
- `premultiplied = false`: `image`'s colors have their alpha apart from them,
  as `Colors.jl` colors do. With `true` it is already multiplied in, as in
  Cairo's images: into the sRGB-encoded colors if `srgb`.

# Numbers

A matrix of plain numbers, or of tuples of 2 or 4 of them, makes a texture of
numbers, which reach the shader bit for bit, with no conversion: a height
map, a lookup table, a field from a simulation. The element type picks the
format:

| Element | Format | GLSL |
|---|---|---|
| `Float16`, `NTuple{2,Float16}`, `NTuple{4,Float16}` | `VK_FORMAT_R16_SFLOAT`, `_R16G16_`, `_R16G16B16A16_` | `texture2D` |
| `Float32`, and tuples of it | `VK_FORMAT_R32_SFLOAT`, ... | `texture2D` |
| `N0f8`, `N0f16`, and tuples of them | `VK_FORMAT_R8_UNORM`, `VK_FORMAT_R16_UNORM`, ...: 0 to 1 | `texture2D` |
| `UInt8`, `UInt16`, `UInt32`, and tuples of them | `VK_FORMAT_R8_UINT`, ... | `utexture2D` |
| `Int8`, `Int16`, `Int32`, and tuples of them | `VK_FORMAT_R8_SINT`, ... | `itexture2D` |

A texture with one or two channels reads as `vec4(r, 0, 0, 1)` or
`vec4(r, g, 0, 1)`. `format` can name another format whose texels have the
size of the elements, such as `VK_FORMAT_R8G8B8A8_SRGB` for `NTuple{4,UInt8}`
that are sRGB-encoded already, or one of the packed formats of 32 bits, such
as `VK_FORMAT_B10G11R11_UFLOAT_PACK32` for `UInt32`s.

A texture of integers is looked up in an array declared with the type of
its texels, at the same binding, which is allowed, and with
`SAMPLER_NEAREST`, as integers cannot be mixed:

```glsl
layout(set = 0, binding = 0) uniform utexture2D uimages[];
uint id = texelFetch(usampler2D(uimages[constants.ids], samplers[0]), ivec2(x, y), 0).r;
```

# From a matrix of either

`mipmaps` makes smaller copies of the picture, which a sampler that mixes
texels uses where the picture is drawn small, so that it does not flicker
there. A picture has them unless told otherwise. Numbers have none unless
asked for, and then the format must be one that can be mixed and drawn to:
not integers and, unless the window was opened for mixing them, not `N0f16`
or `Float32`.

# Formats on every device

Graphics devices differ in what they can do with a format. So that what
works in a test, on the software renderer, works on every GPU, a window uses
a format only for what every device can do with it, listed under "What every
window has" in [`open_window`](@ref), and any other use is an
`ArgumentError`, on every device. In short:

- 8-bit colors, `N0f8` and `Float16`: everything.
- `N0f16`: looked up, drawn to and blended into, not mixed.
- `Float32`: looked up and drawn to, not mixed or blended into.
- Integers: looked up and drawn to, never mixed or blended into.
- Depths: looked up, not mixed.
- Other formats, such as `VK_FORMAT_R16_SNORM`: not at all.

"Mixed" is a lookup with a sampler such as `SAMPLER_LINEAR`, and mipmaps;
what is not mixed is looked up with `SAMPLER_NEAREST` or `texelFetch`. For
more, open the window with `device_formats`: only a device that can do it is
then used. Desktop GPUs mix `N0f16` and `Float32` and blend into `Float32`,
and many phones do not:

```julia
open_window(; device_formats = (
    VK_FORMAT_R32_SFLOAT => VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT,))
```

Data that a shader reads by index, with nothing mixed, can be
in a [`GPUBuffer`](@ref) instead, which holds any plain data.

# Drawn to

`GPUTexture(window, width, height)` makes a texture with nothing in it yet,
for render passes to draw to:
[`begin_pass!(commands, texture)`](@ref begin_pass!) begins one that draws
to it instead of to the window. After the pass, shaders look up what was
drawn through `texture.index`, as in any texture, in the passes that follow,
in the same frame and in later ones: the view of a second camera, a scene to
work over with another shader, or a 3D view to show in a panel of the
interface with [`draw_texture!`](@ref). A pass must not look up a texture it
draws to.

- `format = window.color_format`: what a texel holds. The default is what the
  window's own render pass draws to, so one [`GPUPipeline`](@ref) draws in
  both. Another, such as `VK_FORMAT_R16G16B16A16_SFLOAT` for colors brighter
  than white, needs pipelines made for it. A format of depths, which is
  `window.depth_format` (`VK_FORMAT_D32_SFLOAT`) or `VK_FORMAT_D16_UNORM`,
  makes the depth image of a pass, given to `begin_pass!` as its `depth`.
  Shaders look the depths up afterwards as they do colors, in the red
  channel and with `SAMPLER_NEAREST`, or compare them with `SAMPLER_SHADOW`.
- `usage`: what the image is made for, in Vulkan's `VK_IMAGE_USAGE_...` flags.
  The default is what a render pass needs, `VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT`,
  or `VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT` for a format of depths.
  Others are for commands of your own, such as `VK_IMAGE_USAGE_STORAGE_BIT`
  for an image that a compute shader writes. Being looked up and being
  copied to and from (`SAMPLED`, `TRANSFER_DST`, `TRANSFER_SRC`) are always added.
  The format must be one that every window has for the use, or that this
  one was opened for.

A texture of colors starts out transparent, and one of depths at 1, the
farthest. What is drawn has its alpha multiplied in, as everything drawn
has, so the interface draws such a texture as it does any other.

# Fields
- `index::UInt32`: the texture's place in the array.
- `width::Int`, `height::Int`: in texels.
- `handle::VkImage`, `view::VkImageView`, `format::VkFormat`, `usage::UInt32`:
  for use with Vulkan's C API. The view is of the whole image. The image is
  in the layout `VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL`, except during a
  pass that draws to it; commands of your own that move it to another layout
  move it back.

The texture is destroyed by `close(texture)`, or with its window; its index is
then given to a texture that is made later. A window takes a few thousand
textures at a time, fewer on some graphics devices.
"""
function GPUTexture(window::Window, image::AbstractMatrix{<:Colorant}; srgb::Bool = true,
                    format::VkFormat = srgb ? VK_FORMAT_R8G8B8A8_SRGB : VK_FORMAT_R8G8B8A8_UNORM,
                    mipmaps::Bool = true, premultiplied::Bool = false)
    window.open || throw(ArgumentError("the window is closed"))
    _check_color_format(format)
    return _gpu_texture(window, _color_rows(image, srgb, premultiplied, format), format, srgb, mipmaps)
end

function GPUTexture(window::Window, data::AbstractMatrix{T}; format::VkFormat = _data_format(T),
                    mipmaps::Bool = false) where {T}
    window.open || throw(ArgumentError("the window is closed"))
    _check_data(T, format)
    return _gpu_texture(window, _data_rows(data), format, false, mipmaps)
end

# Make a texture from `rows`, its texels row after row, as the GPU takes them.
function _gpu_texture(window::Window, rows::Matrix, format::VkFormat, srgb::Bool, mipmaps::Bool)
    width, height = size(rows)
    _check_texture_size(window, width, height)
    g = window.graphics
    levels = mipmaps ? ndigits(max(width, height); base = 2) : 1
    if levels > 1
        _check_format(g, format, FORMAT_MIPMAPS, "a texture with smaller copies of itself (`mipmaps`, which " *
                      "a picture has unless it is given `mipmaps = false`)")
    else
        _check_format(g, format, _flags(VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT), "a texture")
    end
    _check_texture_room(g)
    handle, memory, view = _create_image(g, format, width, height, _ALWAYS_USAGE,
                                         VK_IMAGE_ASPECT_COLOR_BIT; levels)
    try
        _fill_texture!(g, handle, width, height, levels, rows)
        return _register_texture!(g, handle, memory, view, width, height, levels, format, _ALWAYS_USAGE, srgb)
    catch
        vkDestroyImageView(g, g.device, view, C_NULL)
        vkDestroyImage(g, g.device, handle, C_NULL)
        vkFreeMemory(g, g.device, memory, C_NULL)
        rethrow()
    end
end

# What every texture's image can be used for: to be looked up, and to be
# copied to and from.
const _ALWAYS_USAGE = _flags(VK_IMAGE_USAGE_SAMPLED_BIT) | _flags(VK_IMAGE_USAGE_TRANSFER_DST_BIT) |
                      _flags(VK_IMAGE_USAGE_TRANSFER_SRC_BIT)

# Give the image's view a place in the array of textures, and the window the
# texture to destroy with itself.
function _register_texture!(g::Graphics, handle::VkImage, memory::VkDeviceMemory, view::VkImageView,
                            width::Integer, height::Integer, levels::Integer, format::VkFormat,
                            usage::UInt32, srgb::Bool)
    index = _texture_index!(g, view)
    texture = GPUTexture(handle, memory, view, index, Int(width), Int(height), Int(levels), format, usage,
                         srgb, _format_uses(g, format), format in INTEGER_FORMATS, g, true)
    push!(g.textures, texture)
    return texture
end

# The formats of depths that a texture can have. Those with a stencil too
# are left out: a view of both cannot be looked up.
const _DEPTH_FORMATS = (VK_FORMAT_D16_UNORM, VK_FORMAT_X8_D24_UNORM_PACK32, VK_FORMAT_D32_SFLOAT)
const _STENCIL_FORMATS = (VK_FORMAT_S8_UINT, VK_FORMAT_D16_UNORM_S8_UINT, VK_FORMAT_D24_UNORM_S8_UINT,
                          VK_FORMAT_D32_SFLOAT_S8_UINT)
_is_depth(format::VkFormat) = format in _DEPTH_FORMATS

function GPUTexture(window::Window, width::Integer, height::Integer;
                    format::VkFormat = window.color_format,
                    usage::Integer = _is_depth(format) ? VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT :
                                                         VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT)
    window.open || throw(ArgumentError("the window is closed"))
    _check_texture_size(window, width, height)
    format in _STENCIL_FORMATS && throw(ArgumentError(
        "a texture cannot be of `$(_format_name(format))`, which has a stencil; make the image with Vulkan, " *
        "and give a view of its depths to `TextureSlot`"))
    g = window.graphics
    usage = _flags(usage) | _ALWAYS_USAGE
    _check_texture_usage(usage)
    _check_format(g, format, _usage_format_uses(usage), "a texture with this `usage`")
    properties = Ref{VkImageFormatProperties}()
    vkGetPhysicalDeviceImageFormatProperties(g, g.physical_device, format, VK_IMAGE_TYPE_2D,
        VK_IMAGE_TILING_OPTIMAL, usage, 0, properties) == VK_SUCCESS || throw(ArgumentError(
        "the graphics device has no images of `$(_format_name(format))` for this use (`usage` $(repr(usage)))"))
    _check_texture_room(g)
    depth = _is_depth(format)
    handle, memory, view = _create_image(g, format, width, height, usage,
                                         depth ? VK_IMAGE_ASPECT_DEPTH_BIT : VK_IMAGE_ASPECT_COLOR_BIT)
    try
        _clear_texture!(g, handle, depth)
        return _register_texture!(g, handle, memory, view, width, height, 1, format, usage, false)
    catch
        vkDestroyImageView(g, g.device, view, C_NULL)
        vkDestroyImage(g, g.device, handle, C_NULL)
        vkFreeMemory(g, g.device, memory, C_NULL)
        rethrow()
    end
end

# The usages a texture can be made for. What each needs of the texture's
# format is in `_usage_format_uses`.
const _TEXTURE_USAGE = _ALWAYS_USAGE | _flags(VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT) |
                       _flags(VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT) |
                       _flags(VK_IMAGE_USAGE_INPUT_ATTACHMENT_BIT) | _flags(VK_IMAGE_USAGE_STORAGE_BIT)

function _check_texture_usage(usage::UInt32)
    usage & ~_TEXTURE_USAGE == 0 || throw(ArgumentError(
        "a texture is made to be looked up, copied, drawn to (`VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT`, " *
        "`VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT`, `VK_IMAGE_USAGE_INPUT_ATTACHMENT_BIT`) or written by a " *
        "compute shader (`VK_IMAGE_USAGE_STORAGE_BIT`), not for `usage` $(repr(usage & ~_TEXTURE_USAGE)); make " *
        "the image with Vulkan, and give a view of it to `TextureSlot`"))
    return
end

# The formats a texture of colors can have, and the type of their texels.
const _COLOR_FORMATS = (VK_FORMAT_R8G8B8A8_SRGB, VK_FORMAT_R8G8B8A8_UNORM,
                        VK_FORMAT_R16G16B16A16_SFLOAT, VK_FORMAT_R32G32B32A32_SFLOAT)
_check_color_format(format::VkFormat) = format in _COLOR_FORMATS || throw(ArgumentError(
    "a texture of colors is `VK_FORMAT_R8G8B8A8_SRGB`, `VK_FORMAT_R8G8B8A8_UNORM`, " *
    "`VK_FORMAT_R16G16B16A16_SFLOAT` or `VK_FORMAT_R32G32B32A32_SFLOAT`, not `$(_format_name(format))`; " *
    "for other formats, give numbers rather than colors"))

function _color_rows(image::AbstractMatrix{<:Colorant}, srgb::Bool, premultiplied::Bool, format::VkFormat)
    format == VK_FORMAT_R16G16B16A16_SFLOAT && return _float_rows(Float16, image, srgb, premultiplied)
    format == VK_FORMAT_R32G32B32A32_SFLOAT && return _float_rows(Float32, image, srgb, premultiplied)
    return _texture_rows(image, srgb, premultiplied, format == VK_FORMAT_R8G8B8A8_SRGB)
end

# The texels of a texture of numbers, from their type: one, two or four
# channels of a type of number, and the format each has, in that order.
const _DATA_TYPES = (
    (Float16, VK_FORMAT_R16_SFLOAT, VK_FORMAT_R16G16_SFLOAT, VK_FORMAT_R16G16B16A16_SFLOAT),
    (Float32, VK_FORMAT_R32_SFLOAT, VK_FORMAT_R32G32_SFLOAT, VK_FORMAT_R32G32B32A32_SFLOAT),
    (N0f8, VK_FORMAT_R8_UNORM, VK_FORMAT_R8G8_UNORM, VK_FORMAT_R8G8B8A8_UNORM),
    (Normed{UInt16,16}, VK_FORMAT_R16_UNORM, VK_FORMAT_R16G16_UNORM, VK_FORMAT_R16G16B16A16_UNORM),
    (UInt8, VK_FORMAT_R8_UINT, VK_FORMAT_R8G8_UINT, VK_FORMAT_R8G8B8A8_UINT),
    (UInt16, VK_FORMAT_R16_UINT, VK_FORMAT_R16G16_UINT, VK_FORMAT_R16G16B16A16_UINT),
    (UInt32, VK_FORMAT_R32_UINT, VK_FORMAT_R32G32_UINT, VK_FORMAT_R32G32B32A32_UINT),
    (Int8, VK_FORMAT_R8_SINT, VK_FORMAT_R8G8_SINT, VK_FORMAT_R8G8B8A8_SINT),
    (Int16, VK_FORMAT_R16_SINT, VK_FORMAT_R16G16_SINT, VK_FORMAT_R16G16B16A16_SINT),
    (Int32, VK_FORMAT_R32_SINT, VK_FORMAT_R32G32_SINT, VK_FORMAT_R32G32B32A32_SINT),
)

for (N, one, two, four) in _DATA_TYPES
    @eval _data_format(::Type{$N}) = $one
    @eval _data_format(::Type{NTuple{2,$N}}) = $two
    @eval _data_format(::Type{NTuple{4,$N}}) = $four
end
_data_format(::Type{T}) where {T} = throw(ArgumentError(
    "a texture of numbers is made from `Float16`, `Float32`, `N0f8`, `N0f16`, `UInt8`, `UInt16`, " *
    "`UInt32`, `Int8`, `Int16` or `Int32`, or tuples of 2 or 4 of one of them, not $T; " *
    "a tuple of 3 is padded to 4, which is what the graphics devices offer; " *
    "for another type, give a `format` whose texels have its size"))

# The size in bytes of a texel of a format a texture can be made with; 0 if
# that is not known here.
function _texel_bytes(format::VkFormat)
    for (N, one, two, four) in _DATA_TYPES
        format == one && return sizeof(N)
        format == two && return 2sizeof(N)
        format == four && return 4sizeof(N)
    end
    format in (VK_FORMAT_R8G8B8A8_SRGB, VK_FORMAT_B8G8R8A8_UNORM, VK_FORMAT_B8G8R8A8_SRGB,
               VK_FORMAT_A2B10G10R10_UNORM_PACK32, VK_FORMAT_A2R10G10B10_UNORM_PACK32,
               VK_FORMAT_B10G11R11_UFLOAT_PACK32, VK_FORMAT_E5B9G9R9_UFLOAT_PACK32) && return 4
    format in (VK_FORMAT_R16G16B16A16_SNORM,) && return 8
    format in (VK_FORMAT_R8G8B8A8_SNORM, VK_FORMAT_R16G16_SNORM) && return 4
    format in (VK_FORMAT_R8G8_SRGB, VK_FORMAT_R8G8_SNORM, VK_FORMAT_R16_SNORM) && return 2
    format in (VK_FORMAT_R8_SRGB, VK_FORMAT_R8_SNORM) && return 1
    return 0
end

function _check_data(::Type{T}, format::VkFormat) where {T}
    isbitstype(T) || throw(ArgumentError("only plain data can be copied to the GPU, not $T"))
    bytes = _texel_bytes(format)
    bytes == 0 && throw(ArgumentError(
        "FrontPane does not know the size of a texel of `$(_format_name(format))`; " *
        "make the image with Vulkan and give its view to `TextureSlot`"))
    bytes == sizeof(T) || throw(ArgumentError(
        "a texel of `$(_format_name(format))` is $bytes bytes, but a $T is $(sizeof(T))"))
    return
end

# Texels row after row, as the GPU takes them.
function _data_rows(data::AbstractMatrix{T}) where {T}
    rows = Matrix{T}(undef, size(data, 2), size(data, 1))
    for (r, row) in enumerate(axes(data, 1)), (c, column) in enumerate(axes(data, 2))
        rows[c, r] = data[row, column]
    end
    return rows
end


function _check_texture_size(window::Window, width::Integer, height::Integer)
    (width > 0 && height > 0) || throw(ArgumentError("a texture needs at least one pixel"))
    limit = window.max_texture_size
    max(width, height) <= limit || throw(ArgumentError(
        "the texture is to be $(width)×$(height) but the graphics device supports at most $limit pixels per side"))
    return
end

"""
    is_srgb(texture::GPUTexture) -> Bool

Whether the texture was made from sRGB-encoded colors (`srgb = true`), which
is what [`write_texture!`](@ref) takes colors to be unless told otherwise.
`false` for a texture of numbers, of colors made with `srgb = false`, and
for one made with nothing in it. See [`GPUTexture`](@ref).
"""
is_srgb(texture::GPUTexture) = texture.srgb

"""
    write_texture!(texture::GPUTexture, image::AbstractMatrix{<:Colorant};
                   srgb = is_srgb(texture), premultiplied = false) -> texture
    write_texture!(texture::GPUTexture, data::AbstractMatrix) -> texture

Replace what the texture holds with `image` or `data`, which must have its
size. This is for a texture of the formats that one is made from a matrix
with, whichever way it was made. Colors are converted as [`GPUTexture`](@ref) converts them, to what
the texture holds: `srgb` and `premultiplied` say what they are,
sRGB-encoded colors or numbers, with alpha apart or multiplied in. Numbers
are copied as they are, and their elements must have the size of the
texture's texels: `Float16` for a texture made from `Float16`s. The smaller
copies of a texture with mipmaps are made again.

Like making a texture, this waits for the GPU, so it is for a picture that
changes now and then; one that changes every frame is costly this way.
"""
function write_texture!(texture::GPUTexture, image::AbstractMatrix{<:Colorant};
                        srgb::Bool = is_srgb(texture), premultiplied::Bool = false)
    _check_write(texture, image)
    texture.format in _COLOR_FORMATS || throw(ArgumentError(
        "the texture holds numbers, of `$(_format_name(texture.format))`, not colors; write numbers to it"))
    _fill_texture!(texture.graphics::Graphics, texture.handle, texture.width, texture.height,
                   texture.levels, _color_rows(image, srgb, premultiplied, texture.format))
    return texture
end

function write_texture!(texture::GPUTexture, data::AbstractMatrix{T}) where {T}
    _check_write(texture, data)
    _check_data(T, texture.format)
    _fill_texture!(texture.graphics::Graphics, texture.handle, texture.width, texture.height,
                   texture.levels, _data_rows(data))
    return texture
end

function _check_write(texture::GPUTexture, image::AbstractMatrix)
    texture.open || throw(ArgumentError("the texture is closed"))
    size(image) == (texture.height, texture.width) || throw(ArgumentError(
        "the image is $(size(image, 2))×$(size(image, 1)) but the texture is $(texture.width)×$(texture.height)"))
    return
end

"""
    TextureSlot(window, view::VkImageView, width, height;
                layout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL) -> TextureSlot

A place in the window's array of textures for an image view of your own, so
that shaders look it up by `slot.index` as they do a [`GPUTexture`](@ref),
and the interface draws it with [`draw_texture!`](@ref). The array is the
window's, and this is how anything gets into it that a `GPUTexture` does not
put there: an image that you made yourself with Vulkan, or another view of a
`GPUTexture`'s image (`texture.handle`), such as one of its smaller copies.

`view` is a 2D view, made from `window.device`, of an image of `width` by
`height` texels, which is what `draw_texture!` takes its size to be. The
image must have been made with `VK_IMAGE_USAGE_SAMPLED_BIT`, and be in
`layout` whenever a shader that looks it up runs; FrontPane does not move it
between layouts, as it does a `GPUTexture` that is drawn to. `layout` is
`VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL`, or `VK_IMAGE_LAYOUT_GENERAL` for
an image that is also written as a storage image.

The view remains yours: `close(slot)`, or closing the window, gives back
the index but does not destroy it. Close the slot before destroying the view.

# Fields
- `index::UInt32`: the view's place in the array.
- `width::Int`, `height::Int`: as given.
- `view::VkImageView`: what was given.
"""
function TextureSlot(window::Window, view::VkImageView, width::Integer, height::Integer;
                     layout::VkImageLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)
    window.open || throw(ArgumentError("the window is closed"))
    isnull(view) && throw(ArgumentError("the view is null"))
    _check_texture_size(window, width, height)
    g = window.graphics
    _check_texture_room(g)
    index = _texture_index!(g, view; layout)
    slot = TextureSlot(view, index, Int(width), Int(height), g, true)
    push!(g.texture_slots, slot)
    return slot
end

"""
    SamplerSlot(window, sampler::VkSampler) -> SamplerSlot

A place in the window's array of samplers for a sampler of your own, next to
the window's (see [`SAMPLER_LINEAR`](@ref)), so that shaders combine it with
a texture by `slot.index`: for a border color, a mirrored repeat, comparing
depths another way, or any other kind of lookup.

```julia
sampler = @vkout VkSampler vkCreateSampler(window, window.device, @vkstruct(VkSamplerCreateInfo(
    magFilter = VK_FILTER_LINEAR, minFilter = VK_FILTER_LINEAR,
    addressModeU = VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT,
    addressModeV = VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT)), C_NULL)
mirrored = SamplerSlot(window, sampler)
```

The sampler remains yours: `close(slot)`, or closing the window, gives
back the index but does not destroy it. Close the slot before destroying the
`VkSampler`. A window has room for $(MAX_SAMPLERS - RESERVED_SAMPLERS) samplers of your own.

# Fields
- `index::UInt32`: the sampler's place in the array.
- `sampler::VkSampler`: what was given.
"""
function SamplerSlot(window::Window, sampler::VkSampler)
    window.open || throw(ArgumentError("the window is closed"))
    isnull(sampler) && throw(ArgumentError("the sampler is null"))
    g = window.graphics
    (isempty(g.sampler_free) && g.sampler_used >= MAX_SAMPLERS) && throw(ArgumentError(
        "there are $(MAX_SAMPLERS - RESERVED_SAMPLERS) samplers of yours already, which is as many as a window takes; close some"))
    index = isempty(g.sampler_free) ? UInt32((g.sampler_used += 1) - 1) : pop!(g.sampler_free)
    _write_sampler!(g, index, sampler)
    slot = SamplerSlot(sampler, index, g, true)
    push!(g.sampler_slots, slot)
    return slot
end

Base.isopen(buffer::Union{GPUBuffer,CPUBuffer}) = buffer.open
Base.isopen(pipeline::GPUPipeline) = pipeline.open
Base.isopen(texture::GPUTexture) = texture.open
Base.isopen(slot::Union{TextureSlot,SamplerSlot}) = slot.open

"""
    close(buffer::GPUBuffer)
    close(buffer::CPUBuffer)
    close(pipeline::GPUPipeline)
    close(texture::GPUTexture)
    close(slot::TextureSlot)
    close(slot::SamplerSlot)

Destroy it, or for a slot, give its index back. Closing the window does this
for whatever is left, so it is only needed for what an application replaces
while it runs.
"""
function Base.close(buffer::Union{GPUBuffer,CPUBuffer})
    buffer.open || return nothing
    filter!(other -> other !== buffer, buffer.siblings)
    return _destroy(buffer)
end

function Base.close(pipeline::GPUPipeline)
    pipeline.open || return nothing
    filter!(other -> other !== pipeline, pipeline.siblings)
    return _destroy(pipeline)
end

function Base.close(texture::GPUTexture)
    texture.open || return nothing
    filter!(other -> other !== texture, (texture.graphics::Graphics).textures)
    return _destroy(texture)
end

function Base.close(slot::TextureSlot)
    slot.open || return nothing
    filter!(other -> other !== slot, (slot.graphics::Graphics).texture_slots)
    return _destroy(slot)
end

function Base.close(slot::SamplerSlot)
    slot.open || return nothing
    filter!(other -> other !== slot, (slot.graphics::Graphics).sampler_slots)
    return _destroy(slot)
end

"""
    GPUPipeline(window, vertex_shader, fragment_shader; depth = true, blend = false,
                color_format, depth_format, samples) -> GPUPipeline

What draws triangles: a vertex shader, which places the corners, and a
fragment shader, which colors the pixels. Both are given compiled, as SPIR-V
words: write them in GLSL with [`compile_glsl`](@ref) or [`@glsl_file`](@ref),
which in a `const` compile them with the code that uses them. The bytes of a `.spv` file
also work.

The pipeline takes no description of vertices. The vertex shader is run once
for each of the `vertices` of a [`draw_pipeline!`](@ref), with `gl_VertexIndex`
counting from zero, and fetches what it needs from the buffers whose addresses
it was given; see [`GPUBuffer`](@ref). Three vertices in a row make a triangle.

- `depth = true`: nearer triangles hide farther ones, whatever order they are
  drawn in. Depth runs from 0 (near) to 1 (far).
- `blend = false`: colors replace what was drawn before. With `true`, they are
  laid over it by their alpha, which must already be multiplied into the color.
- `color_format = window.color_format`, `depth_format = window.depth_format`,
  `samples = VK_SAMPLE_COUNT_1_BIT`: the render pass the pipeline draws in.
  The defaults are the window's own, the one [`begin_pass!`](@ref) begins
  without further arguments. For another render pass, give the formats of
  its color and depth attachments and its samples per pixel: for a pass to
  a texture, `color_format = texture.format`, and `depth_format =
  VK_FORMAT_UNDEFINED` unless the pass is given `depth`. [`draw_pipeline!`](@ref)
  throws in a pass of other formats that `begin_pass!` began for the window
  or a texture. They must be formats that every window can draw to,
  and with `blend = true` blend into, or that this one was opened for with
  `device_formats` (see [`open_window`](@ref)).

Colors that a fragment shader writes are linear light. Both sides of a
triangle are drawn.

# Fields
- `handle::VkPipeline` and `layout::VkPipelineLayout`, for use with Vulkan's C
  API. The layout is the window's, the same for every pipeline: $PUSH_CONSTANT_BYTES bytes
  of push constants, and one descriptor set, set 0, with the window's textures
  at binding 0 and its samplers at binding 1; see [`GPUTexture`](@ref) and
  [`FrontPane.pipeline_layout`](@ref), which gives it to a pipeline made with
  Vulkan itself.

The pipeline is destroyed by `close(pipeline)`, or with its window.
"""
function GPUPipeline(window::Window, vertex_shader::Vector{UInt32}, fragment_shader::Vector{UInt32};
                     depth::Bool = true, blend::Bool = false,
                     color_format::VkFormat = window.color_format,
                     depth_format::VkFormat = window.depth_format,
                     samples::VkSampleCountFlagBits = VK_SAMPLE_COUNT_1_BIT)
    window.open || throw(ArgumentError("the window is closed"))
    g = window.graphics
    color_format == VK_FORMAT_UNDEFINED ||
        _check_format(g, color_format, blend ? FORMAT_COLOR | FORMAT_BLEND : FORMAT_COLOR,
                      blend ? "a pipeline that draws with `blend = true`" : "a pipeline that draws")
    depth_format == VK_FORMAT_UNDEFINED ||
        _check_format(g, depth_format, FORMAT_DEPTH, "a pipeline that draws in a pass with depths")
    device = g.device
    layout = g.pipeline_layout
    vertex = fragment = VkShaderModule(C_NULL)
    try
        vertex = _load_shader(g, device, vertex_shader)
        fragment = _load_shader(g, device, fragment_shader)
        handle = _create_scene_pipeline(g, device, layout, vertex, fragment, depth, blend,
                                        color_format, depth_format, samples)
        pipeline = GPUPipeline(handle, layout, device, g.vk::VulkanFunctions, g.pipelines,
                               color_format, depth_format, samples, g, true)
        push!(g.pipelines, pipeline)
        return pipeline
    finally
        # A pipeline keeps what it needs of its shaders.
        vkDestroyShaderModule(g, device, vertex, C_NULL)
        vkDestroyShaderModule(g, device, fragment, C_NULL)
    end
end

function GPUPipeline(window::Window, vertex_shader::Vector{UInt8}, fragment_shader::Vector{UInt8}; kwargs...)
    return GPUPipeline(window, _spirv_words(vertex_shader), _spirv_words(fragment_shader); kwargs...)
end

function _spirv_words(bytes::Vector{UInt8})
    (length(bytes) >= 4 && length(bytes) % 4 == 0) ||
        throw(ArgumentError("a compiled shader is a whole number of 32-bit words"))
    return copy(reinterpret(UInt32, bytes))
end

function _create_scene_pipeline(vk, device::VkDevice, layout::VkPipelineLayout,
                                vertex::VkShaderModule, fragment::VkShaderModule,
                                depth::Bool, blend::Bool, color_format::VkFormat,
                                depth_format::VkFormat, samples::VkSampleCountFlagBits)
    info = @vkstruct VkGraphicsPipelineCreateInfo(
        pNext = VkPipelineRenderingCreateInfo(pColorAttachmentFormats = color_format,
                                              depthAttachmentFormat = depth_format),
        pStages = (
            VkPipelineShaderStageCreateInfo(stage = VK_SHADER_STAGE_VERTEX_BIT, _module = vertex, pName = "main"),
            VkPipelineShaderStageCreateInfo(stage = VK_SHADER_STAGE_FRAGMENT_BIT, _module = fragment, pName = "main")),
        pVertexInputState = VkPipelineVertexInputStateCreateInfo(),        # shaders fetch their own
        pInputAssemblyState = VkPipelineInputAssemblyStateCreateInfo(topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST),
        # The viewport and scissor are set for every frame, so that a window of
        # another size needs no new pipeline.
        pViewportState = VkPipelineViewportStateCreateInfo(viewportCount = 1, scissorCount = 1),
        pRasterizationState = VkPipelineRasterizationStateCreateInfo(polygonMode = VK_POLYGON_MODE_FILL,
            cullMode = VK_CULL_MODE_NONE, frontFace = VK_FRONT_FACE_COUNTER_CLOCKWISE, lineWidth = 1),
        pMultisampleState = VkPipelineMultisampleStateCreateInfo(rasterizationSamples = samples,
                                                                 minSampleShading = 1),
        pDepthStencilState = VkPipelineDepthStencilStateCreateInfo(depthTestEnable = depth,
            depthWriteEnable = depth, depthCompareOp = VK_COMPARE_OP_LESS, maxDepthBounds = 1),
        pColorBlendState = VkPipelineColorBlendStateCreateInfo(pAttachments = _blend_attachment(blend)),
        pDynamicState = VkPipelineDynamicStateCreateInfo(
            pDynamicStates = (VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR)),
        layout = layout, basePipelineIndex = -1)
    return @vkout VkPipeline vkCreateGraphicsPipelines(vk, device, VkPipelineCache(C_NULL), 1, info, C_NULL)
end

"""
    FrontPane.pipeline_layout(window) -> VkPipelineLayout
    FrontPane.texture_set_layout(window) -> VkDescriptorSetLayout
    FrontPane.texture_set(window) -> VkDescriptorSet

What a pipeline made with Vulkan itself needs to look up the window's
textures and samplers as a [`GPUPipeline`](@ref) does: those that
[`GPUTexture`](@ref) and [`TextureSlot`](@ref) give an index, with the
samplers of [`SAMPLER_LINEAR`](@ref) and [`SamplerSlot`](@ref).

`pipeline_layout` is the layout of every `GPUPipeline` and of the interface.
It has one descriptor set, set 0, and $PUSH_CONSTANT_BYTES bytes of push constants for the
shaders of every stage, so `vkCmdPushConstants` is given `VK_SHADER_STAGE_ALL`
with it. A pipeline made with it, to draw or to compute, has nothing to bind:
[`begin_commands!`](@ref) binds the set for the whole frame.

```julia
info = @vkstruct VkComputePipelineCreateInfo(layout = FrontPane.pipeline_layout(window), ...)
...
vkCmdBindPipeline(commands, commands.command_buffer, VK_PIPELINE_BIND_POINT_COMPUTE, pipeline)
vkCmdPushConstants(commands, commands.command_buffer, FrontPane.pipeline_layout(window),
                   VK_SHADER_STAGE_ALL, 0, sizeof(constants), Ref(constants))
vkCmdDispatch(commands, commands.command_buffer, 16, 16, 1)
```

A pipeline with descriptor sets of its own has a layout of its own, which
begins as the window's does: `texture_set_layout` first in `pSetLayouts`,
for it to be set 0, and the same push constants. The window's set then stays
bound as pipelines change, and only the other sets are bound, from set 1:

```julia
layout = @vkout VkPipelineLayout vkCreatePipelineLayout(window, window.device,
    @vkstruct(VkPipelineLayoutCreateInfo(pSetLayouts = (FrontPane.texture_set_layout(window), my_set_layout),
        pPushConstantRanges = VkPushConstantRange(VK_SHADER_STAGE_ALL, 0, $PUSH_CONSTANT_BYTES))), C_NULL)
...
vkCmdBindDescriptorSets(commands, commands.command_buffer, VK_PIPELINE_BIND_POINT_GRAPHICS, layout,
                        1, 1, Ref(my_set), 0, C_NULL)
```

Binding sets with a layout that begins otherwise (another set 0, or other
push constants) unbinds the window's: bind `texture_set` again, as set 0
with `pipeline_layout`, before the next [`draw_pipeline!`](@ref) or
[`draw_gui!`](@ref). A command buffer of your own, which no frame began, has
nothing bound until you do the same.

The set has two bindings, for every shader stage: 0, an array of
`VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE`, and 1, an array of
`VK_DESCRIPTOR_TYPE_SAMPLER`. Both are partly bound and updated after being
bound, as textures and samplers are made and closed. The layouts and the set
belong to the window, which destroys them with itself; they are not to be
changed.
"""
pipeline_layout(window::Window) = (_check_open(window); window.graphics.pipeline_layout)

"""
    FrontPane.texture_set_layout(window) -> VkDescriptorSetLayout

The layout of the window's descriptor set of textures and samplers, set 0 of
[`FrontPane.pipeline_layout`](@ref), which says how to use it: first in the
`pSetLayouts` of a pipeline layout that has descriptor sets of its own.
"""
texture_set_layout(window::Window) = (_check_open(window); window.graphics.texture_layout)

"""
    FrontPane.texture_set(window) -> VkDescriptorSet

The window's descriptor set of textures and samplers, which
[`begin_commands!`](@ref) binds as set 0 for the whole frame. Bind it again
with [`FrontPane.pipeline_layout`](@ref), which says when that is needed.
"""
texture_set(window::Window) = (_check_open(window); window.graphics.texture_set)

"""
    draw_pipeline!(command_buffer, pipeline, constants; vertices, instances = 1)

Draw with a [`GPUPipeline`](@ref): run its vertex shader `vertices` times,
`instances` times over, and fill the triangles that come out. For use in a
render pass, after [`begin_pass!`](@ref), on the `command_buffer` of the
[`Commands`](@ref). The pipeline must have been made for the formats of the
pass (the `color_format` and `depth_format` of [`GPUPipeline`](@ref)): in a
pass that `begin_pass!` began for the window or for a texture, another is an
`ArgumentError`.

`constants` is what the shaders are told for this draw, as their push
constants: a plain value of at most $PUSH_CONSTANT_BYTES bytes, laid out as the shaders
declare it. Typically it holds a transform, the addresses of the buffers to
read from, and the indices of the textures to use:

```julia
struct Constants
    transform::NTuple{16,Float32}    # a mat4, column by column
    vertices::UInt64                 # a GPUBuffer's address
end

commands = begin_commands!(window)
if commands !== nothing
    begin_pass!(commands)
    draw_pipeline!(commands.command_buffer, pipeline, Constants(transform, buffer.address); vertices = 36)
    draw_gui!(commands)
    submit_commands!(commands)
end
```

Drawing covers the whole window, unless `vkCmdSetViewport` or
`vkCmdSetScissor` were called on the command buffer to say otherwise.
"""
function draw_pipeline!(command_buffer::VkCommandBuffer, pipeline::GPUPipeline, constants::T;
                        vertices::Integer, instances::Integer = 1) where {T}
    isbitstype(T) || throw(ArgumentError("push constants must be plain data, not $T"))
    bytes = sizeof(T)
    (0 < bytes <= PUSH_CONSTANT_BYTES && bytes % 4 == 0) || throw(ArgumentError(
        "push constants must be a multiple of 4 bytes and at most $PUSH_CONSTANT_BYTES; these are $bytes"))
    pipeline.open || throw(ArgumentError("the pipeline is closed"))
    _check_pass(pipeline.graphics::Graphics, pipeline.color_format, pipeline.depth_format, pipeline.samples, false)
    vkCmdBindPipeline(pipeline.vk, command_buffer, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline.handle)
    vkCmdPushConstants(pipeline.vk, command_buffer, pipeline.layout, PUSH_CONSTANT_STAGES, 0, bytes, Ref(constants))
    vkCmdDraw(pipeline.vk, command_buffer, vertices, instances, 0, 0)
    return nothing
end
