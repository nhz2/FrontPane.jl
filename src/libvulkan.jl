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

Its types come in four kinds:

- **Handles**, such as `VkBuffer` and `VkDevice`: a struct of its own for each
  kind of object, around the driver's `Ptr{Cvoid}`. `VkBuffer(C_NULL)` is a
  null handle.
- **Enumerations and flags**, such as `VkFormat` and `VkBufferUsageFlags`:
  integer types (`UInt32`, or `Int32` for `VkResult`; `UInt64` for 64-bit
  flags), with their values as integer constants, as in C.
- **`VkBool32`**, Vulkan's boolean, a 32-bit type of its own: see
  [`VkBool32`](@ref LibVulkan.VkBool32).
- **Plain structures**, such as `VkExtent2D`, with no pointers and no `sType`:
  ordinary Julia structs with the layout of the C ones.
- **Structures that point at things or are chained**, such as
  `VkBufferCreateInfo`: an abstract type with the name of the structure, and
  no instances. Vulkan reads them from memory that OpenWindows lays out (see
  `OpenWindows.VkChain`); [`LibVulkan.members`](@ref) describes that layout.

Unions hold their bytes in a field `data` and are read as any of their members
(`value.color`); they are made from a value of any of their members' types,
`VkClearValue(color)`. Bit fields are read by their names too; they are stored
together in a field named after all of them.
"""
module LibVulkan

using Vulkan_Headers_jll: Vulkan_Headers_jll

"""
    LibVulkan.VkHandle

The supertype of Vulkan's handles: `VkInstance`, `VkBuffer`, `VkPipeline` and
the rest. Each is a struct around the driver's `Ptr{Cvoid}`, so that one kind
of handle is not taken for another, nor for a pointer to Julia's memory.
`VkBuffer(C_NULL)` is a null handle; see [`isnull`](@ref LibVulkan.isnull).
"""
abstract type VkHandle end

"""
    isnull(handle::VkHandle) -> Bool

Whether `handle` is a null handle, such as `VkBuffer(C_NULL)`.
"""
isnull(h::VkHandle) = getfield(h, :handle) == C_NULL

Base.show(io::IO, h::VkHandle) = print(io, nameof(typeof(h)), "(", getfield(h, :handle), ")")

"""
    LibVulkan.VkBool32

Vulkan's boolean: 32 bits, `VK_TRUE` or `VK_FALSE`. A type of its own, not an
integer: `VkBool32(true)` makes one, `Bool(x)` reads one, and the two convert
to each other, so a `Bool` can be given wherever a `VkBool32` is taken. Like
`Bool`, it is equal to integers by value: `VK_TRUE == 1 == true`.
"""
primitive type VkBool32 32 end

VkBool32(x::Bool) = Core.Intrinsics.bitcast(VkBool32, UInt32(x))
Base.Bool(x::VkBool32) = Core.Intrinsics.bitcast(UInt32, x) != 0
Base.convert(::Type{VkBool32}, x::Bool) = VkBool32(x)
Base.convert(::Type{Bool}, x::VkBool32) = Bool(x)
# Equal to integers by value, as `Bool` is (`VK_TRUE == 1 == true`), and hashed to match.
Base.:(==)(a::VkBool32, b::Integer) = Core.Intrinsics.bitcast(UInt32, a) == b
Base.:(==)(a::Integer, b::VkBool32) = b == a
Base.hash(x::VkBool32, h::UInt) = hash(Core.Intrinsics.bitcast(UInt32, x), h)

"The `VkBool32` that is true."
const VK_TRUE = VkBool32(true)
"The `VkBool32` that is false."
const VK_FALSE = VkBool32(false)

Base.show(io::IO, x::VkBool32) =
    x === VK_TRUE ? print(io, "VK_TRUE") : x === VK_FALSE ? print(io, "VK_FALSE") :
    print(io, "VkBool32(", Core.Intrinsics.bitcast(UInt32, x), ")")

"""
    LibVulkan.VkStructure

The supertype of the structures that point at other memory or are chained
through `pNext`. They are abstract types with no instances, named as in C:
their layout is described by [`LibVulkan.members`](@ref) and
[`LibVulkan.layout`](@ref), and their bytes live in an `OpenWindows.VkChain`.
"""
abstract type VkStructure end

"""
    LibVulkan.VkMember

One member of a [`VkStructure`](@ref LibVulkan.VkStructure): its name (as in
C, with `_` in front of a Julia keyword), its offset in bytes, and its type.

- `pointers == 0`: the member holds a value of `type`, a Julia type or
  another `VkStructure`.
- `pointers >= 1`: the member points at `type` (`Cvoid`, `Cchar`, a Julia
  type or a `VkStructure`), through that many levels of pointers.
- `count`: the member that holds the length of the array this one points at,
  or `Symbol()`. `count_in_bytes`: whether that length is in bytes rather
  than in elements.
- `optional`: whether the registry lets it be null, or left out where another
  array with the same count is given.
"""
struct VkMember
    name::Symbol
    offset::Int
    type::Any
    pointers::Int
    count::Symbol
    count_in_bytes::Bool
    optional::Bool
end

"""
    LibVulkan.members(T) -> Tuple{Vararg{VkMember}}

The members of the [`VkStructure`](@ref LibVulkan.VkStructure) `T`, in order.
"""
members(::Type{T}) where {T<:VkStructure} = MEMBERS[T]
const MEMBERS = IdDict{Type,Tuple{Vararg{VkMember}}}()

# The members of plain unions, such as `VkClearValue`: (name, type) for each.
const UNION_MEMBERS = IdDict{Type,Tuple{Vararg{Tuple{Symbol,Any}}}}()

# The bit fields of plain structures: (name, the field they are stored in,
# shift, width) for each.
const BIT_FIELDS = IdDict{Type,Tuple{Vararg{Tuple{Symbol,Symbol,Int,Int}}}}()

"""
    LibVulkan.fixed_string(characters::NTuple{N,Cchar}) -> String

The text in a fixed-size array of `char`, such as the `deviceName` Vulkan
writes, up to its NUL. Fields of such arrays read as this already.
"""
function fixed_string(characters::NTuple{N,Cchar}) where {N}
    n = something(findfirst(==(Cchar(0)), characters), N + 1) - 1
    return String(UInt8[characters[i] % UInt8 for i in 1:n])
end

"""
    LibVulkan.layout(T) -> (size, alignment)

The size and the alignment, in bytes, of the [`VkStructure`](@ref LibVulkan.VkStructure) `T`.
"""
function layout end

"""
    LibVulkan.extends(T) -> Tuple

The structures that `T` may be chained to, through their `pNext`: the
registry's `structextends`. Empty for a structure that extends none.
"""
extends(::Type) = ()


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

export VkHandle, VkStructure, isnull, VkBool32, VK_TRUE, VK_FALSE
for name in _NAMES
    @eval export $name
end

end # module LibVulkan
