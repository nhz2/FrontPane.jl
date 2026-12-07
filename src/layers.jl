# The Vulkan validation layer, without a Vulkan loader to put it there.
#
# `validation = true` runs a window under VK_LAYER_KHRONOS_validation, the
# validation layer of the Khronos Group. It comes with FrontPane, as an
# artifact (see Artifacts.toml), so that nothing has to be installed for it:
# no Vulkan SDK, no package of the system, no Vulkan loader. That matters most
# where nothing can be installed, or nobody knows to: a test run on a fresh
# machine, or whoever is writing Vulkan code for the first time, for whom the
# layer's messages are the only sign of a call that is wrong and fails
# silently.
#
# A layer sits between the application and the driver. Putting it there is
# the work of a Vulkan loader, and a loader only finds layers in the folders
# of the system or through environment variables (VK_ADD_LAYER_PATH), which
# change the whole process, are not safe to set while other threads read the
# environment, and are ignored in a process with elevated rights. drivers.jl
# avoids them for drivers, and this avoids them for the layer: FrontPane does
# the loader's part itself, for this one layer.
#
#     FrontPane -> top -> validation layer -> bottom -> a driver, or the system's loader
#
# What a loader and a layer owe each other is written down, in the loader's
# LoaderLayerInterface.md and in vk_layer.h (Vulkan-Loader and Vulkan-Headers
# of the Khronos Group), and has a version that the two agree on first. This
# follows it:
#
# - Loading: the library is opened by its path in the artifact, and asked for
#   version 2 of the interface (`vkNegotiateLoaderLayerInterfaceVersion`)
#   before anything else. Its manifest, the JSON file a loader finds a layer
#   by, is not read: what it says is asked of the layer itself.
# - The top is what FrontPane calls. With `vkCreateInstance` and
#   `vkCreateDevice` it hands the layer the chain of structures a loader hands
#   it: where the functions under it are found (VK_LAYER_LINK_INFO), and what
#   to call for an object the layer makes itself (VK_LOADER_DATA_CALLBACK).
#   Everything else it passes to the layer.
# - The bottom is what the layer calls. It takes its link from that chain as a
#   layer does, which also tells it what is under it, and calls that as a
#   loader would call a driver, or as an application would call a loader:
#   without the link structures, whose types are reserved for a loader and
#   its layers, and without the extensions that only the layer has.
# - A layer tells instances and devices apart by the first word of an
#   instance, a physical device, a device, a queue and a command buffer. A
#   driver leaves that word for the loader, which points it at its table of
#   functions for the instance or device (LoaderDriverInterface.md). Over a
#   driver on its own, the bottom gives each instance and each device a word
#   of its own and writes it into every such object the driver hands out.
#   Over the system's loader, that loader has done so already.
#
# What can be under the layer, and when, is decided in `_driver` (drivers.jl):
# Lavapipe or KosmicKrisp on its own, or the system's loader. The layer knows
# a device by the first word of it, so what is under it must leave that word
# alone once the object is made. Mesa's drivers, Lavapipe and KosmicKrisp
# among them, write that word when an object is made and at no other time.
#
# Why this and not a loader of our own (Vulkan_Loader_jll): only for the
# reasons above. What is relied on instead is the interface between loader
# and layer, which has to stay compatible, and the layer is of a version
# chosen here. If the part of a loader that is played here falls short of what
# a newer layer asks, the tests show it when the artifact is changed
# (FRONTPANE_TEST_VALIDATION=true runs all of them under the layer), not a
# user's machine.
#
# The bottom also stands in for a graphics device that has no more than every
# window has. The layer checks a call against what the device says it can do,
# and the software renderer, which tests run on, can do nearly everything with
# every format: mixing the texels of depths, for one, which not every GPU
# can. So the layer's questions about formats are answered here
# (`_bottom_get_format_properties` and the three like it): with what the
# driver answers, less the uses that the window does not have (see
# `BASELINE_FORMATS`, and `device_formats` for more). A shader of the
# application's that looks a texture up in a way not every device can, or an
# image it makes with Vulkan, is then reported on every device alike.
#
# Not done, because the validation layer has no use for it:
#
# - Two more structures a loader puts in the chain of `vkCreateInstance`:
#   VK_LOADER_LAYER_CREATE_DEVICE_CALLBACK, for layers that make devices of
#   their own, and VK_LOADER_FEATURES, flags that say what else the loader can
#   do, none of which applies here.
# - `vk_layerGetPhysicalDeviceProcAddr`, by which a loader finds functions of
#   physical devices that it does not know by name. FrontPane has no such
#   functions: it looks every function up by name, through the layer.
# - Listing the layer: `vkEnumerateInstanceLayerProperties` is answered by
#   what is under the layer. The layer is not one to enable by name; it is
#   there because of `validation = true`.

const VALIDATION_LAYER_NAME = "VK_LAYER_KHRONOS_validation"
const VALIDATION_LAYER_LIBRARY =
    Sys.iswindows() ? joinpath("bin", "VkLayer_khronos_validation.dll") :
    Sys.isapple() ? joinpath("lib", "libVkLayer_khronos_validation.dylib") :
    joinpath("lib", "libVkLayer_khronos_validation.so")

# --- vk_layer.h: what a loader and a layer say to each other.

const LAYER_NEGOTIATE_INTERFACE_STRUCT = UInt32(1)
const LOADER_LAYER_INTERFACE_VERSION = UInt32(2)        # CURRENT_LOADER_LAYER_INTERFACE_VERSION
# `VkLayerFunction`: what a structure of the chain is for.
const VK_LAYER_LINK_INFO, VK_LOADER_DATA_CALLBACK = UInt32(0), UInt32(1)

struct VkNegotiateLayerInterface
    sType::UInt32
    pNext::Ptr{Cvoid}
    loaderLayerInterfaceVersion::UInt32
    pfnGetInstanceProcAddr::Ptr{Cvoid}
    pfnGetDeviceProcAddr::Ptr{Cvoid}
    pfnGetPhysicalDeviceProcAddr::Ptr{Cvoid}
end

# Where a layer finds the functions under it. `pNext` is the link of whatever
# is under that.
struct VkLayerInstanceLink
    pNext::Ptr{Cvoid}
    pfnNextGetInstanceProcAddr::Ptr{Cvoid}
    pfnNextGetPhysicalDeviceProcAddr::Ptr{Cvoid}
