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

"""
    GPUBuffer(window, data::Array) -> GPUBuffer
    GPUBuffer(window, bytes::Integer) -> GPUBuffer

Memory on the GPU that shaders can read: a copy of `data`, or `bytes` bytes
whose contents are not defined yet. Replace the contents with
`write_buffer!(buffer, data)`.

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
  as a vertex, index, uniform or storage buffer.

The buffer is destroyed by `close(buffer)`, or with its window.
"""
function GPUBuffer(window::Window, bytes::Integer)
    window.open || throw(ArgumentError("the window is closed"))
    bytes > 0 || throw(ArgumentError("a buffer needs a size of at least one byte"))
    g = window.graphics
    device = g.device
    usage = VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT | VK_BUFFER_USAGE_STORAGE_BUFFER_BIT |
            VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT | VK_BUFFER_USAGE_VERTEX_BUFFER_BIT |
            VK_BUFFER_USAGE_INDEX_BUFFER_BIT
    info = @vkstruct VkBufferCreateInfo(size = bytes, usage = usage, sharingMode = VK_SHARING_MODE_EXCLUSIVE)
    handle = @vkout VkBuffer vkCreateBuffer(g, device, info, C_NULL)
    memory = VkDeviceMemory(C_NULL)
    try
        requirements = @vkout VkMemoryRequirements vkGetBufferMemoryRequirements(g, device, handle)
        # Memory that the CPU can write to directly. It stays mapped.
        kind = _memory_type(g, g.physical_device, requirements.memoryTypeBits,
                            VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)
        info = @vkstruct VkMemoryAllocateInfo(allocationSize = requirements.size, memoryTypeIndex = kind,
            pNext = @vkstruct(VkMemoryAllocateFlagsInfo(flags = VK_MEMORY_ALLOCATE_DEVICE_ADDRESS_BIT)))
        memory = @vkout VkDeviceMemory vkAllocateMemory(g, device, info, C_NULL)
        @vkcheck vkBindBufferMemory(g, device, handle, memory, 0)
        pointer = @vkout Ptr{Cvoid} vkMapMemory(g, device, memory, 0, bytes, 0)
        address = vkGetBufferDeviceAddress(g, device, @vkstruct(VkBufferDeviceAddressInfo(buffer = handle)))
        buffer = GPUBuffer(handle, memory, pointer, Int(bytes), UInt64(address), device, g.vk::VulkanFunctions, g.buffers, true)
        push!(g.buffers, buffer)
        return buffer
    catch
        vkDestroyBuffer(g, device, handle, C_NULL)
        vkFreeMemory(g, device, memory, C_NULL)
        rethrow()
    end
end

function GPUBuffer(window::Window, data::AbstractArray{T}) where {T}
    isbitstype(T) || throw(ArgumentError("only plain data can be copied to the GPU, not $T"))
    buffer = GPUBuffer(window, length(data) * sizeof(T))
    write_buffer!(buffer, data)
    return buffer
end

"""
    write_buffer!(buffer::GPUBuffer, data::AbstractArray{T}) -> buffer

Copy `data`, an array of plain data, to the start of the buffer. It can be
called every frame, between frames: when [`submit_commands!`](@ref) returns,
the GPU has finished with what was there.

`data`'s elements must be laid out in memory as those of an `Array{T}` of
the same size are: one after another, in column-major order, as in an
`Array`, a `Memory`, or a contiguous view or reinterpretation of one. Its
memory is reached as `ccall` reaches it, with `Base.cconvert(Ptr{T}, data)`.
"""
function write_buffer!(buffer::GPUBuffer, data::AbstractArray{T}) where {T}
    isbitstype(T) || throw(ArgumentError("only plain data can be copied to the GPU, not $T"))
    buffer.open || throw(ArgumentError("the buffer is closed"))
    bytes = length(data) * sizeof(T)
    bytes <= buffer.size || throw(ArgumentError("$bytes bytes do not fit in a buffer of $(buffer.size)"))
    _copy_to_mapped!(buffer.pointer, data)
    return buffer
end

