# Vulkan setup and the per-frame rendering path.
#
# A frame is made in two halves. `begin_commands!` gets the image to draw to and
# starts the frame's command buffer; the application, or `end_drawing!` for
# one that only has an interface, records its render passes into it;
# `submit_commands!` hands the frame to the GPU and to the display's queue, waits
# for the GPU to finish drawing it, however long that takes, and then, where
# the window system says so, for the display to take it (see its documentation
# and `_after_present`). So only one frame is ever in the works. A frame uses
# a `FrameSlot` of the things it needs while it is drawn: its command buffer,
# its vertex data and so on. There are `FRAMES_IN_FLIGHT` of them, used in
# turn; since a frame is finished before the next is started, a slot is always
# free when its turn comes. Anything that is shared between frames and has to
# be replaced (the render target, a texture of a new size) still waits for the
# GPU to go idle first, which now costs nothing.

"""
    Vertex(x, y, u, v, color)

One corner of a triangle for [`draw_tri!`](@ref).

- `x`, `y`: position in pixels. The origin is the top-left corner of the
  window, `x` grows to the right and `y` grows downward.
- `u`, `v`: position in the window's texture, in texels. Use `(0, 0)` for
  shapes in a plain color: the texture is opaque white there. To draw an
  image, add it with [`add_to_atlas!`](@ref) and use coordinates inside the
  rectangle that returns.
- `color`: any `Colors.jl` color. Colors without an alpha channel are opaque.

The texel is multiplied by the color, in linear light. Across a triangle the
colors of its corners are mixed in linear light too, with their alpha
multiplied in.

A `Vertex` is what the GPU reads. Its position and texture coordinates are
`Float32`, and its `color` is an `RGBA{N0f8}`: 8-bit sRGB with straight
alpha, as color pickers return colors, whatever color it was made from.
Channels are clamped to 0 to 1 and rounded to the nearest of 256 levels; NaN
is taken as 0.
"""
struct Vertex
    x::Float32
    y::Float32
    u::Float32
    v::Float32
    color::RGBA{N0f8}             # sRGB, straight alpha
    Vertex(x, y, u, v, color::Colorant) = new(x, y, u, v, _rgba8(color))
end

"""
    PixelRect(x, y, width, height)

An axis-aligned rectangle in pixels of the window's drawable area, with
`(x, y)` its top-left corner. What the drawing functions take
([`draw_rect!`](@ref), [`push_clip!`](@ref), [`draw_texture!`](@ref),
[`start_text_input!`](@ref)), and what [`add_to_atlas!`](@ref) returns, in
texels.

Widgets take a [`Rect`](@ref) instead, relative to the window;
[`pixel_rect`](@ref) converts one to a `PixelRect`, to draw exactly where a
widget is, and [`relative_rect`](@ref) goes the other way. The layout
functions, such as [`cut_top`](@ref), work on both.
"""
struct PixelRect
    x::Float64
    y::Float64
    width::Float64
    height::Float64
end

"""
    Rect(x, y, width, height)

An axis-aligned rectangle relative to the window, with `(x, y)` its top-left
corner: `x` and `width` are fractions of the window's width, `y` and `height`
fractions of its height. `Rect(0, 0, 1, 1)` is the whole window, whatever its
size. What widgets take, so that an interface keeps its arrangement when the
window is resized. The layout functions, such as [`cut_top`](@ref), work on
both kinds.

[`pixel_rect`](@ref) converts one to a [`PixelRect`](@ref), for the drawing
functions, and [`relative_rect`](@ref) goes the other way.
"""
struct Rect
    x::Float64
    y::Float64
    width::Float64
    height::Float64
end

# Either kind, for what works on both: the layout functions.
const _AnyRect = Union{Rect,PixelRect}

# A run of vertices drawn with one scissor rectangle (x, y, width, height).
struct Batch
    scissor::NTuple{4,Int32}
    first::Int32
    count::Int32
    texture::Int32      # what it is drawn from: an index in the window's array of textures
    sampler::Int32      # how: an index in its array of samplers
    mode::Int32         # how: one of the two below
    layer::Int32        # the overlay it was drawn in (see `push_overlay!`); 1 for none
end

# The interface's own two textures have the first two places in the array.
const ATLAS_TEXTURE = Int32(0)      # glyphs, shapes and `add_to_atlas!`'s images
const IMAGES_TEXTURE = Int32(1)     # the color images drawn in this frame
const RESERVED_TEXTURES = 2

const _SAMPLERS_DOC = """
    SAMPLER_NEAREST, SAMPLER_LINEAR, SAMPLER_ANISOTROPIC,
    SAMPLER_NEAREST_REPEAT, SAMPLER_LINEAR_REPEAT, SAMPLER_ANISOTROPIC_REPEAT, SAMPLER_SHADOW

The window's own samplers: their indices in its array of samplers, which
shaders combine with a texture of its array of textures (see
[`GPUTexture`](@ref)), and which [`draw_texture!`](@ref) takes.

- `SAMPLER_NEAREST` (0): the nearest texel, for pictures whose pixels should
  show, and for integers, which cannot be mixed.
- `SAMPLER_LINEAR` (1): texels mixed between, and mipmaps used where there
  are any. For pictures drawn flat, facing the viewer, as the interface draws.
- `SAMPLER_ANISOTROPIC` (2): the same, and where a surface is seen at a
  slant, more texels sampled along the slant, which keeps it sharp there
  (anisotropic filtering, of up to 8 samples). For textures in a 3D scene.
- `SAMPLER_NEAREST_REPEAT` (3), `SAMPLER_LINEAR_REPEAT` (4),
  `SAMPLER_ANISOTROPIC_REPEAT` (5): the same three, with the texture
  repeating outside of `(0, 0)` to `(1, 1)`. The others clamp: the edge goes on.
- `SAMPLER_SHADOW` (6): compares depths, for a shadow map: a lookup with
  `sampler2DShadow` gives 1 where the reference depth is less than or equal
  to the stored one, mixed between texels, and clamps at the edges.

A sampler of your own gets an index with [`SamplerSlot`](@ref).
"""
const SAMPLER_NEAREST = UInt32(0)
const SAMPLER_LINEAR = UInt32(1)
const SAMPLER_ANISOTROPIC = UInt32(2)
const SAMPLER_NEAREST_REPEAT = UInt32(3)
const SAMPLER_LINEAR_REPEAT = UInt32(4)
const SAMPLER_ANISOTROPIC_REPEAT = UInt32(5)
const SAMPLER_SHADOW = UInt32(6)
for name in (:SAMPLER_NEAREST, :SAMPLER_LINEAR, :SAMPLER_ANISOTROPIC, :SAMPLER_NEAREST_REPEAT,
             :SAMPLER_LINEAR_REPEAT, :SAMPLER_ANISOTROPIC_REPEAT, :SAMPLER_SHADOW)
    @eval @doc _SAMPLERS_DOC $name
end
const RESERVED_SAMPLERS = 7
const MAX_SAMPLERS = 64          # the length of the array of samplers

const PREMULTIPLIED_MODE = Int32(0)     # the texel has its alpha multiplied into it
const STRAIGHT_MODE = Int32(1)          # ... or not; the shader multiplies it in

# A color image that `draw_image!` copied for the frame being built.
struct FrameImage
    bytes::Int      # where its RGBA bytes start in `window.image_bytes`, zero-based
    width::Int
    height::Int
    vertex::Int     # the first of its six vertices, zero-based
end

# A buffer in host-visible memory that stays mapped for its whole life.
mutable struct HostBuffer
    const buffer::VkBuffer
    const memory::VkDeviceMemory
    const pointer::Ptr{Cvoid}
    const size::Int
end

# `Graphics` holds the buffers, pipelines and textures, and they need it, so one of
# the types has to be named before it exists.
abstract type AbstractGraphics end

# What an application makes for a scene of its own; see scene.jl. They are
# defined here because the window keeps a list of them, to destroy what is
# left of them when it closes.
mutable struct GPUBuffer
    const handle::VkBuffer
    const memory::VkDeviceMemory        # the GPU's own
    const size::Int                     # in bytes
    const address::UInt64               # where shaders see it
    const device::VkDevice
    const vk::VulkanFunctions           # of its window
    const siblings::Vector{GPUBuffer}   # the list of its window
    const graphics::AbstractGraphics    # its window's
    open::Bool
end

mutable struct CPUBuffer
    const handle::VkBuffer
    const memory::VkDeviceMemory        # memory the CPU sees, which stays mapped
    const pointer::Ptr{Cvoid}           # where the CPU sees it
    const size::Int                     # in bytes
    const device::VkDevice
    const vk::VulkanFunctions           # of its window
    const siblings::Vector{CPUBuffer}   # the list of its window
    const graphics::AbstractGraphics    # its window's
    open::Bool
end

mutable struct GPUPipeline
    const handle::VkPipeline
    const layout::VkPipelineLayout      # the window's, which every pipeline has
    const device::VkDevice
    const vk::VulkanFunctions           # of its window
    const siblings::Vector{GPUPipeline}
    # The render pass it was made to draw in; see `_check_pass`.
    const color_format::VkFormat
    const depth_format::VkFormat
    const samples::VkSampleCountFlagBits
    const graphics::AbstractGraphics
    open::Bool
end

# An image that FrontPane made and destroys, its view of the whole of it, and
# the view's place in the array of textures. The interface's own two textures
# are these too, at the two indices that are kept for them.
mutable struct GPUTexture
    const handle::VkImage
    const memory::VkDeviceMemory
    const view::VkImageView
    const index::UInt32                 # in the array of textures that shaders see
    const width::Int
    const height::Int
    const levels::Int                   # 1 without mipmaps
    const format::VkFormat
    const usage::UInt32                 # what the image was made for (`VkImageUsageFlags`)
    const srgb::Bool                    # made from sRGB-encoded colors; see `is_srgb`
    # What its window may use its format for (`_format_uses`), and whether the
    # format is one of integers: looked up here once, for `draw_texture!`.
    const uses::UInt32
    const integers::Bool
    const graphics::AbstractGraphics
    open::Bool
end

# A place in the array of textures for an image view of the application's,
# which it keeps and destroys.
mutable struct TextureSlot
    const view::VkImageView
    const index::UInt32
    const width::Int
    const height::Int
    const graphics::AbstractGraphics
    open::Bool
end

# A place in the array of samplers for a sampler of the application's, which
# it keeps and destroys.
mutable struct SamplerSlot
    const sampler::VkSampler
    const index::UInt32
    const graphics::AbstractGraphics
    open::Bool
end

const FRAMES_IN_FLIGHT = 2

# What one pending frame keeps using until the GPU has finished it.
mutable struct FrameSlot
    const command_buffer::VkCommandBuffer
    fence::VkFence                  # signaled when the slot's frame has finished
    image_available::VkSemaphore    # signaled when the acquired image may be drawn to
    vertex_buffer::Union{Nothing,HostBuffer}
    staging::Union{Nothing,HostBuffer}          # for uploading rows of the atlas
    image_staging::Union{Nothing,HostBuffer}    # for uploading the frame's color images
end

# Everything whose lifetime is tied to one drawable size.
mutable struct Target
    const width::Int
    const height::Int
    const swapchain::VkSwapchainKHR             # null when drawing offscreen
    const color_images::Vector{VkImage}
    const color_memory::VkDeviceMemory          # offscreen only, null otherwise
    const color_views::Vector{VkImageView}
    const depth_image::VkImage
    const depth_memory::VkDeviceMemory
    const depth_view::VkImageView
    # One per swapchain image: a present may still hold its semaphore when the
    # next frame, which draws to another image, is submitted.
    const render_finished::Vector{VkSemaphore}
    stale::Bool      # the swapchain must be rebuilt before the next frame
    rendered::Bool   # offscreen only: the color image holds a finished frame
    # An on-screen window that the software renderer draws: where each frame
    # is copied to, for the window system to show (`_show_frame!`).
    readback::Union{Nothing,HostBuffer}
end

# The Vulkan objects that live as long as the window. They are filled in one
# by one as the window opens, so that `_release!` can undo however much was
# done, whether opening failed part-way or the window is being closed.
Base.@kwdef mutable struct Graphics <: AbstractGraphics
    instance::VkInstance = VkInstance(C_NULL)
    vk::Union{Nothing,VulkanFunctions} = nothing    # the Vulkan functions, filled in as they are had
    messenger::VkDebugUtilsMessengerEXT = VkDebugUtilsMessengerEXT(C_NULL)
    surface::VkSurfaceKHR = VkSurfaceKHR(C_NULL)
    physical_device::VkPhysicalDevice = VkPhysicalDevice(C_NULL)
    device::VkDevice = VkDevice(C_NULL)
    queue::VkQueue = VkQueue(C_NULL)
    api_version::UInt32 = 0                     # of Vulkan, as asked of the instance
    command_pool::VkCommandPool = VkCommandPool(C_NULL)
    frames::Vector{FrameSlot} = FrameSlot[]
    # The one layout of every pipeline, the interface's and the application's:
    # the arrays of textures and samplers as set 0, and push constants. With
    # it, the set is bound once for a frame and stays bound, whichever
    # pipelines draw (see `_bind_textures!`).
    pipeline_layout::VkPipelineLayout = VkPipelineLayout(C_NULL)
    compute::Bool = false                       # the queue also runs compute pipelines
    # The pipeline that draws the interface, one for each kind of render pass
    # it has been drawn in: the formats of the color, depth and stencil
    # attachments, and the samples per pixel.
    gui_pipelines::Dict{Tuple{VkFormat,VkFormat,VkFormat,VkSampleCountFlagBits},VkPipeline} =
        Dict{Tuple{VkFormat,VkFormat,VkFormat,VkSampleCountFlagBits},VkPipeline}()
    buffers::Vector{GPUBuffer} = GPUBuffer[]
    cpu_buffers::Vector{CPUBuffer} = CPUBuffer[]
    pipelines::Vector{GPUPipeline} = GPUPipeline[]
    # The formats of the render pass in progress, where `begin_pass!` began
    # it for the window or for a texture and so knows them (`pass_known`):
    # what is drawn in it must have been made for them (`_check_pass`).
    pass_known::Bool = false
    pass_color::VkFormat = VK_FORMAT_UNDEFINED
    pass_depth::VkFormat = VK_FORMAT_UNDEFINED      # `VK_FORMAT_UNDEFINED`: a pass without depths
    # One array of textures that every shader sees, in which a texture is
    # known by its index: the interface's own two, then the application's,
    # which are images made here (`textures`) or views of its own in a place
    # it was given (`texture_slots`).
    textures::Vector{GPUTexture} = GPUTexture[]
    texture_slots::Vector{TextureSlot} = TextureSlot[]
    texture_capacity::Int = 0                   # the length of the array
    texture_used::Int = RESERVED_TEXTURES       # indices below this have been handed out
    texture_free::Vector{UInt32} = UInt32[]     # those that were given back
    texture_layout::VkDescriptorSetLayout = VkDescriptorSetLayout(C_NULL)
    texture_pool::VkDescriptorPool = VkDescriptorPool(C_NULL)
    texture_set::VkDescriptorSet = VkDescriptorSet(C_NULL)
    # Beside it in the set, an array of samplers: the window's own, then the
    # application's.
    samplers::Vector{VkSampler} = VkSampler[]                     # the window's own
    sampler_slots::Vector{SamplerSlot} = SamplerSlot[]            # the application's
    sampler_used::Int = RESERVED_SAMPLERS       # indices below this have been handed out
    sampler_free::Vector{UInt32} = UInt32[]     # those that were given back
    max_anisotropy::Float32 = 1
    # What the window may do with each format: the baseline, and what it was
    # opened for beyond it (see `BASELINE_FORMATS`).
    formats::Vector{Pair{VkFormat,UInt32}} = Pair{VkFormat,UInt32}[]
    upload_commands::VkCommandBuffer = VkCommandBuffer(C_NULL)   # for filling textures, between or during frames
    show_due::UInt64 = 0                        # `_show_frame!`: when the next frame may be shown,
    show_paced::Bool = false                    # unless the window system paced the last one