end
struct VkLayerDeviceLink
    pNext::Ptr{Cvoid}
    pfnNextGetInstanceProcAddr::Ptr{Cvoid}
    pfnNextGetDeviceProcAddr::Ptr{Cvoid}
end

# The structures of the chain, of the types
# VK_STRUCTURE_TYPE_LOADER_INSTANCE_CREATE_INFO and ..._DEVICE_CREATE_INFO.
# `u` is a union in C: a pointer to a link for VK_LAYER_LINK_INFO, a function
# for VK_LOADER_DATA_CALLBACK. The instance's is two pointers wide, for a
# member that is not used here.
struct VkLayerInstanceCreateInfo
    sType::UInt32
    pNext::Ptr{Cvoid}
    _function::UInt32
    u::NTuple{2,Ptr{Cvoid}}
end
struct VkLayerDeviceCreateInfo
    sType::UInt32
    pNext::Ptr{Cvoid}
    _function::UInt32
    u::Ptr{Cvoid}
end
# Where `pNext`, `function` and `u` are, in both.
const LINK_NEXT = Int(fieldoffset(VkLayerDeviceCreateInfo, 2))
const LINK_FUNCTION = Int(fieldoffset(VkLayerDeviceCreateInfo, 3))
const LINK_U = Int(fieldoffset(VkLayerDeviceCreateInfo, 4))

# --- Where things are in Vulkan's own structures.

_vk_offset(::Type{T}, name::Symbol) where {T} = LibVulkan.members(T)[_vk_member(T, name)].offset

# `VkInstanceCreateInfo` and `VkDeviceCreateInfo` name what they have in
# common the same.
struct CreateInfoLayout
    size::Int
    next::Int
    layer_count::Int
    layer_names::Int
    extension_count::Int
    extension_names::Int
end
CreateInfoLayout(::Type{T}) where {T} = CreateInfoLayout(_vk_size(T), _vk_offset(T, :pNext),
    _vk_offset(T, :enabledLayerCount), _vk_offset(T, :ppEnabledLayerNames),
    _vk_offset(T, :enabledExtensionCount), _vk_offset(T, :ppEnabledExtensionNames))
const INSTANCE_CREATE_INFO = CreateInfoLayout(VkInstanceCreateInfo)
const DEVICE_CREATE_INFO = CreateInfoLayout(VkDeviceCreateInfo)

# Where the features of a format are, as the layer is told them: of images
# with linear and with optimal tiling.
const FORMAT_LINEAR = Int(fieldoffset(VkFormatProperties, Base.fieldindex(VkFormatProperties, :linearTilingFeatures)))
const FORMAT_OPTIMAL = Int(fieldoffset(VkFormatProperties, Base.fieldindex(VkFormatProperties, :optimalTilingFeatures)))
const FORMAT_2_NEXT = _vk_offset(VkFormatProperties2, :pNext)
const FORMAT_2_PROPERTIES = _vk_offset(VkFormatProperties2, :formatProperties)
const FORMAT_3_NEXT = _vk_offset(VkFormatProperties3, :pNext)
const FORMAT_3_LINEAR = _vk_offset(VkFormatProperties3, :linearTilingFeatures)
const FORMAT_3_OPTIMAL = _vk_offset(VkFormatProperties3, :optimalTilingFeatures)
const IMAGE_FORMAT_INFO_FORMAT = _vk_offset(VkPhysicalDeviceImageFormatInfo2, :format)
const IMAGE_FORMAT_INFO_TILING = _vk_offset(VkPhysicalDeviceImageFormatInfo2, :tiling)
const IMAGE_FORMAT_INFO_USAGE = _vk_offset(VkPhysicalDeviceImageFormatInfo2, :usage)

const COMMAND_BUFFER_COUNT = _vk_offset(VkCommandBufferAllocateInfo, :commandBufferCount)
const DEVICE_GROUP_SIZE = _vk_size(VkPhysicalDeviceGroupProperties)
const DEVICE_GROUP_COUNT = _vk_offset(VkPhysicalDeviceGroupProperties, :physicalDeviceCount)
const DEVICE_GROUP_DEVICES = _vk_offset(VkPhysicalDeviceGroupProperties, :physicalDevices)

# --- Loading the layer.

const VALIDATION_LAYER_ENTRY = Ref{Ptr{Cvoid}}(C_NULL)      # the layer's `vkGetInstanceProcAddr`
const VALIDATION_LAYER_LOOKED = Ref(false)
const VALIDATION_LAYER_PROBLEM = Ref("")                    # why there is no layer, if there is none
# The instance extensions that the layer implements itself.
const VALIDATION_LAYER_EXTENSIONS = String[]

# The layer's `vkGetInstanceProcAddr`; a null pointer if the layer cannot be
# used, and `_validation_layer_problem` says why.
function _validation_layer_entry()
    @lock DRIVER_LOCK begin
        if !VALIDATION_LAYER_LOOKED[]
            VALIDATION_LAYER_LOOKED[] = true
            VALIDATION_LAYER_ENTRY[], VALIDATION_LAYER_PROBLEM[] = _load_validation_layer()
            if VALIDATION_LAYER_ENTRY[] != C_NULL
                list = _vk_global(VALIDATION_LAYER_ENTRY[], "vkEnumerateInstanceExtensionProperties")
                append!(empty!(VALIDATION_LAYER_EXTENSIONS), _extension_names((count, properties) ->
                    ccall(list, VkResult, (Cstring, Ptr{UInt32}, Ptr{VkExtensionProperties}),
                          VALIDATION_LAYER_NAME, count, properties), list))
            end
        end
        return VALIDATION_LAYER_ENTRY[]
    end
end
_validation_layer_problem() = @lock DRIVER_LOCK VALIDATION_LAYER_PROBLEM[]

