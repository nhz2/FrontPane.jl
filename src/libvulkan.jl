"""
    OpenWindows.LibVulkan

Vulkan's C API in Julia, with the names of the C header: its structures,
enumerations, constants and functions. It is made from Vulkan's registry
(`vk.xml` from `Vulkan_Headers_jll`) when OpenWindows is precompiled.

A function takes, before its C arguments, the window whose driver the call
goes to (see [`OpenWindows.VulkanFunctions`](@ref)):

```julia
using OpenWindows.LibVulkan
vkCmdDraw(window, command_buffer, 3, 1, 0, 0)
```

Unions hold their bytes in a field `data` and are read as any of their members
(`value.color`); they are made from a value of any of their members' types,
`VkClearValue(color)`. Bit fields are read by their names too; they are stored
together in a field named after all of them.
"""
module LibVulkan

using Vulkan_Headers_jll: Vulkan_Headers_jll

include("libvulkan/enums.jl")
include("libvulkan/xml.jl")
include("libvulkan/registry.jl")

"""
    LibVulkan.structure_type(T) -> VkStructureType

What the `sType` field of a structure of type `T` is set to; `nothing` for a
structure that has none.
"""
structure_type(::Type) = nothing

# The bytes of a union, from a value of one of its members' types.
_union_bits(::Type{D}, x::D) where {D} = x
function _union_bits(::Type{D}, x::T) where {D,T}
    (isbitstype(T) && sizeof(T) <= sizeof(D)) ||
        throw(ArgumentError("a union of $(sizeof(D)) bytes cannot hold a `$T`"))
    out = Ref{D}(ntuple(_ -> zero(eltype(D)), fieldcount(D)))
    value = Ref(x)
    GC.@preserve out value ccall(:memcpy, Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}, Csize_t),
        Base.unsafe_convert(Ptr{D}, out), Base.unsafe_convert(Ptr{T}, value), sizeof(T))
    return out[]
end

# A union's bytes read as one of its members.
function _union_get(::Type{T}, data::D) where {T,D}
    bytes = Ref(data)
    return GC.@preserve bytes unsafe_load(Ptr{T}(Base.unsafe_convert(Ptr{D}, bytes)))
end

const REGISTRY = let xml = Vulkan_Headers_jll.vk_xml
    [xml, joinpath(dirname(xml), "video.xml")]
end
foreach(include_dependency, REGISTRY)

const COMMANDS, _NAMES = generate!(@__MODULE__, REGISTRY)

"""
    LibVulkan.COMMANDS

Every function: its name, whether it is one of the instance or of the device
(`GLOBAL`, `INSTANCE` or `DEVICE`, by the handle it takes first), what it
returns, and its parameters' names and types.
"""
COMMANDS

export VkEnum
for name in _NAMES
    @eval export $name
end

end # module LibVulkan