end

# ---------------------------------------------------------------------------
# Small helpers.

_flags(flags::Integer) = UInt32(flags)

function _memory_type(vk, physical_device::VkPhysicalDevice, type_bits::Integer, flags)
    kind = _find_memory_type(vk, physical_device, type_bits, flags)
    kind === nothing && error("the graphics device has no suitable memory type")
    return kind
end

# Or `nothing`, if there is none.
function _find_memory_type(vk, physical_device::VkPhysicalDevice, type_bits::Integer, flags)
    wanted = _flags(flags)
    properties = @vkout VkPhysicalDeviceMemoryProperties vkGetPhysicalDeviceMemoryProperties(vk, physical_device)
    for i in 1:Int(properties.memoryTypeCount)
        if type_bits & (1 << (i - 1)) != 0 && properties.memoryTypes[i].propertyFlags & wanted == wanted
            return i - 1
        end
    end
    return nothing
end

"""
    FrontPane.memory_type(window, type_bits, properties) -> Int

The index of a memory type of the window's graphics device that is one of
`type_bits` (the `memoryTypeBits` of a `VkMemoryRequirements`) and has all of
`properties`, for the `memoryTypeIndex` of a `VkMemoryAllocateInfo`:

```julia
requirements = @vkout VkMemoryRequirements vkGetBufferMemoryRequirements(window, device, buffer)
info = @vkstruct VkMemoryAllocateInfo(allocationSize = requirements.size,
    memoryTypeIndex = FrontPane.memory_type(window, requirements.memoryTypeBits,
        VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT))
```

An error if there is none.
"""
memory_type(window, type_bits::Integer, properties) =
    _memory_type(window, window.physical_device, type_bits, properties)

function _allocate(g::Graphics, requirements::VkMemoryRequirements, flags)
    info = @vkstruct VkMemoryAllocateInfo(allocationSize = requirements.size,
        memoryTypeIndex = _memory_type(g, g.physical_device, requirements.memoryTypeBits, flags))
    return @vkout VkDeviceMemory vkAllocateMemory(g, g.device, info, C_NULL)
end

function HostBuffer(g::Graphics, size::Integer, usage)
    device = g.device
    info = @vkstruct VkBufferCreateInfo(size = size, usage = usage, sharingMode = VK_SHARING_MODE_EXCLUSIVE)
    buffer = @vkout VkBuffer vkCreateBuffer(g, device, info, C_NULL)
    memory = VkDeviceMemory(C_NULL)
    try
        requirements = @vkout VkMemoryRequirements vkGetBufferMemoryRequirements(g, device, buffer)
        memory = _allocate(g, requirements, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)
        @vkcheck vkBindBufferMemory(g, device, buffer, memory, 0)
        pointer = @vkout Ptr{Cvoid} vkMapMemory(g, device, memory, 0, size, 0)
        return HostBuffer(buffer, memory, pointer, size)
    catch
        vkDestroyBuffer(g, device, buffer, C_NULL)
        vkFreeMemory(g, device, memory, C_NULL)
        rethrow()
    end
end

function _destroy(buffer::Union{GPUBuffer,CPUBuffer})
    buffer.open || return nothing
    buffer.open = false
    vkDestroyBuffer(buffer.vk, buffer.device, buffer.handle, C_NULL)
    vkFreeMemory(buffer.vk, buffer.device, buffer.memory, C_NULL)
    return nothing
end

function _destroy(pipeline::GPUPipeline)
    pipeline.open || return nothing
    pipeline.open = false
    vkDestroyPipeline(pipeline.vk, pipeline.device, pipeline.handle, C_NULL)
    return nothing      # its layout is the window's
end

function _destroy(g::Graphics, buffer::HostBuffer)
    vkDestroyBuffer(g, g.device, buffer.buffer, C_NULL)
    vkFreeMemory(g, g.device, buffer.memory, C_NULL)   # freeing the memory also unmaps it
    return nothing
end

function _create_view(g::Graphics, image::VkImage, format::VkFormat, aspect; levels::Integer = 1)
    info = @vkstruct VkImageViewCreateInfo(image = image, viewType = VK_IMAGE_VIEW_TYPE_2D,
        format = format, subresourceRange = VkImageSubresourceRange(aspect, 0, levels, 0, 1))
    return @vkout VkImageView vkCreateImageView(g, g.device, info, C_NULL)
end

# Returns (image, memory, view).
function _create_image(g::Graphics, format::VkFormat, width::Integer, height::Integer, usage, aspect;
                       levels::Integer = 1)
    device = g.device
    info = @vkstruct VkImageCreateInfo(imageType = VK_IMAGE_TYPE_2D, format = format,
        extent = VkExtent3D(width, height, 1), mipLevels = levels, arrayLayers = 1,
        samples = VK_SAMPLE_COUNT_1_BIT, tiling = VK_IMAGE_TILING_OPTIMAL, usage = usage,
        sharingMode = VK_SHARING_MODE_EXCLUSIVE, initialLayout = VK_IMAGE_LAYOUT_UNDEFINED)
    image = @vkout VkImage vkCreateImage(g, device, info, C_NULL)
    memory = VkDeviceMemory(C_NULL)
    try
        requirements = @vkout VkMemoryRequirements vkGetImageMemoryRequirements(g, device, image)
        memory = _allocate(g, requirements, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT)
        @vkcheck vkBindImageMemory(g, device, image, memory, 0)
        return image, memory, _create_view(g, image, format, aspect; levels)
    catch
        vkDestroyImage(g, device, image, C_NULL)
        vkFreeMemory(g, device, memory, C_NULL)
        rethrow()
    end
end

# ---------------------------------------------------------------------------
# Instance and device.

# What the validation layer has to say goes to the logger, so that it shows
# up with everything else the program reports, and tests can count it.
function _debug_callback(severity::UInt32, types::UInt32,
                         data::Ptr{VkDebugUtilsMessengerCallbackDataEXT}, ::Ptr{Cvoid})::UInt32
    message = something(VkCView{VkDebugUtilsMessengerCallbackDataEXT}(data).pMessage, "")
    if severity & _flags(VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT) != 0
        @error "Vulkan validation" message
    else
        @warn "Vulkan validation" message
    end
    return VK_FALSE
end

"""
    FrontPane.device_extension_names(vk, physical_device) -> Set{String}

The names of the Vulkan device extensions that a physical device offers. For
the function given to [`open_window`](@ref) as `configure_device`, to ask for
an extension only where there is one.
"""
device_extension_names(vk, physical_device::VkPhysicalDevice) =
    Set{String}(extension.extensionName for extension in
        @vklist VkExtensionProperties vkEnumerateDeviceExtensionProperties(vk, physical_device, C_NULL))

# Sets `g.instance`, `g.vk` and, with validation, `g.messenger`. Leaves the
# instance null if there is no driver for it (see `_driver`).
function _create_instance!(g::Graphics, title::String, extensions::Vector{String}, validation::Bool,
                           software::Bool, version::UInt32)
    driver = _driver(software, validation)
    driver === nothing && return
    vk = g.vk = VulkanFunctions(driver.entry)
    extensions = copy(extensions)
    offered = _instance_extension_names(vk)
    flags = UInt32(0)
    if Sys.isapple() && "VK_KHR_portability_enumeration" in offered
        # Without this the loader hides drivers that are portability
        # implementations, such as MoltenVK in the Vulkan SDK.
        push!(extensions, "VK_KHR_portability_enumeration")
        flags = _flags(VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR)
    end
    if driver.layered
        # The validation layer is in `driver.entry` already (see layers.jl),
        # not enabled by its name. What it has to say goes to a messenger of
        # this extension, which is the layer's own.
        "VK_EXT_debug_utils" in extensions || push!(extensions, "VK_EXT_debug_utils")
    elseif validation
        @warn "FrontPane: `validation = true` was requested, but " * _no_validation_reason() *
              ". The window is opened without validation."
    end
    # A driver of our own is handed to the loader with the instance.
    direct = driver.direct != C_NULL && "VK_LUNARG_direct_driver_loading" in offered
    direct && push!(extensions, "VK_LUNARG_direct_driver_loading")
    drivers = @vkstruct VkDirectDriverLoadingListLUNARG(driverCount = 1,
        pDrivers = @vkstruct(VkDirectDriverLoadingInfoLUNARG(pfnGetInstanceProcAddr = driver.direct)),
        mode = VK_DIRECT_DRIVER_LOADING_MODE_INCLUSIVE_LUNARG)
    # Vulkan 1.0 has no `vkEnumerateInstanceVersion`.
    available_version = _vk_function_or_null(vk, :vkEnumerateInstanceVersion) == C_NULL ?
        _vk_version(1, 0) : @vkout UInt32 vkEnumerateInstanceVersion(vk)
    available_version >= BASELINE_VERSION || error("FrontPane needs Vulkan 1.3; the Vulkan " *
        (driver.loader ? "loader" : "driver") * " on this system is of version " *
        _vk_version_text(available_version) * ".")
    g.api_version = min(available_version, version)
    application = @vkstruct VkApplicationInfo(pApplicationName = title,
        applicationVersion = _vk_version(0, 1), pEngineName = "FrontPane",
        engineVersion = _vk_version(0, 1), apiVersion = g.api_version)
    # Two calls rather than `pNext = direct ? drivers : nothing`, which would
    # leave the type of the structure to be found out while running.
    g.instance = direct ? _vk_create_instance(vk, drivers, flags, application, extensions) :
                          _vk_create_instance(vk, nothing, flags, application, extensions)
    _vk_load_instance!(vk, g.instance)
    if driver.layered && _vk_function_or_null(vk, :vkCreateDebugUtilsMessengerEXT) != C_NULL
        info = @vkstruct VkDebugUtilsMessengerCreateInfoEXT(
            messageSeverity = VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT |
                              VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT,
            messageType = VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT |
                          VK_DEBUG_UTILS_MESSAGE_TYPE_PERFORMANCE_BIT_EXT,
            pfnUserCallback = @cfunction(_debug_callback, UInt32,
                (UInt32, UInt32, Ptr{VkDebugUtilsMessengerCallbackDataEXT}, Ptr{Cvoid})))
        g.messenger = @vkout VkDebugUtilsMessengerEXT vkCreateDebugUtilsMessengerEXT(vk, g.instance,
                                                                                    info, C_NULL)
    end
    return
end

function _vk_create_instance(vk::VulkanFunctions, next, flags::Integer,
                             application::VkChain{VkApplicationInfo}, extensions::Vector{String})
    info = @vkstruct VkInstanceCreateInfo(flags = flags, pApplicationInfo = application, pNext = next,
        enabledExtensionCount = length(extensions), ppEnabledExtensionNames = extensions)
    return @vkout VkInstance vkCreateInstance(vk, info, C_NULL)
end

# Which of several usable devices is used: the highest.
_device_rank(type::VkPhysicalDeviceType) =
    type == VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU ? 4 :
    type == VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU ? 3 :
    type == VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU ? 2 :
    type == VK_PHYSICAL_DEVICE_TYPE_CPU ? 0 : 1

# The first queue family of `physical_device` that can draw, and present to
# `surface` if there is one; -1 if there is none.
function _pick_queue_family(vk, physical_device::VkPhysicalDevice, surface::VkSurfaceKHR)
    families = @vklist VkQueueFamilyProperties vkGetPhysicalDeviceQueueFamilyProperties(vk, physical_device)
    for (i, family) in enumerate(families)
        family.queueFlags & _flags(VK_QUEUE_GRAPHICS_BIT) != 0 || continue
        if !isnull(surface)
            supported = @vkout VkBool32 vkGetPhysicalDeviceSurfaceSupportKHR(vk, physical_device, i - 1, surface)
            supported == VK_TRUE || continue
        end
        return i - 1
    end
    return -1
end

