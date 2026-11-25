# Helpers for calling Vulkan's C API.
#
# OpenWindows calls Vulkan through `LibVulkan` (libvulkan.jl): the C
# structures, constants and one thin `ccall` wrapper per function, with the
# names of the C API, made from Vulkan's registry. That is plain data and plain calls, which keeps every call something
# the compiler can resolve ahead of time (`juliac --trim`). They are called
# with a window as their first argument, which says which driver the call
# goes to (see "Which driver a call goes to" below): not every window has a
# Vulkan loader to call by name.
#
# The C API is repetitive in four ways, and there is one macro for each:
#
# - every fallible function returns a `VkResult` to check: `@vkcheck`;
# - most functions return what they make through a last pointer argument:
#   `@vkout`;
# - lists are fetched with two calls, one for the length: `@vklist`;
# - structures have a type tag and many fields that are usually zero:
#   `@vkstruct`.
#
# Applications that draw their own scene can use them too; they are public.

"""
    OpenWindows.vulkan_result_name(code) -> String

The name of a `VkResult`, such as `"VK_ERROR_DEVICE_LOST"`; the number, for
the rare ones that are not listed here.
"""
function vulkan_result_name(code::Integer)
    code == 0 && return "VK_SUCCESS"
    code == 1 && return "VK_NOT_READY"
    code == 2 && return "VK_TIMEOUT"
    code == 5 && return "VK_INCOMPLETE"
    code == -1 && return "VK_ERROR_OUT_OF_HOST_MEMORY"
    code == -2 && return "VK_ERROR_OUT_OF_DEVICE_MEMORY"
    code == -3 && return "VK_ERROR_INITIALIZATION_FAILED"
    code == -4 && return "VK_ERROR_DEVICE_LOST"
    code == -5 && return "VK_ERROR_MEMORY_MAP_FAILED"
    code == -6 && return "VK_ERROR_LAYER_NOT_PRESENT"
    code == -7 && return "VK_ERROR_EXTENSION_NOT_PRESENT"
    code == -8 && return "VK_ERROR_FEATURE_NOT_PRESENT"
    code == -9 && return "VK_ERROR_INCOMPATIBLE_DRIVER"
    code == -10 && return "VK_ERROR_TOO_MANY_OBJECTS"
    code == -11 && return "VK_ERROR_FORMAT_NOT_SUPPORTED"
    code == -12 && return "VK_ERROR_FRAGMENTED_POOL"
    code == -1000000000 && return "VK_ERROR_SURFACE_LOST_KHR"
    code == -1000000001 && return "VK_ERROR_NATIVE_WINDOW_IN_USE_KHR"
    code == 1000001003 && return "VK_SUBOPTIMAL_KHR"
    code == -1000001004 && return "VK_ERROR_OUT_OF_DATE_KHR"
    code == -1000011001 && return "VK_ERROR_VALIDATION_FAILED_EXT"
    code == -1000069000 && return "VK_ERROR_OUT_OF_POOL_MEMORY"
    return string("VkResult ", Int(code))
end
vulkan_result_name(code::VkResult) = vulkan_result_name(Int32(code))

@noinline _vk_fail(name::String, code::VkResult) =
    error(string("Vulkan: ", name, " failed with ", vulkan_result_name(code)))

# Error codes are negative; the others say how a call succeeded.
_vk_checked(code::VkResult, name::String) = Int32(code) < 0 ? _vk_fail(name, code) : code
_vk_checked(::Nothing, ::String) = nothing     # the function returns nothing to check

function _vk_call_name(call, macro_name::String)
    Meta.isexpr(call, :call) ||
        error("`", macro_name, "` takes a call of a Vulkan function, such as `vkDeviceWaitIdle(window, device)`")
    name = call.args[1]
    return string(Meta.isexpr(name, :.) ? name.args[2].value : name)
end

"""
    OpenWindows.@vkcheck vkFunction(arguments...) -> VkResult

Call a Vulkan function and throw an error that names it if it returns an
error code. Codes that are not errors, such as `VK_SUBOPTIMAL_KHR`, are
returned.

```julia
@vkcheck vkDeviceWaitIdle(window, window.device)
```
"""
macro vkcheck(call)
    name = _vk_call_name(call, "@vkcheck")
    return :(_vk_checked($(esc(call)), $name))
