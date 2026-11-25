# Vulkan structures laid out by `@vkstruct`: handles, chains, counts, links,
# reading what Vulkan wrote, and that none of it costs type stability.

@testset "handles" begin
    @test isnull(VkBuffer(C_NULL))
    @test !isnull(VkBuffer(Ptr{Cvoid}(UInt(0x10))))
    @test VkBuffer(C_NULL) == VkBuffer(C_NULL)
    @test VkBuffer(C_NULL) != VkImage(C_NULL)                   # different kinds of handle
    @test_throws MethodError convert(VkFence, C_NULL)           # a null handle is written VkFence(C_NULL)
    @test_throws MethodError isnull(C_NULL)
    @test sizeof(VkBuffer) == sizeof(Ptr{Cvoid})
    @test isbitstype(VkCommandBuffer)
    # What the window system is asked for carries handles of these types; the
    # request that stops it, made at exit, has none.
    stop = OpenWindows.Request(:stop)
    @test isnull(stop.instance) && isnull(stop.surface)
    @test sprint(show, VkBuffer(Ptr{Cvoid}(UInt(0x10)))) == "VkBuffer(Ptr{Nothing}(0x0000000000000010))"
end

@testset "enumerations and flags are integers" begin
    @test VkFormat === UInt32 && VK_FORMAT_R8G8B8A8_SRGB === UInt32(43)
    @test VkResult === Int32 && VK_ERROR_DEVICE_LOST === Int32(-4)
    @test VkBufferUsageFlags === UInt32 && VkAccessFlags2 === UInt64
    @test VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT === UInt32(3)
    @test VK_ACCESS_2_SHADER_READ_BIT === UInt64(0x20)
    @test (@vkstruct VkImageViewCreateInfo(format = 43)).format === VK_FORMAT_R8G8B8A8_SRGB
end

@testset "VkBool32" begin
    @test isprimitivetype(VkBool32) && sizeof(VkBool32) == 4 && !(VkBool32 <: Integer)
    @test VkBool32(true) === VK_TRUE && VkBool32(false) === VK_FALSE
    @test Bool(VK_TRUE) && !Bool(VK_FALSE)
    @test sprint(show, VK_TRUE) == "VK_TRUE" && sprint(show, VK_FALSE) == "VK_FALSE"
    @test VK_TRUE != VK_FALSE
    @test convert(VkBool32, true) === VK_TRUE && convert(Bool, VK_FALSE) === false
    @test VkPhysicalDeviceFeatures(ntuple(_ -> false, fieldcount(VkPhysicalDeviceFeatures))...).robustBufferAccess === VK_FALSE
    @test_throws MethodError convert(VkBool32, 1)
    @test_throws MethodError convert(UInt32, VK_TRUE)        # not taken where an integer is
    @test VK_TRUE == 1 && 1 == VK_TRUE && VK_TRUE == true && VK_FALSE == 0 && VK_TRUE != 0
    @test isequal(VK_TRUE, 1) && hash(VK_TRUE) == hash(1) == hash(true)
    depth = @vkstruct VkPipelineDepthStencilStateCreateInfo(depthTestEnable = true)
    @test depth.depthTestEnable === VK_TRUE && depth.depthWriteEnable === VK_FALSE
    @test_throws MethodError @vkstruct VkPipelineDepthStencilStateCreateInfo(depthTestEnable = 1)
    @test VkPhysicalDeviceFeatures(ntuple(_ -> VK_FALSE, fieldcount(VkPhysicalDeviceFeatures))...).samplerAnisotropy === VK_FALSE
    # Features found by name, as the renderer does for its baseline.
    features = @vkstruct VkPhysicalDeviceFeatures2(pNext = VkPhysicalDeviceVulkan12Features())
    link = features[VkPhysicalDeviceVulkan12Features]
    OpenWindows._vk_set_bool!(link, :bufferDeviceAddress, true)
    @test OpenWindows._vk_bool(link, :bufferDeviceAddress) && link.bufferDeviceAddress === VK_TRUE
    @test_throws ArgumentError OpenWindows._vk_set_bool!(link, :sType, true)