function _load_validation_layer()
    VALIDATION_LAYER_ARTIFACT === nothing &&
        return C_NULL, "there is no build of it for this kind of machine"
    path = joinpath(Artifacts.artifact_path(VALIDATION_LAYER_ARTIFACT), VALIDATION_LAYER_LIBRARY)
    isfile(path) || return C_NULL, "its artifact is not installed (" * path * ")"
    # The layer is written in C++, and uses the C++ library that comes with Julia.
    @static isdefined(CompilerSupportLibraries_jll, :eager_mode) &&
        CompilerSupportLibraries_jll.eager_mode()
    handle = Libdl.dlopen(path, Libdl.RTLD_LAZY | Libdl.RTLD_DEEPBIND; throw_error = false)
    handle === nothing &&
        return C_NULL, "its library could not be loaded (`Libdl.dlopen(\"" * path * "\")` says why)"
    negotiate = Libdl.dlsym(handle, :vkNegotiateLoaderLayerInterfaceVersion; throw_error = false)
    negotiate === nothing && return C_NULL, "it has no `vkNegotiateLoaderLayerInterfaceVersion`"
    # The first call a loader makes to a layer: the newest version of the
    # interface the loader speaks goes in, the one both speak comes out, and
    # with version 2 the layer's entry points do too.
    interface = Ref(VkNegotiateLayerInterface(LAYER_NEGOTIATE_INTERFACE_STRUCT, C_NULL,
                                              LOADER_LAYER_INTERFACE_VERSION, C_NULL, C_NULL, C_NULL))
    result = ccall(negotiate, VkResult, (Ref{VkNegotiateLayerInterface},), interface)
    version = interface[].loaderLayerInterfaceVersion
    (result == VK_SUCCESS && version == LOADER_LAYER_INTERFACE_VERSION &&
     interface[].pfnGetInstanceProcAddr != C_NULL) ||
        return C_NULL, string("it does not speak version ", LOADER_LAYER_INTERFACE_VERSION,
                              " of the interface between loader and layer (",
                              vulkan_result_name(result), ", version ", version, ")")
    return interface[].pfnGetInstanceProcAddr, ""
end

# The names of the extensions that `list(count, properties)` lists, a function
# of Vulkan's with its first arguments filled in; none if `pointer`, the
# function it calls, is null or it fails.
function _extension_names(list::F, pointer::Ptr{Cvoid}) where {F}
    pointer == C_NULL && return String[]
    count = Ref{UInt32}(0)
    while true
        list(count, C_NULL) == VK_SUCCESS || return String[]
        properties = Vector{VkExtensionProperties}(undef, count[])
        code = list(count, properties)
        code == VK_INCOMPLETE && continue           # there are more than a moment ago
        code == VK_SUCCESS || return String[]
        return String[properties[i].extensionName for i in 1:count[]]
    end
end

# --- What is kept of the instances and devices made through the layer.
#
# By the first word of the instance or device, which is also that of what
# belongs to it. The functions below are called from C, by the layer, so none
# of them may throw, and what they wait for must not be something that lets
# another task run in the middle of the layer.

mutable struct LayeredInstance
    const instance::Ptr{Cvoid}
    const below::Ptr{Cvoid}             # the `vkGetInstanceProcAddr` of what is under the layer
    const loader::Bool                  # whether that is a loader, which sees to its objects itself
    const word::Ptr{Cvoid}              # the word of its own, to free; null over a loader
    create_device::Ptr{Cvoid}           # the layer's `vkCreateDevice`
    device_extensions::Vector{String}   # the device extensions the layer implements itself
    # What the layer is told a format can be used for at most: the formats of
    # the window. `nothing` until they are known, and then it is told all
    # that the driver says (see `_limit_layer_formats!`).
    formats::Union{Nothing,Vector{Pair{UInt32,UInt32}}}
end
struct LayeredDevice
    get_proc_addr::Ptr{Cvoid}           # the driver's `vkGetDeviceProcAddr`
end
const LAYERED_INSTANCES = Dict{Ptr{Cvoid},LayeredInstance}()
const LAYERED_DEVICES = Dict{Ptr{Cvoid},LayeredDevice}()        # only those over a driver on its own
const LAYER_LOCK = Threads.SpinLock()

_layered_instance(word::Ptr{Cvoid}) = @lock LAYER_LOCK get(LAYERED_INSTANCES, word, nothing)
_layered_device(word::Ptr{Cvoid}) = @lock LAYER_LOCK get(LAYERED_DEVICES, word, nothing)

_first_word(object::Ptr{Cvoid}) = unsafe_load(Ptr{Ptr{Cvoid}}(object))
_stamp!(object::Ptr{Cvoid}, word::Ptr{Cvoid}) =
    object == C_NULL ? nothing : unsafe_store!(Ptr{Ptr{Cvoid}}(object), word)
# A function of `object`, or of none, from a `vkGetInstanceProcAddr` or `vkGetDeviceProcAddr`.
_proc(entry::Ptr{Cvoid}, object::Ptr{Cvoid}, name::String) =
    ccall(entry, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring), object, name)

# The address of what a `Ref` holds, good for as long as the `Ref` is preserved.
_address(ref::Base.RefValue{T}) where {T} = Ptr{Cvoid}(Base.unsafe_convert(Ptr{T}, ref))

# The bytes of the structure at `info`, to change without changing the caller's.
function _copy_structure(info::Ptr{Cvoid}, size::Int)
    copy = Vector{UInt8}(undef, size)
    GC.@preserve copy unsafe_copyto!(pointer(copy), Ptr{UInt8}(info), size)
    return copy
end

# `@cfunction` wants its function to exist where it is written.
function _bottom_allocate_command_buffers end
function _bottom_create_device end
function _bottom_create_instance end
function _bottom_destroy_device end
function _bottom_destroy_instance end
function _bottom_device_proc end
function _bottom_enumerate_physical_device_groups end
function _bottom_enumerate_physical_devices end
function _bottom_get_format_properties end
function _bottom_get_format_properties2 end
function _bottom_get_image_format_properties end
function _bottom_get_image_format_properties2 end
function _bottom_get_device_queue end
function _bottom_get_device_queue2 end
function _bottom_instance_proc end
function _layer_no_physical_device_proc end
function _layer_set_loader_data end
function _top_create_device end
function _top_create_instance_kosmickrisp end
function _top_create_instance_lavapipe end
function _top_create_instance_loader end
function _top_instance_proc_kosmickrisp end
function _top_instance_proc_lavapipe end
function _top_instance_proc_loader end

# --- The top: what FrontPane calls.

# What is under the layer. A function called from C cannot be told, so there
# is one entry point for each.
const BELOW_LAVAPIPE, BELOW_LOADER, BELOW_KOSMICKRISP = 1, 2, 3
_below_entry(below::Int) = below == BELOW_LAVAPIPE ? LAVAPIPE_ENTRY[] :
                           below == BELOW_KOSMICKRISP ? KOSMICKRISP_ENTRY[] : SYSTEM_LOADER_ENTRY[]

