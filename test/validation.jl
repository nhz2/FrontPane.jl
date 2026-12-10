# The validation layer that comes with FrontPane (src/layers.jl). These windows
# are opened with `validation = true` whatever FRONTPANE_TEST_VALIDATION says.

# A call that is wrong, and that a driver lets pass: a buffer of no size.
function wrong_call(window)
    info = @vkstruct VkBufferCreateInfo(size = 0, usage = VK_BUFFER_USAGE_VERTEX_BUFFER_BIT)
    buffer = Ref(VkBuffer(C_NULL))
    vkCreateBuffer(window, window.device, info, C_NULL, buffer)
    isnull(buffer[]) || vkDestroyBuffer(window, window.device, buffer[], C_NULL)
    return
end

# What is logged while `f` runs: (level, message, what the layer said).
function validation_messages(f)
    logger = Test.TestLogger(min_level = Logging.Warn)
    with_logger(f, logger)
    return [(log.level, log.message, get(log.kwargs, :message, "")) for log in logger.logs]
end

@testset "validation" begin
    @test FrontPane._validation_layer_entry() != C_NULL
    @test FrontPane._validation_layer_problem() == ""
    instances, devices = length(FrontPane.LAYERED_INSTANCES), length(FrontPane.LAYERED_DEVICES)
    window = open_window(; headless = true, software = true, size = (16, 8), validation = true)
    @test length(FrontPane.LAYERED_INSTANCES) == instances + 1
    @test length(FrontPane.LAYERED_DEVICES) == devices + 1

    # A frame that is right is not remarked on.
    @test isempty(validation_messages() do
        begin_drawing!(window)
        rect!(window, 0, 0, 16, 8, WHITE)
        end_drawing!(window)
    end)
    @test close_to(screenshot(window)[1, 1], WHITE)

    # A call that is wrong is, with the rule it breaks.
    messages = validation_messages(() -> wrong_call(window))
    @test length(messages) == 1
    level, message, said = only(messages)
    @test level == Logging.Error && message == "Vulkan validation"
    @test occursin("vkCreateBuffer", said) && occursin("VUID-VkBufferCreateInfo-size-00912", said)

    close(window)
    @test length(FrontPane.LAYERED_INSTANCES) == instances
    @test length(FrontPane.LAYERED_DEVICES) == devices

    # Without it, nothing is.
    window = open_window(; headless = true, software = true, size = (16, 8), validation = false)
    @test isempty(validation_messages(() -> wrong_call(window)))
    @test length(FrontPane.LAYERED_INSTANCES) == instances
    close(window)

    # The scoped value is the default of the keyword, and the keyword wins.
    @with FrontPane.VALIDATION => true begin
        window = open_window(; headless = true, software = true, size = (16, 8))
        @test length(FrontPane.LAYERED_INSTANCES) == instances + 1
        @test length(validation_messages(() -> wrong_call(window))) == 1
        close(window)
        window = open_window(; headless = true, software = true, size = (16, 8), validation = false)
        @test length(FrontPane.LAYERED_INSTANCES) == instances
        close(window)
    end
end

@testset "validation: the layer's own extensions" begin
    # The layer implements a few extensions itself. They can be enabled, and
    # the driver under the layer, which does not know them, is not asked to.
    # Which ones there are depends on the version of the layer, but every
    # version has VK_EXT_debug_utils, which FrontPane hears the layer through.
    @test "VK_EXT_debug_utils" in FrontPane.VALIDATION_LAYER_EXTENSIONS
    below = FrontPane._instance_extension_names(FrontPane.VulkanFunctions(FrontPane._lavapipe_entry()))
    own = setdiff(FrontPane.VALIDATION_LAYER_EXTENSIONS, below)
    @test !isempty(own)
    # One that the driver has too is passed on to it.
    @test FrontPane._kept_from_below(["VK_EXT_layer_settings", "VK_EXT_debug_utils"],
                                     ["VK_EXT_debug_utils", "VK_KHR_surface"]) == ["VK_EXT_layer_settings"]
    offered = Set{String}()
    window = open_window(; headless = true, software = true, size = (16, 8), validation = true,
        instance_extensions = own,
        configure_device = function (vk, physical_device)
            union!(offered, FrontPane.device_extension_names(vk, physical_device))
            return (; extensions = ["VK_EXT_validation_cache"])
        end)
    @test !("VK_EXT_validation_cache" in offered)       # not the driver's
    @test FrontPane._vk_function_or_null(window, :vkCreateValidationCacheEXT) != C_NULL
    @test isempty(validation_messages() do
        begin_drawing!(window)
        end_drawing!(window)
    end)
    close(window)