end

@testset "layouts" begin
    L = OpenWindows.LibVulkan
    # Sizes from the C header, on 64-bit systems.
    @test L.layout(VkBufferCreateInfo) == (56, 8)
    @test L.layout(VkImageMemoryBarrier) == (72, 8)
    @test L.layout(VkGraphicsPipelineCreateInfo) == (144, 8)
    @test L.layout(VkWriteDescriptorSet) == (64, 8)
    @test L.layout(VkDeviceOrHostAddressConstKHR) == (8, 8)
    @test VkPhysicalDeviceVulkan12Features <: VkStructure && isabstracttype(VkPhysicalDeviceVulkan12Features)
    @test !(VkExtent2D <: VkStructure) && isbitstype(VkExtent2D)
    @test VkDeviceCreateInfo in L.extends(VkPhysicalDeviceVulkan12Features)
    m = L.members(VkBufferCreateInfo)
    @test map(x -> x.name, m)[1:3] == (:sType, :pNext, :flags)
    families = m[findfirst(x -> x.name === :pQueueFamilyIndices, m)]
    @test families.pointers == 1 && families.type === UInt32 && families.count === :queueFamilyIndexCount
    code = L.members(VkShaderModuleCreateInfo)[end]
    @test code.name === :pCode && code.count === :codeSize && code.count_in_bytes
    @test_throws ArgumentError VkBufferCreateInfo(size = 1)    # not a Julia value
end

@testset "building and reading a chain" begin
    info = @vkstruct VkInstanceCreateInfo(ppEnabledExtensionNames = ["VK_KHR_surface", "VK_EXT_debug_utils"],
        pApplicationInfo = VkApplicationInfo(pApplicationName = "app", apiVersion = 7))
    @test info isa VkChain{VkInstanceCreateInfo}
    @test info.sType == VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO
    @test info.enabledExtensionCount == 2                       # filled in from the array
    @test info.ppEnabledExtensionNames == ["VK_KHR_surface", "VK_EXT_debug_utils"]
    @test info.ppEnabledLayerNames === nothing && info.enabledLayerCount == 0
    @test info.pApplicationInfo isa VkView{VkApplicationInfo}
    @test info.pApplicationInfo.pApplicationName == "app"
    @test info.pApplicationInfo.apiVersion == 7
    @test info.pApplicationInfo.sType == VK_STRUCTURE_TYPE_APPLICATION_INFO
    @test occursin("ppEnabledExtensionNames = [\"VK_KHR_surface\"", sprint(show, info))

    # Arrays of plain values, from vectors, tuples, `Ref`s or one value.
    buffer = @vkstruct VkBufferCreateInfo(size = 64, pQueueFamilyIndices = (0, 2))
    @test buffer.pQueueFamilyIndices == UInt32[0, 2] && buffer.queueFamilyIndexCount == 2
    @test (@vkstruct VkBufferCreateInfo(pQueueFamilyIndices = Ref(UInt32(3)))).pQueueFamilyIndices == [3]
    @test (@vkstruct VkBufferCreateInfo(pQueueFamilyIndices = 5)).pQueueFamilyIndices == [5]
    # Any array, copied element by element where its layout is not known.
    @test (@vkstruct VkBufferCreateInfo(pQueueFamilyIndices = 0:2)).pQueueFamilyIndices == [0, 1, 2]
    @test (@vkstruct VkSpecializationInfo(pData = UInt8(1):UInt8(3))).pData == [1, 2, 3]
    # A count that is given must agree; one given with no array stays.
    @test_throws ArgumentError @vkstruct VkBufferCreateInfo(queueFamilyIndexCount = 3, pQueueFamilyIndices = [0])
    @test (@vkstruct VkDescriptorSetLayoutBinding(descriptorCount = 4)).descriptorCount == 4
    # Arrays that share a count have the same length.
    @test_throws ArgumentError @vkstruct VkSubmitInfo(pWaitSemaphores = [VkSemaphore(C_NULL)],
                                                     pWaitDstStageMask = UInt32[1, 2])
    submit = @vkstruct VkSubmitInfo(pWaitSemaphores = VkSemaphore(C_NULL), pWaitDstStageMask = UInt32(1))
    @test submit.waitSemaphoreCount == 1
    # One that the registry requires with another is needed with it.
    @test_throws ArgumentError @vkstruct VkSubmitInfo(pWaitSemaphores = VkSemaphore(C_NULL))
    # An address for an array, with no count, is most likely Julia's memory.
    @test_throws ArgumentError @vkstruct VkBufferCreateInfo(pQueueFamilyIndices = Ptr{UInt32}(UInt(0x10)))
    @test (@vkstruct VkBufferCreateInfo(queueFamilyIndexCount = 1,
                                        pQueueFamilyIndices = Ptr{UInt32}(UInt(0x10)))).queueFamilyIndexCount == 1
    # A count in bytes of words.
    words = UInt32[0x07230203, 0, 0]
    shader = @vkstruct VkShaderModuleCreateInfo(pCode = words)
    @test shader.codeSize == 12 && shader.pCode == words

    # Fields that are not pointers can be changed; counts and pointers cannot.
    buffer.size = 128
    @test buffer.size == 128
    @test_throws ArgumentError (buffer.queueFamilyIndexCount = 9)
    @test_throws ArgumentError (buffer.pQueueFamilyIndices = [1])
    # `void*` that Vulkan keeps or writes takes only C's addresses.
    @test_throws ArgumentError @vkstruct VkDebugUtilsMessengerCreateInfoEXT(pUserData = [1, 2])
    @test (@vkstruct VkDebugUtilsMessengerCreateInfoEXT(pUserData = Ptr{Cvoid}(UInt(0x20)))).pUserData ==
          Ptr{Cvoid}(UInt(0x20))
    # Strings with a NUL in them cannot be C strings.
    @test_throws ArgumentError @vkstruct VkApplicationInfo(pApplicationName = "a\0b")