# What every graphics device must have, and what is turned on for every
# window, so that an application can count on it: Vulkan 1.3 and the features
# below. They are what FrontPane uses itself (dynamic rendering: render
# passes that are begun with the images to draw to, and need no render pass or
# framebuffer objects; the addresses of buffers, for `GPUBuffer`), and what
# decides how an application writes its shaders and organizes its data, which
# it should not have to do in two ways.
const BASELINE_VERSION = _vk_version(1, 3)
const BASELINE_10 = @vkstruct VkPhysicalDeviceFeatures(samplerAnisotropy = true,
                                                        shaderSampledImageArrayDynamicIndexing = true)
# The features of Vulkan 1.2 and 1.3 are written out by name where they are
# checked (`_baseline_missing`) and turned on (`_create_device`): they are
# fields of chained structures, read and set with constant names
# (`features12.bufferDeviceAddress`). Keep the two lists the same:
#   1.2: bufferDeviceAddress, scalarBlockLayout, timelineSemaphore, and, for
#        arrays of textures of any length that a shader indexes with any number,
#        descriptorIndexing, shaderSampledImageArrayNonUniformIndexing,
#        descriptorBindingSampledImageUpdateAfterBind,
#        descriptorBindingUpdateUnusedWhilePending, descriptorBindingPartiallyBound,
#        descriptorBindingVariableDescriptorCount, runtimeDescriptorArray
#   1.3: dynamicRendering, synchronization2

# ---------------------------------------------------------------------------
# The formats every window has.
#
# Tests and most development run on the software renderer, which can do
# nearly everything with every format, and so can the GPU of whoever writes
# the code; other devices cannot. So what a format may be used for is not
# asked of the device at hand, but looked up here: the uses that Vulkan
# promises of every device, and very little more. Only a device that has them
# all is used (`_formats_missing`), and FrontPane's own functions refuse any
# other use (`_check_format`), on every device alike: what works on one
# device works on all. An application that needs more asks for it as the
# window opens (`device_formats`), and then only a device with that is used.
#
# A use is a set of Vulkan's `VK_FORMAT_FEATURE_...` bits.
const FORMAT_LOOKUP = _flags(VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT) | _flags(VK_FORMAT_FEATURE_BLIT_SRC_BIT)
const FORMAT_MIX = _flags(VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT)
const FORMAT_COLOR = _flags(VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT)
const FORMAT_DRAW = FORMAT_COLOR | _flags(VK_FORMAT_FEATURE_BLIT_DST_BIT)
const FORMAT_BLEND = _flags(VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT)
const FORMAT_STORE = _flags(VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT)
const FORMAT_DEPTH = _flags(VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT)
# The smaller copies of a texture are made by blitting, mixing texels.
const FORMAT_MIPMAPS = FORMAT_LOOKUP | FORMAT_MIX | _flags(VK_FORMAT_FEATURE_BLIT_DST_BIT)

# What a format must be usable for, for an image of it to be made for `usage`
# (`VkImageUsageFlags`): asked of a texture as it is made, and by the
# validation layer of every image (layers.jl).
const USAGE_FORMAT_USES = (
    _flags(VK_IMAGE_USAGE_SAMPLED_BIT) => _flags(VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT),
    _flags(VK_IMAGE_USAGE_STORAGE_BIT) => FORMAT_STORE,
    _flags(VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT) => FORMAT_COLOR,
    _flags(VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT) => FORMAT_DEPTH)

function _usage_format_uses(usage::UInt32)
    needed = UInt32(0)
    for (bit, uses) in USAGE_FORMAT_USES
        usage & bit == 0 || (needed |= uses)
    end
    return needed
end

# (format, its name, uses) for each `VK_FORMAT_<name>`.
function _format_rows(uses::UInt32, names::Symbol...)
    return Tuple{VkFormat,String,UInt32}[
        (getfield(LibVulkan, Symbol(:VK_FORMAT_, name))::VkFormat, "VK_FORMAT_" * String(name), uses)
        for name in names]
end

# The rows are those of "Required Format Support" in the Vulkan specification
# that an application is likely to use, with the uses required there of every
# device. A few uses are added to them, marked below: nothing in the
# specification promises them, but the GPUs of desktops and laptops (AMD,
# Intel, NVIDIA, Apple) have them, and so have more than 99% of the phones
# with Vulkan 1.3 that vulkan.gpuinfo.org heard from in the year to December
# 2026. A use that fewer devices have stays out, however common it is on a
# desk: an application asks for it with `device_formats`.
const BASELINE_FORMAT_ROWS = vcat(
    # Colors and numbers from 0 to 1, and half floats: everything but storage.
    _format_rows(FORMAT_LOOKUP | FORMAT_MIX | FORMAT_DRAW | FORMAT_BLEND,
        :R8_UNORM, :R8G8_UNORM, :R8G8B8A8_SRGB, :B8G8R8A8_UNORM, :B8G8R8A8_SRGB,
        :A2B10G10R10_UNORM_PACK32, :R16_SFLOAT, :R16G16_SFLOAT),
    _format_rows(FORMAT_LOOKUP | FORMAT_MIX | FORMAT_DRAW | FORMAT_BLEND | FORMAT_STORE,
        :R8G8B8A8_UNORM, :R16G16B16A16_SFLOAT),
    # 16 bits from 0 to 1. Vulkan promises nothing of them; all of this is
    # added. Mixing their texels is not: desktops can, but of the phones only
    # 56% can mix `R16G16_UNORM` and `R16G16B16A16_UNORM` (96% `R16_UNORM`,
    # which is kept like the other two). Nor is storage: Intel's GPUs have it
    # only from the 11th generation.
    _format_rows(FORMAT_LOOKUP | FORMAT_DRAW | FORMAT_BLEND,
        :R16_UNORM, :R16G16_UNORM, :R16G16B16A16_UNORM),
    # Looked up and mixed, not drawn to.
    _format_rows(FORMAT_LOOKUP | FORMAT_MIX,
        :R8_SNORM, :R8G8_SNORM, :B10G11R11_UFLOAT_PACK32, :E5B9G9R9_UFLOAT_PACK32),
    _format_rows(FORMAT_LOOKUP | FORMAT_MIX | FORMAT_STORE, :R8G8B8A8_SNORM),
    # Integers: never mixed or blended.
    _format_rows(FORMAT_LOOKUP | FORMAT_DRAW,
        :R8_UINT, :R8_SINT, :R8G8_UINT, :R8G8_SINT, :R16_UINT, :R16_SINT, :R16G16_UINT, :R16G16_SINT),
    _format_rows(FORMAT_LOOKUP | FORMAT_DRAW | FORMAT_STORE,
        :R8G8B8A8_UINT, :R8G8B8A8_SINT, :R16G16B16A16_UINT, :R16G16B16A16_SINT,
        :R32_UINT, :R32_SINT, :R32G32_UINT, :R32G32_SINT, :R32G32B32A32_UINT, :R32G32B32A32_SINT),
    # Single floats, as Vulkan promises them: neither mixed nor blended into.
    # Desktops can do both, but of the phones 86% mix them and 60% blend.
    _format_rows(FORMAT_LOOKUP | FORMAT_DRAW | FORMAT_STORE,
        :R32_SFLOAT, :R32G32_SFLOAT, :R32G32B32A32_SFLOAT),
    # Depths. Vulkan promises a pass depths of `D16_UNORM`, and of one of
    # `D32_SFLOAT` and `X8_D24_UNORM_PACK32`; here it is always `D32_SFLOAT`
    # (added), so that depths are as precise on every device.
    _format_rows(FORMAT_LOOKUP | FORMAT_DEPTH, :D16_UNORM, :D32_SFLOAT),
    # Depths with a stencil, for passes made with Vulkan (added: Vulkan
    # promises one of this and `D24_UNORM_S8_UINT`, which AMD's GPUs lack).
    _format_rows(FORMAT_DEPTH, :D32_SFLOAT_S8_UINT))

const BASELINE_FORMATS = Pair{VkFormat,UInt32}[format => uses for (format, _, uses) in BASELINE_FORMAT_ROWS]

# The format of the depths of the window's own pass.
const DEPTH_FORMAT = VK_FORMAT_D32_SFLOAT

# Formats of integers: a shader reads them as integers, and nothing mixes them.
const INTEGER_FORMAT_ROWS = _format_rows(UInt32(0),
    (Symbol(layout, :_, kind) for kind in (:UINT, :SINT) for layout in (
        :R8, :R8G8, :R8G8B8, :B8G8R8, :R8G8B8A8, :B8G8R8A8, :R16, :R16G16, :R16G16B16, :R16G16B16A16,
        :R32, :R32G32, :R32G32B32, :R32G32B32A32, :R64, :R64G64, :R64G64B64, :R64G64B64A64))...,
    :A8B8G8R8_UINT_PACK32, :A8B8G8R8_SINT_PACK32, :A2R10G10B10_UINT_PACK32, :A2R10G10B10_SINT_PACK32,
    :A2B10G10R10_UINT_PACK32, :A2B10G10R10_SINT_PACK32)
const INTEGER_FORMATS = VkFormat[format for (format, _, _) in INTEGER_FORMAT_ROWS]

# The names of formats, for messages: the ones above, and some that an
# application may ask for.
const FORMAT_NAMES = Pair{VkFormat,String}[format => name for (format, name, _) in vcat(
    BASELINE_FORMAT_ROWS, INTEGER_FORMAT_ROWS, _format_rows(UInt32(0),
        :R8_SRGB, :R8G8_SRGB, :R8G8B8_UNORM, :R8G8B8_SRGB, :B8G8R8_UNORM, :B8G8R8_SRGB, :R8G8B8_SNORM,
        :R16G16B16_UNORM,
        :R16_SNORM, :R16G16_SNORM, :R16G16B16A16_SNORM, :R16G16B16_SFLOAT, :R32G32B32_SFLOAT,
        :R5G6B5_UNORM_PACK16, :A8B8G8R8_UNORM_PACK32, :A8B8G8R8_SRGB_PACK32, :A2R10G10B10_UNORM_PACK32,
        :X8_D24_UNORM_PACK32, :S8_UINT, :D16_UNORM_S8_UINT, :D24_UNORM_S8_UINT, :UNDEFINED))]

function _format_name(format::VkFormat)
    for (known, name) in FORMAT_NAMES
        known == format && return name
    end
    return "VkFormat(" * string(Int(format)) * ")"
end

const FORMAT_FEATURE_NAMES = Pair{UInt32,String}[
    _flags(VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT) => "VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT",
    _flags(VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT) => "VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT",
    _flags(VK_FORMAT_FEATURE_BLIT_SRC_BIT) => "VK_FORMAT_FEATURE_BLIT_SRC_BIT",
    _flags(VK_FORMAT_FEATURE_BLIT_DST_BIT) => "VK_FORMAT_FEATURE_BLIT_DST_BIT",
    _flags(VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT) => "VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT",
    _flags(VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT) => "VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT",
    _flags(VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT) => "VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT",
    _flags(VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT) => "VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT"]

# The uses in `uses`, as Julia code that gives them.
function _format_uses_text(uses::UInt32)
    names = String[]
    for (bit, name) in FORMAT_FEATURE_NAMES
        uses & bit == 0 && continue
        push!(names, name)
        uses &= ~bit
    end
    uses == 0 || push!(names, "0x" * string(uses; base = 16, pad = 8))
    return join(names, " | ")
end

# What the window may do with `format`: nothing, if it is not among its formats.
function _format_uses(formats::Vector{Pair{VkFormat,UInt32}}, format::VkFormat)
    for (known, uses) in formats
        known == format && return uses
    end
    return UInt32(0)
end
_format_uses(g::Graphics, format::VkFormat) = _format_uses(g.formats, format)

# Throw unless the window may use `format` for all of `needed`: `what` is
# what is being done, to say in the error.
function _check_format(g::Graphics, format::VkFormat, needed::UInt32, what::String)
    lacking = needed & ~_format_uses(g, format)
    lacking == 0 || _format_error(format, lacking, what)
    return
end

@noinline function _format_error(format::VkFormat, lacking::UInt32, what::String)
    name, uses = _format_name(format), _format_uses_text(lacking)
    throw(ArgumentError(
        what * " needs `" * uses * "` of `" * name * "`, which is not among the formats every window has: " *
        "not every graphics device can do it. Use a format that is (they are listed with `open_window`), or " *
        "open the window with `device_formats = (" * name * " => " * uses * ",)`, and only a graphics " *
        "device that can do it is used."))
end

# Throw unless what is about to draw was made for the render pass in
# progress: for the formats of its colors and of its depths, and for one
# sample a pixel, as the passes that `begin_pass!` begins for the window and
# for a texture are. Vulkan does not allow another pipeline in a pass, and not
# every driver says so. Nothing is known of a pass that the application
# described itself, or began with Vulkan.
function _check_pass(g::Graphics, color_format::VkFormat, depth_format::VkFormat,
                     samples::VkSampleCountFlagBits, gui::Bool)
    g.pass_known || return
    (color_format == g.pass_color && depth_format == g.pass_depth && samples == VK_SAMPLE_COUNT_1_BIT) && return
    _pass_error(g, color_format, depth_format, samples, gui)
end

@noinline function _pass_error(g::Graphics, color_format::VkFormat, depth_format::VkFormat,
                               samples::VkSampleCountFlagBits, gui::Bool)
    said(color, depth) = "`color_format = " * _format_name(color) * ", depth_format = " * _format_name(depth) * "`"
    throw(ArgumentError(
        (gui ? "`draw_gui!` was told of" : "the pipeline was made for") * " a render pass with " *
        said(color_format, depth_format) *
        (samples == VK_SAMPLE_COUNT_1_BIT ? "" : " and more than one sample a pixel") *
        ", but the pass in progress has " * said(g.pass_color, g.pass_depth) * " and one sample a pixel" *
        (g.pass_depth == VK_FORMAT_UNDEFINED ? " (a pass to a texture has no depths unless it is given `depth`)" : "") *
        (gui ? ". Leave the keywords out: `draw_gui!` then draws for the pass in progress." :
               ". Make the pipeline with the formats of the pass.")))
end

# Add a use of a format to those a window is to have.
function _add_format!(formats::Vector{Pair{VkFormat,UInt32}}, format::VkFormat, uses::UInt32)
    for i in eachindex(formats)
        if formats[i].first == format
            formats[i] = format => (formats[i].second | uses)
            return
        end
    end
    push!(formats, format => uses)
    return
