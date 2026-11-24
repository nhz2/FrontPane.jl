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
        local $out = Ref{$(esc(T))}()
        _vk_checked($full, $name)
        $out[]
    end
end

# The two-call idiom: ask how many there are, then ask for them. The number
# can change in between, in which case the second call says it was incomplete.
function _vk_list(f::F, ::Type{T}, name::String, arguments::Vararg{Any,N}) where {F,T,N}
    count = Ref{UInt32}(0)
    while true
        _vk_checked(f(arguments..., count, C_NULL), name)
        items = Vector{T}(undef, count[])
        code = _vk_checked(f(arguments..., count, items), name)
        resize!(items, count[])
        code === VK_INCOMPLETE || return items
    end
end

"""
    OpenWindows.@vklist T vkFunction(arguments...) -> Vector{T}

Call a Vulkan function that fills an array of `T`, leaving out its last two
arguments, the count and the array. Functions that return a `VkResult` are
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
              name -> ccall(entry, Ptr{Cvoid}, (VkInstance, Cstring), C_NULL, name))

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

# For each function `vkF(a, b, ...)` of `LibVulkan`, the method
# `vkF(x::T, a, b, ...)` that calls it through `x`'s table. Defined once the
# types that have a table are.
function _define_vulkan_methods(@nospecialize(T))
    for (i, c) in enumerate(LibVulkan.COMMANDS)
        name = c.name
        @eval @inline LibVulkan.$name(x::$T, $(c.parameters...)) =
            ccall(_vk_pointer(x, $i, $(QuoteNode(name))), $(c.result), ($(c.types...),), $(c.parameters...))
    end
end

# --- Structures.

# Sixteen zero bytes, for C structures that are 16 bytes of zeros (a
# `VkClearColorValue`, X11's `XColor`).
const ZEROS_16 = Tuple(zeros(UInt8, 16))

# The value of a field that is not given: all bits zero.
@inline _vk_zero(::Type{T}) where {T<:Union{Integer,AbstractFloat}} = zero(T)
@inline _vk_zero(::Type{T}) where {T<:Ptr} = T(0)
@inline _vk_zero(::Type{T}) where {B,T<:VkEnum{B}} = reinterpret(T, zero(B))
@inline _vk_zero(::Type{NTuple{N,T}}) where {N,T} = ntuple(_ -> _vk_zero(T), Val(N))
function _vk_zero(::Type{T}) where {T}
    isbitstype(T) || throw(ArgumentError("cannot make a zeroed value of this type"))
    value = Ref{T}()
    ccall(:memset, Ptr{Cvoid}, (Ptr{Cvoid}, Cint, Csize_t), value, 0, sizeof(T))
    return value[]
end

# The value of a field that is given, other than a pointer.
@inline _vk_field(::Type{T}, value::T) where {T} = value
@inline _vk_field(::Type{T}, value) where {T} = convert(T, value)

"""
    OpenWindows.VkStructRef{T} <: Ref{T}

What [`@vkstruct`](@ref) makes: a Vulkan structure of type `T`, together with
what its pointer fields point at. Pass it to a Vulkan function where that
takes a pointer to a `T`, or give it to a pointer field of another
`@vkstruct`. A vector of them is an array of `T`.

Its pointer fields get their addresses when it is passed to C, the way `ccall`
passes anything: what they point at is converted with `Base.cconvert`, that is
kept alive until the call returns, and only then is it turned into addresses
with `Base.unsafe_convert`. So nothing needs `GC.@preserve`.