end

@testset "structures in structures" begin
    # In place, as a chain built before, and in vectors of them.
    stage = @vkstruct VkPipelineShaderStageCreateInfo(stage = VK_SHADER_STAGE_VERTEX_BIT, pName = "main")
    info = @vkstruct VkGraphicsPipelineCreateInfo(
        pStages = (stage, VkPipelineShaderStageCreateInfo(stage = VK_SHADER_STAGE_FRAGMENT_BIT, pName = "frag")),
        pVertexInputState = VkPipelineVertexInputStateCreateInfo(
            pVertexAttributeDescriptions = [VkVertexInputAttributeDescription(0, 0, VK_FORMAT_R32_SFLOAT, 0),
                                            VkVertexInputAttributeDescription(1, 0, VK_FORMAT_R32_SFLOAT, 4)]),
        pColorBlendState = VkPipelineColorBlendStateCreateInfo(
            pAttachments = VkPipelineColorBlendAttachmentState(blendEnable = true, colorWriteMask = 0xf)),
        basePipelineIndex = -1)
    @test info.stageCount == 2
    stages = info.pStages
    @test length(stages) == 2 && stages[1].pName == "main" && stages[2].pName == "frag"
    @test stages[2].stage == VK_SHADER_STAGE_FRAGMENT_BIT
    @test info.pVertexInputState.vertexAttributeDescriptionCount == 2
    @test info.pVertexInputState.pVertexAttributeDescriptions[2].offset == 4
    attachment = info.pColorBlendState.pAttachments[1]
    @test attachment isa VkPipelineColorBlendAttachmentState && attachment.blendEnable === VK_TRUE
    @test info.basePipelineIndex == -1
    # A vector of chains built apart, whatever each holds, is of one type.
    writes = [@vkstruct(VkWriteDescriptorSet(descriptorType = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER,
                  pBufferInfo = VkDescriptorBufferInfo(VkBuffer(C_NULL), 0, 64))),
              @vkstruct(VkWriteDescriptorSet(descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
                  pImageInfo = [VkDescriptorImageInfo(VkSampler(C_NULL), VkImageView(C_NULL),
                                                      VK_IMAGE_LAYOUT_GENERAL)] ))]
    @test writes isa Vector{VkChain{VkWriteDescriptorSet}}
    # Passed to a function as an array, as `vkUpdateDescriptorSets` takes them.
    @test with_pointer(p -> unsafe_load(Ptr{UInt32}(p)), Ptr{VkWriteDescriptorSet}, writes) ==
          UInt32(VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET)
    joined = VkChain{VkWriteDescriptorSet}(writes)
    @test length(joined) == 2 && joined[1].pBufferInfo[1].range == 64 && joined[2].descriptorCount == 1
    # A union, by one of its members.
    triangles = @vkstruct VkAccelerationStructureGeometryTrianglesDataKHR(
        vertexData = VkDeviceOrHostAddressConstKHR(deviceAddress = 0x1234), maxVertex = 3)
    @test triangles.vertexData.deviceAddress == 0x1234 && triangles.maxVertex == 3