# The `vkGetInstanceProcAddr` of the validation layer over that. For once the
# layer and what is under it are loaded (see `_driver`).
_layered_entry(below::Int) =
    below == BELOW_LAVAPIPE ? @cfunction(_top_instance_proc_lavapipe, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring)) :
    below == BELOW_KOSMICKRISP ? @cfunction(_top_instance_proc_kosmickrisp, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring)) :
    @cfunction(_top_instance_proc_loader, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring))

function _top_instance_proc(below::Int, instance::Ptr{Cvoid}, name::Cstring)
    text = unsafe_string(name)
    text == "vkGetInstanceProcAddr" && return _layered_entry(below)
    text == "vkCreateInstance" && return (
        below == BELOW_LAVAPIPE ?
            @cfunction(_top_create_instance_lavapipe, Int32, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}})) :
        below == BELOW_KOSMICKRISP ?
            @cfunction(_top_create_instance_kosmickrisp, Int32, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}})) :
            @cfunction(_top_create_instance_loader, Int32, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}})))
    text == "vkCreateDevice" &&
        return @cfunction(_top_create_device, Int32, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}))
    # What can be asked before there is an instance (the version, the
    # extensions) is answered by what is under the layer.
    instance == C_NULL && return _proc(_below_entry(below), C_NULL, text)
    return _proc(VALIDATION_LAYER_ENTRY[], instance, text)
end
_top_instance_proc_lavapipe(instance::Ptr{Cvoid}, name::Cstring)::Ptr{Cvoid} =
    _top_instance_proc(BELOW_LAVAPIPE, instance, name)
_top_instance_proc_kosmickrisp(instance::Ptr{Cvoid}, name::Cstring)::Ptr{Cvoid} =
    _top_instance_proc(BELOW_KOSMICKRISP, instance, name)
_top_instance_proc_loader(instance::Ptr{Cvoid}, name::Cstring)::Ptr{Cvoid} =
    _top_instance_proc(BELOW_LOADER, instance, name)

# `vkCreateInstance`, through the layer. The chain a loader puts in front of
# the application's own:
#
#     VK_LAYER_LINK_INFO -> the layer's link -> the bottom's link
#     VK_LOADER_DATA_CALLBACK
#
# The layer's link names the bottom, the bottom's names what is under it.
function _top_create_instance(below::Int, info::Ptr{Cvoid}, allocator::Ptr{Cvoid}, out::Ptr{Ptr{Cvoid}})
    layer = VALIDATION_LAYER_ENTRY[]
    create = _proc(layer, C_NULL, "vkCreateInstance")
    create == C_NULL && return VK_ERROR_INITIALIZATION_FAILED
    layout, sType = INSTANCE_CREATE_INFO, VK_STRUCTURE_TYPE_LOADER_INSTANCE_CREATE_INFO
    no_physical_device_proc = @cfunction(_layer_no_physical_device_proc, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring))
    below_link = Ref(VkLayerInstanceLink(C_NULL, _below_entry(below), no_physical_device_proc))
    layer_link = Ref(VkLayerInstanceLink(_address(below_link),
        @cfunction(_bottom_instance_proc, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring)), no_physical_device_proc))
    callback = Ref(VkLayerInstanceCreateInfo(sType, unsafe_load(Ptr{Ptr{Cvoid}}(info + layout.next)),
        VK_LOADER_DATA_CALLBACK,
        (@cfunction(_layer_set_loader_data, Int32, (Ptr{Cvoid}, Ptr{Cvoid})), C_NULL)))
    links = Ref(VkLayerInstanceCreateInfo(sType, _address(callback), VK_LAYER_LINK_INFO,
                                          (_address(layer_link), C_NULL)))
    copy = _copy_structure(info, layout.size)
    result = GC.@preserve below_link layer_link callback links copy begin
        unsafe_store!(Ptr{Ptr{Cvoid}}(pointer(copy) + layout.next), _address(links))
        ccall(create, VkResult, (Ptr{UInt8}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}), copy, allocator, out)
    end
    result == VK_SUCCESS || return result
    # The bottom has noted the instance. The layer's `vkCreateDevice` is where
    # its devices are made (see `_top_create_device`).
    instance = unsafe_load(out)
    record = _layered_instance(_first_word(instance))
    record === nothing && return VK_ERROR_INITIALIZATION_FAILED
    record.create_device = _proc(layer, instance, "vkCreateDevice")
    return result
end
_top_create_instance_lavapipe(info::Ptr{Cvoid}, allocator::Ptr{Cvoid}, out::Ptr{Ptr{Cvoid}})::Int32 =
    _top_create_instance(BELOW_LAVAPIPE, info, allocator, out)
_top_create_instance_kosmickrisp(info::Ptr{Cvoid}, allocator::Ptr{Cvoid}, out::Ptr{Ptr{Cvoid}})::Int32 =
    _top_create_instance(BELOW_KOSMICKRISP, info, allocator, out)
_top_create_instance_loader(info::Ptr{Cvoid}, allocator::Ptr{Cvoid}, out::Ptr{Ptr{Cvoid}})::Int32 =
    _top_create_instance(BELOW_LOADER, info, allocator, out)

# `vkCreateDevice`, through the layer, with the same chain for a device. Over
# a driver on its own, the functions of the device that are under the layer
# are the bottom's too; a loader's are the loader's own.
function _top_create_device(physical_device::Ptr{Cvoid}, info::Ptr{Cvoid}, allocator::Ptr{Cvoid},
                            out::Ptr{Ptr{Cvoid}})::Int32
    record = _layered_instance(_first_word(physical_device))
    (record === nothing || record.create_device == C_NULL) && return VK_ERROR_INITIALIZATION_FAILED
    layer, layout, sType = VALIDATION_LAYER_ENTRY[], DEVICE_CREATE_INFO, VK_STRUCTURE_TYPE_LOADER_DEVICE_CREATE_INFO
    if isempty(record.device_extensions)
        # Asked here, not by the bottom, which the layer calls in the middle
        # of making a device.
        list = _proc(layer, record.instance, "vkEnumerateDeviceExtensionProperties")
        record.device_extensions = _extension_names((count, properties) ->
            ccall(list, VkResult, (Ptr{Cvoid}, Cstring, Ptr{UInt32}, Ptr{VkExtensionProperties}),
                  physical_device, VALIDATION_LAYER_NAME, count, properties), list)
    end
    device_proc = _proc(record.below, record.instance, "vkGetDeviceProcAddr")
    below_link = Ref(VkLayerDeviceLink(C_NULL, record.below, device_proc))
    layer_link = Ref(VkLayerDeviceLink(_address(below_link),
        @cfunction(_bottom_instance_proc, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring)),
        record.loader ? device_proc : @cfunction(_bottom_device_proc, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring))))
    callback = Ref(VkLayerDeviceCreateInfo(sType, unsafe_load(Ptr{Ptr{Cvoid}}(info + layout.next)),
        VK_LOADER_DATA_CALLBACK, @cfunction(_layer_set_loader_data, Int32, (Ptr{Cvoid}, Ptr{Cvoid}))))
    links = Ref(VkLayerDeviceCreateInfo(sType, _address(callback), VK_LAYER_LINK_INFO, _address(layer_link)))
    copy = _copy_structure(info, layout.size)
    return GC.@preserve below_link layer_link callback links copy begin
        unsafe_store!(Ptr{Ptr{Cvoid}}(pointer(copy) + layout.next), _address(links))
        ccall(record.create_device, VkResult, (Ptr{Cvoid}, Ptr{UInt8}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}),
              physical_device, copy, allocator, out)
    end