"""
    GPUTexture(window, image::AbstractMatrix{<:Colorant}; format, srgb = true, premultiplied = false,
               mipmaps = true) -> GPUTexture
    GPUTexture(window, data::AbstractMatrix; format, mipmaps) -> GPUTexture

A picture on the GPU that shaders can look up, made from a matrix on the CPU:
a copy of `image` or `data`, `[1, 1]` being its top-left texel. Replace what
it holds with [`write_texture!`](@ref). A texture that is drawn to on the GPU
instead is a [`RenderTexture`](@ref), and an image of your own made with
Vulkan is given a place among the textures by [`ViewTexture`](@ref).

A shader gets at the texture through its number, `texture.index`, which is
passed along with a draw call ([`draw_pipeline!`](@ref)) as the address of a
[`GPUBuffer`](@ref) is. Every texture of the window, of any kind, is an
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
    colors brighter than white, such as an environment map.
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

# For both

`mipmaps = true` makes smaller copies of the picture, which a sampler that
mixes texels uses where the picture is drawn small, so that it does not
flicker there. Not for integers, where the default is `false`.

The graphics device must be able to look up the format, and with `mipmaps`
make the smaller copies. To look it up with a sampler that mixes texels, it
must be able to mix the format; most can for every format above, but some
cannot mix 32-bit floats.

# Fields
- `index::UInt32`: the texture's place in the array.
- `width::Int`, `height::Int`: in texels.
- `handle::VkImage`, `view::VkImageView`, `format::VkFormat`: for use with
  Vulkan's C API. The image is in the layout
  `VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL`.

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
                    mipmaps::Bool = !_is_integer(T)) where {T}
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
    needed = _flags(VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT) | _flags(VK_FORMAT_FEATURE_TRANSFER_DST_BIT)
    # The smaller copies are made by blitting, mixing texels.
    levels > 1 && (needed |= _flags(VK_FORMAT_FEATURE_BLIT_SRC_BIT) | _flags(VK_FORMAT_FEATURE_BLIT_DST_BIT) |
                             _flags(VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT))
    _check_format_features(g, format, needed,
        "look textures up in format $(Int(format))" *
        (levels > 1 ? " and make smaller copies of them (`mipmaps`)" : ""))
    _check_texture_room(g)
    handle, memory, view = _create_image(g, format, width, height,
        VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT,
        VK_IMAGE_ASPECT_COLOR_BIT; levels)
    try
        _fill_texture!(g, handle, width, height, levels, rows)
        index = _texture_index!(g, view)
        texture = GPUTexture(handle, memory, view, index, width, height, levels, format, srgb, g, true)
        push!(g.textures, texture)
        return texture
    catch
        vkDestroyImageView(g, g.device, view, C_NULL)
        vkDestroyImage(g, g.device, handle, C_NULL)
        vkFreeMemory(g, g.device, memory, C_NULL)
        rethrow()
    end
end

function _check_format_features(g::Graphics, format::VkFormat, needed::UInt32, what::String)
    properties = @vkout VkFormatProperties vkGetPhysicalDeviceFormatProperties(g, g.physical_device, format)
    properties.optimalTilingFeatures & needed == needed ||
        throw(ArgumentError("the graphics device cannot " * what))
    return
end

# The formats a texture of colors can have, and the type of their texels.
const _COLOR_FORMATS = (VK_FORMAT_R8G8B8A8_SRGB, VK_FORMAT_R8G8B8A8_UNORM,
                        VK_FORMAT_R16G16B16A16_SFLOAT, VK_FORMAT_R32G32B32A32_SFLOAT)
_check_color_format(format::VkFormat) = format in _COLOR_FORMATS || throw(ArgumentError(
    "a texture of colors is `VK_FORMAT_R8G8B8A8_SRGB`, `VK_FORMAT_R8G8B8A8_UNORM`, " *
    "`VK_FORMAT_R16G16B16A16_SFLOAT` or `VK_FORMAT_R32G32B32A32_SFLOAT`, not format $(Int(format)); " *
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

_is_integer(::Type{T}) where {T} = T <: Union{Integer,NTuple{N,<:Integer} where N}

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
    format in (VK_FORMAT_R8G8_SRGB,) && return 2
    format in (VK_FORMAT_R8_SRGB,) && return 1
    return 0
end

function _check_data(::Type{T}, format::VkFormat) where {T}
    isbitstype(T) || throw(ArgumentError("only plain data can be copied to the GPU, not $T"))
    bytes = _texel_bytes(format)
    bytes == 0 && throw(ArgumentError(
        "FrontPane does not know the size of a texel of format $(Int(format)); " *
        "make the image with Vulkan and give it to `ViewTexture`"))
    bytes == sizeof(T) || throw(ArgumentError(
        "a texel of format $(Int(format)) is $bytes bytes, but a $T is $(sizeof(T))"))
    return
end

# Texels row after row, as the GPU takes them.
function _data_rows(data::AbstractMatrix{T}) where {T}
    rows = Matrix{T}(undef, size(data, 2), size(data, 1))
    for (r, row) in enumerate(axes(data, 1)), (c, column) in enumerate(axes(data, 2))
        @inbounds rows[c, r] = data[row, column]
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
    RenderTexture(window, width, height; format = window.color_format, depth = true) -> RenderTexture

A picture on the GPU of `width` by `height` pixels that render passes draw
to: [`begin_pass!(commands, texture)`](@ref begin_pass!) begins one that draws
to it instead of to the window. It starts out transparent. After the pass,
shaders look colors up in it through `texture.index` as in a
[`GPUTexture`](@ref), in the passes that follow, in the same frame and in
later ones: the view of a second camera, a scene to work over with another
shader, or a 3D view to show in a panel of the interface with
[`draw_texture!`](@ref). A pass must not look up colors in the texture it
draws to.

Its colors have their alpha multiplied in, as everything that is drawn has,
so it is drawn in the interface as a `GPUTexture` is.

- `format = window.color_format`: what a pixel holds. The default is what the
  window's own render pass draws to, so one [`GPUPipeline`](@ref) draws in
  both. Another, such as `VK_FORMAT_R16G16B16A16_SFLOAT` for colors brighter
  than white, needs pipelines made for it; it must be a color format that the
  graphics device can draw to and look up.
- `depth = true`: the pass that draws to the texture has a depth image, as the
  window's own has, of the format `window.depth_format`. Without one, the
  pipelines that draw to it are made with `depth_format = VK_FORMAT_UNDEFINED`.

# Fields
- `index::UInt32`, `width::Int`, `height::Int`: as for a `GPUTexture`.
- `handle::VkImage`, `view::VkImageView`, `format::VkFormat`: for use with
  Vulkan's C API. The image is in the layout
  `VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL`, except during a pass that draws
  to it.
- `depth_handle::VkImage`, `depth_view::VkImageView`, `depth_format::VkFormat`:
  its depth image; null without one.

It is destroyed by `close(texture)`, or with its window.
"""
function RenderTexture(window::Window, width::Integer, height::Integer;
                       format::VkFormat = window.color_format, depth::Bool = true)
    window.open || throw(ArgumentError("the window is closed"))
    _check_texture_size(window, width, height)
    g = window.graphics
    needed = _flags(VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT) | _flags(VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT)
    _check_format_features(g, format, needed, "draw to format $(Int(format)) and look it up")
    _check_texture_room(g)
    device = g.device
    handle, memory, view = _create_image(g, format, width, height,
        VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_SAMPLED_BIT |
        VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT, VK_IMAGE_ASPECT_COLOR_BIT)
    depth_handle, depth_memory, depth_view = VkImage(C_NULL), VkDeviceMemory(C_NULL), VkImageView(C_NULL)
    try
        if depth
            depth_handle, depth_memory, depth_view = _create_image(g, window.depth_format, width, height,
                VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT, VK_IMAGE_ASPECT_DEPTH_BIT)
        end
        _clear_texture!(g, handle)
        index = _texture_index!(g, view)
        texture = RenderTexture(handle, memory, view, index, Int(width), Int(height), format,
            depth_handle, depth_memory, depth_view, depth ? window.depth_format : VK_FORMAT_UNDEFINED, g, true)
        push!(g.render_textures, texture)
        return texture
    catch
        vkDestroyImageView(g, device, depth_view, C_NULL)
        vkDestroyImage(g, device, depth_handle, C_NULL)
        vkFreeMemory(g, device, depth_memory, C_NULL)
        vkDestroyImageView(g, device, view, C_NULL)
        vkDestroyImage(g, device, handle, C_NULL)
        vkFreeMemory(g, device, memory, C_NULL)
        rethrow()
    end
