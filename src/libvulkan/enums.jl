# Vulkan's enumerations, such as `VkResult` and `VkFormat`: each a type of its
# own, 32 bits wide as in C, with a constant for each of its values. They
# convert to integers, and `|`, `&` and `~` on them give integers, which is
# what the `Flags` fields of structures hold.

"""
    LibVulkan.VkEnum{T<:Integer}

The supertype of Vulkan's enumerations; `T` is the integer type they are
stored as.
"""
abstract type VkEnum{T<:Integer} end

basetype(::Type{<:VkEnum{T}}) where {T} = T

(::Type{I})(x::VkEnum{T}) where {I<:Integer,T} = I(Core.Intrinsics.bitcast(T, x))::I
Base.convert(::Type{I}, x::VkEnum) where {I<:Integer} = I(x)
Base.cconvert(::Type{I}, x::VkEnum) where {I<:Integer} = I(x)
Base.isless(x::E, y::E) where {E<:VkEnum} = isless(basetype(E)(x), basetype(E)(y))
Base.broadcastable(x::VkEnum) = Ref(x)

for op in (:|, :&, :xor, :+, :-)
    @eval begin
        Base.$op(a::VkEnum{T}, b::VkEnum{S}) where {T,S} = (N = promote_type(T, S); $op(N(a), N(b)))
        Base.$op(a::VkEnum{T}, b::Integer) where {T} = (N = promote_type(T, typeof(b)); $op(N(a), N(b)))
        Base.$op(a::Integer, b::VkEnum{T}) where {T} = (N = promote_type(typeof(a), T); $op(N(a), N(b)))
    end
end
Base.:~(a::VkEnum{T}) where {T} = ~T(a)
Base.:(==)(a::VkEnum, b::Integer) = Integer(a) == b
Base.:(==)(a::Integer, b::VkEnum) = a == Integer(b)

# The names of each enumeration's values, for printing them.
function value_names end

function Base.Symbol(x::VkEnum)
    value = basetype(typeof(x))(x)
    for (name, v) in value_names(typeof(x))
        v == value && return name
    end
    return :UnknownValue
end
Base.print(io::IO, x::VkEnum) = print(io, Symbol(x))
Base.show(io::IO, x::VkEnum) = print(io, Symbol(x))
Base.show(io::IO, ::MIME"text/plain", x::VkEnum) =
    print(io, Symbol(x), "::", nameof(typeof(x)), " = ", basetype(typeof(x))(x))
Base.instances(::Type{E}) where {E<:VkEnum} = Tuple(E(v) for (_, v) in value_names(E))