end

# VK_LOADER_DATA_CALLBACK: what a layer calls for an object it made itself by
# calling down, a command buffer for one, to have it filled in as the loader
# fills in the ones the application makes. The loader's word is that of the
# instance or device the object belongs to.
function _layer_set_loader_data(parent::Ptr{Cvoid}, object::Ptr{Cvoid})::Int32
    (parent == C_NULL || object == C_NULL) && return VK_ERROR_INITIALIZATION_FAILED
    _stamp!(object, _first_word(parent))
    return VK_SUCCESS
end

# The `vk_layerGetPhysicalDeviceProcAddr` of what is under the layer: it has
# no functions of physical devices that are not found by name.
_layer_no_physical_device_proc(::Ptr{Cvoid}, ::Cstring)::Ptr{Cvoid} = C_NULL

# --- The bottom: what the layer calls.

# The structure of the type `sType` and for `kind` in the `pNext` chain of the
# structure at `info`; a null pointer if there is none.
function _chain_info(info::Ptr{Cvoid}, sType::UInt32, kind::UInt32)
    node = unsafe_load(Ptr{Ptr{Cvoid}}(info + LINK_NEXT))
    while node != C_NULL
        unsafe_load(Ptr{UInt32}(node)) == sType && unsafe_load(Ptr{UInt32}(node + LINK_FUNCTION)) == kind &&
            return node
        node = unsafe_load(Ptr{Ptr{Cvoid}}(node + LINK_NEXT))
    end
    return C_NULL
end

# What a layer does first in `vkCreateInstance` and `vkCreateDevice`: take
# the link that is for it out of the chain, and leave the next one in its
# place for whatever it calls. A null pointer if there is no link.
function _take_link(info::Ptr{Cvoid}, sType::UInt32)
    node = _chain_info(info, sType, VK_LAYER_LINK_INFO)
    node == C_NULL && return C_NULL
    link = unsafe_load(Ptr{Ptr{Cvoid}}(node + LINK_U))
    link == C_NULL && return C_NULL
    unsafe_store!(Ptr{Ptr{Cvoid}}(node + LINK_U), unsafe_load(Ptr{Ptr{Cvoid}}(link)))    # the link's `pNext`
    return link
end

# The extensions of the layer's own, `layer`, that are not passed on when
# they are enabled: the ones that what is under the layer does not offer too.
# The layer implements them; a driver or loader that does not know a name
# would refuse to make an instance or device with it. This is what a loader
# does before it calls a driver. The ones that are offered below as well,
# VK_EXT_debug_utils for one, are passed on, so that what a driver has to say
# is heard along with the layer.
_kept_from_below(layer::Vector{String}, offered::Vector{String}) =
    filter(name -> !(name in offered), layer)

# Call `f` with a copy of the `VkInstanceCreateInfo` or `VkDeviceCreateInfo`
# at `info` as what is under the layer is to see it: without the extensions
# `dropped`, without the structures of the type `link` in its chain, and, for
# a driver, without layers, which are not a driver's business.
#
# The structures of the chain are not copied, so the ones in front of a link
# structure are changed for the length of the call. The links are the first
# of the chain unless the layer puts something in front of them, so that is
# the copy and nothing else.
function _for_below(f::F, info::Ptr{Cvoid}, layout::CreateInfoLayout, link::UInt32, loader::Bool,
                    dropped::Vector{String}) where {F}
    copy = _copy_structure(info, layout.size)
    names = Ptr{UInt8}[]
    enabled = unsafe_load(Ptr{Ptr{Ptr{UInt8}}}(info + layout.extension_names))
    for i in 1:unsafe_load(Ptr{UInt32}(info + layout.extension_count))
        name = unsafe_load(enabled, i)
        unsafe_string(name) in dropped || push!(names, name)
    end
    undo = Tuple{Ptr{Ptr{Cvoid}},Ptr{Cvoid}}[]
    GC.@preserve copy names begin
        base = Ptr{Cvoid}(pointer(copy))
        unsafe_store!(Ptr{UInt32}(base + layout.extension_count), UInt32(length(names)))
        unsafe_store!(Ptr{Ptr{Cvoid}}(base + layout.extension_names),
                      isempty(names) ? C_NULL : Ptr{Cvoid}(pointer(names)))
        if !loader
            unsafe_store!(Ptr{UInt32}(base + layout.layer_count), UInt32(0))
            unsafe_store!(Ptr{Ptr{Cvoid}}(base + layout.layer_names), C_NULL)
        end
        at = Ptr{Ptr{Cvoid}}(base + layout.next)        # the `pNext` that leads to `node`
        node = unsafe_load(at)
        while node != C_NULL
            next = unsafe_load(Ptr{Ptr{Cvoid}}(node + LINK_NEXT))
            if unsafe_load(Ptr{UInt32}(node)) == link
                push!(undo, (at, node))
                unsafe_store!(at, next)
            else
                at = Ptr{Ptr{Cvoid}}(node + LINK_NEXT)
            end
            node = next
        end
        result = f(base)
        for (at, node) in Iterators.reverse(undo)
            unsafe_store!(at, node)
        end
        return result
    end
end