end

"""
    is_srgb(texture::GPUTexture) -> Bool

Whether the texture was made from sRGB-encoded colors (`srgb = true`), which
is what [`write_texture!`](@ref) takes colors to be unless told otherwise.
`false` for a texture of numbers, and of colors made with `srgb = false`.
See [`GPUTexture`](@ref).
"""
is_srgb(texture::GPUTexture) = texture.srgb

"""
    write_texture!(texture::GPUTexture, image::AbstractMatrix{<:Colorant};
                   srgb = is_srgb(texture), premultiplied = false) -> texture
    write_texture!(texture::GPUTexture, data::AbstractMatrix) -> texture

Replace what the texture holds with `image` or `data`, which must have its
size. Colors are converted as [`GPUTexture`](@ref) converts them, to what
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
        "the texture holds numbers of format $(Int(texture.format)), not colors; write numbers to it"))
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
    ViewTexture(window, view::VkImageView, width, height;
                layout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL) -> ViewTexture

An image that you made yourself with Vulkan, given a place in the window's
array of textures, so that shaders look it up by `texture.index` as they do
a [`GPUTexture`](@ref), and the interface draws it with
[`draw_texture!`](@ref). This is for whatever the other kinds of texture do
not make: a format of your choosing, a texture written by a compute shader,
a shadow map, the resolved image of a pass with many samples per pixel.

`view` is a 2D view of an image of `width` by `height` texels, made from
`window.device`. The image must have been made with
`VK_IMAGE_USAGE_SAMPLED_BIT`, and be in `layout` whenever a shader that
looks it up runs; FrontPane does not move it between layouts, as it does a
[`RenderTexture`](@ref). `layout` is
`VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL`, or `VK_IMAGE_LAYOUT_GENERAL` for
an image that is also written as a storage image.

The view remains yours: `close(texture)`, or closing the window, gives back
the index but does not destroy it. Close the texture before destroying the view.

# Fields
- `index::UInt32`, `width::Int`, `height::Int`: as for a `GPUTexture`.
- `view::VkImageView`: what was given.
"""
function ViewTexture(window::Window, view::VkImageView, width::Integer, height::Integer;
                     layout::VkImageLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)
    window.open || throw(ArgumentError("the window is closed"))
    isnull(view) && throw(ArgumentError("the view is null"))
    _check_texture_size(window, width, height)
    g = window.graphics
    _check_texture_room(g)
    index = _texture_index!(g, view; layout)
    texture = ViewTexture(view, index, Int(width), Int(height), g, true)
    push!(g.view_textures, texture)
    return texture