end

# The layer checks a call against what the device can do, and the software
# renderer can do nearly everything with every format. Under the layer is a
# device that has no more than the window has (src/layers.jl), so that a use
# of a format that not every GPU has is reported here too.
const COMBINED_COMPUTE = compile_glsl("""
    #version 450
    layout(local_size_x = 1) in;
    layout(set = 1, binding = 0, std430) buffer Result { vec4 texel; } result;
    layout(set = 1, binding = 1) uniform sampler2D picture;

    void main() {
        result.texel = textureLod(picture, vec2(0.5), 0.0);
    }
    """, :comp)
const INDEXED_COMPUTE = compile_glsl("""
    #version 450
    #extension GL_EXT_nonuniform_qualifier : require
    #extension GL_EXT_buffer_reference : require
    layout(local_size_x = 1) in;
    layout(set = 0, binding = 0) uniform texture2D images[];
    layout(set = 0, binding = 1) uniform sampler samplers[];
    layout(buffer_reference, std430) buffer Result { vec4 texel; };
    layout(push_constant) uniform Constants { Result result; uint picture; uint how; } constants;

    void main() {
        constants.result.texel = textureLod(sampler2D(images[constants.picture], samplers[constants.how]), vec2(0.5), 0.0);
    }
    """, :comp)

