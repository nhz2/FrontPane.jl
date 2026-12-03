# PROTOTYPE: the Vulkan validation layer without a Vulkan loader.
#
# A layer sits between the application and the driver. Putting it there is
# the loader's work; here FrontPane does that work itself, for this one layer:
#
#     FrontPane -> top (here) -> validation layer -> bottom (here) -> driver
#
# - The top hands the layer, with `vkCreateInstance` and `vkCreateDevice`,
#   where the functions below it are found (the "link" structures of the
#   loader's layer interface, vk_layer.h).
# - The bottom does what a loader does to the objects a driver makes. A layer
#   tells instances and devices apart by the first word of an instance, a
#   physical device, a device, a queue and a command buffer, which a driver
#   leaves for the loader to fill in. So each instance and each device gets a
#   word of its own, written into everything that belongs to it.
#   Over the system's loader, which fills that word in itself, the bottom
#   only takes the link structures out again before the loader is called.
#
# What it is used for is decided in `_driver` (drivers.jl): software windows
# with validation use it whenever the layer's library is found. The
# environment variable FRONTPANE_LAYER_CHAIN=off turns it off, and =loader
# also uses it for GPU windows, over the system's loader.
#
# State of the prototype: with layer 1.3.275 on Linux x86_64, the whole test
# suite passes under validation over Lavapipe, and a headless window on a GPU
# works over the system's loader (1.3.275).
#
# Why it is done this way:
#
# - The aim is that `validation = true` works with nothing installed: the
#   layer is to come with FrontPane, as Lavapipe and MoltenVK do. Otherwise
#   the layers come from a package of the system on Linux and from the Vulkan
#   SDK on Windows and macOS, and a software window is only validated where
#   the system's loader is of version 1.3.234 or newer. That matters most to
#   whoever cannot install anything, or does not know to: a test run on a
#   fresh machine, or an AI agent writing Vulkan code, for whom the layer's
#   messages are the only sign of a call that is wrong and fails silently.
# - A real loader (the system's, or Vulkan_Loader_jll, which is new enough)
#   was the other way. A loader can be handed a driver, but not a layer: it
#   only finds layers in the folders of the system and through an environment
#   variable (VK_ADD_LAYER_PATH), which it reads again at every
#   `vkCreateInstance` and `vkEnumerateInstance*`. It was not chosen: the
#   variable changes the whole process, which drivers.jl avoids for drivers;
#   setting it while other threads read the environment is not safe in C on
#   Linux and macOS, and no lock of ours covers the readers in other
#   libraries; and the loader ignores it in a process with elevated rights.
#   Had it been chosen, it would have been set once, at the first window
#   with validation, and left set, not in `__init__`.
# - What is relied on instead is the interface between loader and layer
#   (vk_layer.h, LoaderLayerInterface.md in Vulkan-Loader), which has a
#   version that is negotiated and has to stay compatible, and the rule that
#   the first word of a dispatchable object is the loader's. The layer is to
#   be an artifact of a version chosen here, so if the part of a loader that
#   is played here falls short of what a newer layer asks, the tests under
#   validation show it when the version is changed, not a user's machine.
# - The loader is only ever called as an application would call it. The link
#   structures have types reserved for the loader
#   (VK_STRUCTURE_TYPE_LOADER_INSTANCE_CREATE_INFO and ..._DEVICE_CREATE_INFO),
#   and what a loader does with ones it did not make is not specified. The
#   current one passes them through, but they are taken out all the same.
# - The same layer is meant for GPU windows too, over the system's loader,
#   so that nothing has to be installed for them either. Until that has been
#   tried on more machines it is behind FRONTPANE_LAYER_CHAIN=loader.
#
# TO DO before this is more than a prototype:
#
# 1. Take the layer from an artifact (lazy: it is large, and only for
#    development) instead of the library installed on the system
#    (`_validation_layer_entry`). Needs a Yggdrasil recipe first.
# 2. Proper structure definitions for what is now written as words of 64 bits
#    (VkNegotiateLayerInterface, VkLayerInstanceCreateInfo, VkLayerInstanceLink,
#    VkLayerDeviceCreateInfo, VkLayerDeviceLink, and the offsets into
#    VkInstanceCreateInfo, VkDeviceCreateInfo, VkCommandBufferAllocateInfo and
#    VkPhysicalDeviceGroupProperties). The functions that hand out an
#    instance, physical device, device, queue or command buffer could be found
#    in vk.xml rather than listed by hand.
# 3. The bottom over a driver is written for Lavapipe only (`LAVAPIPE_ENTRY`).
#    Make it take MoltenVK too, and test it on macOS.
# 4. Over the system's loader, a `LayeredInstance` is never removed when its
#    instance is destroyed: wrap `vkDestroyInstance` there too.
# 5. Run it with a window on screen and a GPU (surface and swapchain through
#    the layer); so far only headless windows were tried.
# 6. Then: the README and the `open_window` docstring (what `validation = true`
#    needs), the CHANGELOG, and tests that validation reports an error.