end

"""
    CustomSampler(window, sampler::VkSampler) -> CustomSampler

A sampler that you made yourself with Vulkan, given a place in the window's
array of samplers, next to its own (see [`SAMPLER_LINEAR`](@ref)), so that
shaders combine it with a texture by `sampler.index`: for a border color, a
mirrored repeat, comparing depths another way, or any other kind of lookup.

```julia
handle = @vkout VkSampler vkCreateSampler(window, window.device, @vkstruct(VkSamplerCreateInfo(
    magFilter = VK_FILTER_LINEAR, minFilter = VK_FILTER_LINEAR,
    addressModeU = VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT,
    addressModeV = VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT)), C_NULL)
mirrored = CustomSampler(window, handle)
```

The sampler remains yours: `close(sampler)`, or closing the window, gives
back the index but does not destroy it. Close it before destroying the
`VkSampler`. A window has room for $(MAX_SAMPLERS - RESERVED_SAMPLERS) samplers of your own.

# Fields
- `index::UInt32`: its place in the array of samplers.
- `handle::VkSampler`: what was given.
"""
function CustomSampler(window::Window, sampler::VkSampler)
    window.open || throw(ArgumentError("the window is closed"))
    isnull(sampler) && throw(ArgumentError("the sampler is null"))
    g = window.graphics
    (isempty(g.sampler_free) && g.sampler_used >= MAX_SAMPLERS) && throw(ArgumentError(
        "there are $(MAX_SAMPLERS - RESERVED_SAMPLERS) samplers of yours already, which is as many as a window takes; close some"))
    index = isempty(g.sampler_free) ? UInt32((g.sampler_used += 1) - 1) : pop!(g.sampler_free)
    _write_sampler!(g, index, sampler)
    custom = CustomSampler(sampler, index, g, true)
    push!(g.custom_samplers, custom)
    return custom