@testset "validation: no more formats than every window has" begin
    mixed, sampled = VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT, VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT
    blended = VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT
    features(window, format) = (FrontPane.@vkout VkFormatProperties vkGetPhysicalDeviceFormatProperties(
        window, window.physical_device, format))
    features3(window, format) = begin
        properties = @vkstruct VkFormatProperties2(pNext = VkFormatProperties3())
        vkGetPhysicalDeviceFormatProperties2(window, window.physical_device, format, properties)
        properties[VkFormatProperties3]
    end
    images(window, format, usage; tiling = VK_IMAGE_TILING_OPTIMAL) = vkGetPhysicalDeviceImageFormatProperties(
        window, window.physical_device, format, VK_IMAGE_TYPE_2D, tiling, usage, 0, Ref{VkImageFormatProperties}())
    images2(window, format, usage) = vkGetPhysicalDeviceImageFormatProperties2(window, window.physical_device,
        @vkstruct(VkPhysicalDeviceImageFormatInfo2(format = format, type = VK_IMAGE_TYPE_2D,
            tiling = VK_IMAGE_TILING_OPTIMAL, usage = usage)), @vkstruct(VkImageFormatProperties2()))

    # While the window opens, the device is seen as it is: by `configure_device`, to choose by.
    seen = Ref{UInt32}(0)
    window = open_window(; headless = true, software = true, size = (16, 8), validation = true,
        configure_device = (vk, physical_device) -> begin
            seen[] = (FrontPane.@vkout VkFormatProperties vkGetPhysicalDeviceFormatProperties(
                vk, physical_device, VK_FORMAT_R32_SFLOAT)).optimalTilingFeatures
            nothing
        end)
    @test seen[] & mixed != 0 && seen[] & blended != 0
    device, g = window.device, window.graphics

    # Afterwards the layer, and whoever asks through it, is told what the window has.
    # Single floats are neither mixed nor blended into, which the device at hand can do.
    floats = features(window, VK_FORMAT_R32_SFLOAT)
    @test floats.optimalTilingFeatures & (mixed | blended) == 0
    @test floats.optimalTilingFeatures & FrontPane.FORMAT_LOOKUP == FrontPane.FORMAT_LOOKUP
    @test floats.bufferFeatures != 0                                    # buffers of it: as the driver says
    @test floats.linearTilingFeatures & FrontPane._governed_format_uses() == 0
    @test features3(window, VK_FORMAT_R32_SFLOAT).optimalTilingFeatures & (mixed | blended) == 0
    @test features3(window, VK_FORMAT_D32_SFLOAT).optimalTilingFeatures & (mixed | sampled) == sampled
    @test features(window, VK_FORMAT_R16_SFLOAT).optimalTilingFeatures & (mixed | blended) == mixed | blended
    @test features(window, VK_FORMAT_D32_SFLOAT).optimalTilingFeatures & (mixed | sampled) == sampled
    @test features(window, VK_FORMAT_R16_UNORM).optimalTilingFeatures & FrontPane._governed_format_uses() ==
          FrontPane.FORMAT_LOOKUP | FrontPane.FORMAT_DRAW | FrontPane.FORMAT_BLEND     # not mixed, no storage
    @test features(window, VK_FORMAT_R16_SNORM).optimalTilingFeatures & FrontPane._governed_format_uses() == 0
    # Comparing depths is among the features that Vulkan 1.3 added, which are left alone.
    @test features3(window, VK_FORMAT_D32_SFLOAT).optimalTilingFeatures &
          VK_FORMAT_FEATURE_2_SAMPLED_IMAGE_DEPTH_COMPARISON_BIT != 0
    @test images(window, VK_FORMAT_R16_SFLOAT, VK_IMAGE_USAGE_SAMPLED_BIT) == VK_SUCCESS
    @test images(window, VK_FORMAT_R16_UNORM, VK_IMAGE_USAGE_SAMPLED_BIT) == VK_SUCCESS
    @test images(window, VK_FORMAT_R16_UNORM, VK_IMAGE_USAGE_STORAGE_BIT) == VK_ERROR_FORMAT_NOT_SUPPORTED
    @test images(window, VK_FORMAT_R16_SNORM, VK_IMAGE_USAGE_SAMPLED_BIT) == VK_ERROR_FORMAT_NOT_SUPPORTED
    @test images2(window, VK_FORMAT_R16_SNORM, VK_IMAGE_USAGE_SAMPLED_BIT) == VK_ERROR_FORMAT_NOT_SUPPORTED
    @test images2(window, VK_FORMAT_R32_SFLOAT, VK_IMAGE_USAGE_STORAGE_BIT) == VK_SUCCESS
    @test images(window, VK_FORMAT_R16_SFLOAT, VK_IMAGE_USAGE_STORAGE_BIT) == VK_ERROR_FORMAT_NOT_SUPPORTED
    # Nothing is promised of images with linear tiling but that they can be copied.
    @test images(window, VK_FORMAT_R8G8B8A8_UNORM, VK_IMAGE_USAGE_SAMPLED_BIT; tiling = VK_IMAGE_TILING_LINEAR) ==
          VK_ERROR_FORMAT_NOT_SUPPORTED
    @test images(window, VK_FORMAT_R8G8B8A8_UNORM, VK_IMAGE_USAGE_TRANSFER_DST_BIT; tiling = VK_IMAGE_TILING_LINEAR) ==
          VK_SUCCESS

    # An image made with Vulkan, of a format the window does not have.
    messages = validation_messages() do
        image = Ref(VkImage(C_NULL))
        vkCreateImage(window, device, @vkstruct(VkImageCreateInfo(imageType = VK_IMAGE_TYPE_2D,
            format = VK_FORMAT_R16_SNORM, extent = VkExtent3D(4, 4, 1), mipLevels = 1, arrayLayers = 1,
            samples = VK_SAMPLE_COUNT_1_BIT, tiling = VK_IMAGE_TILING_OPTIMAL, usage = VK_IMAGE_USAGE_SAMPLED_BIT,
            initialLayout = VK_IMAGE_LAYOUT_UNDEFINED)), C_NULL, image)
        isnull(image[]) || vkDestroyImage(window, device, image[], C_NULL)
    end
    @test length(messages) == 1 && occursin("VK_FORMAT_R16_SNORM", messages[1][3])

    # A pipeline made with Vulkan that draws to a format the window does not
    # draw to: FrontPane's own refuses. Half floats are drawn to and blended into; single floats are
    # drawn to, and blending into them is reported.
    vertex, fragment = FrontPane._load_shader(g, device, PICTURE_VERTEX), FrontPane._load_shader(g, device, PICTURE_FRAGMENT)
    pipeline(format; blend = true) = FrontPane._create_scene_pipeline(g, device, g.pipeline_layout, vertex, fragment,
        false, blend, format, VK_FORMAT_UNDEFINED, VK_SAMPLE_COUNT_1_BIT)
    @test isempty(validation_messages(
        () -> vkDestroyPipeline(window, device, pipeline(VK_FORMAT_R16G16B16A16_SFLOAT), C_NULL)))
    @test isempty(validation_messages(
        () -> vkDestroyPipeline(window, device, pipeline(VK_FORMAT_R32G32B32A32_SFLOAT; blend = false), C_NULL)))
    messages = validation_messages(
        () -> vkDestroyPipeline(window, device, pipeline(VK_FORMAT_R32G32B32A32_SFLOAT), C_NULL))
    @test length(messages) == 1 && occursin("COLOR_ATTACHMENT_BLEND", messages[1][3])
    messages = validation_messages(
        () -> vkDestroyPipeline(window, device, pipeline(VK_FORMAT_B10G11R11_UFLOAT_PACK32), C_NULL))
    @test length(messages) == 2         # not drawn to, and so not blended into
    @test any(m -> occursin("VK_FORMAT_B10G11R11_UFLOAT_PACK32", m[3]), messages)
    @test any(m -> occursin("COLOR_ATTACHMENT_BLEND", m[3]), messages)
    vkDestroyShaderModule(window, device, vertex, C_NULL)
    vkDestroyShaderModule(window, device, fragment, C_NULL)

    # A shader that looks a texture up with a sampler that mixes, in a set of its own.
    compute(code, layout) = begin
        shader = @vkout VkShaderModule vkCreateShaderModule(window, device,
            @vkstruct(VkShaderModuleCreateInfo(codeSize = sizeof(code), pCode = code)), C_NULL)
        made = @vkout VkPipeline vkCreateComputePipelines(window, device, VkPipelineCache(C_NULL), 1,
            @vkstruct(VkComputePipelineCreateInfo(layout = layout, stage = VkPipelineShaderStageCreateInfo(
                stage = VK_SHADER_STAGE_COMPUTE_BIT, _module = shader, pName = "main"))), C_NULL)
        vkDestroyShaderModule(window, device, shader, C_NULL)
        made
    end
    set_layout = @vkout VkDescriptorSetLayout vkCreateDescriptorSetLayout(window, device,
        @vkstruct(VkDescriptorSetLayoutCreateInfo(pBindings = (
            VkDescriptorSetLayoutBinding(binding = 0, descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
                                         descriptorCount = 1, stageFlags = VK_SHADER_STAGE_COMPUTE_BIT),
            VkDescriptorSetLayoutBinding(binding = 1, descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
                                         descriptorCount = 1, stageFlags = VK_SHADER_STAGE_COMPUTE_BIT)))), C_NULL)
    layout = @vkout VkPipelineLayout vkCreatePipelineLayout(window, device,
        @vkstruct(VkPipelineLayoutCreateInfo(pSetLayouts = (FrontPane.texture_set_layout(window), set_layout),
            pPushConstantRanges = VkPushConstantRange(VK_SHADER_STAGE_ALL, 0, 128))), C_NULL)
    pool = @vkout VkDescriptorPool vkCreateDescriptorPool(window, device,
        @vkstruct(VkDescriptorPoolCreateInfo(maxSets = 1, pPoolSizes = (
            VkDescriptorPoolSize(VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1),
            VkDescriptorPoolSize(VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 1)))), C_NULL)
    set = @vkout VkDescriptorSet vkAllocateDescriptorSets(window, device,
        @vkstruct(VkDescriptorSetAllocateInfo(descriptorPool = pool, pSetLayouts = set_layout)))
    combined = compute(COMBINED_COMPUTE, layout)
    indexed = compute(INDEXED_COMPUTE, FrontPane.pipeline_layout(window))
    result = GPUBuffer(window, 16)
    # Half floats are mixed in every window, and so are their mipmaps made; single floats and depths are not.
    halves = Ref{GPUTexture}()
    @test isempty(validation_messages(() -> halves[] = GPUTexture(window, Float16[1 1; 1 1]; mipmaps = true)))
    @test halves[].levels == 2
    singles = GPUTexture(window, Float32[1 1; 1 1])
    depths = GPUTexture(window, 2, 2; format = window.depth_format)
    in_a_set(texture, sampler) = validation_messages() do
        vkUpdateDescriptorSets(window, device, 2, [
            @vkstruct(VkWriteDescriptorSet(dstSet = set, dstBinding = 0,
                descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
                pBufferInfo = VkDescriptorBufferInfo(result.handle, 0, VK_WHOLE_SIZE))),
            @vkstruct(VkWriteDescriptorSet(dstSet = set, dstBinding = 1,
                descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
                pImageInfo = VkDescriptorImageInfo(g.samplers[sampler + 1], texture.view,
                                                   VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)))], 0, C_NULL)
        begin_drawing!(window)
        commands = begin_commands!(window)
        cmd = commands.command_buffer
        vkCmdBindPipeline(commands, cmd, VK_PIPELINE_BIND_POINT_COMPUTE, combined)
        vkCmdBindDescriptorSets(commands, cmd, VK_PIPELINE_BIND_POINT_COMPUTE, layout, 1, 1, Ref(set), 0, C_NULL)
        vkCmdDispatch(commands, cmd, 1, 1, 1)
        begin_pass!(commands)
        submit_commands!(commands)
    end
    @test isempty(in_a_set(halves[], SAMPLER_LINEAR))
    @test isempty(in_a_set(singles, SAMPLER_NEAREST))
    messages = in_a_set(singles, SAMPLER_LINEAR)
    @test length(messages) == 1 && occursin("VK_FORMAT_R32_SFLOAT", messages[1][3])
    @test isempty(in_a_set(depths, SAMPLER_NEAREST))
    messages = in_a_set(depths, SAMPLER_LINEAR)
    @test length(messages) == 1 && occursin("VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT", messages[1][3])
    @test occursin("VK_FORMAT_D32_SFLOAT", messages[1][3])

    # Through the window's arrays of textures and samplers, what is right is
    # not reported either. What is wrong may not be: the layer, without its
    # checks on the GPU, does not follow which sampler a shader pairs with which
    # texture there, so a depth texture mixed that way goes unremarked. That is
    # the layer's to learn, not FrontPane's, and is not tested here.
    in_the_arrays(texture, sampler) = validation_messages() do
        begin_drawing!(window)
        commands = begin_commands!(window)
        cmd = commands.command_buffer
        vkCmdBindPipeline(commands, cmd, VK_PIPELINE_BIND_POINT_COMPUTE, indexed)
        vkCmdPushConstants(commands, cmd, FrontPane.pipeline_layout(window), VK_SHADER_STAGE_ALL, 0, 16,
                           Ref((result.address, texture.index, UInt32(sampler))))
        vkCmdDispatch(commands, cmd, 1, 1, 1)
        begin_pass!(commands)
        submit_commands!(commands)
    end
    @test isempty(in_the_arrays(depths, SAMPLER_NEAREST))
    vkDestroyPipeline(window, device, combined, C_NULL)
    vkDestroyPipeline(window, device, indexed, C_NULL)
    vkDestroyPipelineLayout(window, device, layout, C_NULL)
    vkDestroyDescriptorPool(window, device, pool, C_NULL)
    vkDestroyDescriptorSetLayout(window, device, set_layout, C_NULL)
    close(window)

    # A window opened for more: the layer is told that too.
    window = open_window(; headless = true, software = true, size = (16, 8), validation = true,
                         device_formats = (VK_FORMAT_D32_SFLOAT => mixed, VK_FORMAT_R16_SNORM => sampled,
                                           VK_FORMAT_R32G32B32A32_SFLOAT => mixed | blended))
    @test features(window, VK_FORMAT_D32_SFLOAT).optimalTilingFeatures & (mixed | sampled) == mixed | sampled
    @test features(window, VK_FORMAT_R16_SNORM).optimalTilingFeatures & (mixed | sampled) == sampled
    @test images(window, VK_FORMAT_R16_SNORM, VK_IMAGE_USAGE_SAMPLED_BIT) == VK_SUCCESS
    @test isempty(validation_messages() do
        texture = GPUTexture(window, 2, 2; format = window.depth_format)
        target = GPUTexture(window, 2, 2; format = VK_FORMAT_R32G32B32A32_SFLOAT)
        begin_drawing!(window)
        draw_texture!(window, texture, PixelRect(0, 0, 16, 8))      # depths, with a sampler that mixes
        commands = begin_commands!(window)
        begin_pass!(commands, target)
        draw_gui!(commands; color_format = target.format, depth_format = VK_FORMAT_UNDEFINED)     # blended
        end_pass!(commands)
        begin_pass!(commands)
        draw_gui!(commands)
        submit_commands!(commands)
    end)
    close(window)

    # Without the layer, nothing stands in for the device.
    window = open_window(; headless = true, software = true, size = (16, 8), validation = false)
    @test features(window, VK_FORMAT_D32_SFLOAT).optimalTilingFeatures & mixed != 0
    close(window)
end

@testset "validation: what takes a pointer to a dispatchable object" begin
    # The layer knows an instance or device by the first word of an instance,
    # a physical device, a device, a queue and a command buffer, which the
    # bottom fills in for every function that hands one out (src/layers.jl).
    # These are the functions of the registry that take a pointer to one. The
    # first six hand objects out and are the bottom's, with
    # `vkEnumeratePhysicalDeviceGroups`, which hands them out in a structure;
    # the last two are given them. One that is new here has to be looked at.
    dispatchable = (VkInstance, VkPhysicalDevice, VkDevice, VkQueue, VkCommandBuffer)
    found = [String(c.name) for c in FrontPane.LibVulkan.COMMANDS
             if any(type -> any(handle -> type === Ptr{handle}, dispatchable), c.types)]
    @test sort(found) == sort(["vkCreateInstance", "vkEnumeratePhysicalDevices", "vkCreateDevice",
                               "vkGetDeviceQueue", "vkGetDeviceQueue2", "vkAllocateCommandBuffers",
                               "vkFreeCommandBuffers", "vkCmdExecuteCommands"])
end