end

"""
    OpenWindows.@vkout T vkFunction(arguments...) -> T

Call a Vulkan function that returns something of type `T` through its last
argument, a pointer, which is left out here. The call is checked like
[`@vkcheck`](@ref) does.

For several, such as command buffers, pass the array to fill yourself:
`buffers = Vector{VkCommandBuffer}(undef, n)`, then
`@vkcheck vkAllocateCommandBuffers(window, device, info, buffers)`.

For a structure that `@vkstruct` lays out, such as `VkPhysicalDeviceProperties2`,
the result is a [`VkChain`](@ref) with `sType` set and nothing chained to it.
To have structures chained to it filled in too, make it with `@vkstruct` and
call the function yourself:

```julia
properties = @vkstruct VkPhysicalDeviceProperties2(pNext = VkPhysicalDeviceVulkan12Properties())
vkGetPhysicalDeviceProperties2(window, physical_device, properties)
properties[VkPhysicalDeviceVulkan12Properties].maxUpdateAfterBindDescriptorsInAllPools
```

```julia
buffer = @vkout VkBuffer vkCreateBuffer(window, device, info, C_NULL)
requirements = @vkout VkMemoryRequirements vkGetBufferMemoryRequirements(window, device, buffer)
```
"""
macro vkout(T, call)
    name = _vk_call_name(call, "@vkout")
    out = gensym(:out)
    full = Expr(:call, map(esc, call.args)..., out)
    return quote
        local $out = _vk_out($(esc(T)))
        _vk_checked($full, $name)
        _vk_out_value($out)
    end
end

# The two-call idiom: ask how many there are, then ask for them. The number
# can change in between, in which case the second call says it was incomplete.
function _vk_list(f::F, ::Type{T}, name::String, arguments::Vararg{Any,N}) where {F,T,N}
    count = Ref{UInt32}(0)
    while true
        _vk_checked(f(arguments..., count, C_NULL), name)
        items = _vk_list_items(T, count[])
        code = _vk_checked(f(arguments..., count, items), name)
        code === VK_INCOMPLETE || return _vk_list_resize(items, count[])
    end
end

"""
    OpenWindows.@vklist T vkFunction(arguments...) -> Vector{T} or VkChain{T}

Call a Vulkan function that fills an array of `T`, leaving out its last two
arguments, the count and the array. For a structure that `@vkstruct` lays
out, such as `VkQueueFamilyProperties2`, the result is a [`VkChain`](@ref) of
that many, each with `sType` set; `list[i]` is a [`VkView`](@ref) of one. Functions that return a `VkResult` are
checked like [`@vkcheck`](@ref) does; those that return nothing work too.

```julia
devices = @vklist VkPhysicalDevice vkEnumeratePhysicalDevices(window, instance)
families = @vklist VkQueueFamilyProperties vkGetPhysicalDeviceQueueFamilyProperties(window, physical_device)
```
"""
macro vklist(T, call)
    name = _vk_call_name(call, "@vklist")
    return :(_vk_list($(esc(call.args[1])), $(esc(T)), $name, $(map(esc, call.args[2:end])...)))
end

# --- Which driver a call goes to.
#
# Vulkan's functions are found through a `vkGetInstanceProcAddr`, the entry
# point of a Vulkan loader or of a single driver (see drivers.jl). A loader
# exports the core functions by name and sorts out which driver a call is for;
# a driver used without one exports none. So every function is called through
# a pointer, from a table of them that each window has: `VulkanFunctions`.
# The table is filled when the window opens, in three steps, as Vulkan
# hands the pointers out: the global functions from the entry point, those
# of the instance once there is one, and those of the device, from
# `vkGetDeviceProcAddr`, once there is one. That also skips the loader's
# trampolines where there is a loader.
#
# Every function of `LibVulkan` gets a method that takes a window (or its
# `Graphics`, or a table) as its first argument and calls through the table
# (see `_define_vulkan_methods`):
#
#     vkCmdDraw(window, command_buffer, 3, 1, 0, 0)