const VALIDATION_LAYER_NAMES = Sys.iswindows() ? ["VkLayer_khronos_validation.dll"] :
                               Sys.isapple() ? ["libVkLayer_khronos_validation.dylib"] :
                               ["libVkLayer_khronos_validation.so"]
const VALIDATION_LAYER_ENTRY = Ref{Ptr{Cvoid}}(C_NULL)       # the layer's `vkGetInstanceProcAddr`
const VALIDATION_LAYER_LOOKED = Ref(false)

# The layer's `vkGetInstanceProcAddr`, or a null pointer if there is no layer.
function _validation_layer_entry()
    @lock DRIVER_LOCK begin
        if !VALIDATION_LAYER_LOOKED[]
            VALIDATION_LAYER_LOOKED[] = true
            for name in VALIDATION_LAYER_NAMES
                handle = Libdl.dlopen(name, Libdl.RTLD_LAZY; throw_error = false)
                handle === nothing && continue
                negotiate = Libdl.dlsym(handle, :vkNegotiateLoaderLayerInterfaceVersion; throw_error = false)
                negotiate === nothing && continue
                # VkNegotiateLayerInterface: sType, pNext, version, then three functions.
                interface = UInt64[1, 0, 2, 0, 0, 0]
                ccall(negotiate, Int32, (Ptr{UInt64},), interface) == 0 || continue
                interface[4] == 0 && continue
                VALIDATION_LAYER_ENTRY[] = Ptr{Cvoid}(interface[4])
                break
            end
        end
        return VALIDATION_LAYER_ENTRY[]
    end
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
function _bottom_get_device_queue end
function _bottom_get_device_queue2 end
function _bottom_instance_proc end
function _loader_instance_proc end
function _loader_create_instance end
function _loader_create_device end
function _layer_no_physical_device_proc end
function _layer_set_loader_data end
function _top_create_device_1 end
function _top_create_device_2 end
function _top_create_instance_1 end
function _top_create_instance_2 end
function _top_instance_proc_1 end
function _top_instance_proc_2 end

mutable struct LayeredInstance
    const instance::Ptr{Cvoid}
    const key::Ptr{Cvoid}               # the word of its own, to free; null if the loader below made it
    create_device::Ptr{Cvoid}           # the layer's `vkCreateDevice`
end
struct LayeredDevice
    get_proc_addr::Ptr{Cvoid}           # the driver's `vkGetDeviceProcAddr`
end
# By the first word of the instance or device.
const LAYERED_INSTANCES = Dict{Ptr{Cvoid},LayeredInstance}()
const LAYERED_DEVICES = Dict{Ptr{Cvoid},LayeredDevice}()
const LAYER_LOCK = ReentrantLock()

_first_word(object::Ptr{Cvoid}) = unsafe_load(Ptr{Ptr{Cvoid}}(object))
_stamp!(object::Ptr{Cvoid}, key::Ptr{Cvoid}) =
    object == C_NULL ? nothing : unsafe_store!(Ptr{Ptr{Cvoid}}(object), key)
_proc(entry::Ptr{Cvoid}, object::Ptr{Cvoid}, name::String) =
    ccall(entry, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring), object, name)