end

@testset "pNext" begin
    features = @vkstruct VkPhysicalDeviceFeatures2(pNext = (
        VkPhysicalDeviceVulkan12Features(bufferDeviceAddress = true), VkPhysicalDeviceVulkan13Features()))
    @test features[VkPhysicalDeviceVulkan12Features].bufferDeviceAddress === VK_TRUE
    @test features[VkPhysicalDeviceVulkan13Features].synchronization2 === VK_FALSE
    @test_throws KeyError features[VkPhysicalDeviceVulkan11Features]
    @test_throws ArgumentError features.pNext                  # read through `features[...]`
    features[VkPhysicalDeviceVulkan13Features].synchronization2 = true
    @test features[VkPhysicalDeviceVulkan13Features].synchronization2 === VK_TRUE
    # A link built apart, and one chained to it: the order is kept.
    link = @vkstruct VkPhysicalDeviceVulkan11Features(multiview = true)
    more = @vkstruct VkPhysicalDeviceFeatures2(pNext = (link, VkPhysicalDeviceVulkan12Features()))
    @test more[VkPhysicalDeviceVulkan11Features].multiview === VK_TRUE
    @test more[VkPhysicalDeviceVulkan12Features] isa VkView{VkPhysicalDeviceVulkan12Features}
    # A structure that does not extend the head: when the macro expands, or
    # when the chain is built for one made apart.
    @test_throws Exception macroexpand(@__MODULE__,
        :(@vkstruct VkPhysicalDeviceFeatures2(pNext = VkPhysicalDeviceVulkan12Properties())))
    @test_throws ArgumentError @vkstruct VkDeviceCreateInfo(pNext = @vkstruct(VkPhysicalDeviceVulkan12Properties()))
    # Other mistakes the macro finds.
    @test_throws Exception macroexpand(@__MODULE__, :(@vkstruct VkBufferCreateInfo(sizee = 1)))
    @test_throws Exception macroexpand(@__MODULE__,
        :(@vkstruct VkBufferCreateInfo(sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO)))
end

@testset "plain structures" begin
    @test (@vkstruct VkExtent2D(width = 3)) === VkExtent2D(3, 0)
    @test (@vkstruct VkPhysicalDeviceFeatures(samplerAnisotropy = true)).samplerAnisotropy === VK_TRUE
end