`s[]` is the structure as Vulkan last saw it, or as Vulkan filled it in, for a
structure that a function writes to. Its pointers are not to be followed once
the call has returned.
"""
struct VkStructRef{T,P<:Tuple} <: Ref{T}
    value::Base.RefValue{T}     # where the structure is put together for C, and C writes to
    pointees::P                 # what the pointer fields point at
end
VkStructRef(value::T, pointees::Tuple) where {T} = VkStructRef{T,typeof(pointees)}(Ref(value), pointees)
Base.getindex(s::VkStructRef) = s.value[]

# What field number `index` of a structure, of type `P`, points at: `P` is a
# pointer, or a structure held by value that has pointers in it.
struct _VkPointee{P,index,V}
    value::V
end
_VkPointee{P,index}(value::V) where {P,index,V} = _VkPointee{P,index,V}(value)

# Whether a field of type `T` holds an address, or a structure that does.
_vk_has_pointers(::Type{T}) where {T} =
    T <: Ptr || (isstructtype(T) && isconcretetype(T) && any(_vk_has_pointers, fieldtypes(T)))

_vk_cconvert(pointee::_VkPointee{P,index}) where {P,index} = _VkPointee{P,index}(_vk_cconvert(P, pointee.value))
_vk_cconvert(::Type{P}, value) where {P} = Base.cconvert(P, value)
_vk_cconvert(::Type{P}, ::Nothing) where {P} = nothing

_vk_unsafe_convert(pointee::_VkPointee{P}) where {P} = _vk_unsafe_convert(P, pointee.value)
_vk_unsafe_convert(::Type{P}, converted) where {P} = Base.unsafe_convert(P, converted)
_vk_unsafe_convert(::Type{P}, ::Nothing) where {P} = P(0)
_vk_unsafe_convert(::Type{T}, value::T) where {T} = value     # given as it is, addresses and all

# A structure held by value: given as a `@vkstruct`, it is converted as one,
# and its own pointer fields are filled in.
_vk_cconvert(::Type{T}, value::VkStructRef{T}) where {T} = Base.cconvert(Ptr{T}, value)

# `value` with the address of what each pointee points at in its field:
# `T(getfield(value, 1), <address>, getfield(value, 3), ...)`, written out.
@generated function _vk_with_addresses(value::T, pointees::Tuple) where {T}
    fields = Any[:(getfield(value, $i)) for i in 1:fieldcount(T)]
    for (k, pointee) in enumerate(pointees.parameters)
        fields[pointee.parameters[2]] = :(_vk_unsafe_convert(pointees[$k]))
    end
    return :($T($(fields...)))
end

# What `cconvert` makes of a `VkStructRef`, which is kept alive while C has
# the structure: the structure, and what `cconvert` made of what each of its
# pointer fields points at.
struct _VkConvertedStruct{T,C<:Tuple}
    value::Base.RefValue{T}
    pointees::C
end

Base.cconvert(::Union{Type{Ptr{T}},Type{Ptr{Cvoid}}}, s::VkStructRef{T}) where {T} =
    _VkConvertedStruct(s.value, map(_vk_cconvert, s.pointees))
Base.cconvert(::Type{Ref{T}}, s::VkStructRef{T}) where {T} =
    _VkConvertedStruct(s.value, map(_vk_cconvert, s.pointees))

function Base.unsafe_convert(P::Union{Type{Ptr{T}},Type{Ptr{Cvoid}}}, converted::_VkConvertedStruct{T}) where {T}
    _vk_fill!(converted)
    return Base.unsafe_convert(P, converted.value)
end

# Put the addresses of what the pointer fields point at in the structure, and
# return it.
function _vk_fill!(converted::_VkConvertedStruct)
    converted.value[] = _vk_with_addresses(converted.value[], converted.pointees)
    return converted.value[]
end

_vk_unsafe_convert(::Type{T}, converted::_VkConvertedStruct{T}) where {T} = _vk_fill!(converted)

# A vector of `VkStructRef`s, passed as an array of the structures: the array,
# what `cconvert` made of it, and what it made of each structure.
struct _VkConvertedArray{T,A,C}
    array::Vector{T}
    converted_array::A
    structures::Vector{C}
end

function Base.cconvert(::Type{Ptr{T}}, structures::Vector{<:VkStructRef{T}}) where {T}
    array = Vector{T}(undef, length(structures))
    return _VkConvertedArray(array, Base.cconvert(Ptr{T}, array),
                             map(structure -> Base.cconvert(Ptr{T}, structure), structures))
end

function Base.unsafe_convert(::Type{Ptr{T}}, converted::_VkConvertedArray{T}) where {T}
    for i in eachindex(converted.array, converted.structures)
        converted.array[i] = _vk_fill!(converted.structures[i])
    end
    return Base.unsafe_convert(Ptr{T}, converted.converted_array)
end

# VkBufferCreateInfo -> VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO
_vk_structure_type(T::DataType) = LibVulkan.structure_type(T)

"""
    OpenWindows.@vkstruct VkStructure(field = value, ...) -> VkStructRef{VkStructure}