_layered_instance(key::Ptr{Cvoid}) = @lock LAYER_LOCK LAYERED_INSTANCES[key]
_layered_device(key::Ptr{Cvoid}) = @lock LAYER_LOCK LAYERED_DEVICES[key]

const VK_LAYER_CREATE_INFO_INSTANCE, VK_LAYER_CREATE_INFO_DEVICE = 47, 48    # the loader's sTypes
const VK_LAYER_LINK_INFO, VK_LAYER_DATA_CALLBACK = 0, 1

# What a layer calls to have the loader fill in an object it made itself.
function _layer_set_loader_data(parent::Ptr{Cvoid}, object::Ptr{Cvoid})::Int32
    _stamp!(object, _first_word(parent))
    return 0
end
_layer_no_physical_device_proc(::Ptr{Cvoid}, ::Cstring)::Ptr{Cvoid} = C_NULL

# --- The bottom: what the layer calls, over a driver that has no loader.

function _bottom_instance_proc(instance::Ptr{Cvoid}, name::Cstring)::Ptr{Cvoid}
    text = unsafe_string(name)
    text == "vkGetInstanceProcAddr" &&
        return @cfunction(_bottom_instance_proc, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring))
    text == "vkGetDeviceProcAddr" &&
        return @cfunction(_bottom_device_proc, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring))
    text == "vkCreateInstance" &&
        return @cfunction(_bottom_create_instance, Int32, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}))
    text == "vkDestroyInstance" &&
        return @cfunction(_bottom_destroy_instance, Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}))
    text == "vkEnumeratePhysicalDevices" &&
        return @cfunction(_bottom_enumerate_physical_devices, Int32, (Ptr{Cvoid}, Ptr{UInt32}, Ptr{Ptr{Cvoid}}))
    (text == "vkEnumeratePhysicalDeviceGroups" || text == "vkEnumeratePhysicalDeviceGroupsKHR") &&
        return @cfunction(_bottom_enumerate_physical_device_groups, Int32, (Ptr{Cvoid}, Ptr{UInt32}, Ptr{UInt8}))
    text == "vkCreateDevice" &&
        return @cfunction(_bottom_create_device, Int32, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}))
    return ccall(LAVAPIPE_ENTRY[], Ptr{Cvoid}, (Ptr{Cvoid}, Cstring), instance, name)
end

function _bottom_create_instance(info::Ptr{Cvoid}, allocator::Ptr{Cvoid}, out::Ptr{Ptr{Cvoid}})::Int32
    result = ccall(_proc(LAVAPIPE_ENTRY[], C_NULL, "vkCreateInstance"), Int32,
                   (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}), info, allocator, out)
    result == 0 || return result
    instance = unsafe_load(out)
    key = Libc.malloc(8)
    _stamp!(instance, key)
    @lock LAYER_LOCK LAYERED_INSTANCES[key] = LayeredInstance(instance, key, C_NULL)
    return result
end

function _bottom_destroy_instance(instance::Ptr{Cvoid}, allocator::Ptr{Cvoid})::Cvoid
    instance == C_NULL && return
    key = _first_word(instance)
    ccall(_proc(LAVAPIPE_ENTRY[], instance, "vkDestroyInstance"), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}), instance, allocator)
    @lock LAYER_LOCK delete!(LAYERED_INSTANCES, key)
    Libc.free(key)
    return
end

function _bottom_enumerate_physical_devices(instance::Ptr{Cvoid}, count::Ptr{UInt32}, devices::Ptr{Ptr{Cvoid}})::Int32
    result = ccall(_proc(LAVAPIPE_ENTRY[], instance, "vkEnumeratePhysicalDevices"), Int32,
                   (Ptr{Cvoid}, Ptr{UInt32}, Ptr{Ptr{Cvoid}}), instance, count, devices)
    if devices != C_NULL && (result == 0 || result == 5)             # VK_SUCCESS, VK_INCOMPLETE
        for i in 1:unsafe_load(count)
            _stamp!(unsafe_load(devices, i), _first_word(instance))
        end
    end
    return result
end