# The `vkGetInstanceProcAddr` under the layer. The functions that hand out an
# instance, a physical device or a device are the bottom's; the rest are
# those of what is under it.
function _bottom_instance_proc(instance::Ptr{Cvoid}, name::Cstring)::Ptr{Cvoid}
    text = unsafe_string(name)
    text == "vkGetInstanceProcAddr" &&
        return @cfunction(_bottom_instance_proc, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring))
    # These two are found whatever the instance: a layer asks for the first
    # without one, and layers older than the rule asked for the second so too.
    text == "vkCreateInstance" &&
        return @cfunction(_bottom_create_instance, Int32, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}))
    text == "vkCreateDevice" &&
        return @cfunction(_bottom_create_device, Int32, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}))
    instance == C_NULL && return C_NULL
    record = _layered_instance(_first_word(instance))
    record === nothing && return C_NULL
    below = _proc(record.below, instance, text)
    below == C_NULL && return C_NULL
    text == "vkDestroyInstance" &&
        return @cfunction(_bottom_destroy_instance, Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}))
    # What a format can be used for: no more than the window has.
    text == "vkGetPhysicalDeviceFormatProperties" &&
        return @cfunction(_bottom_get_format_properties, Cvoid, (Ptr{Cvoid}, UInt32, Ptr{Cvoid}))
    (text == "vkGetPhysicalDeviceFormatProperties2" || text == "vkGetPhysicalDeviceFormatProperties2KHR") &&
        return @cfunction(_bottom_get_format_properties2, Cvoid, (Ptr{Cvoid}, UInt32, Ptr{Cvoid}))
    text == "vkGetPhysicalDeviceImageFormatProperties" &&
        return @cfunction(_bottom_get_image_format_properties, Int32,
                          (Ptr{Cvoid}, UInt32, UInt32, UInt32, UInt32, UInt32, Ptr{Cvoid}))
    (text == "vkGetPhysicalDeviceImageFormatProperties2" || text == "vkGetPhysicalDeviceImageFormatProperties2KHR") &&
        return @cfunction(_bottom_get_image_format_properties2, Int32, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}))
    record.loader && return below
    text == "vkGetDeviceProcAddr" &&
        return @cfunction(_bottom_device_proc, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring))
    text == "vkEnumeratePhysicalDevices" &&
        return @cfunction(_bottom_enumerate_physical_devices, Int32, (Ptr{Cvoid}, Ptr{UInt32}, Ptr{Ptr{Cvoid}}))
    (text == "vkEnumeratePhysicalDeviceGroups" || text == "vkEnumeratePhysicalDeviceGroupsKHR") &&
        return @cfunction(_bottom_enumerate_physical_device_groups, Int32, (Ptr{Cvoid}, Ptr{UInt32}, Ptr{Cvoid}))
    return below
end

function _bottom_create_instance(info::Ptr{Cvoid}, allocator::Ptr{Cvoid}, out::Ptr{Ptr{Cvoid}})::Int32
    sType = VK_STRUCTURE_TYPE_LOADER_INSTANCE_CREATE_INFO
    link = _take_link(info, sType)
    link == C_NULL && return VK_ERROR_INITIALIZATION_FAILED
    below = unsafe_load(Ptr{VkLayerInstanceLink}(link)).pfnNextGetInstanceProcAddr
    create = _proc(below, C_NULL, "vkCreateInstance")
    create == C_NULL && return VK_ERROR_INITIALIZATION_FAILED
    loader = below == SYSTEM_LOADER_ENTRY[]
    list = _proc(below, C_NULL, "vkEnumerateInstanceExtensionProperties")
    offered = _extension_names((count, properties) ->
        ccall(list, VkResult, (Cstring, Ptr{UInt32}, Ptr{VkExtensionProperties}), C_NULL, count, properties), list)
    dropped = _kept_from_below(VALIDATION_LAYER_EXTENSIONS, offered)
    result = _for_below(info, INSTANCE_CREATE_INFO, sType, loader, dropped) do stripped
        ccall(create, VkResult, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}), stripped, allocator, out)
    end
    result == VK_SUCCESS || return result
    instance = unsafe_load(out)
    word = C_NULL
    if !loader
        word = Libc.malloc(sizeof(Ptr{Cvoid}))
        _stamp!(instance, word)
    end
    record = LayeredInstance(instance, below, loader, word, C_NULL, String[], nothing)
    @lock LAYER_LOCK LAYERED_INSTANCES[_first_word(instance)] = record
    return result
end

function _bottom_destroy_instance(instance::Ptr{Cvoid}, allocator::Ptr{Cvoid})::Cvoid
    instance == C_NULL && return
    # Forgotten before it is destroyed: a loader may give the next instance the same word.
    record = @lock LAYER_LOCK pop!(LAYERED_INSTANCES, _first_word(instance), nothing)
    record === nothing && return
    destroy = _proc(record.below, instance, "vkDestroyInstance")
    destroy == C_NULL || ccall(destroy, Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}), instance, allocator)
    Libc.free(record.word)
    return
end

function _bottom_enumerate_physical_devices(instance::Ptr{Cvoid}, count::Ptr{UInt32},
                                            devices::Ptr{Ptr{Cvoid}})::Int32
    record = _layered_instance(_first_word(instance))
    record === nothing && return VK_ERROR_INITIALIZATION_FAILED
    enumerate = _proc(record.below, instance, "vkEnumeratePhysicalDevices")
    enumerate == C_NULL && return VK_ERROR_INITIALIZATION_FAILED
    result = ccall(enumerate, VkResult, (Ptr{Cvoid}, Ptr{UInt32}, Ptr{Ptr{Cvoid}}), instance, count, devices)
    if devices != C_NULL && (result == VK_SUCCESS || result == VK_INCOMPLETE)
        for i in 1:unsafe_load(count)
            _stamp!(unsafe_load(devices, i), record.word)
        end
    end
    return result
end

function _bottom_enumerate_physical_device_groups(instance::Ptr{Cvoid}, count::Ptr{UInt32},
                                                  groups::Ptr{Cvoid})::Int32
    record = _layered_instance(_first_word(instance))
    record === nothing && return VK_ERROR_INITIALIZATION_FAILED
    # One function under two names, since Vulkan 1.1.
    enumerate = _proc(record.below, instance, "vkEnumeratePhysicalDeviceGroups")
    enumerate == C_NULL && (enumerate = _proc(record.below, instance, "vkEnumeratePhysicalDeviceGroupsKHR"))
    enumerate == C_NULL && return VK_ERROR_INITIALIZATION_FAILED
    result = ccall(enumerate, VkResult, (Ptr{Cvoid}, Ptr{UInt32}, Ptr{Cvoid}), instance, count, groups)
    if groups != C_NULL && (result == VK_SUCCESS || result == VK_INCOMPLETE)
        for i in 1:unsafe_load(count)
            group = groups + DEVICE_GROUP_SIZE * (i - 1)
            for d in 1:unsafe_load(Ptr{UInt32}(group + DEVICE_GROUP_COUNT))
                _stamp!(unsafe_load(Ptr{Ptr{Cvoid}}(group + DEVICE_GROUP_DEVICES), d), record.word)
            end
        end
    end
    return result