end

# What a device lacks of `formats`, in words; empty if nothing.
function _formats_missing(vk, physical_device::VkPhysicalDevice, formats::Vector{Pair{VkFormat,UInt32}})
    lacking = String[]
    for (format, uses) in formats
        properties = @vkout VkFormatProperties vkGetPhysicalDeviceFormatProperties(vk, physical_device, format)
        missing_uses = uses & ~_flags(properties.optimalTilingFeatures)
        missing_uses == 0 ||
            push!(lacking, _format_name(format) * " for " * _format_uses_text(missing_uses))
    end
    return lacking
end

# The features of one version are turned on in the structure of that version.
# Vulkan does not take the structure of a single feature next to it, so those
# cannot be given by an application.
const SINGLE_FEATURE_STRUCTURES = (
    (VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES, "VkPhysicalDeviceVulkan12Features", (
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_8BIT_STORAGE_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_BUFFER_DEVICE_ADDRESS_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DESCRIPTOR_INDEXING_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_HOST_QUERY_RESET_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGELESS_FRAMEBUFFER_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SCALAR_BLOCK_LAYOUT_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SEPARATE_DEPTH_STENCIL_LAYOUTS_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_ATOMIC_INT64_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_FLOAT16_INT8_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_SUBGROUP_EXTENDED_TYPES_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_TIMELINE_SEMAPHORE_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_UNIFORM_BUFFER_STANDARD_LAYOUT_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_MEMORY_MODEL_FEATURES)),
    (VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES, "VkPhysicalDeviceVulkan13Features", (
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DYNAMIC_RENDERING_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGE_ROBUSTNESS_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_INLINE_UNIFORM_BLOCK_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MAINTENANCE_4_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PIPELINE_CREATION_CACHE_CONTROL_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRIVATE_DATA_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_DEMOTE_TO_HELPER_INVOCATION_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_INTEGER_DOT_PRODUCT_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_TERMINATE_INVOCATION_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SUBGROUP_SIZE_CONTROL_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SYNCHRONIZATION_2_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_TEXTURE_COMPRESSION_ASTC_HDR_FEATURES,
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_ZERO_INITIALIZE_WORKGROUP_MEMORY_FEATURES)),
)

# The features of Vulkan 1.0 that are on in `a` or in `b`. The constructor's
# call is written out, a field at a time: splatting all 55 into it cannot be
# compiled ahead of time (`juliac --trim`).
@generated function _either(a::VkPhysicalDeviceFeatures, b::VkPhysicalDeviceFeatures)
    fields = (:(getfield(a, $i) | getfield(b, $i)) for i in 1:fieldcount(VkPhysicalDeviceFeatures))
    return :(VkPhysicalDeviceFeatures($(fields...)))
end

# What a device lacks of the baseline, in words; empty if nothing.
function _baseline_missing(vk, physical_device::VkPhysicalDevice)
    properties = @vkout VkPhysicalDeviceProperties vkGetPhysicalDeviceProperties(vk, physical_device)
    properties.apiVersion >= BASELINE_VERSION ||
        return ["Vulkan 1.3 (it has " * _vk_version_text(properties.apiVersion) * ")"]
    missing_features = String[]
    features = @vkstruct VkPhysicalDeviceFeatures2(pNext = (
        VkPhysicalDeviceVulkan12Features(), VkPhysicalDeviceVulkan13Features()))
    vkGetPhysicalDeviceFeatures2(vk, physical_device, features)
    basic = features.features
    for i in 1:fieldcount(VkPhysicalDeviceFeatures)
        getfield(BASELINE_10, i) == VK_TRUE && getfield(basic, i) != VK_TRUE &&
            push!(missing_features, String(fieldname(VkPhysicalDeviceFeatures, i)))
    end
    features12 = features[VkPhysicalDeviceVulkan12Features]
    features12.bufferDeviceAddress == VK_TRUE || push!(missing_features, "bufferDeviceAddress")
    features12.scalarBlockLayout == VK_TRUE || push!(missing_features, "scalarBlockLayout")
    features12.timelineSemaphore == VK_TRUE || push!(missing_features, "timelineSemaphore")
    features12.descriptorIndexing == VK_TRUE || push!(missing_features, "descriptorIndexing")
    features12.shaderSampledImageArrayNonUniformIndexing == VK_TRUE ||
        push!(missing_features, "shaderSampledImageArrayNonUniformIndexing")
    features12.descriptorBindingSampledImageUpdateAfterBind == VK_TRUE ||
        push!(missing_features, "descriptorBindingSampledImageUpdateAfterBind")
    features12.descriptorBindingUpdateUnusedWhilePending == VK_TRUE ||
        push!(missing_features, "descriptorBindingUpdateUnusedWhilePending")
    features12.descriptorBindingPartiallyBound == VK_TRUE ||
        push!(missing_features, "descriptorBindingPartiallyBound")
    features12.descriptorBindingVariableDescriptorCount == VK_TRUE ||
        push!(missing_features, "descriptorBindingVariableDescriptorCount")
    features12.runtimeDescriptorArray == VK_TRUE || push!(missing_features, "runtimeDescriptorArray")
    features13 = features[VkPhysicalDeviceVulkan13Features]
    features13.dynamicRendering == VK_TRUE || push!(missing_features, "dynamicRendering")
    features13.synchronization2 == VK_TRUE || push!(missing_features, "synchronization2")
    return missing_features
end

# Returns (physical_device, queue_family_index, seen) for the best usable
# device, where `seen` lists every device with why it will not do. The device
# is null if none will.
function _find_device(g::Graphics, software::Bool, extensions::Vector{String},
                      formats::Vector{Pair{VkFormat,UInt32}})
    instance, surface = g.instance, g.surface
    best, best_family, best_rank = VkPhysicalDevice(C_NULL), -1, -1
    isnull(instance) && return best, best_family, [_no_driver_reason(software)]
    seen = String[]         # every device, with why it will not do
    for physical_device in @vklist VkPhysicalDevice vkEnumeratePhysicalDevices(g, instance)
        properties = @vkout VkPhysicalDeviceProperties vkGetPhysicalDeviceProperties(g, physical_device)
        name = properties.deviceName
        if software && properties.deviceType != VK_PHYSICAL_DEVICE_TYPE_CPU
            push!(seen, name * " (not a software renderer)")
            continue
        end
        lacking = _baseline_missing(g, physical_device)
        available = device_extension_names(g, physical_device)
        append!(lacking, filter(!in(available), extensions))
        append!(lacking, _formats_missing(g, physical_device, formats))
        family = _pick_queue_family(g, physical_device, surface)
        family < 0 && push!(lacking, isnull(surface) ? "a graphics queue" :
                                                         "a graphics queue that can show frames in the window")
        if !isempty(lacking)
            push!(seen, name * " (lacks " * join(lacking, ", ") * ")")
            continue
        end
        push!(seen, name)
        rank = _device_rank(properties.deviceType)
        if rank > best_rank
            best, best_family, best_rank = physical_device, family, rank
        end
    end
    return best, best_family, seen
end

@noinline function _no_device_error(software::Bool, seen::Vector{String})
    error(
        "no usable Vulkan " * (software ? "software renderer" : "device") * " was found" *
        (isempty(seen) ? "." : " among: " * join(seen, "; ") * ".") *
        "\nFrontPane needs Vulkan 1.3 with a few of its features and formats, and the formats and " *
        "extensions that were asked for." *
        (!Sys.isapple() || software ? "" :
            "\nOn macOS, drawing with the GPU goes through KosmicKrisp, which comes with " *
            "FrontPane and needs Apple silicon and macOS 26 or later; it could not be loaded, " *
            "or this Mac's GPU is not supported."))
end

function _pick_surface_format(vk, physical_device::VkPhysicalDevice, surface::VkSurfaceKHR)
    formats = @vklist VkSurfaceFormatKHR vkGetPhysicalDeviceSurfaceFormatsKHR(vk, physical_device, surface)
    for wanted in (VK_FORMAT_B8G8R8A8_SRGB, VK_FORMAT_R8G8B8A8_SRGB)
        for format in formats
            if format.format == wanted && format.colorSpace == VK_COLOR_SPACE_SRGB_NONLINEAR_KHR
                return wanted
            end
        end
    end
    error("the window system offers no 8-bit sRGB surface format")
end

# `chain` is the feature structures the application asked for; the baseline
# is turned on in them, or added to them.
function _create_device(vk, physical_device::VkPhysicalDevice, family::Integer,
                        extensions::Vector{String}, features::VkPhysicalDeviceFeatures,
                        chain::Vector{_VkLink})
    tags = UInt32[UInt32(link.structure_type) for link in chain]
    allunique(tags) || throw(ArgumentError("the same structure is given twice in the device features"))
    UInt32(VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2) in tags && throw(ArgumentError(
        "give the features of Vulkan 1.0 as a `VkPhysicalDeviceFeatures`, not in a `VkPhysicalDeviceFeatures2`"))
    for (_, version, singles) in SINGLE_FEATURE_STRUCTURES
        any(tag -> UInt32(tag) in tags, singles) && throw(ArgumentError(
            "give the features that Vulkan 1.2 and 1.3 made part of the core in a `$version`, not in the " *
            "structure of the single feature: FrontPane turns features on in the former, and Vulkan " *
            "does not take both"))
    end
    features = _either(features, BASELINE_10)
    links = copy(chain)
    UInt32(VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES) in tags ||
        push!(links, _vk_link(VkDeviceCreateInfo, @vkstruct VkPhysicalDeviceVulkan12Features()))
    UInt32(VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES) in tags ||
        push!(links, _vk_link(VkDeviceCreateInfo, @vkstruct VkPhysicalDeviceVulkan13Features()))
    info = @vkstruct VkDeviceCreateInfo(
        pQueueCreateInfos = VkDeviceQueueCreateInfo(queueFamilyIndex = family, queueCount = 1,
                                                    pQueuePriorities = 1.0f0),
        ppEnabledExtensionNames = extensions, pEnabledFeatures = features, pNext = links)
    # The baseline, turned on in the copies of the structures that the chain has.
    features12 = info[VkPhysicalDeviceVulkan12Features]
    features12.bufferDeviceAddress = true
    features12.scalarBlockLayout = true
    features12.timelineSemaphore = true
    features12.descriptorIndexing = true
    features12.shaderSampledImageArrayNonUniformIndexing = true
    features12.descriptorBindingSampledImageUpdateAfterBind = true
    features12.descriptorBindingUpdateUnusedWhilePending = true
    features12.descriptorBindingPartiallyBound = true
    features12.descriptorBindingVariableDescriptorCount = true
    features12.runtimeDescriptorArray = true
    features13 = info[VkPhysicalDeviceVulkan13Features]
    features13.dynamicRendering = true
    features13.synchronization2 = true
    device = @vkout VkDevice vkCreateDevice(vk, physical_device, info, C_NULL)
    _vk_load_device!(_vk_table(vk), device)
    return device
end

# Premultiplied-alpha "over" blending, or none.
_blend_attachment(blend::Bool) = @vkstruct VkPipelineColorBlendAttachmentState(blendEnable = blend,
    srcColorBlendFactor = VK_BLEND_FACTOR_ONE,
    dstColorBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA, colorBlendOp = VK_BLEND_OP_ADD,
    srcAlphaBlendFactor = VK_BLEND_FACTOR_ONE,
    dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA, alphaBlendOp = VK_BLEND_OP_ADD,
    colorWriteMask = VK_COLOR_COMPONENT_R_BIT | VK_COLOR_COMPONENT_G_BIT |
                     VK_COLOR_COMPONENT_B_BIT | VK_COLOR_COMPONENT_A_BIT)

# ---------------------------------------------------------------------------
# The 2D pipeline.

const GUI_VERTEX_SHADER = @glsl_file "shaders/gui.vert"
const GUI_FRAGMENT_SHADER = @glsl_file "shaders/gui.frag"

function _load_shader(vk, device::VkDevice, code::Vector{UInt32})
    info = @vkstruct VkShaderModuleCreateInfo(codeSize = sizeof(code), pCode = code)
    return @vkout VkShaderModule vkCreateShaderModule(vk, device, info, C_NULL)
end

function _create_gui_pipeline(vk, device::VkDevice, layout::VkPipelineLayout, color_format::VkFormat,
                              depth_format::VkFormat, stencil_format::VkFormat,
                              samples::VkSampleCountFlagBits)
    vertex = _load_shader(vk, device, GUI_VERTEX_SHADER)
    fragment = VkShaderModule(C_NULL)
    try
        fragment = _load_shader(vk, device, GUI_FRAGMENT_SHADER)
        # Every structure is written in place; the counts are filled in.
        info = @vkstruct VkGraphicsPipelineCreateInfo(
            pNext = VkPipelineRenderingCreateInfo(pColorAttachmentFormats = color_format,
                depthAttachmentFormat = depth_format, stencilAttachmentFormat = stencil_format),
            pStages = (
                VkPipelineShaderStageCreateInfo(stage = VK_SHADER_STAGE_VERTEX_BIT, _module = vertex, pName = "main"),
                VkPipelineShaderStageCreateInfo(stage = VK_SHADER_STAGE_FRAGMENT_BIT, _module = fragment, pName = "main")),
            pVertexInputState = VkPipelineVertexInputStateCreateInfo(
                pVertexBindingDescriptions = VkVertexInputBindingDescription(0, sizeof(Vertex), VK_VERTEX_INPUT_RATE_VERTEX),
                pVertexAttributeDescriptions = (
                    VkVertexInputAttributeDescription(0, 0, VK_FORMAT_R32G32_SFLOAT, fieldoffset(Vertex, 1)),
                    VkVertexInputAttributeDescription(1, 0, VK_FORMAT_R32G32_SFLOAT, fieldoffset(Vertex, 3)),
                    VkVertexInputAttributeDescription(2, 0, VK_FORMAT_R8G8B8A8_UNORM, fieldoffset(Vertex, 5)))),
            pInputAssemblyState = VkPipelineInputAssemblyStateCreateInfo(topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST),
            # Viewport and scissor are dynamic; only their counts are fixed here.
            pViewportState = VkPipelineViewportStateCreateInfo(viewportCount = 1, scissorCount = 1),
            pRasterizationState = VkPipelineRasterizationStateCreateInfo(polygonMode = VK_POLYGON_MODE_FILL,
                cullMode = VK_CULL_MODE_NONE, frontFace = VK_FRONT_FACE_CLOCKWISE, lineWidth = 1),
            pMultisampleState = VkPipelineMultisampleStateCreateInfo(rasterizationSamples = samples,
                                                                     minSampleShading = 1),
            pDepthStencilState = VkPipelineDepthStencilStateCreateInfo(depthCompareOp = VK_COMPARE_OP_ALWAYS,
                                                                       maxDepthBounds = 1),
            pColorBlendState = VkPipelineColorBlendStateCreateInfo(logicOp = VK_LOGIC_OP_COPY,
                pAttachments = _blend_attachment(true)),
            pDynamicState = VkPipelineDynamicStateCreateInfo(
                pDynamicStates = (VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR)),
            layout = layout, basePipelineIndex = -1)
        return @vkout VkPipeline vkCreateGraphicsPipelines(vk, device, VkPipelineCache(C_NULL), 1, info, C_NULL)
    finally
        vkDestroyShaderModule(vk, device, vertex, C_NULL)
        vkDestroyShaderModule(vk, device, fragment, C_NULL)
    end