function _bottom_enumerate_physical_device_groups(instance::Ptr{Cvoid}, count::Ptr{UInt32}, groups::Ptr{UInt8})::Int32
    result = ccall(_proc(LAVAPIPE_ENTRY[], instance, "vkEnumeratePhysicalDeviceGroups"), Int32,
                   (Ptr{Cvoid}, Ptr{UInt32}, Ptr{UInt8}), instance, count, groups)
    if groups != C_NULL && (result == 0 || result == 5)
        for i in 1:unsafe_load(count)
            group = groups + 288 * (i - 1)                           # VkPhysicalDeviceGroupProperties
            for d in 1:unsafe_load(Ptr{UInt32}(group + 16))
                _stamp!(unsafe_load(Ptr{Ptr{Cvoid}}(group + 24), d), _first_word(instance))
            end
        end
    end
    return result
end

function _bottom_create_device(physical_device::Ptr{Cvoid}, info::Ptr{Cvoid}, allocator::Ptr{Cvoid},
                               out::Ptr{Ptr{Cvoid}})::Int32
    instance = _layered_instance(_first_word(physical_device)).instance
    result = ccall(_proc(LAVAPIPE_ENTRY[], instance, "vkCreateDevice"), Int32,
                   (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}), physical_device, info, allocator, out)
    result == 0 || return result
    key = Libc.malloc(8)
    _stamp!(unsafe_load(out), key)
    @lock LAYER_LOCK LAYERED_DEVICES[key] = LayeredDevice(_proc(LAVAPIPE_ENTRY[], instance, "vkGetDeviceProcAddr"))
    return result
end

function _bottom_device_proc(device::Ptr{Cvoid}, name::Cstring)::Ptr{Cvoid}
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
        return @cfunction(_bottom_allocate_command_buffers, Int32, (Ptr{Cvoid}, Ptr{UInt8}, Ptr{Ptr{Cvoid}}))
    return ccall(_layered_device(_first_word(device)).get_proc_addr, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring), device, name)
end

_device_proc(device::Ptr{Cvoid}, name::String) =
    _proc(_layered_device(_first_word(device)).get_proc_addr, device, name)

function _bottom_destroy_device(device::Ptr{Cvoid}, allocator::Ptr{Cvoid})::Cvoid
    device == C_NULL && return
    key = _first_word(device)
    ccall(_device_proc(device, "vkDestroyDevice"), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}), device, allocator)
    @lock LAYER_LOCK delete!(LAYERED_DEVICES, key)
    Libc.free(key)
    return
end

function _bottom_get_device_queue(device::Ptr{Cvoid}, family::UInt32, index::UInt32, out::Ptr{Ptr{Cvoid}})::Cvoid
    ccall(_device_proc(device, "vkGetDeviceQueue"), Cvoid, (Ptr{Cvoid}, UInt32, UInt32, Ptr{Ptr{Cvoid}}),
          device, family, index, out)
    _stamp!(unsafe_load(out), _first_word(device))
    return
end

function _bottom_get_device_queue2(device::Ptr{Cvoid}, info::Ptr{Cvoid}, out::Ptr{Ptr{Cvoid}})::Cvoid
    ccall(_device_proc(device, "vkGetDeviceQueue2"), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}),
          device, info, out)
    _stamp!(unsafe_load(out), _first_word(device))
    return
end

function _bottom_allocate_command_buffers(device::Ptr{Cvoid}, info::Ptr{UInt8}, out::Ptr{Ptr{Cvoid}})::Int32
    result = ccall(_device_proc(device, "vkAllocateCommandBuffers"), Int32, (Ptr{Cvoid}, Ptr{UInt8}, Ptr{Ptr{Cvoid}}),
                   device, info, out)
    result == 0 || return result
    for i in 1:unsafe_load(Ptr{UInt32}(info + 28))                   # commandBufferCount
        _stamp!(unsafe_load(out, i), _first_word(device))
    end
    return result
end

# --- The bottom over the system's loader. The loader fills in the first word
# of its objects itself. All that is done here is to take the link structures
# out again before the loader is called: they are for the layer, and their
# type is reserved, so the loader is only ever called as an application would.