end

Base.isopen(sampler::CustomSampler) = sampler.open

function Base.close(sampler::CustomSampler)
    sampler.open || return nothing
    g = sampler.graphics::Graphics
    filter!(other -> other !== sampler, g.custom_samplers)
    return _destroy(sampler)
end

Base.isopen(buffer::GPUBuffer) = buffer.open
Base.isopen(pipeline::GPUPipeline) = pipeline.open
Base.isopen(texture::AbstractGPUTexture) = texture.open

function Base.close(texture::AbstractGPUTexture)
    texture.open || return nothing
    g = texture.graphics::Graphics
    filter!(other -> other !== texture, _textures(g, texture))
    return _destroy(texture)
end

# Where the window keeps textures of the kind of `texture`, to destroy them with it.
_textures(g::Graphics, ::GPUTexture) = g.textures
_textures(g::Graphics, ::RenderTexture) = g.render_textures
_textures(g::Graphics, ::ViewTexture) = g.view_textures

"""
    close(buffer::GPUBuffer)
    close(pipeline::GPUPipeline)
    close(texture::AbstractGPUTexture)

Destroy it. Closing the window does this for whatever is left, so it is only
needed for what an application replaces while it runs.
"""
function Base.close(buffer::GPUBuffer)
    buffer.open || return nothing
    filter!(other -> other !== buffer, buffer.siblings)
    return _destroy(buffer)
end

function Base.close(pipeline::GPUPipeline)
    pipeline.open || return nothing
    filter!(other -> other !== pipeline, pipeline.siblings)
    return _destroy(pipeline)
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
  without further arguments. For a render pass of your own, give the formats
  of its color and depth attachments (`VK_FORMAT_UNDEFINED` for no depth) and
  its samples per pixel.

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
    device = g.device
    layout = g.pipeline_layout
    vertex = fragment = VkShaderModule(C_NULL)
    try
        vertex = _load_shader(g, device, vertex_shader)
        fragment = _load_shader(g, device, fragment_shader)
        handle = _create_scene_pipeline(g, device, layout, vertex, fragment, depth, blend,
                                        color_format, depth_format, samples)
        pipeline = GPUPipeline(handle, layout, device, g.vk::VulkanFunctions, g.pipelines, true)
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
[`GPUTexture`](@ref), [`RenderTexture`](@ref) and [`ViewTexture`](@ref) give
an index, with the samplers of [`SAMPLER_LINEAR`](@ref) and
[`CustomSampler`](@ref).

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
texture_set_layout(window::Window) = (_check_open(window); window.graphics.texture_layout)
texture_set(window::Window) = (_check_open(window); window.graphics.texture_set)

"""
    draw_pipeline!(command_buffer, pipeline, constants; vertices, instances = 1)

Draw with a [`GPUPipeline`](@ref): run its vertex shader `vertices` times,
`instances` times over, and fill the triangles that come out. For use in the
window's render pass, after [`begin_pass!`](@ref),
on the `command_buffer` of the [`Commands`](@ref).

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
    vkCmdBindPipeline(pipeline.vk, command_buffer, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline.handle)
    vkCmdPushConstants(pipeline.vk, command_buffer, pipeline.layout, PUSH_CONSTANT_STAGES, 0, bytes, Ref(constants))
    vkCmdDraw(pipeline.vk, command_buffer, vertices, instances, 0, 0)
    return nothing
end