end

# The pipeline that draws the interface in this kind of render pass, made the
# first time it is asked for.
function _gui_pipeline!(g::Graphics, color_format::VkFormat, depth_format::VkFormat,
                        stencil_format::VkFormat, samples::VkSampleCountFlagBits)
    key = (color_format, depth_format, stencil_format, samples)
    pipeline = get(g.gui_pipelines, key, VkPipeline(C_NULL))
    if isnull(pipeline)
        # The interface is laid over what is there by its alpha.
        _check_format(g, color_format, FORMAT_COLOR | FORMAT_BLEND,
                      "to draw the interface to a color attachment")
        depth_format == VK_FORMAT_UNDEFINED ||
            _check_format(g, depth_format, FORMAT_DEPTH, "to draw the interface in a pass with depths")
        stencil_format == VK_FORMAT_UNDEFINED ||
            _check_format(g, stencil_format, FORMAT_DEPTH, "to draw the interface in a pass with a stencil")
        pipeline = _create_gui_pipeline(g, g.device, g.pipeline_layout, color_format, depth_format,
                                        stencil_format, samples)
        g.gui_pipelines[key] = pipeline
    end
    return pipeline
end

# Create the rest of what `g` holds once it has a device.
function _create_gui_objects!(g::Graphics, family::Integer, color_format::VkFormat, depth_format::VkFormat)
    device = g.device
    info = @vkstruct VkCommandPoolCreateInfo(queueFamilyIndex = family,
        flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT)
    g.command_pool = @vkout VkCommandPool vkCreateCommandPool(g, device, info, C_NULL)
    _create_frame_slots!(g)
    _create_texture_set!(g)
    families = @vklist VkQueueFamilyProperties vkGetPhysicalDeviceQueueFamilyProperties(g, g.physical_device)
    g.compute = families[family + 1].queueFlags & _flags(VK_QUEUE_COMPUTE_BIT) != 0

    # The interface draws with the same layout as the scene, and so from the
    # same arrays of textures and samplers.
    info = @vkstruct VkPipelineLayoutCreateInfo(pSetLayouts = g.texture_layout,
        pPushConstantRanges = VkPushConstantRange(PUSH_CONSTANT_STAGES, 0, PUSH_CONSTANT_BYTES))
    g.pipeline_layout = @vkout VkPipelineLayout vkCreatePipelineLayout(g, device, info, C_NULL)
    # For the window's own pass.
    _gui_pipeline!(g, color_format, depth_format, VK_FORMAT_UNDEFINED, VK_SAMPLE_COUNT_1_BIT)
    return
end

# ---------------------------------------------------------------------------
# The arrays of textures and samplers.

const MAX_TEXTURES = 4096

# The push constants of the window's pipeline layout: as many bytes as every
# Vulkan device offers at least, for the shaders of every stage.
const PUSH_CONSTANT_BYTES = 128
const PUSH_CONSTANT_STAGES = VK_SHADER_STAGE_ALL

# What an array that grows and shrinks while frames use the set needs.
const _ARRAY_BINDING_FLAGS = _flags(VK_DESCRIPTOR_BINDING_PARTIALLY_BOUND_BIT) |
                             _flags(VK_DESCRIPTOR_BINDING_UPDATE_AFTER_BIND_BIT) |
                             _flags(VK_DESCRIPTOR_BINDING_UPDATE_UNUSED_WHILE_PENDING_BIT)

# One descriptor set, for the interface and for every `GPUPipeline`, with two
# arrays: binding 0 the textures (sampled images), binding 1 the samplers,
# which shaders combine as they look up. The textures start out empty; an
# entry is written when a texture is made, also while a frame that has the
# set bound is being recorded, and entries that no draw uses may be empty or
# stale. The window's own samplers are written here, once. A frame binds the
# set once, as it begins (`_bind_textures!`).
function _create_texture_set!(g::Graphics)
    device = g.device
    properties = @vkstruct VkPhysicalDeviceProperties2(pNext = VkPhysicalDeviceVulkan12Properties())
    vkGetPhysicalDeviceProperties2(g, g.physical_device, properties)
    g.max_anisotropy = properties.properties.limits.maxSamplerAnisotropy
    limits = properties[VkPhysicalDeviceVulkan12Properties]
    g.texture_capacity = Int(min(MAX_TEXTURES,
        limits.maxPerStageDescriptorUpdateAfterBindSampledImages,
        limits.maxDescriptorSetUpdateAfterBindSampledImages))
    info = @vkstruct VkDescriptorSetLayoutCreateInfo(
        pNext = VkDescriptorSetLayoutBindingFlagsCreateInfo(pBindingFlags =
            (_ARRAY_BINDING_FLAGS, _ARRAY_BINDING_FLAGS)),
        flags = VK_DESCRIPTOR_SET_LAYOUT_CREATE_UPDATE_AFTER_BIND_POOL_BIT,
        pBindings = (
            VkDescriptorSetLayoutBinding(binding = 0, descriptorType = VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE,
                descriptorCount = g.texture_capacity, stageFlags = VK_SHADER_STAGE_ALL),
            VkDescriptorSetLayoutBinding(binding = 1, descriptorType = VK_DESCRIPTOR_TYPE_SAMPLER,
                descriptorCount = MAX_SAMPLERS, stageFlags = VK_SHADER_STAGE_ALL)))
    g.texture_layout = @vkout VkDescriptorSetLayout vkCreateDescriptorSetLayout(g, device, info, C_NULL)
    info = @vkstruct VkDescriptorPoolCreateInfo(flags = VK_DESCRIPTOR_POOL_CREATE_UPDATE_AFTER_BIND_BIT,
        maxSets = 1,
        pPoolSizes = (VkDescriptorPoolSize(VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, g.texture_capacity),
                      VkDescriptorPoolSize(VK_DESCRIPTOR_TYPE_SAMPLER, MAX_SAMPLERS)))
    g.texture_pool = @vkout VkDescriptorPool vkCreateDescriptorPool(g, device, info, C_NULL)
    info = @vkstruct VkDescriptorSetAllocateInfo(descriptorPool = g.texture_pool, pSetLayouts = g.texture_layout)
    g.texture_set = @vkout VkDescriptorSet vkAllocateDescriptorSets(g, device, info)
    _create_samplers!(g)
    info = @vkstruct VkCommandBufferAllocateInfo(commandPool = g.command_pool,
        level = VK_COMMAND_BUFFER_LEVEL_PRIMARY, commandBufferCount = 1)
    g.upload_commands = @vkout VkCommandBuffer vkAllocateCommandBuffers(g, device, info)
    return
end

# The window's own samplers, in the order of their indices (`SAMPLER_NEAREST`, ...).
function _create_samplers!(g::Graphics)
    # Seen at a slant, a texture is sharper when more of it is sampled.
    most = min(8.0f0, g.max_anisotropy)
    clamp, repeat = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE, VK_SAMPLER_ADDRESS_MODE_REPEAT
    # How texels are mixed: `:nearest`, `:linear`, `:anisotropic` or `:shadow`.
    for (kind, address) in ((:nearest, clamp), (:linear, clamp), (:anisotropic, clamp),
                            (:nearest, repeat), (:linear, repeat), (:anisotropic, repeat),
                            (:shadow, clamp))
        filter = kind === :nearest ? VK_FILTER_NEAREST : VK_FILTER_LINEAR
        anisotropy = kind === :anisotropic ? most : 1.0f0
        compare = kind === :shadow
        info = @vkstruct VkSamplerCreateInfo(magFilter = filter, minFilter = filter,
            mipmapMode = kind === :nearest ? VK_SAMPLER_MIPMAP_MODE_NEAREST : VK_SAMPLER_MIPMAP_MODE_LINEAR,
            addressModeU = address, addressModeV = address, addressModeW = address,
            anisotropyEnable = anisotropy > 1, maxAnisotropy = anisotropy,
            compareEnable = compare, compareOp = compare ? VK_COMPARE_OP_LESS_OR_EQUAL : VK_COMPARE_OP_ALWAYS,
            maxLod = 1000.0f0, borderColor = VK_BORDER_COLOR_FLOAT_OPAQUE_WHITE)
        sampler = @vkout VkSampler vkCreateSampler(g, g.device, info, C_NULL)
        push!(g.samplers, sampler)
        _write_sampler!(g, length(g.samplers) - 1, sampler)
    end
    return
end

# Make `sampler` what shaders see at `index` in the array of samplers.
function _write_sampler!(g::Graphics, index::Integer, sampler::VkSampler)
    write = @vkstruct VkWriteDescriptorSet(dstSet = g.texture_set, dstBinding = 1,
        dstArrayElement = index, descriptorType = VK_DESCRIPTOR_TYPE_SAMPLER,
        pImageInfo = VkDescriptorImageInfo(sampler, VkImageView(C_NULL), VK_IMAGE_LAYOUT_UNDEFINED))
    vkUpdateDescriptorSets(g, g.device, 1, write, 0, C_NULL)
    return
end

# Record commands with `record(command_buffer)`, apart from any frame, and
# wait for the GPU to have run them.
function _run_commands(record::F, g::Graphics) where {F}
    cmd = g.upload_commands
    done = false
    try
        _begin_commands(g, cmd)
        record(cmd)
        @vkcheck vkEndCommandBuffer(g, cmd)
        info = @vkstruct VkSubmitInfo(pCommandBuffers = cmd)
        @vkcheck vkQueueSubmit(g, g.queue, 1, info, VkFence(C_NULL))
        done = true
    finally
        # Also after a failure: nothing the commands use is let go of while
        # the GPU may still be using it.
        vkQueueWaitIdle(g, g.queue)
        done || vkResetCommandBuffer(g, cmd, 0)
    end
    return
end

# One pixel of an image as a `GPUTexture` holds it: alpha multiplied into the
# color in linear light, then sRGB-encoded if the texture is (`srgb_out`).
# `srgb` and `premultiplied` say what the pixel is; premultiplied sRGB colors
# are taken to have been multiplied while encoded, as Cairo's are.
function _texel_rgba(color::Colorant, srgb::Bool, premultiplied::Bool, srgb_out::Bool)
    c = convert(RGBA{Float32}, color)
    a = isnan(c.alpha) ? 0.0f0 : clamp(c.alpha, 0.0f0, 1.0f0)
    r, g, b = c.r, c.g, c.b
    if !(a == 1 && srgb == srgb_out)        # otherwise there is nothing to multiply or encode
        a == 0 && return RGBA{N0f8}(0, 0, 0, 0)
        premultiplied && ((r, g, b) = (r / a, g / a, b / a))
        linear(x) = srgb ? _srgb_to_linear(clamp(x, 0.0f0, 1.0f0)) : x
        stored(x) = srgb_out ? _linear_to_srgb(clamp(x, 0.0f0, 1.0f0)) : x
        r, g, b = stored(linear(r) * a), stored(linear(g) * a), stored(linear(b) * a)
    end
    n(x) = reinterpret(N0f8, _channel(x))
    return RGBA{N0f8}(n(r), n(g), n(b), n(a))
end

# The pixels of `image` as `_texel_rgba` makes them, row after row as the GPU
# takes them.
function _texture_rows(image::AbstractMatrix{<:Colorant}, srgb::Bool, premultiplied::Bool, srgb_out::Bool)
    rows = Matrix{RGBA{N0f8}}(undef, size(image, 2), size(image, 1))
    for (r, row) in enumerate(axes(image, 1)), (c, column) in enumerate(axes(image, 2))
        rows[c, r] = _texel_rgba(image[row, column], srgb, premultiplied, srgb_out)
    end
    return rows
end

# The pixels of `image` in linear light with alpha multiplied in, as floats
# of type `F`, row after row: for textures of colors brighter than white,
# which are not clamped.
function _float_rows(::Type{F}, image::AbstractMatrix{<:Colorant}, srgb::Bool, premultiplied::Bool) where {F}
    rows = Matrix{NTuple{4,F}}(undef, size(image, 2), size(image, 1))
    for (r, row) in enumerate(axes(image, 1)), (c, column) in enumerate(axes(image, 2))
        color = convert(RGBA{Float32}, image[row, column])
        a = isnan(color.alpha) ? 0.0f0 : clamp(color.alpha, 0.0f0, 1.0f0)
        unmultiplied(x) = premultiplied ? (a == 0 ? 0.0f0 : x / a) : x
        # sRGB's curve goes on past 1, for colors brighter than white.
        linear(x) = srgb ? _srgb_to_linear(max(x, 0.0f0)) : x
        channel(x) = F(linear(unmultiplied(x)) * a)
        rows[c, r] = (channel(color.r), channel(color.g), channel(color.b), F(a))
    end
    return rows
