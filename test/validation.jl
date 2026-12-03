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
    @test "VK_EXT_layer_settings" in FrontPane.VALIDATION_LAYER_EXTENSIONS
    @test "VK_EXT_debug_utils" in FrontPane.VALIDATION_LAYER_EXTENSIONS
    # One that the driver has too is passed on to it.
    @test FrontPane._kept_from_below(["VK_EXT_layer_settings", "VK_EXT_debug_utils"],
                                     ["VK_EXT_debug_utils", "VK_KHR_surface"]) == ["VK_EXT_layer_settings"]
    offered = Set{String}()
    window = open_window(; headless = true, software = true, size = (16, 8), validation = true,
        instance_extensions = ["VK_EXT_layer_settings"],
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
