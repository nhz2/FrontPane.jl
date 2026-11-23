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
`copyto!(buffer, data)`.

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

The elements of `data` must be laid out as the shader expects them; with
`std430` that is the case for `Float32`, `Int32`, `UInt32` and for structures
of them whose size is a multiple of 16 bytes, such as two `NTuple{4,Float32}`.

# Fields
- `address::UInt64`: where shaders see the memory.
- `size::Int`: in bytes.
- `handle::VkBuffer`: for use with Vulkan's C API. The buffer can also be used
  as a vertex, index, uniform or storage buffer.

The buffer is destroyed by `close(buffer)`, or with its window. It needs a
graphics device that offers Vulkan 1.2's buffer addresses, which is every
current one; an error is thrown otherwise.
"""
function GPUBuffer(window::Window, bytes::Integer)
    window.open || throw(ArgumentError("the window is closed"))
    bytes > 0 || throw(ArgumentError("a buffer needs a size of at least one byte"))
    g = window.graphics
    g.buffer_addresses ||
        error("this graphics device cannot give shaders the address of a buffer (Vulkan 1.2 `bufferDeviceAddress`)")
    device = g.device
    usage = VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT | VK_BUFFER_USAGE_STORAGE_BUFFER_BIT |
            VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT | VK_BUFFER_USAGE_VERTEX_BUFFER_BIT |
            VK_BUFFER_USAGE_INDEX_BUFFER_BIT
    info = @vkstruct VkBufferCreateInfo(size = bytes, usage = usage, sharingMode = VK_SHARING_MODE_EXCLUSIVE)
    handle = @vkout VkBuffer vkCreateBuffer(device, Ref(info), C_NULL)
    memory = VkDeviceMemory(C_NULL)
    try
        requirements = @vkout VkMemoryRequirements vkGetBufferMemoryRequirements(device, handle)
        # Memory that the CPU can write to directly. It stays mapped.
        kind = _memory_type(g.physical_device, requirements.memoryTypeBits,
                            VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)
        flags = Ref(@vkstruct VkMemoryAllocateFlagsInfo(flags = VK_MEMORY_ALLOCATE_DEVICE_ADDRESS_BIT))
        memory = GC.@preserve flags begin
            info = @vkstruct VkMemoryAllocateInfo(pNext = flags, allocationSize = requirements.size,
                                                  memoryTypeIndex = kind)
            @vkout VkDeviceMemory vkAllocateMemory(device, Ref(info), C_NULL)
        end
        @vkcheck vkBindBufferMemory(device, handle, memory, 0)
        pointer = @vkout Ptr{Cvoid} vkMapMemory(device, memory, 0, bytes, 0)
        address = vkGetBufferDeviceAddress(device, Ref(@vkstruct VkBufferDeviceAddressInfo(buffer = handle)))
        buffer = GPUBuffer(handle, memory, pointer, Int(bytes), UInt64(address), device, g.buffers, true)
        push!(g.buffers, buffer)
        return buffer
    catch
        vkDestroyBuffer(device, handle, C_NULL)
        vkFreeMemory(device, memory, C_NULL)
        rethrow()
    end
end

function GPUBuffer(window::Window, data::DenseArray{T}) where {T}
    buffer = GPUBuffer(window, sizeof(data))
    copyto!(buffer, data)
    return buffer
end

"""
    copyto!(buffer::GPUBuffer, data::Array) -> buffer

Copy `data` to the start of the buffer. It can be called every frame, between
frames: when [`done_drawing!`](@ref) returns, the GPU has finished with what
was there.
"""
function Base.copyto!(buffer::GPUBuffer, data::DenseArray{T}) where {T}
    isbitstype(T) || throw(ArgumentError("only plain data can be copied to the GPU, not $T"))
    buffer.open || throw(ArgumentError("the buffer is closed"))
    sizeof(data) <= buffer.size ||
        throw(ArgumentError("$(sizeof(data)) bytes do not fit in a buffer of $(buffer.size)"))
    GC.@preserve data unsafe_copyto!(Ptr{T}(buffer.pointer), pointer(data), length(data))
    return buffer
end

Base.isopen(buffer::GPUBuffer) = buffer.open
Base.isopen(pipeline::GPUPipeline) = pipeline.open

"""
    close(buffer::GPUBuffer)
    close(pipeline::GPUPipeline)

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
    GPUPipeline(window, vertex_shader, fragment_shader; depth = true, blend = false) -> GPUPipeline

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