end

# Copy `rows`, a texture's texels row after row, into the image, make the
# smaller copies of it that the further levels hold, and wait for the GPU to
# have done so.
function _fill_texture!(g::Graphics, image::VkImage, width::Int, height::Int, levels::Int,
                        rows::Matrix)
    staging = HostBuffer(g, sizeof(rows), VK_BUFFER_USAGE_TRANSFER_SRC_BIT)
    try
        _copy_to_mapped!(staging.pointer, rows)
        _run_commands(g) do cmd
            transfer = VK_PIPELINE_STAGE_TRANSFER_BIT
            _transition!(g, cmd, image, 0, VK_ACCESS_TRANSFER_WRITE_BIT,
                VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, transfer; levels)
            vkCmdCopyBufferToImage(g, cmd, staging.buffer, image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                                   1, Ref(_whole_image(width, height)))
            # Each level is the one before it at half the size, and is ready
            # for shaders once the next has been made from it.
            level_width, level_height = width, height
            for level in 1:levels - 1
                _transition!(g, cmd, image, VK_ACCESS_TRANSFER_WRITE_BIT, VK_ACCESS_TRANSFER_READ_BIT,
                    VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                    transfer, transfer; level = level - 1)
                half_width, half_height = max(level_width ÷ 2, 1), max(level_height ÷ 2, 1)
                blit = VkImageBlit(
                    VkImageSubresourceLayers(VK_IMAGE_ASPECT_COLOR_BIT, level - 1, 0, 1),
                    (VkOffset3D(0, 0, 0), VkOffset3D(level_width, level_height, 1)),
                    VkImageSubresourceLayers(VK_IMAGE_ASPECT_COLOR_BIT, level, 0, 1),
                    (VkOffset3D(0, 0, 0), VkOffset3D(half_width, half_height, 1)))
                vkCmdBlitImage(g, cmd, image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                               image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, Ref(blit), VK_FILTER_LINEAR)
                _transition!(g, cmd, image, VK_ACCESS_TRANSFER_READ_BIT, VK_ACCESS_SHADER_READ_BIT,
                    VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                    transfer, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT; level = level - 1)
                level_width, level_height = half_width, half_height
            end
            _transition!(g, cmd, image, VK_ACCESS_TRANSFER_WRITE_BIT, VK_ACCESS_SHADER_READ_BIT,
                VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                transfer, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT; level = levels - 1)
        end
    finally
        _destroy(g, staging)
    end
    return
end

# Fill the image with transparent black, or with the farthest depth, which
# leaves it ready for shaders.
function _clear_texture!(g::Graphics, image::VkImage, depth::Bool)
    aspect = depth ? VK_IMAGE_ASPECT_DEPTH_BIT : VK_IMAGE_ASPECT_COLOR_BIT
    _run_commands(g) do cmd
        transfer = VK_PIPELINE_STAGE_TRANSFER_BIT
        _transition!(g, cmd, image, 0, VK_ACCESS_TRANSFER_WRITE_BIT,
            VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
            VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, transfer; aspect)
        range = Ref(VkImageSubresourceRange(aspect, 0, 1, 0, 1))
        if depth
            vkCmdClearDepthStencilImage(g, cmd, image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                                        Ref(VkClearDepthStencilValue(1.0f0, 0)), 1, range)
        else
            vkCmdClearColorImage(g, cmd, image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                                 Ref(VkClearColorValue(ZEROS_16)), 1, range)
        end
        _transition!(g, cmd, image, VK_ACCESS_TRANSFER_WRITE_BIT, VK_ACCESS_SHADER_READ_BIT,
            VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
            transfer, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT; aspect)
    end
    return
end

# Make the image what shaders see at `index` in the array of textures.
function _write_texture!(g::Graphics, index::Integer, view::VkImageView,
                         layout::VkImageLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)
    write = @vkstruct VkWriteDescriptorSet(dstSet = g.texture_set, dstBinding = 0,
        dstArrayElement = index, descriptorType = VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE,
        pImageInfo = VkDescriptorImageInfo(VkSampler(C_NULL), view, layout))
    vkUpdateDescriptorSets(g, g.device, 1, write, 0, C_NULL)
    return
end

# Give a texture's view a place in the array that shaders see, and return it.
function _texture_index!(g::Graphics, view::VkImageView;
                         layout::VkImageLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)
    index = isempty(g.texture_free) ? UInt32((g.texture_used += 1) - 1) : pop!(g.texture_free)
    _write_texture!(g, index, view, layout)
    return index
end

function _check_texture_room(g::Graphics)
    (isempty(g.texture_free) && g.texture_used >= g.texture_capacity) &&
        error("there are $(g.texture_capacity - RESERVED_TEXTURES) textures already, which is as many as this window takes; close some")
    return
end

function _destroy(texture::GPUTexture)
    texture.open || return nothing
    texture.open = false
    g = texture.graphics::Graphics
    vkDestroyImageView(g, g.device, texture.view, C_NULL)
    vkDestroyImage(g, g.device, texture.handle, C_NULL)
    vkFreeMemory(g, g.device, texture.memory, C_NULL)
    # For the next texture; the interface's own two keep their indices.
    texture.index >= RESERVED_TEXTURES && push!(g.texture_free, texture.index)
    return nothing
end

# The view and the sampler are the application's to destroy; only the index
# is given back.
function _destroy(slot::TextureSlot)
    slot.open || return nothing
    slot.open = false
    push!((slot.graphics::Graphics).texture_free, slot.index)
    return nothing
end

function _destroy(slot::SamplerSlot)
    slot.open || return nothing
    slot.open = false
    push!((slot.graphics::Graphics).sampler_free, slot.index)
    return nothing
end

# Destroy everything `g` holds, in the reverse of the order it was made in.
# Destroying a null handle does nothing, so this works however far opening got.
function _release!(g::Graphics)
    device = g.device
    if !isnull(device)
        vkDeviceWaitIdle(g, device)
        # What the application made for its scene and did not close itself.
        foreach(_destroy, g.buffers)
        foreach(_destroy, g.cpu_buffers)
        foreach(_destroy, g.pipelines)
        foreach(_destroy, g.textures)
        foreach(_destroy, g.texture_slots)
        foreach(_destroy, g.sampler_slots)
        empty!(g.buffers)
        empty!(g.cpu_buffers)
        empty!(g.pipelines)
        empty!(g.textures)
        empty!(g.texture_slots)
        empty!(g.sampler_slots)
        for sampler in g.samplers
            vkDestroySampler(g, device, sampler, C_NULL)
        end
        empty!(g.samplers)
        vkDestroyDescriptorPool(g, device, g.texture_pool, C_NULL)        # frees the descriptor set
        vkDestroyDescriptorSetLayout(g, device, g.texture_layout, C_NULL)
        for slot in g.frames
            _destroy(g, slot)
        end
        empty!(g.frames)
        for pipeline in values(g.gui_pipelines)
            vkDestroyPipeline(g, device, pipeline, C_NULL)
        end
        empty!(g.gui_pipelines)
        vkDestroyPipelineLayout(g, device, g.pipeline_layout, C_NULL)
        vkDestroyCommandPool(g, device, g.command_pool, C_NULL)           # frees the command buffers
        vkDestroyDevice(g, device, C_NULL)
        g.device = VkDevice(C_NULL)
    end
    instance = g.instance
    if !isnull(instance)
        isnull(g.surface) || vkDestroySurfaceKHR(g, instance, g.surface, C_NULL)
        if !isnull(g.messenger)
            vkDestroyDebugUtilsMessengerEXT(g, instance, g.messenger, C_NULL)
        end
        vkDestroyInstance(g, instance, C_NULL)
        g.instance = VkInstance(C_NULL)
    end
    return nothing
end

# ---------------------------------------------------------------------------
# Render targets.

# Returns a null handle when the window system will not give us this size.
function _create_swapchain(w, width::Int, height::Int, old::VkSwapchainKHR)
    g = w.graphics
    physical_device, surface = g.physical_device, g.surface
    capabilities = @vkout VkSurfaceCapabilitiesKHR vkGetPhysicalDeviceSurfaceCapabilitiesKHR(g, physical_device, surface)
    extent = capabilities.currentExtent
    if extent.width == typemax(UInt32)
        # The window system lets the swapchain decide the size.
        extent = VkExtent2D(
            clamp(width, capabilities.minImageExtent.width, capabilities.maxImageExtent.width),
            clamp(height, capabilities.minImageExtent.height, capabilities.maxImageExtent.height))
    end
    (extent.width == width && extent.height == height) || return VkSwapchainKHR(C_NULL)
    # As few images as the window system needs. With every further one, one
    # more frame can wait to be shown, and the display falls that much behind
    # what the user is doing.
    count = capabilities.minImageCount
    capabilities.maxImageCount > 0 && (count = min(count, capabilities.maxImageCount))
    alpha = VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR
    if capabilities.supportedCompositeAlpha & _flags(alpha) == 0
        alpha = VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR
    end
    # Frames are shown whole, one per refresh, in the order they were handed
    # over. This is the one mode every driver has.
    present_mode = VK_PRESENT_MODE_FIFO_KHR
    info = @vkstruct VkSwapchainCreateInfoKHR(surface = surface, minImageCount = count,
        imageFormat = w.color_format, imageColorSpace = VK_COLOR_SPACE_SRGB_NONLINEAR_KHR,
        imageExtent = extent, imageArrayLayers = 1, imageUsage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT,
        imageSharingMode = VK_SHARING_MODE_EXCLUSIVE, preTransform = capabilities.currentTransform,
        compositeAlpha = alpha, presentMode = present_mode, clipped = true, oldSwapchain = old)
    return @vkout VkSwapchainKHR vkCreateSwapchainKHR(g, g.device, info, C_NULL)
end

function _create_semaphore(vk, device::VkDevice)
    info = @vkstruct VkSemaphoreCreateInfo()
    return @vkout VkSemaphore vkCreateSemaphore(vk, device, info, C_NULL)
end

function _create_fence(vk, device::VkDevice)
    info = @vkstruct VkFenceCreateInfo(flags = VK_FENCE_CREATE_SIGNALED_BIT)
    return @vkout VkFence vkCreateFence(vk, device, info, C_NULL)
end

# Build a target of exactly `width` x `height`, or return `nothing` when the
# window system will not currently give us that size (the window was resized
# since the frame was laid out, or is minimized).
function _create_target(w, width::Int, height::Int, old::Union{Nothing,Target})
    g = w.graphics
    device = g.device
    offscreen = isnull(g.surface)
    swapchain = VkSwapchainKHR(C_NULL)
    if !offscreen
        swapchain = _create_swapchain(w, width, height,
                                      old === nothing ? VkSwapchainKHR(C_NULL) : old.swapchain)
        isnull(swapchain) && return nothing
    end
    target = Target(width, height, swapchain, VkImage[], VkDeviceMemory(C_NULL), VkImageView[],
                    VkImage(C_NULL), VkDeviceMemory(C_NULL), VkImageView(C_NULL), VkSemaphore[],
                    false, false, nothing)
    try
        color_memory = VkDeviceMemory(C_NULL)
        if offscreen
            image, color_memory, view = _create_image(g, w.color_format, width, height,
                VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT,
                VK_IMAGE_ASPECT_COLOR_BIT)
            push!(target.color_images, image)
            push!(target.color_views, view)
        else
            append!(target.color_images, @vklist VkImage vkGetSwapchainImagesKHR(g, device, swapchain))
            for image in target.color_images
                push!(target.color_views, _create_view(g, image, w.color_format, VK_IMAGE_ASPECT_COLOR_BIT))
            end
        end
        depth_image, depth_memory, depth_view = _create_image(g, w.depth_format, width, height,
            VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT, VK_IMAGE_ASPECT_DEPTH_BIT)
        # The fields above are constant; a target that is complete replaces the draft.
        target = Target(width, height, swapchain, target.color_images, color_memory,
                        target.color_views, depth_image, depth_memory, depth_view,
                        target.render_finished, false, false, nothing)
        if offscreen && w.handle != C_NULL
            target.readback = HostBuffer(g, 4 * width * height, VK_BUFFER_USAGE_TRANSFER_DST_BIT)
        end
        if !offscreen
            for _ in target.color_views
                push!(target.render_finished, _create_semaphore(g, device))
            end
        end
        return target
    catch
        _destroy(g, target)
        rethrow()
    end
end

function _destroy(g::Graphics, target::Target)
    device = g.device
    vkDestroyImageView(g, device, target.depth_view, C_NULL)
    vkDestroyImage(g, device, target.depth_image, C_NULL)
    vkFreeMemory(g, device, target.depth_memory, C_NULL)
    for view in target.color_views
        vkDestroyImageView(g, device, view, C_NULL)
    end
    if isnull(target.swapchain)       # otherwise the images belong to the swapchain
        for image in target.color_images
            vkDestroyImage(g, device, image, C_NULL)
        end
    end
    vkFreeMemory(g, device, target.color_memory, C_NULL)
    for semaphore in target.render_finished
        vkDestroySemaphore(g, device, semaphore, C_NULL)
    end
    target.readback === nothing || _destroy(g, target.readback)
    target.readback = nothing
    # Not called without one: with no swapchain extension enabled (headless),
    # the function does not exist for this device.
    isnull(target.swapchain) || vkDestroySwapchainKHR(g, device, target.swapchain, C_NULL)
    empty!(target.color_views)
    empty!(target.color_images); empty!(target.render_finished)
    return nothing
end

# Make `w.target` match the size the current frame was laid out for. Returns
# false if that is not possible right now.
function _ensure_target!(w)
    width, height = w.size
    target = w.target
    if target !== nothing && !target.stale && (target.width, target.height) == (width, height)
        return true
    end
    @vkcheck vkDeviceWaitIdle(w, w.device)
    new_target = _create_target(w, width, height, target)
    # The old swapchain had to stay alive until it was handed to its successor.
    target === nothing || _destroy(w.graphics, target)
    w.target = new_target
    return new_target !== nothing