# Which functions there are, and when each is handed out (see `LibVulkan.COMMANDS`).
const VK_COMMANDS = Symbol[c.name for c in LibVulkan.COMMANDS]
const VK_COMMAND_LEVELS = Int[c.level for c in LibVulkan.COMMANDS]
const VK_GLOBAL, VK_INSTANCE, VK_DEVICE = LibVulkan.GLOBAL, LibVulkan.INSTANCE, LibVulkan.DEVICE
const VK_COMMAND_INDEX = Dict(name => i for (i, name) in enumerate(VK_COMMANDS))

"""
    OpenWindows.VulkanFunctions

The Vulkan functions of one window's instance and device, as pointers, which
every call goes through. Each window has its own, filled in when it opens,
since different windows can be drawn by different drivers. Functions of
extensions that were not enabled are null pointers.
"""
struct VulkanFunctions
    entry::Ptr{Cvoid}                   # the `vkGetInstanceProcAddr` it was filled from
    pointers::Memory{Ptr{Cvoid}}        # in the order of `VK_COMMANDS`
end

function _vk_fill!(vk::VulkanFunctions, level::Int, lookup::F) where {F}
    for (i, name) in enumerate(VK_COMMANDS)
        VK_COMMAND_LEVELS[i] == level && (vk.pointers[i] = lookup(String(name)))
    end
    return vk
end

# The global functions, of the entry point `vkGetInstanceProcAddr`.
VulkanFunctions(entry::Ptr{Cvoid}) =
    _vk_fill!(VulkanFunctions(entry, fill!(Memory{Ptr{Cvoid}}(undef, length(VK_COMMANDS)), C_NULL)), VK_GLOBAL,
              name -> ccall(entry, Ptr{Cvoid}, (VkInstance, Cstring), VkInstance(C_NULL), name))

# Those of the instance. The device's are looked up through it too, for now:
# `vkGetDeviceProcAddr` is one of them.
function _vk_load_instance!(vk::VulkanFunctions, instance::VkInstance)
    lookup = name -> ccall(vk.entry, Ptr{Cvoid}, (VkInstance, Cstring), instance, name)
    _vk_fill!(vk, VK_INSTANCE, lookup)
    return _vk_fill!(vk, VK_DEVICE, lookup)
end

# Those of the device, from the device itself.
function _vk_load_device!(vk::VulkanFunctions, device::VkDevice)
    get_device_proc_addr = vk.pointers[VK_COMMAND_INDEX[:vkGetDeviceProcAddr]]
    return _vk_fill!(vk, VK_DEVICE,
                     name -> ccall(get_device_proc_addr, Ptr{Cvoid}, (VkDevice, Cstring), device, name))
end

@noinline _vk_missing_function(name::Symbol) =
    error("Vulkan: the driver has no `$name`; is the extension or version it belongs to enabled?")

_vk_table(vk::VulkanFunctions) = vk

@inline function _vk_pointer(x, i::Int, name::Symbol)
    p = @inbounds _vk_table(x).pointers[i]
    p == C_NULL && _vk_missing_function(name)
    return p
end

# A function by its name, for the few calls made with `ccall` directly. A null
# pointer if the driver has none.
_vk_function_or_null(x, name::Symbol) = _vk_table(x).pointers[VK_COMMAND_INDEX[name]]
_vk_function(x, name::Symbol) = _vk_pointer(x, VK_COMMAND_INDEX[name], name)

# The functions that can wait: for the GPU, for the display, or for a
# shader compiler. They are called GC-safe, so that a task on another thread
# that needs to collect garbage does not have to wait for them too. What they
# are passed stays rooted by `ccall`, and Julia's collector moves nothing, so
# their pointers stay good.
const VK_GC_SAFE_COMMANDS = Set{Symbol}([
    :vkWaitForFences, :vkWaitSemaphores, :vkWaitSemaphoresKHR, :vkQueueWaitIdle, :vkDeviceWaitIdle,
    :vkAcquireNextImageKHR, :vkAcquireNextImage2KHR, :vkQueuePresentKHR,
    :vkWaitForPresentKHR, :vkWaitForPresent2KHR,
    :vkQueueSubmit, :vkQueueSubmit2, :vkQueueSubmit2KHR, :vkQueueBindSparse,
    :vkGetQueryPoolResults, :vkGetSemaphoreCounterValue,
    :vkCreateGraphicsPipelines, :vkCreateComputePipelines, :vkCreateRayTracingPipelinesKHR,
    :vkCreateShadersEXT, :vkDeferredOperationJoinKHR, :vkBuildAccelerationStructuresKHR,
])

