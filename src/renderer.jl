# Vulkan setup and the per-frame rendering path.
#
# `done_drawing!` hands a frame to the GPU and to the display's queue, waits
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
  shapes in a plain color: the texture has full coverage there. To draw an
  image, add it with [`append_texture!`](@ref) and use coordinates inside the
  rectangle that returns.
- `color`: any `Colors.jl` color. Colors without an alpha channel are opaque.
"""
struct Vertex
    x::Float32
    y::Float32
    u::Float32
    v::Float32
    color::RGBA{Float32}
    Vertex(x, y, u, v, color::Colorant) = new(x, y, u, v, convert(RGBA{Float32}, color))
end

"""
    Rect(x, y, width, height)

An axis-aligned rectangle in pixels, with `(x, y)` its top-left corner.
"""
struct Rect
    x::Float32
    y::Float32
    width::Float32
    height::Float32
end

# A run of vertices drawn with one scissor rectangle (x, y, width, height).
struct Batch
    scissor::NTuple{4,Int32}
    first::Int32
    count::Int32
    image::Bool     # drawn from this frame's color images rather than the atlas
end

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

# What an application makes for a scene of its own; see scene.jl. They are
# defined here because the window keeps a list of them, to destroy what is
# left of them when it closes.
mutable struct GPUBuffer
    const handle::VkBuffer
    const memory::VkDeviceMemory
    const pointer::Ptr{Cvoid}           # where the CPU sees the memory
    const size::Int                     # in bytes
    const address::UInt64               # where shaders see it
    const device::VkDevice
    const siblings::Vector{GPUBuffer}   # the list of its window
    open::Bool
end

mutable struct GPUPipeline
    const handle::VkPipeline
    const layout::VkPipelineLayout
    const device::VkDevice
    const siblings::Vector{GPUPipeline}
    open::Bool
end

const FRAMES_IN_FLIGHT = 2

# What one pending frame keeps using until the GPU has finished it.
mutable struct FrameSlot
    const command_buffer::VkCommandBuffer
    fence::VkFence                  # signaled when the slot's frame has finished
    image_available::VkSemaphore    # signaled when the acquired image may be drawn to
    vertex_buffer::Union{Nothing,HostBuffer}
    staging::Union{Nothing,HostBuffer}          # for uploading the atlas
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
    const framebuffers::Vector{VkFramebuffer}
    # One per swapchain image: a present may still hold its semaphore when the
    # next frame, which draws to another image, is submitted.
    const render_finished::Vector{VkSemaphore}
    stale::Bool      # the swapchain must be rebuilt before the next frame
    rendered::Bool   # offscreen only: the color image holds a finished frame
end

mutable struct Texture
    const width::Int
    const height::Int
    const image::VkImage
    const memory::VkDeviceMemory
    const view::VkImageView
end

# The Vulkan objects that live as long as the window. They are filled in one
# by one as the window opens, so that `_release!` can undo however much was
# done, whether opening failed part-way or the window is being closed.
Base.@kwdef mutable struct Graphics
    instance::VkInstance = C_NULL
    messenger::VkDebugUtilsMessengerEXT = C_NULL
    surface::VkSurfaceKHR = C_NULL
    physical_device::VkPhysicalDevice = C_NULL
    device::VkDevice = C_NULL
    queue::VkQueue = C_NULL
    render_pass::VkRenderPass = C_NULL
    command_pool::VkCommandPool = C_NULL
    frames::Vector{FrameSlot} = FrameSlot[]
    sampler::VkSampler = C_NULL
    image_sampler::VkSampler = C_NULL
    descriptor_layout::VkDescriptorSetLayout = C_NULL
    descriptor_pool::VkDescriptorPool = C_NULL
    descriptor_set::VkDescriptorSet = C_NULL
    gui_layout::VkPipelineLayout = C_NULL
    gui_pipeline::VkPipeline = C_NULL
    buffer_addresses::Bool = false              # shaders can be given the address of a buffer
    buffers::Vector{GPUBuffer} = GPUBuffer[]
    pipelines::Vector{GPUPipeline} = GPUPipeline[]
end

# ---------------------------------------------------------------------------
# Small helpers.

_flags(flags::Integer) = UInt32(flags)
_flags(flags::LibVulkan.CEnum.Cenum) = UInt32(flags)

function _memory_type(physical_device::VkPhysicalDevice, type_bits::Integer, flags)
    wanted = _flags(flags)
    properties = @vkout VkPhysicalDeviceMemoryProperties vkGetPhysicalDeviceMemoryProperties(physical_device)
    for i in 1:Int(properties.memoryTypeCount)
        if type_bits & (1 << (i - 1)) != 0 && properties.memoryTypes[i].propertyFlags & wanted == wanted
            return i - 1
        end
    end
    error("the graphics device has no suitable memory type")
end

function _allocate(g::Graphics, requirements::VkMemoryRequirements, flags)
    info = @vkstruct VkMemoryAllocateInfo(allocationSize = requirements.size,
        memoryTypeIndex = _memory_type(g.physical_device, requirements.memoryTypeBits, flags))
    return @vkout VkDeviceMemory vkAllocateMemory(g.device, Ref(info), C_NULL)
end

function HostBuffer(g::Graphics, size::Integer, usage)
    device = g.device
    info = @vkstruct VkBufferCreateInfo(size = size, usage = usage, sharingMode = VK_SHARING_MODE_EXCLUSIVE)
    buffer = @vkout VkBuffer vkCreateBuffer(device, Ref(info), C_NULL)
    memory = C_NULL
    try
        requirements = @vkout VkMemoryRequirements vkGetBufferMemoryRequirements(device, buffer)
        memory = _allocate(g, requirements, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)
        @vkcheck vkBindBufferMemory(device, buffer, memory, 0)
        pointer = @vkout Ptr{Cvoid} vkMapMemory(device, memory, 0, size, 0)
        return HostBuffer(buffer, memory, pointer, size)
    catch
        vkDestroyBuffer(device, buffer, C_NULL)
        vkFreeMemory(device, memory, C_NULL)
        rethrow()
    end
end

function _destroy(buffer::GPUBuffer)
    buffer.open || return nothing
    buffer.open = false
    vkDestroyBuffer(buffer.device, buffer.handle, C_NULL)
    vkFreeMemory(buffer.device, buffer.memory, C_NULL)
    return nothing
end

function _destroy(pipeline::GPUPipeline)
    pipeline.open || return nothing
    pipeline.open = false
    vkDestroyPipeline(pipeline.device, pipeline.handle, C_NULL)
    vkDestroyPipelineLayout(pipeline.device, pipeline.layout, C_NULL)
    return nothing
end

function _destroy(g::Graphics, buffer::HostBuffer)
    vkDestroyBuffer(g.device, buffer.buffer, C_NULL)
    vkFreeMemory(g.device, buffer.memory, C_NULL)   # freeing the memory also unmaps it
    return nothing
end

function _destroy(g::Graphics, texture::Texture)
    vkDestroyImageView(g.device, texture.view, C_NULL)
    vkDestroyImage(g.device, texture.image, C_NULL)
    vkFreeMemory(g.device, texture.memory, C_NULL)
    return nothing
end

const COLOR_RANGE = VkImageSubresourceRange(VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1)

function _create_view(g::Graphics, image::VkImage, format::VkFormat, aspect)
    info = @vkstruct VkImageViewCreateInfo(image = image, viewType = VK_IMAGE_VIEW_TYPE_2D,
        format = format, subresourceRange = VkImageSubresourceRange(aspect, 0, 1, 0, 1))
    return @vkout VkImageView vkCreateImageView(g.device, Ref(info), C_NULL)
end

# Returns (image, memory, view).
function _create_image(g::Graphics, format::VkFormat, width::Integer, height::Integer, usage, aspect)
    device = g.device
    info = @vkstruct VkImageCreateInfo(imageType = VK_IMAGE_TYPE_2D, format = format,
        extent = VkExtent3D(width, height, 1), mipLevels = 1, arrayLayers = 1,
        samples = VK_SAMPLE_COUNT_1_BIT, tiling = VK_IMAGE_TILING_OPTIMAL, usage = usage,
        sharingMode = VK_SHARING_MODE_EXCLUSIVE, initialLayout = VK_IMAGE_LAYOUT_UNDEFINED)
    image = @vkout VkImage vkCreateImage(device, Ref(info), C_NULL)
    memory = C_NULL
    try
        requirements = @vkout VkMemoryRequirements vkGetImageMemoryRequirements(device, image)
        memory = _allocate(g, requirements, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT)
        @vkcheck vkBindImageMemory(device, image, memory, 0)
        return image, memory, _create_view(g, image, format, aspect)
    catch
        vkDestroyImage(device, image, C_NULL)
        vkFreeMemory(device, memory, C_NULL)
        rethrow()
    end
end

# ---------------------------------------------------------------------------
# Instance and device.

# What the validation layers have to say goes to the logger, so that it shows
# up with everything else the program reports, and tests can count it.
function _debug_callback(severity::UInt32, types::UInt32,
                         data::Ptr{VkDebugUtilsMessengerCallbackDataEXT}, ::Ptr{Cvoid})::UInt32
    text = unsafe_load(data).pMessage
    message = text == C_NULL ? "" : unsafe_string(text)
    if severity & _flags(VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT) != 0
        @error "Vulkan validation" message
    else
        @warn "Vulkan validation" message
    end
    return VK_FALSE
end

_instance_extension_names() = Set{String}(_vk_string(extension.extensionName) for extension in
    @vklist VkExtensionProperties vkEnumerateInstanceExtensionProperties(C_NULL))
_device_extension_names(physical_device::VkPhysicalDevice) =
    Set{String}(_vk_string(extension.extensionName) for extension in
        @vklist VkExtensionProperties vkEnumerateDeviceExtensionProperties(physical_device, C_NULL))

# Sets `g.instance` and, with validation, `g.messenger`.
function _create_instance!(g::Graphics, title::String, extensions::Vector{String}, validation::Bool,
                           software::Bool)
    layers = String[]
    extensions = copy(extensions)
    offered = _instance_extension_names()
    flags = UInt32(0)
    if Sys.isapple() && "VK_KHR_portability_enumeration" in offered
        # Without this the loader hides MoltenVK, the driver for Apple GPUs.
        push!(extensions, "VK_KHR_portability_enumeration")
        flags = _flags(VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR)
    end
    debug = false
    if validation
        available = @vklist VkLayerProperties vkEnumerateInstanceLayerProperties()
        if any(layer -> _vk_string(layer.layerName) == "VK_LAYER_KHRONOS_validation", available)
            push!(layers, "VK_LAYER_KHRONOS_validation")
        else
            @warn "OpenWindows: `validation = true` was requested but the Vulkan validation " *
                  "layers are not installed (VK_LAYER_KHRONOS_validation was not found)."
        end
        if "VK_EXT_debug_utils" in offered
            push!(extensions, "VK_EXT_debug_utils")
            debug = true
        end
    end
    # A driver of our own is handed to the loader with the instance.
    entry, exclusive = _bundled_driver(software)
    direct = entry != C_NULL && "VK_LUNARG_direct_driver_loading" in offered
    direct && push!(extensions, "VK_LUNARG_direct_driver_loading")
    driver = Ref(@vkstruct VkDirectDriverLoadingInfoLUNARG(pfnGetInstanceProcAddr = entry))
    loader_version = @vkout UInt32 vkEnumerateInstanceVersion()
    engine = "OpenWindows"
    layer_names = map(pointer, layers)
    extension_names = map(pointer, extensions)
    application = Ref(@vkstruct VkApplicationInfo(pApplicationName = title,
        applicationVersion = _vk_version(0, 1), pEngineName = engine,
        engineVersion = _vk_version(0, 1), apiVersion = min(loader_version, _vk_version(1, 3))))
    GC.@preserve title engine layers extensions layer_names extension_names application driver begin
        drivers = Ref(@vkstruct VkDirectDriverLoadingListLUNARG(driverCount = 1, pDrivers = driver,
            mode = exclusive ? VK_DIRECT_DRIVER_LOADING_MODE_EXCLUSIVE_LUNARG :
                               VK_DIRECT_DRIVER_LOADING_MODE_INCLUSIVE_LUNARG))
        info = @vkstruct VkInstanceCreateInfo(flags = flags, pApplicationInfo = application,
            pNext = direct ? drivers : nothing,
            enabledLayerCount = length(layers), ppEnabledLayerNames = layer_names,
            enabledExtensionCount = length(extensions), ppEnabledExtensionNames = extension_names)
        g.instance = GC.@preserve drivers @vkout VkInstance vkCreateInstance(Ref(info), C_NULL)
    end
    if debug
        # Functions of extensions are looked up; the loader does not export them.
        create = vkGetInstanceProcAddr(g.instance, "vkCreateDebugUtilsMessengerEXT")
        info = @vkstruct VkDebugUtilsMessengerCreateInfoEXT(
            messageSeverity = VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT |
                              VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT,
            messageType = VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT |
                          VK_DEBUG_UTILS_MESSAGE_TYPE_PERFORMANCE_BIT_EXT,
            pfnUserCallback = @cfunction(_debug_callback, UInt32,
                (UInt32, UInt32, Ptr{VkDebugUtilsMessengerCallbackDataEXT}, Ptr{Cvoid})))
        messenger = Ref{VkDebugUtilsMessengerEXT}(C_NULL)
        create == C_NULL || _vk_checked(
            vkCreateDebugUtilsMessengerEXT(g.instance, Ref(info), C_NULL, messenger, create),
            "vkCreateDebugUtilsMessengerEXT")
        g.messenger = messenger[]
    end
    return
end

_device_rank(type::VkPhysicalDeviceType) =
    type == VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU ? 4 :
    type == VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU ? 3 :
    type == VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU ? 2 :
    type == VK_PHYSICAL_DEVICE_TYPE_CPU ? 0 : 1

# The first queue family of `physical_device` that can draw, and present to
# `surface` if there is one; -1 if there is none.
function _pick_queue_family(physical_device::VkPhysicalDevice, surface::VkSurfaceKHR)
    families = @vklist VkQueueFamilyProperties vkGetPhysicalDeviceQueueFamilyProperties(physical_device)
    for (i, family) in enumerate(families)
        family.queueFlags & _flags(VK_QUEUE_GRAPHICS_BIT) != 0 || continue
        if surface != C_NULL
            supported = @vkout VkBool32 vkGetPhysicalDeviceSurfaceSupportKHR(physical_device, i - 1, surface)
            supported == VK_TRUE || continue
        end
        return i - 1
    end
    return -1
end

# Returns (physical_device, queue_family_index) for the best usable device.
function _pick_device(instance::VkInstance, surface::VkSurfaceKHR, software::Bool,
                      extensions::Vector{String})
    best, best_family, best_rank = VkPhysicalDevice(C_NULL), -1, -1
    names = String[]
    for physical_device in @vklist VkPhysicalDevice vkEnumeratePhysicalDevices(instance)
        properties = @vkout VkPhysicalDeviceProperties vkGetPhysicalDeviceProperties(physical_device)
        push!(names, _vk_string(properties.deviceName))
        software && properties.deviceType != VK_PHYSICAL_DEVICE_TYPE_CPU && continue
        available = _device_extension_names(physical_device)
        all(in(available), extensions) || continue
        family = _pick_queue_family(physical_device, surface)
        family < 0 && continue
        rank = _device_rank(properties.deviceType)
        if rank > best_rank
            best, best_family, best_rank = physical_device, family, rank
        end
    end
    best_rank < 0 && error(
        "no usable Vulkan " * (software ? "software renderer" : "device") * " was found" *
        (isempty(names) ? "." : " among: " * join(names, ", ") * ".") *
        (!software ? "" : "\nThe software renderer that comes with OpenWindows needs a Vulkan loader of " *
            "version 1.3.234 or newer; this one is " * _vk_version_text(@vkout UInt32 vkEnumerateInstanceVersion()) * ".") *
        (!Sys.isapple() || software ? "" :
            "\nOn macOS, drawing with the GPU goes through MoltenVK, which comes with " *
            "OpenWindows; it could not be loaded, or this Mac's GPU is not supported."))
    return best, best_family
end

function _pick_surface_format(physical_device::VkPhysicalDevice, surface::VkSurfaceKHR)
    formats = @vklist VkSurfaceFormatKHR vkGetPhysicalDeviceSurfaceFormatsKHR(physical_device, surface)
    for wanted in (VK_FORMAT_B8G8R8A8_SRGB, VK_FORMAT_R8G8B8A8_SRGB)
        for format in formats
            if format.format == wanted && format.colorSpace == VK_COLOR_SPACE_SRGB_NONLINEAR_KHR
                return wanted
            end
        end
    end
    error("the window system offers no 8-bit sRGB surface format")
end

function _pick_depth_format(physical_device::VkPhysicalDevice)
    for format in (VK_FORMAT_D32_SFLOAT, VK_FORMAT_X8_D24_UNORM_PACK32, VK_FORMAT_D16_UNORM)
        properties = @vkout VkFormatProperties vkGetPhysicalDeviceFormatProperties(physical_device, format)
        if properties.optimalTilingFeatures & _flags(VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT) != 0
            return format
        end
    end
    error("the graphics device supports no depth format")
end

# Whether shaders can be handed the address of a buffer (Vulkan 1.2's
# `bufferDeviceAddress`), which is what `GPUBuffer` is built on.
function _supports_buffer_addresses(physical_device::VkPhysicalDevice)
    version = _vk_version(1, 2)
    (@vkout UInt32 vkEnumerateInstanceVersion()) >= version || return false
    properties = @vkout VkPhysicalDeviceProperties vkGetPhysicalDeviceProperties(physical_device)
    properties.apiVersion >= version || return false
    addresses = Ref(@vkstruct VkPhysicalDeviceBufferDeviceAddressFeatures())
    GC.@preserve addresses begin
        features = Ref(@vkstruct VkPhysicalDeviceFeatures2(pNext = addresses))
        vkGetPhysicalDeviceFeatures2(physical_device, features)
    end
    return addresses[].bufferDeviceAddress != 0
end

function _create_device(physical_device::VkPhysicalDevice, family::Integer,
                        extensions::Vector{String}, features::VkPhysicalDeviceFeatures,
                        buffer_addresses::Bool)
    priorities = Float32[1]
    extension_names = map(pointer, extensions)
    enabled = Ref(features)
    addresses = Ref(@vkstruct VkPhysicalDeviceBufferDeviceAddressFeatures(bufferDeviceAddress = true))
    GC.@preserve priorities extensions extension_names enabled addresses begin
        queue = Ref(@vkstruct VkDeviceQueueCreateInfo(queueFamilyIndex = family, queueCount = 1,
                                                      pQueuePriorities = priorities))
        GC.@preserve queue begin
            info = @vkstruct VkDeviceCreateInfo(queueCreateInfoCount = 1, pQueueCreateInfos = queue,
                enabledExtensionCount = length(extensions), ppEnabledExtensionNames = extension_names,
                pEnabledFeatures = enabled, pNext = buffer_addresses ? addresses : nothing)
            return @vkout VkDevice vkCreateDevice(physical_device, Ref(info), C_NULL)
        end
    end
end

function _create_render_pass(device::VkDevice, color_format::VkFormat, depth_format::VkFormat,
                             offscreen::Bool)
    attachments = [
        @vkstruct(VkAttachmentDescription(format = color_format, samples = VK_SAMPLE_COUNT_1_BIT,
            loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR, storeOp = VK_ATTACHMENT_STORE_OP_STORE,
            stencilLoadOp = VK_ATTACHMENT_LOAD_OP_DONT_CARE, stencilStoreOp = VK_ATTACHMENT_STORE_OP_DONT_CARE,
            initialLayout = VK_IMAGE_LAYOUT_UNDEFINED,
            finalLayout = offscreen ? VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL : VK_IMAGE_LAYOUT_PRESENT_SRC_KHR)),
        @vkstruct(VkAttachmentDescription(format = depth_format, samples = VK_SAMPLE_COUNT_1_BIT,
            loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR, storeOp = VK_ATTACHMENT_STORE_OP_DONT_CARE,
            stencilLoadOp = VK_ATTACHMENT_LOAD_OP_DONT_CARE, stencilStoreOp = VK_ATTACHMENT_STORE_OP_DONT_CARE,
            initialLayout = VK_IMAGE_LAYOUT_UNDEFINED,
            finalLayout = VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL)),
    ]
    color = Ref(VkAttachmentReference(0, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL))
    depth = Ref(VkAttachmentReference(1, VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL))
    stages = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT |
             VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT |
             VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT
    dependencies = [@vkstruct VkSubpassDependency(srcSubpass = VK_SUBPASS_EXTERNAL, dstSubpass = 0,
        srcStageMask = stages, dstStageMask = stages,
        dstAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT |
                        VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT)]
    if offscreen
        # The finished image is read back by a later transfer.
        push!(dependencies, @vkstruct VkSubpassDependency(srcSubpass = 0, dstSubpass = VK_SUBPASS_EXTERNAL,
            srcStageMask = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
            dstStageMask = VK_PIPELINE_STAGE_TRANSFER_BIT,
            srcAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
            dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT))
    end
    GC.@preserve attachments color depth dependencies begin
        subpass = Ref(@vkstruct VkSubpassDescription(pipelineBindPoint = VK_PIPELINE_BIND_POINT_GRAPHICS,
            colorAttachmentCount = 1, pColorAttachments = color, pDepthStencilAttachment = depth))
        GC.@preserve subpass begin
            info = @vkstruct VkRenderPassCreateInfo(
                attachmentCount = length(attachments), pAttachments = attachments,
                subpassCount = 1, pSubpasses = subpass,
                dependencyCount = length(dependencies), pDependencies = dependencies)
            return @vkout VkRenderPass vkCreateRenderPass(device, Ref(info), C_NULL)
        end
    end
end

# ---------------------------------------------------------------------------
# The 2D pipeline.

const GUI_VERTEX_SHADER = @glsl_file "shaders/gui.vert"
const GUI_FRAGMENT_SHADER = @glsl_file "shaders/gui.frag"

function _load_shader(device::VkDevice, code::Vector{UInt32})
    info = @vkstruct VkShaderModuleCreateInfo(codeSize = sizeof(code), pCode = code)
    return GC.@preserve code @vkout VkShaderModule vkCreateShaderModule(device, Ref(info), C_NULL)
end

function _create_gui_pipeline(device::VkDevice, render_pass::VkRenderPass, layout::VkPipelineLayout)
    vertex = _load_shader(device, GUI_VERTEX_SHADER)
    fragment = C_NULL
    try
        fragment = _load_shader(device, GUI_FRAGMENT_SHADER)
        entry = "main"
        stages = [
            @vkstruct(VkPipelineShaderStageCreateInfo(stage = VK_SHADER_STAGE_VERTEX_BIT,
                                                      _module = vertex, pName = entry)),
            @vkstruct(VkPipelineShaderStageCreateInfo(stage = VK_SHADER_STAGE_FRAGMENT_BIT,
                                                      _module = fragment, pName = entry)),
        ]
        bindings = [VkVertexInputBindingDescription(0, sizeof(Vertex), VK_VERTEX_INPUT_RATE_VERTEX)]
        attributes = [
            VkVertexInputAttributeDescription(0, 0, VK_FORMAT_R32G32_SFLOAT, fieldoffset(Vertex, 1)),
            VkVertexInputAttributeDescription(1, 0, VK_FORMAT_R32G32_SFLOAT, fieldoffset(Vertex, 3)),
            VkVertexInputAttributeDescription(2, 0, VK_FORMAT_R32G32B32A32_SFLOAT, fieldoffset(Vertex, 5)),
        ]
        # Premultiplied-alpha "over" blending.
        blend_attachment = Ref(@vkstruct VkPipelineColorBlendAttachmentState(blendEnable = true,
            srcColorBlendFactor = VK_BLEND_FACTOR_ONE,
            dstColorBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA, colorBlendOp = VK_BLEND_OP_ADD,
            srcAlphaBlendFactor = VK_BLEND_FACTOR_ONE,
            dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA, alphaBlendOp = VK_BLEND_OP_ADD,
            colorWriteMask = VK_COLOR_COMPONENT_R_BIT | VK_COLOR_COMPONENT_G_BIT |
                             VK_COLOR_COMPONENT_B_BIT | VK_COLOR_COMPONENT_A_BIT))
        dynamic_states = [VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR]
        GC.@preserve entry stages bindings attributes blend_attachment dynamic_states begin
            vertex_input = Ref(@vkstruct VkPipelineVertexInputStateCreateInfo(
                vertexBindingDescriptionCount = length(bindings), pVertexBindingDescriptions = bindings,
                vertexAttributeDescriptionCount = length(attributes),
                pVertexAttributeDescriptions = attributes))
            input_assembly = Ref(@vkstruct VkPipelineInputAssemblyStateCreateInfo(
                topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST))
            # Viewport and scissor are dynamic; only their counts are fixed here.
            viewport = Ref(@vkstruct VkPipelineViewportStateCreateInfo(viewportCount = 1, scissorCount = 1))
            rasterization = Ref(@vkstruct VkPipelineRasterizationStateCreateInfo(
                polygonMode = VK_POLYGON_MODE_FILL, cullMode = VK_CULL_MODE_NONE,
                frontFace = VK_FRONT_FACE_CLOCKWISE, lineWidth = 1))
            multisample = Ref(@vkstruct VkPipelineMultisampleStateCreateInfo(
                rasterizationSamples = VK_SAMPLE_COUNT_1_BIT, minSampleShading = 1))
            depth_stencil = Ref(@vkstruct VkPipelineDepthStencilStateCreateInfo(
                depthCompareOp = VK_COMPARE_OP_ALWAYS, maxDepthBounds = 1))
            blend = Ref(@vkstruct VkPipelineColorBlendStateCreateInfo(logicOp = VK_LOGIC_OP_COPY,
                attachmentCount = 1, pAttachments = blend_attachment))
            dynamic = Ref(@vkstruct VkPipelineDynamicStateCreateInfo(
                dynamicStateCount = length(dynamic_states), pDynamicStates = dynamic_states))
            GC.@preserve vertex_input input_assembly viewport rasterization multisample depth_stencil blend dynamic begin
                info = @vkstruct VkGraphicsPipelineCreateInfo(
                    stageCount = length(stages), pStages = stages,
                    pVertexInputState = vertex_input, pInputAssemblyState = input_assembly,
                    pViewportState = viewport, pRasterizationState = rasterization,
                    pMultisampleState = multisample, pDepthStencilState = depth_stencil,
                    pColorBlendState = blend, pDynamicState = dynamic,
                    layout = layout, renderPass = render_pass, subpass = 0, basePipelineIndex = -1)
                return @vkout VkPipeline vkCreateGraphicsPipelines(device, C_NULL, 1, Ref(info), C_NULL)
            end
        end
    finally
        vkDestroyShaderModule(device, vertex, C_NULL)
        vkDestroyShaderModule(device, fragment, C_NULL)
    end
end

# Create the rest of what `g` holds once it has a device.
function _create_gui_objects!(g::Graphics, family::Integer)
    device = g.device
    info = @vkstruct VkCommandPoolCreateInfo(queueFamilyIndex = family,
        flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT)
    g.command_pool = @vkout VkCommandPool vkCreateCommandPool(device, Ref(info), C_NULL)
    _create_frame_slots!(g)
    g.sampler = _create_sampler(device, VK_FILTER_LINEAR)
    g.image_sampler = _create_sampler(device, VK_FILTER_NEAREST)

    bindings = [@vkstruct VkDescriptorSetLayoutBinding(binding = binding,
        descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, descriptorCount = 1,
        stageFlags = VK_SHADER_STAGE_FRAGMENT_BIT) for binding in 0:1]
    info = @vkstruct VkDescriptorSetLayoutCreateInfo(bindingCount = length(bindings), pBindings = bindings)
    g.descriptor_layout = GC.@preserve bindings @vkout VkDescriptorSetLayout vkCreateDescriptorSetLayout(
        device, Ref(info), C_NULL)

    sizes = Ref(VkDescriptorPoolSize(VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 2))
    info = @vkstruct VkDescriptorPoolCreateInfo(maxSets = 1, poolSizeCount = 1, pPoolSizes = sizes)
    g.descriptor_pool = GC.@preserve sizes @vkout VkDescriptorPool vkCreateDescriptorPool(
        device, Ref(info), C_NULL)

    layouts = Ref(g.descriptor_layout)
    info = @vkstruct VkDescriptorSetAllocateInfo(descriptorPool = g.descriptor_pool,
        descriptorSetCount = 1, pSetLayouts = layouts)
    g.descriptor_set = GC.@preserve layouts @vkout VkDescriptorSet vkAllocateDescriptorSets(device, Ref(info))

    constants = Ref(VkPushConstantRange(VK_SHADER_STAGE_VERTEX_BIT | VK_SHADER_STAGE_FRAGMENT_BIT, 0, 20))
    info = @vkstruct VkPipelineLayoutCreateInfo(setLayoutCount = 1, pSetLayouts = layouts,
        pushConstantRangeCount = 1, pPushConstantRanges = constants)
    g.gui_layout = GC.@preserve layouts constants @vkout VkPipelineLayout vkCreatePipelineLayout(
        device, Ref(info), C_NULL)
    g.gui_pipeline = _create_gui_pipeline(device, g.render_pass, g.gui_layout)
    return
end

function _create_sampler(device::VkDevice, filter::VkFilter)
    clamp_edge = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE
    info = @vkstruct VkSamplerCreateInfo(magFilter = filter, minFilter = filter,
        mipmapMode = VK_SAMPLER_MIPMAP_MODE_NEAREST, addressModeU = clamp_edge,
        addressModeV = clamp_edge, addressModeW = clamp_edge, maxAnisotropy = 1,
        compareOp = VK_COMPARE_OP_ALWAYS, borderColor = VK_BORDER_COLOR_FLOAT_OPAQUE_WHITE)
    return @vkout VkSampler vkCreateSampler(device, Ref(info), C_NULL)
end

# Destroy everything `g` holds, in the reverse of the order it was made in.
# Destroying a null handle does nothing, so this works however far opening got.
function _release!(g::Graphics)
    device = g.device
    if device != C_NULL
        vkDeviceWaitIdle(device)
        # What the application made for its scene and did not close itself.
        foreach(_destroy, g.buffers)
        foreach(_destroy, g.pipelines)
        empty!(g.buffers)
        empty!(g.pipelines)
        for slot in g.frames
            _destroy(g, slot)
        end
        empty!(g.frames)
        vkDestroyPipeline(device, g.gui_pipeline, C_NULL)
        vkDestroyPipelineLayout(device, g.gui_layout, C_NULL)
        vkDestroyDescriptorPool(device, g.descriptor_pool, C_NULL)     # frees the descriptor set
        vkDestroyDescriptorSetLayout(device, g.descriptor_layout, C_NULL)
        vkDestroySampler(device, g.sampler, C_NULL)
        vkDestroySampler(device, g.image_sampler, C_NULL)
        vkDestroyCommandPool(device, g.command_pool, C_NULL)           # frees the command buffers
        vkDestroyRenderPass(device, g.render_pass, C_NULL)
        vkDestroyDevice(device, C_NULL)
        g.device = C_NULL
    end
    instance = g.instance
    if instance != C_NULL
        g.surface == C_NULL || vkDestroySurfaceKHR(instance, g.surface, C_NULL)
        if g.messenger != C_NULL
            destroy = vkGetInstanceProcAddr(instance, "vkDestroyDebugUtilsMessengerEXT")
            destroy == C_NULL || vkDestroyDebugUtilsMessengerEXT(instance, g.messenger, C_NULL, destroy)
        end
        vkDestroyInstance(instance, C_NULL)
        g.instance = C_NULL
    end
    return nothing
end

# ---------------------------------------------------------------------------
# Render targets.

# Returns a null handle when the window system will not give us this size.
function _create_swapchain(w, width::Int, height::Int, old::VkSwapchainKHR)
    g = w.graphics
    physical_device, surface = g.physical_device, g.surface
    capabilities = @vkout VkSurfaceCapabilitiesKHR vkGetPhysicalDeviceSurfaceCapabilitiesKHR(physical_device, surface)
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
    return @vkout VkSwapchainKHR vkCreateSwapchainKHR(g.device, Ref(info), C_NULL)
end

function _create_semaphore(device::VkDevice)
    info = @vkstruct VkSemaphoreCreateInfo()
    return @vkout VkSemaphore vkCreateSemaphore(device, Ref(info), C_NULL)
end

function _create_fence(device::VkDevice)
    info = @vkstruct VkFenceCreateInfo(flags = VK_FENCE_CREATE_SIGNALED_BIT)
    return @vkout VkFence vkCreateFence(device, Ref(info), C_NULL)
end

# Build a target of exactly `width` x `height`, or return `nothing` when the
# window system will not currently give us that size (the window was resized
# since the frame was laid out, or is minimized).
function _create_target(w, width::Int, height::Int, old::Union{Nothing,Target})
    g = w.graphics
    device = g.device
    offscreen = g.surface == C_NULL
    swapchain = VkSwapchainKHR(C_NULL)
    if !offscreen
        swapchain = _create_swapchain(w, width, height,
                                      old === nothing ? VkSwapchainKHR(C_NULL) : old.swapchain)
        swapchain == C_NULL && return nothing
    end
    target = Target(width, height, swapchain, VkImage[], C_NULL, VkImageView[], C_NULL, C_NULL,
                    C_NULL, VkFramebuffer[], VkSemaphore[], false, false)
    try
        color_memory = VkDeviceMemory(C_NULL)
        if offscreen
            image, color_memory, view = _create_image(g, w.color_format, width, height,
                VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT,
                VK_IMAGE_ASPECT_COLOR_BIT)
            push!(target.color_images, image)
            push!(target.color_views, view)
        else
            append!(target.color_images, @vklist VkImage vkGetSwapchainImagesKHR(device, swapchain))
            for image in target.color_images
                push!(target.color_views, _create_view(g, image, w.color_format, VK_IMAGE_ASPECT_COLOR_BIT))
            end
        end
        depth_image, depth_memory, depth_view = _create_image(g, w.depth_format, width, height,
            VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT, VK_IMAGE_ASPECT_DEPTH_BIT)
        # The fields above are constant; a target that is complete replaces the draft.
        target = Target(width, height, swapchain, target.color_images, color_memory,
                        target.color_views, depth_image, depth_memory, depth_view,
                        target.framebuffers, target.render_finished, false, false)
        for view in target.color_views
            attachments = [view, depth_view]
            info = @vkstruct VkFramebufferCreateInfo(renderPass = w.render_pass,
                attachmentCount = 2, pAttachments = attachments, width = width, height = height, layers = 1)
            push!(target.framebuffers,
                  GC.@preserve attachments @vkout VkFramebuffer vkCreateFramebuffer(device, Ref(info), C_NULL))
            offscreen || push!(target.render_finished, _create_semaphore(device))
        end
        return target
    catch
        _destroy(g, target)
        rethrow()
    end
end

function _destroy(g::Graphics, target::Target)
    device = g.device
    for framebuffer in target.framebuffers
        vkDestroyFramebuffer(device, framebuffer, C_NULL)
    end
    vkDestroyImageView(device, target.depth_view, C_NULL)
    vkDestroyImage(device, target.depth_image, C_NULL)
    vkFreeMemory(device, target.depth_memory, C_NULL)
    for view in target.color_views
        vkDestroyImageView(device, view, C_NULL)
    end
    if target.swapchain == C_NULL       # otherwise the images belong to the swapchain
        for image in target.color_images
            vkDestroyImage(device, image, C_NULL)
        end
    end
    vkFreeMemory(device, target.color_memory, C_NULL)
    for semaphore in target.render_finished
        vkDestroySemaphore(device, semaphore, C_NULL)
    end
    # Not called without one: with no swapchain extension enabled (headless),
    # the function does not exist for this device.
    target.swapchain == C_NULL || vkDestroySwapchainKHR(device, target.swapchain, C_NULL)
    empty!(target.framebuffers); empty!(target.color_views)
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
    @vkcheck vkDeviceWaitIdle(w.device)
    new_target = _create_target(w, width, height, target)
    # The old swapchain had to stay alive until it was handed to its successor.
    target === nothing || _destroy(w.graphics, target)
    w.target = new_target
    return new_target !== nothing
end

# ---------------------------------------------------------------------------
# Texture.

# Create a texture and make it what the shader sees at `binding`: 0 is the
# one-channel atlas, 1 the color images of the frame.
function _create_texture(w, width::Int, height::Int; binding::Int = 0)
    g = w.graphics
    format = binding == 0 ? VK_FORMAT_R8_UNORM : VK_FORMAT_R8G8B8A8_SRGB
    image, memory, view = _create_image(g, format, width, height,
        VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT, VK_IMAGE_ASPECT_COLOR_BIT)
    image_info = Ref(VkDescriptorImageInfo(binding == 0 ? g.sampler : g.image_sampler, view,
                                           VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL))
    GC.@preserve image_info begin
        write = @vkstruct VkWriteDescriptorSet(dstSet = g.descriptor_set, dstBinding = binding,
            descriptorCount = 1, descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
            pImageInfo = image_info)
        vkUpdateDescriptorSets(g.device, 1, Ref(write), 0, C_NULL)
    end
    return Texture(width, height, image, memory, view)
end

function _transition!(cmd::VkCommandBuffer, image::VkImage, from_access, to_access,
                      from_layout::VkImageLayout, to_layout::VkImageLayout, from_stage, to_stage)
    barrier = @vkstruct VkImageMemoryBarrier(srcAccessMask = from_access, dstAccessMask = to_access,
        oldLayout = from_layout, newLayout = to_layout,
        srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED, dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        image = image, subresourceRange = COLOR_RANGE)
    vkCmdPipelineBarrier(cmd, from_stage, to_stage, 0, 0, C_NULL, 0, C_NULL, 1, Ref(barrier))
    return
end

_whole_image(width::Integer, height::Integer) = VkBufferImageCopy(0, 0, 0,
    VkImageSubresourceLayers(VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1),
    VkOffset3D(0, 0, 0), VkExtent3D(width, height, 1))

# Record the copy of `width` x `height` texels from the start of `buffer` into
# the top-left corner of `texture`, leaving it ready to be sampled.
function _record_upload!(cmd::VkCommandBuffer, buffer::HostBuffer, texture::Texture, width::Int, height::Int)
    _transition!(cmd, texture.image, 0, VK_ACCESS_TRANSFER_WRITE_BIT,
        VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
        VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT)
    vkCmdCopyBufferToImage(cmd, buffer.buffer, texture.image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                           1, Ref(_whole_image(width, height)))
    _transition!(cmd, texture.image, VK_ACCESS_TRANSFER_WRITE_BIT, VK_ACCESS_SHADER_READ_BIT,
        VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
        VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT)
    return
end

# The color images of the frame share one texture, in which `_pack_images!`
# has given each a place. Record its upload. The texture only ever grows, and
# what is left in it from earlier frames is never sampled.
function _upload_images!(w, slot::FrameSlot)
    g = w.graphics
    texture = w.image_texture
    isempty(w.frame_images) && texture !== nothing && return
    # The shader is given this texture whether or not a frame draws images, so
    # it must exist, and have been written once, before anything is drawn.
    width, height = isempty(w.frame_images) ? (1, 1) : w.image_canvas
    if texture === nothing
        texture = w.image_texture = _create_texture(w, width, height; binding = 1)
    elseif texture.width < width || texture.height < height
        # Pending frames still draw with the old image and descriptor.
        @vkcheck vkDeviceWaitIdle(g.device)
        # Grow by more than is needed, so that this does not happen often.
        new_width = max(width, texture.width)
        new_height = min(max(nextpow(2, height), texture.height), w.max_texture_size)
        _destroy(g, texture)
        w.image_texture = nothing
        texture = w.image_texture = _create_texture(w, new_width, new_height; binding = 1)
    end
    staging = slot.image_staging
    if staging === nothing || staging.size < 4 * width * height
        staging === nothing || _destroy(g, staging)
        slot.image_staging = nothing
        staging = slot.image_staging = HostBuffer(g, max(4 * width * height, 4096),
                                                  VK_BUFFER_USAGE_TRANSFER_SRC_BIT)
    end
    bytes = w.image_bytes
    destination = Ptr{UInt8}(staging.pointer)
    isempty(w.frame_images) && unsafe_store!(Ptr{UInt32}(staging.pointer), 0)
    GC.@preserve bytes for (image, (x, y)) in zip(w.frame_images, w.image_places)
        for row in 0:image.height - 1
            unsafe_copyto!(destination + 4 * ((y + row) * width + x),
                           pointer(bytes, image.bytes + 4 * row * image.width + 1), 4 * image.width)
        end
    end
    _record_upload!(slot.command_buffer, staging, texture, width, height)
    return
end

# Record the upload of the pending texture pixels into the slot's command buffer.
function _upload_texture!(w, slot::FrameSlot)
    g = w.graphics
    cmd = slot.command_buffer
    width, height = w.texture_size
    pixels = w.texture_pixels
    texture = w.texture
    if texture === nothing || (texture.width, texture.height) != (width, height)
        if texture !== nothing
            # Pending frames still draw with the old image and descriptor.
            @vkcheck vkDeviceWaitIdle(g.device)
            _destroy(g, texture)
            w.texture = nothing
        end
        texture = w.texture = _create_texture(w, width, height)
    end
    # Writing new pixels into the same image needs no waiting: the GPU runs
    # this copy after the frames that were submitted before it.
    staging = slot.staging
    if staging === nothing || staging.size < length(pixels)
        staging === nothing || _destroy(g, staging)
        slot.staging = nothing
        staging = slot.staging = HostBuffer(g, max(length(pixels), 4096), VK_BUFFER_USAGE_TRANSFER_SRC_BIT)
    end
    GC.@preserve pixels unsafe_copyto!(Ptr{UInt8}(staging.pointer), pointer(pixels), length(pixels))
    _record_upload!(cmd, staging, texture, width, height)
    w.texture_dirty = false
    return nothing
end

# ---------------------------------------------------------------------------
# Calls that block.
#
# Waiting for the GPU or for the display's next refresh can take a whole frame
# time. These three calls are marked GC-safe, so that a task on another thread
# that needs to collect garbage does not have to wait for them.

function _wait_fence(w, slot::FrameSlot)
    fence = Ref(slot.fence)
    code = @ccall gc_safe = true libvulkan.vkWaitForFences(w.device::VkDevice, 1::UInt32,
        fence::Ptr{VkFence}, VK_TRUE::VkBool32, typemax(UInt64)::UInt64)::VkResult
    _vk_checked(code, "vkWaitForFences")
    return
end

# Returns (image index, result code); the code may be an error.
function _acquire_next_image(w, target::Target, semaphore::VkSemaphore, timeout_ns::Integer)
    index = Ref{UInt32}(0)
    code = @ccall gc_safe = true libvulkan.vkAcquireNextImageKHR(
        w.device::VkDevice, target.swapchain::VkSwapchainKHR, timeout_ns::UInt64,
        semaphore::VkSemaphore, C_NULL::VkFence, index::Ptr{UInt32})::VkResult
    return Int(index[]), code
end

# Returns the result code, which may be an error.
function _queue_present(w, target::Target, image_index::Int)
    semaphore = Ref(target.render_finished[image_index + 1])
    swapchain = Ref(target.swapchain)
    index = Ref(UInt32(image_index))
    GC.@preserve semaphore swapchain index begin
        info = Ref(@vkstruct VkPresentInfoKHR(waitSemaphoreCount = 1, pWaitSemaphores = semaphore,
            swapchainCount = 1, pSwapchains = swapchain, pImageIndices = index))
        return @ccall gc_safe = true libvulkan.vkQueuePresentKHR(w.queue::VkQueue,
            info::Ptr{VkPresentInfoKHR})::VkResult
    end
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

function _record_gui!(w, slot::FrameSlot)
    isempty(w.batches) && return
    g = w.graphics
    cmd = slot.command_buffer
    width, height = w.size
    vkCmdBindPipeline(cmd, VK_PIPELINE_BIND_POINT_GRAPHICS, g.gui_pipeline)
    vkCmdSetViewport(cmd, 0, 1, Ref(VkViewport(0, 0, width, height, 0, 1)))
    vkCmdBindDescriptorSets(cmd, VK_PIPELINE_BIND_POINT_GRAPHICS, g.gui_layout, 0, 1,
                            Ref(g.descriptor_set), 0, C_NULL)
    vkCmdBindVertexBuffers(cmd, 0, 1, Ref((slot.vertex_buffer::HostBuffer).buffer), Ref(UInt64(0)))
    stages = VK_SHADER_STAGE_VERTEX_BIT | VK_SHADER_STAGE_FRAGMENT_BIT
    current = nothing       # which texture the shader is set up for
    for batch in w.batches
        if batch.image !== current
            current = batch.image
            texture = (current ? w.image_texture : w.texture)::Texture
            constants = Ref((2.0f0 / width, 2.0f0 / height, 1.0f0 / texture.width,
                             1.0f0 / texture.height, Int32(current)))
            vkCmdPushConstants(cmd, g.gui_layout, stages, 0, sizeof(constants), constants)
        end
        x, y, sw, sh = batch.scissor
        vkCmdSetScissor(cmd, 0, 1, Ref(VkRect2D(VkOffset2D(x, y), VkExtent2D(sw, sh))))
        vkCmdDraw(cmd, batch.count, 1, batch.first, 0)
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
    GC.@preserve vertices unsafe_copyto!(Ptr{Vertex}(buffer.pointer), pointer(vertices),
                                         length(vertices))
    return
end

function _create_frame_slots!(g::Graphics)
    device = g.device
    buffers = Vector{VkCommandBuffer}(undef, FRAMES_IN_FLIGHT)
    info = @vkstruct VkCommandBufferAllocateInfo(commandPool = g.command_pool,
        level = VK_COMMAND_BUFFER_LEVEL_PRIMARY, commandBufferCount = FRAMES_IN_FLIGHT)
    @vkcheck vkAllocateCommandBuffers(device, Ref(info), buffers)
    for buffer in buffers
        slot = FrameSlot(buffer, C_NULL, C_NULL, nothing, nothing, nothing)
        push!(g.frames, slot)       # first, so that a failure below still releases it
        slot.fence = _create_fence(device)
        slot.image_available = _create_semaphore(device)
    end
    return
end

function _destroy(g::Graphics, slot::FrameSlot)
    vkDestroyFence(g.device, slot.fence, C_NULL)
    vkDestroySemaphore(g.device, slot.image_available, C_NULL)
    slot.fence = slot.image_available = C_NULL
    slot.vertex_buffer === nothing || _destroy(g, slot.vertex_buffer)
    slot.staging === nothing || _destroy(g, slot.staging)
    slot.image_staging === nothing || _destroy(g, slot.image_staging)
    slot.vertex_buffer = slot.staging = slot.image_staging = nothing
    return nothing   # the command buffer goes with its pool
end

function _begin_commands(cmd::VkCommandBuffer)
    info = @vkstruct VkCommandBufferBeginInfo(flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT)
    @vkcheck vkBeginCommandBuffer(cmd, Ref(info))
    return
end

# Submit the slot's command buffer. With `wait` and `signal`, the commands
# wait for the first semaphore before drawing and signal the second when done.
function _submit(w, slot::FrameSlot, wait::VkSemaphore = VkSemaphore(C_NULL),
                 signal::VkSemaphore = VkSemaphore(C_NULL))
    commands, fences = Ref(slot.command_buffer), Ref(slot.fence)
    waits, signals = Ref(wait), Ref(signal)
    stage = Ref(_flags(VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT))
    @vkcheck vkResetFences(w.device, 1, fences)
    GC.@preserve commands waits signals stage begin
        info = wait == C_NULL ?
            @vkstruct(VkSubmitInfo(commandBufferCount = 1, pCommandBuffers = commands)) :
            @vkstruct(VkSubmitInfo(waitSemaphoreCount = 1, pWaitSemaphores = waits,
                pWaitDstStageMask = stage, commandBufferCount = 1, pCommandBuffers = commands,
                signalSemaphoreCount = 1, pSignalSemaphores = signals))
        @vkcheck vkQueueSubmit(w.queue, 1, Ref(info), slot.fence)
    end
    return
end

function _render_frame!(scene::F, w) where {F}
    slot = w.frames[w.frame_index]
    # Returns at once: every frame is waited for before `done_drawing!`
    # returns. Kept for a frame whose wait was cut short by an error.
    _wait_fence(w, slot)
    _ensure_target!(w) || return false
    target = w.target::Target
    onscreen = target.swapchain != C_NULL
    image_index = 0
    if onscreen
        acquired = _acquire!(w, slot)
        if acquired === nothing && target.stale
            # Out of date: rebuild once and try again.
            _ensure_target!(w) || return false
            target = w.target::Target
            acquired = _acquire!(w, slot)
        end
        acquired === nothing && return false
        image_index = acquired
    end
    cmd = slot.command_buffer
    submitted = false
    try
        _upload_vertices!(w, slot)
        _begin_commands(cmd)
        w.texture_dirty && _upload_texture!(w, slot)
        _upload_images!(w, slot)
        clear_values = [_vk_clear_color(_linear_premultiplied(w.background)), _vk_clear_depth(1.0f0)]
        GC.@preserve clear_values begin
            info = @vkstruct VkRenderPassBeginInfo(renderPass = w.render_pass,
                framebuffer = target.framebuffers[image_index + 1],
                renderArea = VkRect2D(VkOffset2D(0, 0), VkExtent2D(target.width, target.height)),
                clearValueCount = 2, pClearValues = clear_values)
            vkCmdBeginRenderPass(cmd, Ref(info), VK_SUBPASS_CONTENTS_INLINE)
        end
        if scene !== nothing
            # The scene starts out drawing to the whole window.
            vkCmdSetViewport(cmd, 0, 1, Ref(VkViewport(0, 0, target.width, target.height, 0, 1)))
            vkCmdSetScissor(cmd, 0, 1, Ref(VkRect2D(VkOffset2D(0, 0), VkExtent2D(target.width, target.height))))
            scene(cmd)
        end
        _record_gui!(w, slot)
        vkCmdEndRenderPass(cmd)
        @vkcheck vkEndCommandBuffer(cmd)
        if onscreen
            _submit(w, slot, slot.image_available, target.render_finished[image_index + 1])
        else
            _submit(w, slot)
            target.rendered = true
        end
        submitted = true
    finally
        if !submitted
            # The frame was abandoned part-way (most likely the scene callback
            # threw). Put the slot back into a usable state; the swapchain
            # image we acquired is only recovered by rebuilding the swapchain.
            target.stale = true
            _recover_slot!(w, slot, onscreen)
        end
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
    return true
end

# After a frame that was started in `slot` was not submitted: its fence must
# read as signaled again, its command buffer must leave the recording state,
# and a semaphore that an acquire signaled but nothing waited on is unusable.
function _recover_slot!(w, slot::FrameSlot, acquired::Bool)
    device = w.device
    @vkcheck vkDeviceWaitIdle(device)
    if vkGetFenceStatus(device, slot.fence) != VK_SUCCESS
        vkDestroyFence(device, slot.fence, C_NULL)
        slot.fence = C_NULL
        slot.fence = _create_fence(device)
    end
    if acquired
        vkDestroySemaphore(device, slot.image_available, C_NULL)
        slot.image_available = C_NULL
        slot.image_available = _create_semaphore(device)
    end
    vkResetCommandBuffer(slot.command_buffer, 0)
    return
end

_srgb_to_linear(c::Float32) = c <= 0.04045f0 ? c / 12.92f0 : ((c + 0.055f0) / 1.055f0)^2.4f0

function _linear_premultiplied(color::RGBA{Float32})
    a = clamp(color.alpha, 0.0f0, 1.0f0)
    channel(c) = _srgb_to_linear(clamp(c, 0.0f0, 1.0f0)) * a
    return (channel(color.r), channel(color.g), channel(color.b), a)
end

# ---------------------------------------------------------------------------
# Reading back an offscreen frame.

function _read_pixels(w)
    target = w.target
    (target === nothing || !target.rendered) && error(
        "nothing has been drawn yet; call `done_drawing!` before `screenshot`")
    g = w.graphics
    @vkcheck vkDeviceWaitIdle(g.device)   # the frame to read, and every slot, is finished
    slot = w.frames[w.frame_index]
    width, height = target.width, target.height
    readback = HostBuffer(g, 4 * width * height, VK_BUFFER_USAGE_TRANSFER_DST_BIT)
    try
        cmd = slot.command_buffer
        _begin_commands(cmd)
        vkCmdCopyImageToBuffer(cmd, target.color_images[1], VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                               readback.buffer, 1, Ref(_whole_image(width, height)))
        @vkcheck vkEndCommandBuffer(cmd)
        submitted = false
        try
            _submit(w, slot)
            submitted = true
        finally
            submitted || _recover_slot!(w, slot, false)
        end
        _wait_fence(w, slot)
        # The GPU image is row-major RGBA; Julia images are indexed [row, column].
        rows = unsafe_wrap(Array, Ptr{RGBA{N0f8}}(readback.pointer), (width, height))
        return permutedims(rows)
    finally
        _destroy(g, readback)
    end
end