end

# ---------------------------------------------------------------------------
# The interface's own textures.

# Create one of the interface's own two textures, and give it its place in
# the array of textures. Both hold colors, sRGB-encoded: the atlas's with
# their alpha multiplied in, in linear light, and the images' without.
function _create_texture(w, width::Int, height::Int, index::Int32)
    g = w.graphics
    format = VK_FORMAT_R8G8B8A8_SRGB
    usage = _flags(VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT)
    image, memory, view = _create_image(g, format, width, height, usage, VK_IMAGE_ASPECT_COLOR_BIT)
    _write_texture!(g, index, view)
    return GPUTexture(image, memory, view, UInt32(index), width, height, 1, format, usage, false,
                      _format_uses(g, format), false, g, true)
end

function _transition!(vk, cmd::VkCommandBuffer, image::VkImage, from_access, to_access,
                      from_layout::VkImageLayout, to_layout::VkImageLayout, from_stage, to_stage;
                      aspect = VK_IMAGE_ASPECT_COLOR_BIT, level::Integer = 0, levels::Integer = 1)
    barrier = @vkstruct VkImageMemoryBarrier(srcAccessMask = from_access, dstAccessMask = to_access,
        oldLayout = from_layout, newLayout = to_layout,
        srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED, dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        image = image, subresourceRange = VkImageSubresourceRange(aspect, level, levels, 0, 1))
    vkCmdPipelineBarrier(vk, cmd, from_stage, to_stage, 0, 0, C_NULL, 0, C_NULL, 1, barrier)
    return
end

# Make what `from_access` did at `from_stage`, in the commands before this
# one, visible to what `to_access` does at `to_stage` in the commands after it.
function _memory_barrier!(vk, cmd::VkCommandBuffer, from_stage, from_access, to_stage, to_access)
    barrier = @vkstruct VkMemoryBarrier(srcAccessMask = from_access, dstAccessMask = to_access)
    vkCmdPipelineBarrier(vk, cmd, from_stage, to_stage, 0, 1, barrier, 0, C_NULL, 0, C_NULL)
    return
end

_whole_image(width::Integer, height::Integer) = VkBufferImageCopy(0, 0, 0,
    VkImageSubresourceLayers(VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1),
    VkOffset3D(0, 0, 0), VkExtent3D(width, height, 1))

# The stages of the interface's shaders, which look its textures up: the
# vertex shader for their sizes, the fragment shader for their texels.
const _GUI_SHADER_STAGES = VK_PIPELINE_STAGE_VERTEX_SHADER_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT

# Record the copy of `width` x `rows` texels from the start of `buffer` into
# `texture`, from its row `top` down, leaving it ready to be sampled. With
# `keep`, the rest of what it holds stays; without, the rest is undefined.
function _record_upload!(vk, cmd::VkCommandBuffer, buffer::HostBuffer, texture::GPUTexture, width::Int, rows::Int;
                         top::Int = 0, keep::Bool = false)
    _transition!(vk, cmd, texture.handle, 0, VK_ACCESS_TRANSFER_WRITE_BIT,
        keep ? VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL : VK_IMAGE_LAYOUT_UNDEFINED,
        VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
        keep ? _GUI_SHADER_STAGES : VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT)
    region = VkBufferImageCopy(0, 0, 0, VkImageSubresourceLayers(VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1),
                               VkOffset3D(0, top, 0), VkExtent3D(width, rows, 1))
    vkCmdCopyBufferToImage(vk, cmd, buffer.buffer, texture.handle, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                           1, Ref(region))
    _transition!(vk, cmd, texture.handle, VK_ACCESS_TRANSFER_WRITE_BIT, VK_ACCESS_SHADER_READ_BIT,
        VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
        VK_PIPELINE_STAGE_TRANSFER_BIT, _GUI_SHADER_STAGES)
    return
end

# The color images of the frame share one texture, in which `_pack_images!`
# has given each a place. Record its upload. The texture only ever grows, and
# what is left in it from earlier frames is never sampled.
function _upload_images!(w, slot::FrameSlot)
    g = w.graphics
    texture = w.image_texture
    isempty(w.frame_images) && return
    width, height = w.image_canvas
    if texture === nothing
        texture = w.image_texture = _create_texture(w, width, height, IMAGES_TEXTURE)
    elseif texture.width < width || texture.height < height
        # Pending frames still draw with the old image.
        @vkcheck vkDeviceWaitIdle(g, g.device)
        # Grow by more than is needed, so that this does not happen often.
        new_width = max(width, texture.width)
        new_height = min(max(nextpow(2, height), texture.height), w.max_texture_size)
        _destroy(texture)
        w.image_texture = nothing
        texture = w.image_texture = _create_texture(w, new_width, new_height, IMAGES_TEXTURE)
    end
    staging = slot.image_staging
    if staging === nothing || staging.size < 4 * width * height
        staging === nothing || _destroy(g, staging)
        slot.image_staging = nothing
        staging = slot.image_staging = HostBuffer(g, max(4 * width * height, 4096),
                                                  VK_BUFFER_USAGE_TRANSFER_SRC_BIT)
    end
    destination = Ptr{UInt8}(staging.pointer)
    bytes = Base.cconvert(Ptr{UInt8}, w.image_bytes)
    GC.@preserve bytes begin
        source = Base.unsafe_convert(Ptr{UInt8}, bytes)
        for (image, (x, y)) in zip(w.frame_images, w.image_places), row in 0:image.height - 1
            unsafe_copyto!(destination + 4 * ((y + row) * width + x),
                           source + image.bytes + 4 * row * image.width, 4 * image.width)
        end
    end
    _record_upload!(g, slot.command_buffer, staging, texture, width, height)
    return
end

# Record the upload of what has changed in the atlas into the slot's command
# buffer: the rows that have, or all of those in use into a new texture, or
# into one whose contents were lost (see `_abandon_frame!`). Rows that are not
# in use yet are never sampled, so they need not be uploaded.
function _upload_atlas!(w, slot::FrameSlot)
    g = w.graphics
    atlas = w.gui.atlas
    pixels = atlas.pixels                       # [column, row]: row after row, as the GPU takes them
    width, height = size(pixels)
    texture = w.texture
    if texture === nothing || (texture.width, texture.height) != (width, height)
        if texture !== nothing
            # Pending frames still draw with the old image.
            @vkcheck vkDeviceWaitIdle(g, g.device)
            _destroy(texture)
            w.texture = nothing
        end
        texture = w.texture = _create_texture(w, width, height, ATLAS_TEXTURE)
        w.atlas_lost = true
    end
    keep = !w.atlas_lost
    top, bottom = keep ? (atlas.dirty_top, atlas.dirty_bottom) : (0, _used_rows(atlas))
    top < bottom || return
    # Writing new pixels into the same image needs no waiting: the GPU runs
    # this copy after the frames that were submitted before it.
    bytes = 4 * width * (bottom - top)
    staging = slot.staging
    if staging === nothing || staging.size < bytes
        staging === nothing || _destroy(g, staging)
        slot.staging = nothing
        staging = slot.staging = HostBuffer(g, max(bytes, 1 << 16), VK_BUFFER_USAGE_TRANSFER_SRC_BIT)
    end
    _copy_to_mapped!(staging.pointer, view(vec(pixels), width * top + 1:width * bottom))
    _record_upload!(g, slot.command_buffer, staging, texture, width, bottom - top; top, keep)
    atlas.dirty_top, atlas.dirty_bottom = height, 0
    w.atlas_lost = false
    return nothing
end

# ---------------------------------------------------------------------------
# Calls that block.
#
# Waiting for the GPU or for the display's next refresh can take a whole frame
# time. Such functions are called GC-safe (see `VK_GC_SAFE_COMMANDS`), so that
# a task on another thread that needs to collect garbage does not wait for them.

function _wait_fence(w, slot::FrameSlot)
    @vkcheck vkWaitForFences(w, w.device, 1, Ref(slot.fence), VK_TRUE, typemax(UInt64))
    return
end

# Returns (image index, result code); the code may be an error.
function _acquire_next_image(w, target::Target, semaphore::VkSemaphore, timeout_ns::Integer)
    index = Ref{UInt32}(0)
    code = vkAcquireNextImageKHR(w, w.device, target.swapchain, timeout_ns, semaphore, VkFence(C_NULL), index)
    return Int(index[]), code
end

# Returns the result code, which may be an error.
function _queue_present(w, target::Target, image_index::Int)
    info = @vkstruct VkPresentInfoKHR(pWaitSemaphores = target.render_finished[image_index + 1],
        pSwapchains = target.swapchain, pImageIndices = UInt32(image_index))
    return vkQueuePresentKHR(w, w.queue, info)
end

# ---------------------------------------------------------------------------
# One frame.

const ACQUIRE_TIMEOUT_NS = 250_000_000

# Returns the index of the swapchain image to draw to, or `nothing` if no
# image can be had right now.
function _acquire!(w, slot::FrameSlot)
    target = w.target::Target
    index, code = _acquire_next_image(w, target, slot.image_available, ACQUIRE_TIMEOUT_NS)
    if code == VK_ERROR_OUT_OF_DATE_KHR
        target.stale = true
        return nothing
    end
    _vk_checked(code, "vkAcquireNextImageKHR")
    # A hidden window may never release an image; skip the frame rather than
    # freeze the application.
    (code == VK_TIMEOUT || code == VK_NOT_READY) && return nothing
    code == VK_SUBOPTIMAL_KHR && (target.stale = true)
    return index
end

function _record_gui!(w, slot::FrameSlot, pipeline::VkPipeline)
    isempty(w.batches) && return
    g = w.graphics
    cmd = slot.command_buffer
    width, height = w.size
    vkCmdBindPipeline(g, cmd, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline)
    vkCmdSetViewport(g, cmd, 0, 1, Ref(VkViewport(0, 0, width, height, 0, 1)))
    vkCmdBindVertexBuffers(g, cmd, 0, 1, Ref((slot.vertex_buffer::HostBuffer).buffer), Ref(UInt64(0)))
    current = (Int32(-1), Int32(-1), Int32(-1))    # what the shader is set up to draw from, and how
    for batch in w.batches
        if (batch.texture, batch.sampler, batch.mode) != current
            current = (batch.texture, batch.sampler, batch.mode)
            # Texture coordinates are in texels; the shader looks up the
            # texture's size.
            constants = Ref((2.0f0 / width, 2.0f0 / height, batch.mode, batch.texture, batch.sampler))
            vkCmdPushConstants(g, cmd, g.pipeline_layout, PUSH_CONSTANT_STAGES, 0, sizeof(constants), constants)
        end
        x, y, sw, sh = batch.scissor
        vkCmdSetScissor(g, cmd, 0, 1, Ref(VkRect2D(VkOffset2D(x, y), VkExtent2D(sw, sh))))
        vkCmdDraw(g, cmd, batch.count, 1, batch.first, 0)
    end
    return
end

function _upload_vertices!(w, slot::FrameSlot)
    vertices = w.vertices
    isempty(vertices) && return
    bytes = sizeof(vertices)
    buffer = slot.vertex_buffer
    if buffer === nothing || buffer.size < bytes
        buffer === nothing || _destroy(w.graphics, buffer)
        slot.vertex_buffer = nothing
        buffer = slot.vertex_buffer = HostBuffer(w.graphics, max(2 * bytes, 1 << 16),
                                                 VK_BUFFER_USAGE_VERTEX_BUFFER_BIT)
    end
    _copy_to_mapped!(buffer.pointer, vertices)
    return
end

function _create_frame_slots!(g::Graphics)
    device = g.device
    buffers = Vector{VkCommandBuffer}(undef, FRAMES_IN_FLIGHT)
    info = @vkstruct VkCommandBufferAllocateInfo(commandPool = g.command_pool,
        level = VK_COMMAND_BUFFER_LEVEL_PRIMARY, commandBufferCount = FRAMES_IN_FLIGHT)
    @vkcheck vkAllocateCommandBuffers(g, device, info, buffers)
    for buffer in buffers
        slot = FrameSlot(buffer, VkFence(C_NULL), VkSemaphore(C_NULL), nothing, nothing, nothing)
        push!(g.frames, slot)       # first, so that a failure below still releases it
        slot.fence = _create_fence(g, device)
        slot.image_available = _create_semaphore(g, device)
    end
    return
end

function _destroy(g::Graphics, slot::FrameSlot)
    vkDestroyFence(g, g.device, slot.fence, C_NULL)
    vkDestroySemaphore(g, g.device, slot.image_available, C_NULL)
    slot.fence, slot.image_available = VkFence(C_NULL), VkSemaphore(C_NULL)
    slot.vertex_buffer === nothing || _destroy(g, slot.vertex_buffer)
    slot.staging === nothing || _destroy(g, slot.staging)
    slot.image_staging === nothing || _destroy(g, slot.image_staging)
    slot.vertex_buffer = slot.staging = slot.image_staging = nothing
    return nothing   # the command buffer goes with its pool
end

# Bind the window's arrays of textures and samplers as set 0, for every
# pipeline that draws or computes in the command buffer from here on. What is
# bound stays bound from one pipeline to the next as long as their layouts
# agree on it, and all of them have the window's layout, or one that begins
# as it does (see `pipeline_layout`).
function _bind_textures!(g::Graphics, cmd::VkCommandBuffer)
    set = Ref(g.texture_set)
    vkCmdBindDescriptorSets(g, cmd, VK_PIPELINE_BIND_POINT_GRAPHICS, g.pipeline_layout, 0, 1, set, 0, C_NULL)
    g.compute &&
        vkCmdBindDescriptorSets(g, cmd, VK_PIPELINE_BIND_POINT_COMPUTE, g.pipeline_layout, 0, 1, set, 0, C_NULL)
    return
end

function _begin_commands(vk, cmd::VkCommandBuffer)
    info = @vkstruct VkCommandBufferBeginInfo(flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT)
    @vkcheck vkBeginCommandBuffer(vk, cmd, info)
    return
end