# Call `f` with a copy of the structure at `info` (of `words` words) whose
# chain has no structure of the type `link`.
function _without_links(f::F, info::Ptr{Cvoid}, words::Int, link::Int) where {F}
    copy = Base.copy(unsafe_wrap(Array, Ptr{UInt64}(info), words))
    undo = Tuple{Ptr{UInt64},UInt64}[]
    GC.@preserve copy begin
        at = pointer(copy, 2)                                        # the `pNext` that leads to `node`
        node = unsafe_load(at)
        while node != 0
            next = unsafe_load(Ptr{UInt64}(node + 8))
            if unsafe_load(Ptr{UInt32}(node)) == link
                push!(undo, (at, node))
                unsafe_store!(at, next)
            else
                at = Ptr{UInt64}(node + 8)
            end
            node = next
        end
        result = f(pointer(copy))
        for (at, node) in Iterators.reverse(undo)
            unsafe_store!(at, node)
        end
        return result
    end
end

function _loader_create_instance(info::Ptr{Cvoid}, allocator::Ptr{Cvoid}, out::Ptr{Ptr{Cvoid}})::Int32
    create = _proc(SYSTEM_LOADER_ENTRY[], C_NULL, "vkCreateInstance")
    return _without_links(info, 8, VK_LAYER_CREATE_INFO_INSTANCE) do stripped
        ccall(create, Int32, (Ptr{UInt64}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}), stripped, allocator, out)
    end
end

function _loader_create_device(physical_device::Ptr{Cvoid}, info::Ptr{Cvoid}, allocator::Ptr{Cvoid},
                               out::Ptr{Ptr{Cvoid}})::Int32
    instance = _layered_instance(_first_word(physical_device)).instance
    create = _proc(SYSTEM_LOADER_ENTRY[], instance, "vkCreateDevice")
    return _without_links(info, 9, VK_LAYER_CREATE_INFO_DEVICE) do stripped
        ccall(create, Int32, (Ptr{Cvoid}, Ptr{UInt64}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}), physical_device, stripped, allocator, out)
    end
end

function _loader_instance_proc(instance::Ptr{Cvoid}, name::Cstring)::Ptr{Cvoid}
    text = unsafe_string(name)
    text == "vkGetInstanceProcAddr" &&
        return @cfunction(_loader_instance_proc, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring))
    text == "vkCreateInstance" &&
        return @cfunction(_loader_create_instance, Int32, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}))
    text == "vkCreateDevice" &&
        return @cfunction(_loader_create_device, Int32, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}))
    return ccall(SYSTEM_LOADER_ENTRY[], Ptr{Cvoid}, (Ptr{Cvoid}, Cstring), instance, name)
end

# --- The top: what FrontPane calls. `below` is the driver (1: Lavapipe on its
# own) or the loader (2) under the layer.

_below_entry(below::Int) = below == 1 ? LAVAPIPE_ENTRY[] : SYSTEM_LOADER_ENTRY[]
# Where the layer finds the functions below it.
_below_instance_proc(below::Int) = below == 1 ?
    @cfunction(_bottom_instance_proc, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring)) :
    @cfunction(_loader_instance_proc, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring))

function _top_instance_proc(below::Int, instance::Ptr{Cvoid}, name::Cstring)
    text = unsafe_string(name)
    text == "vkCreateInstance" && return below == 1 ?
        @cfunction(_top_create_instance_1, Int32, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}})) :
        @cfunction(_top_create_instance_2, Int32, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}))
    text == "vkCreateDevice" && return below == 1 ?
        @cfunction(_top_create_device_1, Int32, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}})) :
        @cfunction(_top_create_device_2, Int32, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}))
    # What can be asked before there is an instance is answered from below.
    instance == C_NULL && return ccall(_below_entry(below), Ptr{Cvoid}, (Ptr{Cvoid}, Cstring), C_NULL, name)
    return ccall(VALIDATION_LAYER_ENTRY[], Ptr{Cvoid}, (Ptr{Cvoid}, Cstring), instance, name)
end
_top_instance_proc_1(instance::Ptr{Cvoid}, name::Cstring)::Ptr{Cvoid} = _top_instance_proc(1, instance, name)
_top_instance_proc_2(instance::Ptr{Cvoid}, name::Cstring)::Ptr{Cvoid} = _top_instance_proc(2, instance, name)