Colors that a fragment shader writes are linear light. Both sides of a
triangle are drawn.

# Fields
- `handle::VkPipeline` and `layout::VkPipelineLayout`, for use with Vulkan's C
  API. The layout has $PUSH_CONSTANT_BYTES bytes of push constants, for both shaders,
  and nothing else.

The pipeline is destroyed by `close(pipeline)`, or with its window.
"""
function GPUPipeline(window::Window, vertex_shader::Vector{UInt32}, fragment_shader::Vector{UInt32};
                     depth::Bool = true, blend::Bool = false)
    window.open || throw(ArgumentError("the window is closed"))
    g = window.graphics
    device = g.device
    constants = Ref(VkPushConstantRange(PUSH_CONSTANT_STAGES, 0, PUSH_CONSTANT_BYTES))
    layout = GC.@preserve constants begin
        info = @vkstruct VkPipelineLayoutCreateInfo(pushConstantRangeCount = 1, pPushConstantRanges = constants)
        @vkout VkPipelineLayout vkCreatePipelineLayout(device, Ref(info), C_NULL)
    end
    vertex = fragment = VkShaderModule(C_NULL)
    try
        vertex = _load_shader(device, vertex_shader)
        fragment = _load_shader(device, fragment_shader)
        handle = _create_scene_pipeline(device, window.render_pass, layout, vertex, fragment, depth, blend)
        pipeline = GPUPipeline(handle, layout, device, g.pipelines, true)
        push!(g.pipelines, pipeline)
        return pipeline
    catch
        vkDestroyPipelineLayout(device, layout, C_NULL)
        rethrow()
    finally
        # A pipeline keeps what it needs of its shaders.
        vkDestroyShaderModule(device, vertex, C_NULL)
        vkDestroyShaderModule(device, fragment, C_NULL)
    end
end

function GPUPipeline(window::Window, vertex_shader::Vector{UInt8}, fragment_shader::Vector{UInt8};
                     depth::Bool = true, blend::Bool = false)
    return GPUPipeline(window, _spirv_words(vertex_shader), _spirv_words(fragment_shader); depth, blend)
end

function _spirv_words(bytes::Vector{UInt8})
    (length(bytes) >= 4 && length(bytes) % 4 == 0) ||
        throw(ArgumentError("a compiled shader is a whole number of 32-bit words"))
    words = Vector{UInt32}(undef, length(bytes) ÷ 4)
    GC.@preserve bytes words unsafe_copyto!(Ptr{UInt8}(pointer(words)), pointer(bytes), length(bytes))
    return words
end

function _create_scene_pipeline(device::VkDevice, render_pass::VkRenderPass, layout::VkPipelineLayout,
                                vertex::VkShaderModule, fragment::VkShaderModule,
                                depth::Bool, blend::Bool)
    entry = "main"
    stages = [
        @vkstruct(VkPipelineShaderStageCreateInfo(stage = VK_SHADER_STAGE_VERTEX_BIT,
                                                  _module = vertex, pName = entry)),
        @vkstruct(VkPipelineShaderStageCreateInfo(stage = VK_SHADER_STAGE_FRAGMENT_BIT,
                                                  _module = fragment, pName = entry)),
    ]
    # Premultiplied-alpha "over" blending, when asked for.
    blend_attachment = Ref(@vkstruct VkPipelineColorBlendAttachmentState(blendEnable = blend,
        srcColorBlendFactor = VK_BLEND_FACTOR_ONE,
        dstColorBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA, colorBlendOp = VK_BLEND_OP_ADD,
        srcAlphaBlendFactor = VK_BLEND_FACTOR_ONE,
        dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA, alphaBlendOp = VK_BLEND_OP_ADD,
        colorWriteMask = VK_COLOR_COMPONENT_R_BIT | VK_COLOR_COMPONENT_G_BIT |
                         VK_COLOR_COMPONENT_B_BIT | VK_COLOR_COMPONENT_A_BIT))
    # The viewport and scissor are set for every frame, so that a window of
    # another size needs no new pipeline.
    dynamic_states = [VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR]
    GC.@preserve entry stages blend_attachment dynamic_states begin
        vertex_input = Ref(@vkstruct VkPipelineVertexInputStateCreateInfo())    # shaders fetch their own
        input_assembly = Ref(@vkstruct VkPipelineInputAssemblyStateCreateInfo(
            topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST))
        viewport = Ref(@vkstruct VkPipelineViewportStateCreateInfo(viewportCount = 1, scissorCount = 1))
        rasterization = Ref(@vkstruct VkPipelineRasterizationStateCreateInfo(
            polygonMode = VK_POLYGON_MODE_FILL, cullMode = VK_CULL_MODE_NONE,
            frontFace = VK_FRONT_FACE_COUNTER_CLOCKWISE, lineWidth = 1))
        multisample = Ref(@vkstruct VkPipelineMultisampleStateCreateInfo(
            rasterizationSamples = VK_SAMPLE_COUNT_1_BIT, minSampleShading = 1))
        depth_stencil = Ref(@vkstruct VkPipelineDepthStencilStateCreateInfo(depthTestEnable = depth,
            depthWriteEnable = depth, depthCompareOp = VK_COMPARE_OP_LESS, maxDepthBounds = 1))
        color_blend = Ref(@vkstruct VkPipelineColorBlendStateCreateInfo(attachmentCount = 1,
                                                                        pAttachments = blend_attachment))
        dynamic = Ref(@vkstruct VkPipelineDynamicStateCreateInfo(
            dynamicStateCount = length(dynamic_states), pDynamicStates = dynamic_states))
        GC.@preserve vertex_input input_assembly viewport rasterization multisample depth_stencil color_blend dynamic begin
            info = @vkstruct VkGraphicsPipelineCreateInfo(
                stageCount = length(stages), pStages = stages,
                pVertexInputState = vertex_input, pInputAssemblyState = input_assembly,
                pViewportState = viewport, pRasterizationState = rasterization,
                pMultisampleState = multisample, pDepthStencilState = depth_stencil,
                pColorBlendState = color_blend, pDynamicState = dynamic,
                layout = layout, renderPass = render_pass, subpass = 0, basePipelineIndex = -1)
            return @vkout VkPipeline vkCreateGraphicsPipelines(device, C_NULL, 1, Ref(info), C_NULL)
        end
    end
end

"""
    draw_pipeline!(command_buffer, pipeline, constants; vertices, instances = 1)

Draw with a [`GPUPipeline`](@ref): run its vertex shader `vertices` times,
`instances` times over, and fill the triangles that come out. For use in the
function given to [`done_drawing!`](@ref), which supplies the `command_buffer`.

`constants` is what the shaders are told for this draw, as their push
constants: a plain value of at most $PUSH_CONSTANT_BYTES bytes, laid out as the shaders
declare it. Typically it holds a transform and the addresses of the buffers to
read from:

```julia
struct Constants
    transform::NTuple{16,Float32}    # a mat4, column by column
    vertices::UInt64                 # a GPUBuffer's address
end

done_drawing!(window) do command_buffer
    draw_pipeline!(command_buffer, pipeline, Constants(transform, buffer.address); vertices = 36)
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
    vkCmdBindPipeline(command_buffer, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline.handle)
    vkCmdPushConstants(command_buffer, pipeline.layout, PUSH_CONSTANT_STAGES, 0, bytes, Ref(constants))
    vkCmdDraw(command_buffer, vertices, instances, 0, 0)
    return nothing
end