@testset "type stability and allocations" begin
    pass(color) = @vkstruct VkRenderingInfo(layerCount = 1,
        pDepthAttachment = color ? VkRenderingAttachmentInfo(imageLayout = VK_IMAGE_LAYOUT_GENERAL) : nothing)
    @test @inferred(pass(true)) isa VkChain{VkRenderingInfo}
    @test pass(true).pDepthAttachment.imageLayout == VK_IMAGE_LAYOUT_GENERAL
    @test pass(false).pDepthAttachment === nothing
    features = @vkstruct VkPhysicalDeviceFeatures2(pNext = VkPhysicalDeviceVulkan12Features())
    read12(f) = f[VkPhysicalDeviceVulkan12Features].bufferDeviceAddress
    @test @inferred(read12(features)) === VK_FALSE
    barrier() = @vkstruct VkImageMemoryBarrier(srcAccessMask = VK_ACCESS_SHADER_READ_BIT,
        image = VkImage(C_NULL), subresourceRange = VkImageSubresourceRange(VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1))
    barrier()
    @test @allocated(barrier()) <= 160                          # the builder and the block
    chain = barrier()
    address(c) = with_pointer(a -> a, Ptr{VkImageMemoryBarrier}, c)
    address(chain)
    @test @allocated(address(chain)) == 0                       # passing it costs nothing
end

@testset "one chain passed from several threads at once" begin
    info = @vkstruct VkApplicationInfo(pApplicationName = "shared", apiVersion = 9)
    seen = fetch.([Threads.@spawn begin
        ok = true
        for _ in 1:1000
            with_pointer(Ptr{VkApplicationInfo}, info) do p
                view = VkCView{VkApplicationInfo}(p)
                ok &= view.pApplicationName == "shared" && view.apiVersion == 9
            end
        end
        ok
    end for _ in 1:4])
    @test all(seen)
end

@testset "C's memory, and outputs" begin
    info = @vkstruct VkApplicationInfo(pApplicationName = "seen from C", apiVersion = 3)
    with_pointer(Ptr{VkApplicationInfo}, info) do p
        view = VkCView{VkApplicationInfo}(p)
        @test view.pApplicationName == "seen from C"
        @test view.apiVersion == 3
        @test view.pEngineName === nothing
    end
    window = headless(size = (8, 8))
    # A structure for Vulkan to fill in, with `sType` set.
    properties = @vkout VkPhysicalDeviceProperties2 vkGetPhysicalDeviceProperties2(window, window.physical_device)
    @test properties isa VkChain{VkPhysicalDeviceProperties2}
    @test properties.properties.apiVersion >= OpenWindows._vk_version(1, 3)
    # A list of them.
    families = @vklist VkQueueFamilyProperties2 vkGetPhysicalDeviceQueueFamilyProperties2(window,
                                                                                         window.physical_device)
    @test families isa VkChain{VkQueueFamilyProperties2} && length(families) >= 1
    @test all(f -> f.sType == VK_STRUCTURE_TYPE_QUEUE_FAMILY_PROPERTIES_2, families)
    @test families[window.queue_family_index + 1].queueFamilyProperties.queueFlags &
          OpenWindows._flags(VK_QUEUE_GRAPHICS_BIT) != 0
    # A chain made for several of a kind.
    @test length(VkChain{VkQueueFamilyProperties2}(3)) == 3
    # A memory type for memory of one's own.
    index = OpenWindows.memory_type(window, typemax(UInt32), VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT)
    memory = @vkout VkPhysicalDeviceMemoryProperties vkGetPhysicalDeviceMemoryProperties(window, window.physical_device)
    @test memory.memoryTypes[index + 1].propertyFlags & OpenWindows._flags(VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT) != 0
    @test_throws ErrorException OpenWindows.memory_type(window, 0, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT)
    close(window)
end