Make a Vulkan structure from the fields that matter. Every field that is not
given is zero (a null pointer, `VK_FALSE`, no flags), and `sType` is filled in
from the name of the structure, for structures that have one; any structure of
`LibVulkan` can be made. Naming a field the structure does not have is an error
when the code is compiled. `LibVulkan` names the field `module` as `_module`.

The result is a [`VkStructRef`](@ref OpenWindows.VkStructRef), which is passed
to Vulkan as it is, where a function takes a pointer to the structure.
`s[]` is the structure itself.

Values are converted to the type of their field. A pointer field takes what to
point at, anything that `ccall` would pass as that pointer: a `Vector`, a
`Ref`, a `String` for a C string, a `Vector{String}` for an array of them,
another `@vkstruct` or a vector of them; `nothing` is a null pointer. A field
that holds a structure with pointers in it, such as the `stage` of a
`VkComputePipelineCreateInfo`, takes a `@vkstruct` of that structure. They are
kept with the structure, and are kept alive whenever it is passed to C.
A `Ptr` is used as it is, for what C owns, such as a handle or memory Vulkan
has mapped; never give a pointer field `pointer(x)` of Julia's memory, as
nothing would keep `x` alive.

```julia
info = @vkstruct VkBufferCreateInfo(size = 1024, usage = VK_BUFFER_USAGE_VERTEX_BUFFER_BIT,
                                    queueFamilyIndexCount = 1, pQueueFamilyIndices = UInt32[0])
buffer = @vkout VkBuffer vkCreateBuffer(window, device, info, C_NULL)
```

What a field points at is part of the type of the result, so a field that
points at one thing or another, such as `pNext = cond ? chain : nothing`, can
only be dispatched on while running. Where that matters, as for `juliac --trim`,
write two `@vkstruct`s, one in each branch.

A structure that Vulkan fills in is read back with `[]`:

