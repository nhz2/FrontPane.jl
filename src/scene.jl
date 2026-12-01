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

const PUSH_CONSTANT_BYTES = 128      # what every Vulkan device offers at least
const PUSH_CONSTANT_STAGES = VK_SHADER_STAGE_VERTEX_BIT | VK_SHADER_STAGE_FRAGMENT_BIT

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
    GPUTexture(window, image::AbstractMatrix{<:Colorant}; filter = :linear, repeat = false,
               mipmaps = true, srgb = true, premultiplied = false) -> GPUTexture

A picture on the GPU that shaders can look colors up in: a copy of `image`,
`image[1, 1]` being its top-left pixel. Replace the picture with
[`write_texture!`](@ref). A picture that is drawn to on the GPU instead is a
[`RenderTexture`](@ref).

A shader gets at the texture through its number, `texture.index`, which is
passed along with a draw call ([`draw_pipeline!`](@ref)) as the address of a
[`GPUBuffer`](@ref) is. Every texture of the window, of either kind, is an
element of one array, which a [`GPUPipeline`](@ref)'s shaders declare, in GLSL:

```glsl
#extension GL_EXT_nonuniform_qualifier : require
layout(set = 0, binding = 0) uniform sampler2D textures[];
layout(push_constant) uniform Constants { mat4 transform; uint picture; } constants;

void main() {
    out_color = texture(textures[constants.picture], in_uv);
}
```

There is nothing to bind. Texture coordinates run from `(0, 0)` at the
top-left corner of the picture to `(1, 1)` at the bottom-right. An index that
differs from one pixel or one vertex to the next, rather than from one draw to
the next, is written `textures[nonuniformEXT(index)]`.

A shader gets colors with their alpha multiplied in, from every texture: the
picture is stored so. The texture holds 8 bits per channel, red, green, blue
and alpha; `image` may be of any colors, which are converted.

- `filter = :linear`: between pixels of the picture, colors are mixed.
  `:nearest` takes the nearest one, for pictures whose pixels should show.
- `repeat = false`: outside the picture, the color of its edge goes on. With
  `true` the picture repeats.
- `mipmaps = true`: smaller copies of the picture are made and used where it
  is drawn small, which keeps it from flickering there.
- `srgb = true`: `image` holds colors, sRGB-encoded as `Colors.jl` colors are,
  and a shader gets them in linear light. With `false` it holds numbers,
  which reach the shader as they are, each channel from 0 to 1, for pictures
  that hold something else, such as directions. [`is_srgb`](@ref) tells which.
- `premultiplied = false`: `image`'s colors have their alpha apart from them,
  as `Colors.jl` colors do. With `true` it is already multiplied in, as in
  Cairo's images: into the sRGB-encoded colors if `srgb`.

# Fields
- `index::UInt32`: the texture's place in the array.
- `width::Int`, `height::Int`: in pixels.
- `handle::VkImage`, `view::VkImageView`, `format::VkFormat`: for use with
  Vulkan's C API. `format` is `VK_FORMAT_R8G8B8A8_SRGB`, or
  `VK_FORMAT_R8G8B8A8_UNORM` without `srgb`. The image is in the layout
  `VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL`.

The texture is destroyed by `close(texture)`, or with its window; its index is
then given to a texture that is made later. A window takes a few thousand
textures at a time, fewer on some graphics devices.
"""
function GPUTexture(window::Window, image::AbstractMatrix{<:Colorant}; filter::Symbol = :linear,
                    repeat::Bool = false, mipmaps::Bool = true, srgb::Bool = true,
                    premultiplied::Bool = false)
    window.open || throw(ArgumentError("the window is closed"))
    _check_filter(filter)
    height, width = size(image)
    _check_texture_size(window, width, height)
    rows = _texture_rows(image, srgb, premultiplied, srgb)
    g = window.graphics
    _check_texture_room(g)
    levels = mipmaps ? ndigits(max(width, height); base = 2) : 1
    format = srgb ? VK_FORMAT_R8G8B8A8_SRGB : VK_FORMAT_R8G8B8A8_UNORM
    handle, memory, view = _create_image(g, format, width, height,
        VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT,
        VK_IMAGE_ASPECT_COLOR_BIT; levels)
    try
        _fill_texture!(g, handle, width, height, levels, rows)
        index = _texture_index!(g, view, filter === :linear, repeat, levels > 1)
        texture = GPUTexture(handle, memory, view, index, width, height, levels, format, g, true)
        push!(g.textures, texture)
        return texture
    catch
        vkDestroyImageView(g, g.device, view, C_NULL)
        vkDestroyImage(g, g.device, handle, C_NULL)
        vkFreeMemory(g, g.device, memory, C_NULL)
        rethrow()
    end
end

# Not `repr(filter)`, which a trimmed program (`juliac --trim`) cannot call.
_check_filter(filter::Symbol) = filter in (:linear, :nearest) ||
    throw(ArgumentError("`filter` is `:linear` or `:nearest`, not `:" * String(filter) * "`"))

function _check_texture_size(window::Window, width::Integer, height::Integer)
    (width > 0 && height > 0) || throw(ArgumentError("a texture needs at least one pixel"))
    limit = window.max_texture_size
    max(width, height) <= limit || throw(ArgumentError(
        "the texture is to be $(width)×$(height) but the graphics device supports at most $limit pixels per side"))
    return
end

"""
    RenderTexture(window, width, height; format = window.color_format, depth = true,
                  filter = :linear, repeat = false) -> RenderTexture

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
  graphics device can draw to and look colors up in, also between pixels
  with `filter = :linear`.