@testset "text, bit fields and C strings" begin
    window = headless(size = (8, 8))
    # Names Vulkan writes into fixed arrays of `char` read as strings,
    # in plain structures and in chains.
    properties = @vkout VkPhysicalDeviceProperties vkGetPhysicalDeviceProperties(window, window.physical_device)
    @test properties.deviceName isa String && !isempty(properties.deviceName)
    driver = @vkstruct VkPhysicalDeviceProperties2(pNext = VkPhysicalDeviceDriverProperties())
    vkGetPhysicalDeviceProperties2(window, window.physical_device, driver)
    @test driver.properties.deviceName == properties.deviceName
    @test driver[VkPhysicalDeviceDriverProperties].driverName isa String
    extensions = @vklist VkExtensionProperties vkEnumerateDeviceExtensionProperties(window,
                                                                                   window.physical_device, C_NULL)
    @test all(e -> startswith(e.extensionName, "VK_"), extensions)
    # A string for one: it must fit with its NUL.
    label = @vkstruct VkPhysicalDeviceDriverProperties(driverName = "mine")
    @test label.driverName == "mine"
    @test_throws ArgumentError @vkstruct VkPhysicalDeviceDriverProperties(driverName = "x"^300)
    # String parameters are C strings: a NUL in one is an error, not a cut.
    @test vkGetDeviceProcAddr(window, window.device, "vkCmdDraw") != C_NULL
    @test_throws ArgumentError vkGetDeviceProcAddr(window, window.device, "vkCmdDraw\0")
    close(window)
    # Bit fields of plain structures, set and read by name.
    instance = @vkstruct VkAccelerationStructureInstanceKHR(instanceCustomIndex = 5, mask = 0xff,
        instanceShaderBindingTableRecordOffset = 3, flags = VK_GEOMETRY_INSTANCE_TRIANGLE_FACING_CULL_DISABLE_BIT_KHR,
        accelerationStructureReference = 0x1000)
    @test instance.instanceCustomIndex == 5 && instance.mask == 0xff
    @test instance.instanceShaderBindingTableRecordOffset == 3 && instance.flags == 1
    @test instance.accelerationStructureReference == 0x1000
    @test_throws ArgumentError @vkstruct VkAccelerationStructureInstanceKHR(mask = 0x100)
end

@testset "comprehensions, unions and mapped memory" begin
    # Structures made in a loop, laid out in place.
    layout = @vkstruct VkDescriptorSetLayoutCreateInfo(
        pBindings = [VkDescriptorSetLayoutBinding(binding = i, descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
                                                  descriptorCount = 1, stageFlags = VK_SHADER_STAGE_COMPUTE_BIT)
                     for i in 0:2])
    @test layout.bindingCount == 3 && [b.binding for b in layout.pBindings] == [0, 1, 2]
    names = ["a", "b"]
    stages = @vkstruct VkGraphicsPipelineCreateInfo(
        pStages = [VkPipelineShaderStageCreateInfo(pName = n) for n in names if n != "c"])
    @test [s.pName for s in stages.pStages] == names
    # A union, by the member meant; nested, too.
    clear = @vkstruct VkClearValue(color = VkClearColorValue(float32 = (0, 0.5, 1, 1)))
    @test clear.color.float32 == (0f0, 0.5f0, 1f0, 1f0)
    attachment = @vkstruct VkRenderingAttachmentInfo(
        clearValue = VkClearValue(depthStencil = VkClearDepthStencilValue(1, 0)))
    @test attachment.clearValue.depthStencil.depth == 1
    @test_throws Exception macroexpand(@__MODULE__, :(@vkstruct VkClearValue(colour = 1)))
    # Copying to and from memory that C owns, here C's own malloc.
    data = Float32[1, 2, 3]
    memory = Libc.malloc(16)
    try
        @test OpenWindows.copy_to_mapped!(memory, data; offset = 4) == memory
        @test OpenWindows.copy_from_mapped!(zeros(Float32, 3), memory; offset = 4) == data
        @test_throws ArgumentError OpenWindows.copy_to_mapped!(memory, Any[1])
        # Any array laid out as an `Array` is: a contiguous view, a reinterpretation.
        OpenWindows.copy_to_mapped!(memory, view(Float32[0, 7, 8, 9], 2:4))
        @test OpenWindows.copy_from_mapped!(zeros(Float32, 3), memory) == [7, 8, 9]
        OpenWindows.copy_to_mapped!(memory, reinterpret(Float32, UInt32[0x3f800000]))
        @test OpenWindows.copy_from_mapped!(zeros(Float32, 1), memory) == [1]
        into = zeros(Float32, 4)
        OpenWindows.copy_from_mapped!(view(into, 2:3), memory)
        @test into[2] == 1
    finally
        Libc.free(memory)
    end
end