```julia
vulkan12 = @vkstruct VkPhysicalDeviceVulkan12Features()
features = @vkstruct VkPhysicalDeviceFeatures2(pNext = vulkan12)
vkGetPhysicalDeviceFeatures2(window, physical_device, features)
vulkan12[].bufferDeviceAddress
```
"""
macro vkstruct(call)
    Meta.isexpr(call, :call) ||
        error("`@vkstruct` takes a structure and its fields, such as `VkExtent2D(width = 1, height = 1)`")
    T = Core.eval(__module__, call.args[1])
    (T isa DataType && isstructtype(T) && isconcretetype(T)) ||
        error("`@vkstruct`: `", call.args[1], "` is not a structure")
    given = Dict{Symbol,Any}()
    for argument in call.args[2:end]
        Meta.isexpr(argument, :parameters) && error("`@vkstruct`: write the fields without a `;`")
        if argument isa Symbol          # `f(; x)` style shorthand: the variable `x` for field `x`
            name, value = argument, argument
        elseif Meta.isexpr(argument, :kw)
            name, value = argument.args
        else
            error("`@vkstruct`: expected `field = value`, got `", argument, "`")
        end
        name in fieldnames(T) ||
            error("`@vkstruct`: `", nameof(T), "` has no field `", name, "`; it has ",
                  join(fieldnames(T), ", "))
        haskey(given, name) && error("`@vkstruct`: the field `", name, "` is given twice")
        given[name] = value
    end
    # What pointer fields point at is kept apart, and only becomes addresses
    # when the structure is passed to C. So is a structure held by value that
    # has pointers, such as the `stage` of a `VkComputePipelineCreateInfo`.
    pointees = Any[]
    values = map(fieldnames(T), fieldtypes(T)) do name, type
        if haskey(given, name) && _vk_has_pointers(type)
            push!(pointees, :(_VkPointee{$type,$(Base.fieldindex(T, name))}($(esc(given[name])))))
            :(_vk_zero($type))
        elseif haskey(given, name)
            :(_vk_field($type, $(esc(given[name]))))
        elseif name === :sType
            tag = _vk_structure_type(T)
            tag === nothing && error("`@vkstruct`: cannot tell the `sType` of `", nameof(T),
                                     "`; give it as a field")
            tag
        else
            :(_vk_zero($type))
        end
    end
    return :(VkStructRef($T($(values...)), ($(pointees...),)))
end

# --- Small conversions.

# The text in a fixed-size character array of a Vulkan structure.
function _vk_string(characters::NTuple{N,Cchar}) where {N}
    length = something(findfirst(==(0), characters), N + 1) - 1
    return String(UInt8[characters[i] % UInt8 for i in 1:length])
end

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

What an attachment is cleared to, for [`RenderingAttachment`](@ref): a color,
its four numbers written to the attachment as they are, or a depth and a
stencil value. `VkClearValue` is a C union, which is why it takes a function
to make one.
"""
clear_value(red::Real, green::Real, blue::Real, alpha::Real = 1) =
    _vk_clear_color((Float32(red), Float32(green), Float32(blue), Float32(alpha)))
clear_value(depth::Real; stencil::Integer = 0) = _vk_clear_depth(Float32(depth), UInt32(stencil))

"""
    OpenWindows.RenderingAttachment(; imageView, imageLayout, loadOp, storeOp, clearValue, ...)

Vulkan's `VkRenderingAttachmentInfo`: one image that a render pass draws to,
for the `pColorAttachments`, `pDepthAttachment` and `pStencilAttachment` of a
`VkRenderingInfo` (see [`begin_pass!`](@ref)). It has the fields of the C
structure, with defaults for its fields.
Fields that are not given are zero, which means: no resolve, the contents
loaded and stored.

A `Ref` to one, or a `Vector` of them, is passed where Vulkan takes a pointer
to `VkRenderingAttachmentInfo`s:

```julia
color = OpenWindows.RenderingAttachment(imageView = frame.view,
    imageLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
    loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR, clearValue = OpenWindows.clear_value(0, 0, 0))
info = @vkstruct VkRenderingInfo(renderArea = area, layerCount = 1,
    colorAttachmentCount = 1, pColorAttachments = Ref(color))
```
"""
Base.@kwdef struct RenderingAttachment
    sType::VkStructureType = VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO
    pNext::Ptr{Cvoid} = C_NULL
    imageView::VkImageView = C_NULL
    imageLayout::VkImageLayout = VK_IMAGE_LAYOUT_UNDEFINED
    resolveMode::VkResolveModeFlagBits = VK_RESOLVE_MODE_NONE
    resolveImageView::VkImageView = C_NULL
    resolveImageLayout::VkImageLayout = VK_IMAGE_LAYOUT_UNDEFINED
    loadOp::VkAttachmentLoadOp = VK_ATTACHMENT_LOAD_OP_LOAD
    storeOp::VkAttachmentStoreOp = VK_ATTACHMENT_STORE_OP_STORE
    clearValue::VkClearValue = _vk_clear_depth(0.0f0)