end

# --- Formats: the layer sees a device that has what every window has.

# From now on, the layer under `instance` is told that a format can be used
# for `formats` at most: the formats of the window that is being opened.
# Before, it is told what the driver says, as is whoever asks through it:
# FrontPane, choosing a device, and `configure_device`. Nothing to do for an
# instance that is not under the layer.
function _limit_layer_formats!(instance::Ptr{Cvoid}, formats::Vector{Pair{UInt32,UInt32}})
    instance == C_NULL && return
    record = _layered_instance(_first_word(instance))
    record === nothing || (record.formats = copy(formats))
    return
end

# The uses that the window's formats say yes or no to. The layer is told the
# rest of what a driver says of a format as it is: buffers of it, and what
# Vulkan added since (comparing depths, storage without a format).
_governed_format_uses() = FORMAT_LOOKUP | FORMAT_MIX | FORMAT_DRAW | FORMAT_BLEND | FORMAT_STORE | FORMAT_DEPTH

# The features at `linear` and `optimal` of `format`, without the uses the
# window does not have: a `VkFormatFeatureFlags` each or, of 64 bits, a
# `VkFormatFeatureFlags2`, whose first 32 bits mean the same. The window's
# formats are for images with optimal tiling. Of images with linear tiling
# Vulkan promises nothing, so none of those uses is left: the layer goes by
# both where the tiling is not known, the formats of a pipeline for one.
function _limit_features!(record::LayeredInstance, format::UInt32, linear::Ptr{T}, optimal::Ptr{T}) where {T<:Unsigned}
    formats = record.formats
    formats === nothing && return
    governed = _governed_format_uses()
    unsafe_store!(linear, unsafe_load(linear) & ~T(governed))
    unsafe_store!(optimal, unsafe_load(optimal) & ~T(governed & ~_format_uses(formats, format)))
    return
end

# What a format must be usable for, for an image of it to be made for `usage`.
function _usage_format_uses(usage::UInt32)
    needed = UInt32(0)
    usage & UInt32(VK_IMAGE_USAGE_SAMPLED_BIT) == 0 || (needed |= UInt32(VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT))
    usage & UInt32(VK_IMAGE_USAGE_STORAGE_BIT) == 0 || (needed |= FORMAT_STORE)
    usage & UInt32(VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT) == 0 || (needed |= FORMAT_COLOR)
    usage & UInt32(VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT) == 0 || (needed |= FORMAT_DEPTH)
    return needed
end

# Whether the layer is to be told that there are no images of `format` for
# `usage`: the window does not have the format for that.
function _image_refused(record::LayeredInstance, format::UInt32, tiling::UInt32, usage::UInt32)
    formats = record.formats
    formats === nothing && return false
    has = tiling == UInt32(VK_IMAGE_TILING_OPTIMAL) ? _format_uses(formats, format) : UInt32(0)
    return _usage_format_uses(usage) & ~has != 0
end

function _bottom_get_format_properties(physical_device::Ptr{Cvoid}, format::UInt32, out::Ptr{Cvoid})::Cvoid
    record = _layered_instance(_first_word(physical_device))
    record === nothing && return
    get = _proc(record.below, record.instance, "vkGetPhysicalDeviceFormatProperties")
    get == C_NULL && return
    ccall(get, Cvoid, (Ptr{Cvoid}, UInt32, Ptr{Cvoid}), physical_device, format, out)
    _limit_features!(record, format, Ptr{UInt32}(out + FORMAT_LINEAR), Ptr{UInt32}(out + FORMAT_OPTIMAL))
    return
end

function _bottom_get_format_properties2(physical_device::Ptr{Cvoid}, format::UInt32, out::Ptr{Cvoid})::Cvoid
    record = _layered_instance(_first_word(physical_device))
    record === nothing && return
    # One function under two names, since Vulkan 1.1.
    get = _proc(record.below, record.instance, "vkGetPhysicalDeviceFormatProperties2")
    get == C_NULL && (get = _proc(record.below, record.instance, "vkGetPhysicalDeviceFormatProperties2KHR"))
    get == C_NULL && return
    ccall(get, Cvoid, (Ptr{Cvoid}, UInt32, Ptr{Cvoid}), physical_device, format, out)
    properties = out + FORMAT_2_PROPERTIES
    _limit_features!(record, format, Ptr{UInt32}(properties + FORMAT_LINEAR), Ptr{UInt32}(properties + FORMAT_OPTIMAL))
    # The same features again, with those that Vulkan 1.3 added, where they are asked for.
    node = unsafe_load(Ptr{Ptr{Cvoid}}(out + FORMAT_2_NEXT))
    while node != C_NULL
        unsafe_load(Ptr{UInt32}(node)) == UInt32(VK_STRUCTURE_TYPE_FORMAT_PROPERTIES_3) &&
            _limit_features!(record, format, Ptr{UInt64}(node + FORMAT_3_LINEAR), Ptr{UInt64}(node + FORMAT_3_OPTIMAL))
        node = unsafe_load(Ptr{Ptr{Cvoid}}(node + FORMAT_3_NEXT))     # where `pNext` is in every structure
    end
    return
end

function _bottom_get_image_format_properties(physical_device::Ptr{Cvoid}, format::UInt32, type::UInt32,
                                             tiling::UInt32, usage::UInt32, flags::UInt32,
                                             out::Ptr{Cvoid})::Int32
    record = _layered_instance(_first_word(physical_device))
    record === nothing && return VK_ERROR_INITIALIZATION_FAILED
    get = _proc(record.below, record.instance, "vkGetPhysicalDeviceImageFormatProperties")
    get == C_NULL && return VK_ERROR_INITIALIZATION_FAILED
    result = ccall(get, VkResult, (Ptr{Cvoid}, UInt32, UInt32, UInt32, UInt32, UInt32, Ptr{Cvoid}),
                   physical_device, format, type, tiling, usage, flags, out)
    result == VK_SUCCESS && _image_refused(record, format, tiling, usage) && return VK_ERROR_FORMAT_NOT_SUPPORTED
    return result