# The `vkGetInstanceProcAddr` of the validation layer over the driver or loader.
_layered_entry(below::Int) = below == 1 ?
    @cfunction(_top_instance_proc_1, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring)) :
    @cfunction(_top_instance_proc_2, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring))

function _top_create_instance(below::Int, info::Ptr{Cvoid}, allocator::Ptr{Cvoid}, out::Ptr{Ptr{Cvoid}})
    layer = VALIDATION_LAYER_ENTRY[]
    copy = unsafe_wrap(Array, Ptr{UInt64}(info), 8) |> Base.copy     # VkInstanceCreateInfo
    link = UInt64[0, UInt(_below_instance_proc(below)),
                  UInt(@cfunction(_layer_no_physical_device_proc, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring)))]
    callback = UInt64[VK_LAYER_CREATE_INFO_INSTANCE, copy[2], VK_LAYER_DATA_CALLBACK,
                      UInt(@cfunction(_layer_set_loader_data, Int32, (Ptr{Cvoid}, Ptr{Cvoid}))), 0]
    links = UInt64[VK_LAYER_CREATE_INFO_INSTANCE, UInt(pointer(callback)), VK_LAYER_LINK_INFO,
                   UInt(pointer(link)), 0]
    copy[2] = UInt(pointer(links))
    result = GC.@preserve link callback links ccall(_proc(layer, C_NULL, "vkCreateInstance"), Int32,
        (Ptr{UInt64}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}), copy, allocator, out)
    result == 0 || return result
    instance = unsafe_load(out)
    @lock LAYER_LOCK begin
        record = get!(() -> LayeredInstance(instance, C_NULL, C_NULL), LAYERED_INSTANCES, _first_word(instance))
        record.create_device = _proc(layer, instance, "vkCreateDevice")
    end
    return result
end
_top_create_instance_1(info::Ptr{Cvoid}, allocator::Ptr{Cvoid}, out::Ptr{Ptr{Cvoid}})::Int32 =
    _top_create_instance(1, info, allocator, out)
_top_create_instance_2(info::Ptr{Cvoid}, allocator::Ptr{Cvoid}, out::Ptr{Ptr{Cvoid}})::Int32 =
    _top_create_instance(2, info, allocator, out)

function _top_create_device(below::Int, physical_device::Ptr{Cvoid}, info::Ptr{Cvoid},
                            allocator::Ptr{Cvoid}, out::Ptr{Ptr{Cvoid}})
    record = _layered_instance(_first_word(physical_device))
    copy = unsafe_wrap(Array, Ptr{UInt64}(info), 9) |> Base.copy     # VkDeviceCreateInfo
    device_proc = below == 1 ? @cfunction(_bottom_device_proc, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring)) :
                               _proc(SYSTEM_LOADER_ENTRY[], record.instance, "vkGetDeviceProcAddr")
    link = UInt64[0, UInt(_below_instance_proc(below)), UInt(device_proc)]
    callback = UInt64[VK_LAYER_CREATE_INFO_DEVICE, copy[2], VK_LAYER_DATA_CALLBACK,
                      UInt(@cfunction(_layer_set_loader_data, Int32, (Ptr{Cvoid}, Ptr{Cvoid})))]
    links = UInt64[VK_LAYER_CREATE_INFO_DEVICE, UInt(pointer(callback)), VK_LAYER_LINK_INFO, UInt(pointer(link))]
    copy[2] = UInt(pointer(links))
    return GC.@preserve link callback links ccall(record.create_device, Int32,
        (Ptr{Cvoid}, Ptr{UInt64}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}), physical_device, copy, allocator, out)
end
_top_create_device_1(physical_device::Ptr{Cvoid}, info::Ptr{Cvoid}, allocator::Ptr{Cvoid},
                     out::Ptr{Ptr{Cvoid}})::Int32 = _top_create_device(1, physical_device, info, allocator, out)
_top_create_device_2(physical_device::Ptr{Cvoid}, info::Ptr{Cvoid}, allocator::Ptr{Cvoid},
                     out::Ptr{Ptr{Cvoid}})::Int32 = _top_create_device(2, physical_device, info, allocator, out)