end
@assert sizeof(RenderingAttachment) == sizeof(VkRenderingAttachmentInfo)

# The two are the same bytes. `cconvert` does for them what it does for a
# `RenderingAttachment`; only the type of the address differs.
struct _AsAttachmentInfo{C}
    converted::C
end
Base.cconvert(::Type{Ptr{VkRenderingAttachmentInfo}}, attachment::Base.RefValue{RenderingAttachment}) =
    _AsAttachmentInfo(Base.cconvert(Ptr{RenderingAttachment}, attachment))
Base.cconvert(::Type{Ptr{VkRenderingAttachmentInfo}}, attachments::Vector{RenderingAttachment}) =
    _AsAttachmentInfo(Base.cconvert(Ptr{RenderingAttachment}, attachments))
Base.unsafe_convert(::Type{Ptr{VkRenderingAttachmentInfo}}, attachments::_AsAttachmentInfo) =
    Ptr{VkRenderingAttachmentInfo}(Base.unsafe_convert(Ptr{RenderingAttachment}, attachments.converted))

# --- Chains of structures.
#
# Features of a device are asked for with a chain of structures, each pointing
# at the next. Applications give theirs by value; here they are copied into
# blocks of bytes, one each, so that they can be changed (to turn on what
# OpenWindows itself needs) without knowing their types.

function _chain_block(structure::T) where {T}
    (isbitstype(T) && fieldcount(T) >= 2 && fieldname(T, 1) === :sType && fieldname(T, 2) === :pNext) ||
        throw(ArgumentError("device features are Vulkan structures such as " *
            "`VkPhysicalDeviceVulkan12Features` or a `VkPhysicalDeviceFeatures`, not a `$T`"))
    block = Vector{UInt8}(undef, sizeof(T))
    ccall(:memcpy, Ptr{Cvoid}, (Ptr{Cvoid}, Ref{T}, Csize_t), block, structure, sizeof(T))
    return block
end

# The number of type `T` at `offset` bytes into `block`.
_chain_view(block::Vector{UInt8}, ::Type{T}, offset::Integer) where {T} =
    reinterpret(T, view(block, offset + 1:offset + sizeof(T)))

_chain_tag(block::Vector{UInt8}) = _chain_view(block, UInt32, 0)[1]

# Set the feature `field` of the structure `T`, whose `sType` is `tag`, if the
# chain has one. Returns whether it has.
function _chain_enable!(chain::Vector{Vector{UInt8}}, tag::VkStructureType, ::Type{T}, field::Symbol) where {T}
    for block in chain
        _chain_tag(block) == UInt32(tag) || continue
        _chain_view(block, VkBool32, fieldoffset(T, Base.fieldindex(T, field)))[1] = VkBool32(VK_TRUE)
        return true
    end
    return false
end

# The blocks, for the `pNext` of a structure: passed to C, each points at the
# next, and the first is pointed at.
struct _FeatureChain
    blocks::Vector{Vector{UInt8}}
end

struct _ConvertedChain{C}
    blocks::Vector{Vector{UInt8}}
    converted::Vector{C}            # what `cconvert` made of each block
end

Base.cconvert(::Type{Ptr{Cvoid}}, chain::_FeatureChain) =
    _ConvertedChain(chain.blocks, map(block -> Base.cconvert(Ptr{UInt8}, block), chain.blocks))

function Base.unsafe_convert(::Type{Ptr{Cvoid}}, chain::_ConvertedChain)
    next = fieldoffset(VkPhysicalDeviceFeatures2, 2)       # where `pNext` is in every one
    after = Ptr{Cvoid}(0)
    for i in reverse(eachindex(chain.blocks, chain.converted))
        _chain_view(chain.blocks[i], Ptr{Cvoid}, next)[1] = after
        after = Ptr{Cvoid}(Base.unsafe_convert(Ptr{UInt8}, chain.converted[i]))
    end
    return after
end