end

function _bottom_get_image_format_properties2(physical_device::Ptr{Cvoid}, info::Ptr{Cvoid},
                                              out::Ptr{Cvoid})::Int32
    record = _layered_instance(_first_word(physical_device))
    record === nothing && return VK_ERROR_INITIALIZATION_FAILED
    get = _proc(record.below, record.instance, "vkGetPhysicalDeviceImageFormatProperties2")
    get == C_NULL && (get = _proc(record.below, record.instance, "vkGetPhysicalDeviceImageFormatProperties2KHR"))
    get == C_NULL && return VK_ERROR_INITIALIZATION_FAILED
    result = ccall(get, VkResult, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}), physical_device, info, out)
    result == VK_SUCCESS && info != C_NULL && _image_refused(record,
        unsafe_load(Ptr{UInt32}(info + IMAGE_FORMAT_INFO_FORMAT)),
        unsafe_load(Ptr{UInt32}(info + IMAGE_FORMAT_INFO_TILING)),
        unsafe_load(Ptr{UInt32}(info + IMAGE_FORMAT_INFO_USAGE))) && return VK_ERROR_FORMAT_NOT_SUPPORTED
    return result
end

function _bottom_create_device(physical_device::Ptr{Cvoid}, info::Ptr{Cvoid}, allocator::Ptr{Cvoid},
                               out::Ptr{Ptr{Cvoid}})::Int32
    record = _layered_instance(_first_word(physical_device))
    record === nothing && return VK_ERROR_INITIALIZATION_FAILED
    sType = VK_STRUCTURE_TYPE_LOADER_DEVICE_CREATE_INFO
    link = _take_link(info, sType)
    link == C_NULL && return VK_ERROR_INITIALIZATION_FAILED
    device_proc = unsafe_load(Ptr{VkLayerDeviceLink}(link)).pfnNextGetDeviceProcAddr
    create = _proc(record.below, record.instance, "vkCreateDevice")
    (create == C_NULL || device_proc == C_NULL) && return VK_ERROR_INITIALIZATION_FAILED
    list = _proc(record.below, record.instance, "vkEnumerateDeviceExtensionProperties")
    offered = _extension_names((count, properties) ->
        ccall(list, VkResult, (Ptr{Cvoid}, Cstring, Ptr{UInt32}, Ptr{VkExtensionProperties}),
              physical_device, C_NULL, count, properties), list)
    dropped = _kept_from_below(record.device_extensions, offered)
    result = _for_below(info, DEVICE_CREATE_INFO, sType, record.loader, dropped) do stripped
        ccall(create, VkResult, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}),
              physical_device, stripped, allocator, out)
    end
    (result == VK_SUCCESS && !record.loader) || return result
    word = Libc.malloc(sizeof(Ptr{Cvoid}))
    _stamp!(unsafe_load(out), word)
    @lock LAYER_LOCK LAYERED_DEVICES[word] = LayeredDevice(device_proc)
    return result
end

# --- The bottom of a device, over a driver on its own.

# The `vkGetDeviceProcAddr` under the layer. The functions that hand out a
# queue or a command buffer are the bottom's; the rest are the driver's.
function _bottom_device_proc(device::Ptr{Cvoid}, name::Cstring)::Ptr{Cvoid}
    device == C_NULL && return C_NULL
    record = _layered_device(_first_word(device))
    record === nothing && return C_NULL
    below = ccall(record.get_proc_addr, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring), device, name)
    below == C_NULL && return C_NULL
    text = unsafe_string(name)
    text == "vkGetDeviceProcAddr" &&
        return @cfunction(_bottom_device_proc, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring))
    text == "vkDestroyDevice" &&
        return @cfunction(_bottom_destroy_device, Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}))
    text == "vkGetDeviceQueue" &&
        return @cfunction(_bottom_get_device_queue, Cvoid, (Ptr{Cvoid}, UInt32, UInt32, Ptr{Ptr{Cvoid}}))
    text == "vkGetDeviceQueue2" &&
        return @cfunction(_bottom_get_device_queue2, Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}))
    text == "vkAllocateCommandBuffers" &&
        return @cfunction(_bottom_allocate_command_buffers, Int32, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}))
    return below
end

# The driver's function `name` of `device`; a null pointer if the device is
# not one of ours.
function _device_proc(device::Ptr{Cvoid}, name::String)
    record = _layered_device(_first_word(device))
    record === nothing && return C_NULL
    return _proc(record.get_proc_addr, device, name)
end

function _bottom_destroy_device(device::Ptr{Cvoid}, allocator::Ptr{Cvoid})::Cvoid
    device == C_NULL && return
    word = _first_word(device)
    destroy = _device_proc(device, "vkDestroyDevice")
    @lock LAYER_LOCK delete!(LAYERED_DEVICES, word)
    destroy == C_NULL && return
    ccall(destroy, Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}), device, allocator)
    Libc.free(word)
    return
end

function _bottom_get_device_queue(device::Ptr{Cvoid}, family::UInt32, index::UInt32,
                                  out::Ptr{Ptr{Cvoid}})::Cvoid
    get = _device_proc(device, "vkGetDeviceQueue")
    get == C_NULL && return
    ccall(get, Cvoid, (Ptr{Cvoid}, UInt32, UInt32, Ptr{Ptr{Cvoid}}), device, family, index, out)
    _stamp!(unsafe_load(out), _first_word(device))
    return
end

function _bottom_get_device_queue2(device::Ptr{Cvoid}, info::Ptr{Cvoid}, out::Ptr{Ptr{Cvoid}})::Cvoid
    get = _device_proc(device, "vkGetDeviceQueue2")
    get == C_NULL && return
    ccall(get, Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}), device, info, out)
    _stamp!(unsafe_load(out), _first_word(device))
    return
end

function _bottom_allocate_command_buffers(device::Ptr{Cvoid}, info::Ptr{Cvoid},
                                          out::Ptr{Ptr{Cvoid}})::Int32
    allocate = _device_proc(device, "vkAllocateCommandBuffers")
    allocate == C_NULL && return VK_ERROR_INITIALIZATION_FAILED
    result = ccall(allocate, VkResult, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}), device, info, out)
    result == VK_SUCCESS || return result
    for i in 1:unsafe_load(Ptr{UInt32}(info + COMMAND_BUFFER_COUNT))
        _stamp!(unsafe_load(out, i), _first_word(device))
    end
    return result
end