# For each function `vkF(a, b, ...)` of `LibVulkan`, the method
# `vkF(x::T, a, b, ...)` that calls it through `x`'s table. Defined once the
# types that have a table are.
function _define_vulkan_methods(@nospecialize(T))
    for (i, c) in enumerate(LibVulkan.COMMANDS)
        name = c.name
        pointer = :(_vk_pointer(x, $i, $(QuoteNode(name))))
        call = if name in VK_GC_SAFE_COMMANDS
            arguments = (Expr(:(::), p, t) for (p, t) in zip(c.parameters, c.types))
            Expr(:macrocall, Symbol("@ccall"), LineNumberNode(@__LINE__, Symbol(@__FILE__)),
                 Expr(:(=), :gc_safe, true), Expr(:(::), Expr(:call, Expr(:$, pointer), arguments...), c.result))
        else
            :(ccall($pointer, $(c.result), ($(c.types...),), $(c.parameters...)))
        end
        @eval @inline LibVulkan.$name(x::$T, $(c.parameters...)) = $call
    end
end

# --- Structures.

# Sixteen zero bytes, for C structures that are 16 bytes of zeros (a
# `VkClearColorValue`, X11's `XColor`).
const ZEROS_16 = Tuple(zeros(UInt8, 16))

# The value of a field that is not given: all bits zero.
@inline _vk_zero(::Type{T}) where {T<:Union{Integer,AbstractFloat}} = zero(T)
@inline _vk_zero(::Type{T}) where {T<:Ptr} = T(0)
@inline _vk_zero(::Type{T}) where {T<:VkHandle} = T(C_NULL)
@inline _vk_zero(::Type{T}) where {B,T<:VkEnum{B}} = reinterpret(T, zero(B))
@inline _vk_zero(::Type{NTuple{N,T}}) where {N,T} = ntuple(_ -> _vk_zero(T), Val(N))
function _vk_zero(::Type{T}) where {T}
    isbitstype(T) || throw(ArgumentError("cannot make a zeroed value of this type"))
    value = Ref{T}()
    ccall(:memset, Ptr{Cvoid}, (Ptr{Cvoid}, Cint, Csize_t), value, 0, sizeof(T))
    return value[]
end

# --- Small conversions.


# Vulkan packs versions into 32 bits.
_vk_version(major::Integer, minor::Integer, patch::Integer = 0) =
    (UInt32(major) << 22) | (UInt32(minor) << 12) | UInt32(patch)

_vk_version_text(version::UInt32) =
    string(version >> 22, ".", (version >> 12) & 0x3ff, ".", version & 0xfff)

# The two clear values a frame uses. `VkClearValue` is a C union, 16 bytes.
_vk_clear_color(color::NTuple{4,Float32}) = VkClearValue(reinterpret(NTuple{16,UInt8}, color))
_vk_clear_depth(depth::Float32, stencil::UInt32 = UInt32(0)) =
    VkClearValue(reinterpret(NTuple{16,UInt8}, (depth, stencil, UInt32(0), UInt32(0))))

"""
    OpenWindows.clear_value(red, green, blue, alpha = 1) -> VkClearValue
    OpenWindows.clear_value(depth; stencil = 0) -> VkClearValue

What an attachment is cleared to, the `clearValue` of a `VkRenderingAttachmentInfo`: a color,
its four numbers written to the attachment as they are, or a depth and a
stencil value. `VkClearValue` is a C union, which is why it takes a function
to make one.
"""
clear_value(red::Real, green::Real, blue::Real, alpha::Real = 1) =
    _vk_clear_color((Float32(red), Float32(green), Float32(blue), Float32(alpha)))
clear_value(depth::Real; stencil::Integer = 0) = _vk_clear_depth(Float32(depth), UInt32(stencil))