- `depth = true`: the pass that draws to the texture has a depth image, as the
  window's own has, of the format `window.depth_format`. Without one, the
  pipelines that draw to it are made with `depth_format = VK_FORMAT_UNDEFINED`.
- `filter`, `repeat`: as for a `GPUTexture`.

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
                       format::VkFormat = window.color_format, depth::Bool = true,
                       filter::Symbol = :linear, repeat::Bool = false)
    window.open || throw(ArgumentError("the window is closed"))
    _check_filter(filter)
    _check_texture_size(window, width, height)
    g = window.graphics
    properties = @vkout VkFormatProperties vkGetPhysicalDeviceFormatProperties(g, g.physical_device, format)
    needed = _flags(VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT) | _flags(VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT)
    filter === :linear && (needed |= _flags(VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT))
    properties.optimalTilingFeatures & needed == needed || throw(ArgumentError(
        "the graphics device cannot draw to format $(Int(format)) and look colors up in it" *
        (filter === :linear ? ", mixing them between pixels" : "")))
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
        index = _texture_index!(g, view, filter === :linear, repeat, false)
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

Whether the texture holds colors, which shaders get in linear light (`true`),
or numbers, which reach them as they are (`false`). See [`GPUTexture`](@ref).
"""
is_srgb(texture::GPUTexture) = texture.format == VK_FORMAT_R8G8B8A8_SRGB

"""
    write_texture!(texture::GPUTexture, image::AbstractMatrix{<:Colorant};
                   srgb = is_srgb(texture), premultiplied = false) -> texture

Replace the picture with `image`, which must have its size. Its colors are
converted as [`GPUTexture`](@ref) converts them: `srgb` and `premultiplied`
say what they are, sRGB-encoded colors or numbers, with alpha apart or
multiplied in. With `srgb` other than the texture's, they are decoded or
encoded to what it holds. The smaller copies of a texture with mipmaps are
made again.

Like making a texture, this waits for the GPU, so it is for a picture that
changes now and then; one that changes every frame is costly this way.
"""
function write_texture!(texture::GPUTexture, image::AbstractMatrix{<:Colorant};
                        srgb::Bool = is_srgb(texture), premultiplied::Bool = false)
    texture.open || throw(ArgumentError("the texture is closed"))
    size(image) == (texture.height, texture.width) || throw(ArgumentError(
        "the image is $(size(image, 2))×$(size(image, 1)) but the texture is $(texture.width)×$(texture.height)"))
    rows = _texture_rows(image, srgb, premultiplied, is_srgb(texture))
    _fill_texture!(texture.graphics::Graphics, texture.handle, texture.width, texture.height,
                   texture.levels, rows)
    return texture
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
words: write them in GLSL with [`@glsl_str`](@ref) or [`@glsl_file`](@ref),
which compile them with the code that uses them. The bytes of a `.spv` file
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
  API. The layout has $PUSH_CONSTANT_BYTES bytes of push constants, for both shaders,
  and one descriptor set, set 0, with the window's textures at binding 0;
  see [`GPUTexture`](@ref).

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
    info = @vkstruct VkPipelineLayoutCreateInfo(pSetLayouts = g.texture_layout,
        pPushConstantRanges = VkPushConstantRange(PUSH_CONSTANT_STAGES, 0, PUSH_CONSTANT_BYTES))
    layout = @vkout VkPipelineLayout vkCreatePipelineLayout(g, device, info, C_NULL)
    vertex = fragment = VkShaderModule(C_NULL)
    try
        vertex = _load_shader(g, device, vertex_shader)
        fragment = _load_shader(g, device, fragment_shader)
        handle = _create_scene_pipeline(g, device, layout, vertex, fragment, depth, blend,
                                        color_format, depth_format, samples)
        pipeline = GPUPipeline(handle, layout, g.texture_set, device, g.vk::VulkanFunctions, g.pipelines, true)
        push!(g.pipelines, pipeline)
        return pipeline
    catch
        vkDestroyPipelineLayout(g, device, layout, C_NULL)
        rethrow()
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
    vkCmdBindDescriptorSets(pipeline.vk, command_buffer, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline.layout, 0, 1,
                            Ref(pipeline.textures), 0, C_NULL)
    vkCmdPushConstants(pipeline.vk, command_buffer, pipeline.layout, PUSH_CONSTANT_STAGES, 0, bytes, Ref(constants))
    vkCmdDraw(pipeline.vk, command_buffer, vertices, instances, 0, 0)
    return nothing
end