# Submit the slot's command buffer. With `wait` and `signal`, the commands
# wait for the first semaphore before drawing and signal the second when done.
function _submit(w, slot::FrameSlot, wait::VkSemaphore = VkSemaphore(C_NULL),
                 signal::VkSemaphore = VkSemaphore(C_NULL))
    @vkcheck vkResetFences(w, w.device, 1, Ref(slot.fence))
    info = isnull(wait) ? @vkstruct(VkSubmitInfo(pCommandBuffers = slot.command_buffer)) :
        @vkstruct(VkSubmitInfo(pWaitSemaphores = wait,
            pWaitDstStageMask = _flags(VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT),
            pCommandBuffers = slot.command_buffer, pSignalSemaphores = signal))
    @vkcheck vkQueueSubmit(w, w.queue, 1, info, slot.fence)
    return
end

# The first half of a frame: get the image to draw to, start the slot's command
# buffer, and record the uploads the interface needs, which go before any
# render pass. Returns the index of the image, or `nothing` if there is no
# image to be had right now.
function _begin_frame!(w)
    slot = w.frames[w.frame_index]
    # Returns at once: every frame is waited for before `submit_commands!` returns.
    # Kept for a frame whose wait was cut short by an error.
    _wait_fence(w, slot)
    _ensure_target!(w) || return nothing
    target = w.target::Target
    onscreen = !isnull(target.swapchain)
    image_index = 0
    if onscreen
        acquired = _acquire!(w, slot)
        if acquired === nothing && target.stale
            # Out of date: rebuild once and try again.
            _ensure_target!(w) || return nothing
            target = w.target::Target
            acquired = _acquire!(w, slot)
        end
        acquired === nothing && return nothing
        image_index = acquired
    end
    started = false
    try
        _upload_vertices!(w, slot)
        _begin_commands(w, slot.command_buffer)
        _bind_textures!(w.graphics, slot.command_buffer)
        _upload_atlas!(w, slot)
        _upload_images!(w, slot)
        # What was in the images is not kept. From here to the end of the
        # frame they are in the layouts that render passes draw to them in.
        cmd = slot.command_buffer
        _transition!(w, cmd, target.color_images[image_index + 1], 0, VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
            VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT, VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT)
        depth_stages = VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT | VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT
        _transition!(w, cmd, target.depth_image, 0,
            VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_READ_BIT | VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT,
            VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
            depth_stages, depth_stages; aspect = VK_IMAGE_ASPECT_DEPTH_BIT)
        started = true
    finally
        started || _abandon_frame!(w)
    end
    return image_index
end

# Begin the window's own render pass, cleared, drawing to the whole window.
function _begin_pass!(w, cmd::VkCommandBuffer, image_index::Int)
    target = w.target::Target
    info = @vkstruct VkRenderingInfo(
        renderArea = VkRect2D(VkOffset2D(0, 0), VkExtent2D(target.width, target.height)), layerCount = 1,
        pColorAttachments = VkRenderingAttachmentInfo(imageView = target.color_views[image_index + 1],
            imageLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR,
            clearValue = _vk_clear_color(_linear_premultiplied(w.background))),
        pDepthAttachment = VkRenderingAttachmentInfo(imageView = target.depth_view,
            imageLayout = VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL, loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR,
            storeOp = VK_ATTACHMENT_STORE_OP_DONT_CARE, clearValue = _vk_clear_depth(1.0f0)))
    vkCmdBeginRendering(w, cmd, info)
    vkCmdSetViewport(w, cmd, 0, 1, Ref(VkViewport(0, 0, target.width, target.height, 0, 1)))
    vkCmdSetScissor(w, cmd, 0, 1, Ref(VkRect2D(VkOffset2D(0, 0), VkExtent2D(target.width, target.height))))
    return
end

# The second half: submit what was recorded, queue the image for the display,
# and wait.
function _end_frame!(w, image_index::Int)
    slot = w.frames[w.frame_index]
    target = w.target::Target
    onscreen = !isnull(target.swapchain)
    submitted = false
    try
        # The image leaves the layout it was drawn to in: for the display, or
        # for `screenshot` to copy from.
        cmd, image = slot.command_buffer, target.color_images[image_index + 1]
        if onscreen
            _transition!(w, cmd, image, VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT, 0,
                VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, VK_IMAGE_LAYOUT_PRESENT_SRC_KHR,
                VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT)
        else
            _transition!(w, cmd, image, VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT, VK_ACCESS_TRANSFER_READ_BIT,
                VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT)
            readback = target.readback
            if readback !== nothing
                vkCmdCopyImageToBuffer(w, cmd, image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, readback.buffer, 1,
                                       Ref(_whole_image(target.width, target.height)))
                # For the CPU to read once the frame's fence has been signaled.
                barrier = @vkstruct VkMemoryBarrier(srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT,
                                                    dstAccessMask = VK_ACCESS_HOST_READ_BIT)
                vkCmdPipelineBarrier(w, cmd, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_HOST_BIT, 0,
                                     1, barrier, 0, C_NULL, 0, C_NULL)
            end
        end
        # Whatever the frame wrote, the CPU sees once it is done: in a
        # `CPUBuffer` that a copy of the frame went to, for one.
        _memory_barrier!(w, cmd, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, VK_ACCESS_MEMORY_WRITE_BIT,
                         VK_PIPELINE_STAGE_HOST_BIT, VK_ACCESS_HOST_READ_BIT)
        @vkcheck vkEndCommandBuffer(w, cmd)
        if onscreen
            _submit(w, slot, slot.image_available, target.render_finished[image_index + 1])
        else
            _submit(w, slot)
            target.rendered = true
        end
        submitted = true
    finally
        submitted || _abandon_frame!(w)
    end
    w.frame_index = mod1(w.frame_index + 1, FRAMES_IN_FLIGHT)
    if onscreen
        # Queues the image for display; the GPU may not have drawn it yet.
        _before_present(w.handle)
        code = _queue_present(w, target, image_index)
        if code == VK_ERROR_OUT_OF_DATE_KHR || code == VK_SUBOPTIMAL_KHR
            target.stale = true
        else
            _vk_checked(code, "vkQueuePresentKHR")
        end
        @atomic w.inbox.presented = _pack_size(target.width, target.height)
        @atomic w.inbox.frames += 1
    end
    # The frame is not done until the GPU has drawn it, and the next one is
    # not started before that: frames that wait for the GPU are frames drawn
    # from old input. There is no limit on this wait. A program whose frames
    # take long is slow, and should look it.
    _wait_fence(w, slot)
    # Only now for the display, and that wait has a limit of its own.
    onscreen && _after_present(w.handle)
    target.readback === nothing || _show_frame!(w, target)
    return
end

# How often the frames of the software renderer are shown, at most, where the
# window system does not say when it is ready for the next one (as it does
# for a swapchain): an application whose frames are quick would otherwise
# draw far more than are seen.
const SHOW_INTERVAL_NS = 16_666_667        # 60 a second

# Hand the frame that was copied to `target.readback` to the window system,
# and wait until it is ready for the next one, as `vkQueuePresentKHR` and
# `_after_present` do for a swapchain.
function _show_frame!(w, target::Target)
    g = w.graphics
    platform = PLATFORM[]::Platform
    # The window system did not pace the last frame: hold this one back until
    # it is due. The thread sleeps, as it would in the driver with a GPU: a
    # task's `sleep` is too coarse to keep a steady 60 a second.
    g.show_paced || _sleep_ns(Int64(g.show_due) - Int64(time_ns()))
    readback = target.readback::HostBuffer
    _before_present(w.handle)
    _request(platform, :show; handle = w.handle, width = target.width,
             height = target.height, pixels = readback.pointer)
    @atomic w.inbox.presented = _pack_size(target.width, target.height)
    @atomic w.inbox.frames += 1
    # Frames are due at even intervals, whatever the time it took to draw and
    # to show this one, unless that was more than an interval.
    g.show_due = max(g.show_due + SHOW_INTERVAL_NS, time_ns())
    _after_present(w.handle)
    g.show_paced = (@atomic platform.state) === :running && _pace_shown!(platform.backend::Backend, w.handle)
    return
end

# Put the thread to sleep, letting the garbage collector run meanwhile.
function _sleep_ns(ns::Int64)
    ns <= 0 && return
    @static if Sys.iswindows()
        @ccall gc_safe = true "kernel32".Sleep(((ns + 999_999) ÷ 1_000_000)::UInt32)::Cvoid
    else
        @ccall gc_safe = true usleep((ns ÷ 1000)::Cuint)::Cint
    end
    return
end

# A frame was begun and will not be submitted: recording it failed, or the
# application started another one instead of ending it. Put the slot back into
# a usable state; the swapchain image that was acquired is only recovered by
# rebuilding the swapchain.
function _abandon_frame!(w)
    w.pending = 0
    w.in_pass = false
    w.pass_target = w.pass_depth = nothing
    w.graphics.pass_known = false
    # The atlas upload may have been recorded in the dropped command buffer,
    # which never runs: upload all of it again with the next frame.
    w.atlas_lost = true
    target = w.target
    target === nothing && return
    target.stale = true
    _recover_slot!(w, w.frames[w.frame_index], !isnull(target.swapchain))
    return
end

# After a frame that was started in `slot` was not submitted: its fence must
# read as signaled again, its command buffer must leave the recording state,
# and a semaphore that an acquire signaled but nothing waited on is unusable.
function _recover_slot!(w, slot::FrameSlot, acquired::Bool)
    device = w.device
    @vkcheck vkDeviceWaitIdle(w, device)
    if vkGetFenceStatus(w, device, slot.fence) != VK_SUCCESS
        vkDestroyFence(w, device, slot.fence, C_NULL)
        slot.fence = VkFence(C_NULL)
        slot.fence = _create_fence(w, device)
    end
    if acquired
        vkDestroySemaphore(w, device, slot.image_available, C_NULL)
        slot.image_available = VkSemaphore(C_NULL)
        slot.image_available = _create_semaphore(w, device)
    end
    vkResetCommandBuffer(w, slot.command_buffer, 0)
    return
end

_srgb_to_linear(c::Float32) = c <= 0.04045f0 ? c / 12.92f0 : ((c + 0.055f0) / 1.055f0)^2.4f0
_linear_to_srgb(c::Float32) = c <= 0.0031308f0 ? 12.92f0 * c : 1.055f0 * c^(1 / 2.4f0) - 0.055f0

# A number from 0 to 1 as the nearest of the 256 levels of a channel: clamped
# to 0 to 1, NaN taken as 0, rounded half to even as Colors.jl rounds. Written
# out rather than with `convert`, whose error for a number out of range
# prints a type, which cannot be compiled ahead of time (`juliac --trim`).
_level(x::Real) = (x = Float32(x); reinterpret(N0f8, isnan(x) ? 0x00 : round(UInt8, 255 * clamp(x, 0.0f0, 1.0f0))))

# A color as a `Vertex`, the `Style` and a color picker hold it: 8-bit sRGB,
# straight alpha, each channel a `_level`.
_rgba8(color::RGBA{N0f8}) = color
function _rgba8(color::Colorant)
    c = convert(RGBA{Float32}, color)
    return RGBA{N0f8}(_level(c.r), _level(c.g), _level(c.b), _level(c.alpha))
end

# A color in linear light, with its alpha multiplied in, as a clear value
# takes it. NaN is taken as 0.
function _linear_premultiplied(color::Colorant)
    c = convert(RGBA{Float32}, color)
    unit(x) = isnan(x) ? 0.0f0 : clamp(x, 0.0f0, 1.0f0)
    a = unit(c.alpha)
    channel(x) = _srgb_to_linear(unit(x)) * a
    return (channel(c.r), channel(c.g), channel(c.b), a)
end

# ---------------------------------------------------------------------------
# Reading back an offscreen frame.

# A pixel of the frame as a `Colors.jl` color. The frame holds colors with
# their alpha multiplied in, in linear light, then sRGB-encoded; the alpha is
# taken out again. Opaque pixels, nearly all of them, are left exactly as they
# are, and so are fully transparent ones, which are black.
function _straight_alpha(pixel::Union{RGBA{N0f8},BGRA{N0f8}})
    a = pixel.alpha
    (a == 1 || a == 0) && return RGBA{N0f8}(pixel.r, pixel.g, pixel.b, a)
    af = Float32(a)
    channel(c) = reinterpret(N0f8, _channel(_linear_to_srgb(min(_srgb_to_linear(Float32(c)) / af, 1.0f0))))
    return RGBA{N0f8}(channel(pixel.r), channel(pixel.g), channel(pixel.b), a)
end

function _read_pixels(w)
    target = w.target
    (target === nothing || !target.rendered) && error(
        "nothing has been drawn yet; call `end_drawing!` before `screenshot`")
    w.pending == 0 || error("a frame is being recorded; call `submit_commands!` before `screenshot`")
    g = w.graphics
    @vkcheck vkDeviceWaitIdle(g, g.device)   # the frame to read, and every slot, is finished
    slot = w.frames[w.frame_index]
    width, height = target.width, target.height
    readback = HostBuffer(g, 4 * width * height, VK_BUFFER_USAGE_TRANSFER_DST_BIT)
    try
        cmd = slot.command_buffer
        _begin_commands(g, cmd)
        vkCmdCopyImageToBuffer(g, cmd, target.color_images[1], VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                               readback.buffer, 1, Ref(_whole_image(width, height)))
        @vkcheck vkEndCommandBuffer(g, cmd)
        submitted = false
        try
            _submit(w, slot)
            submitted = true
        finally
            submitted || _recover_slot!(w, slot, false)
        end
        _wait_fence(w, slot)
        # The GPU image is row after row; Julia images are indexed [row, column].
        if w.color_format == VK_FORMAT_B8G8R8A8_SRGB
            rows = _copy_from_c!(Matrix{BGRA{N0f8}}(undef, width, height), readback.pointer)
            return permutedims(_straight_alpha.(rows))
        end
        rows = _copy_from_c!(Matrix{RGBA{N0f8}}(undef, width, height), readback.pointer)
        return permutedims(map!(_straight_alpha, rows, rows))
    finally
        _destroy(g, readback)
    end
end
