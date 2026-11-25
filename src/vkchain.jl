# Vulkan structures that point at other memory, laid out in one block of bytes.
#
# A Vulkan structure such as `VkGraphicsPipelineCreateInfo` points at other
# structures, arrays and strings, and through `pNext` at a chain of structures
# that extend it. In C all of that is scattered memory that the caller keeps
# alive. Here it is copied into one `Memory`, `VkChain`'s, as C would lay it
# out: the structure, then everything it points at, each at the alignment of
# its type. The pointers within the block are kept as a table of patches,
# (where, what it points at) as offsets into the block, and become addresses
# only when the chain is passed to C:
#
#     cconvert(Ptr{H}, chain)        -> the chain itself (and its memory)
#     GC.@preserve ...               -> ccall keeps that alive for the call
#     unsafe_convert(Ptr{H}, ...)    -> each patch written as base + offset;
#                                       the address of the first structure
#
# This is what Julia does for a `BigFloat`, whose limbs are in a `Memory` and
# whose pointer to them is set in `unsafe_convert`. The only Julia object that
# C sees memory of is the block, and that is what `ccall` preserves.
#
# The types of the structures are `LibVulkan.VkStructure`s: abstract types
# with no instances, whose layout the generator worked out from the registry
# (`LibVulkan.members`, `LibVulkan.layout`). A chain's type has the type of
# its first structure only, `VkChain{VkDeviceCreateInfo}`, whatever is chained
# to it or pointed at, so building one is never type-unstable and a vector of
# them has a concrete element type.

using .LibVulkan: VkStructure, VkHandle, VkMember

const _VK_POINTER = sizeof(Ptr{Cvoid})

_vk_size(::Type{T}) where {T<:VkStructure} = LibVulkan.layout(T)[1]
_vk_align(::Type{T}) where {T<:VkStructure} = LibVulkan.layout(T)[2]
_vk_size(::Type{T}) where {T} = sizeof(T)
_vk_align(::Type{T}) where {T} = Base.datatype_alignment(T)

"""
    OpenWindows.VkChain{H}

Vulkan structures of type `H` (a `LibVulkan.VkStructure`, such as
`VkBufferCreateInfo`), with everything they point at and every structure
chained to them through `pNext`, in one block of memory. [`@vkstruct`](@ref)
makes one. It is passed to Vulkan where a function takes a pointer to an `H`;
the addresses in it are filled in then, so nothing needs `GC.@preserve`.

- `chain.field` reads a field of the (first) structure; `chain.field = x`
  writes one that is not a pointer.
- `chain[L]` is the structure of type `L` chained to it, for reading what
  Vulkan wrote: `features[VkPhysicalDeviceVulkan12Features].bufferDeviceAddress`.
- `chain[i]` is the `i`th structure, for a chain of several (from `@vklist`, or
  `VkChain{H}(n)`); `length(chain)` is how many.

Pointer fields read as copies of what they point at (a `String`, a `Vector`)
or as views of the structures ([`VkView`](@ref)), never as addresses; a
pointer with no count reads as the one thing it points at. Its type has only
`H` in it, whatever is chained or pointed at.

Only fields that hold values can be written: not pointers, not `sType`, and
not counts, which say how much was laid out.

A `Vector` of chains is passed as an array by joining them into a new chain
for the call; what Vulkan writes into that is not seen in the chains of the
vector. For an array that Vulkan writes to, pass one chain of several
structures: `VkChain{H}(n)`, or what `@vklist` gives.

The addresses in a chain are good for the call it is passed to. Where Vulkan
keeps using what it was given after the call returns (a deferred operation),
keep the chain alive until it is done.

One chain can be passed from several threads at once: the addresses written
into it as it is passed are the same every time, and are written atomically.
As for any mutable object, what is not safe is changing it (`chain.field = x`)
while another thread passes it, or two threads passing one that Vulkan
writes its results into.
"""
struct VkChain{H}
    data::Memory{UInt64}    # the structures and what they point at, then the patches
    count::Int              # how many structures of type `H` are at its start
    size::Int               # bytes before the patches, a multiple of 8
    function VkChain{H}(data::Memory{UInt64}, count::Int, size::Int) where {H}
        H <: VkStructure || throw(ArgumentError("a VkChain holds a LibVulkan.VkStructure, not a `$H`"))
        return new{H}(data, count, size)
    end
end

"""
    OpenWindows.VkView{T}

One structure of type `T` inside a [`VkChain`](@ref): a member held by value,
an element, or a structure chained through `pNext`. It reads and writes like
the chain does, and keeps the chain's memory alive: `view.field`,
`view.field = value`, and `view[L]` for a structure chained to it.
"""
struct VkView{T}
    data::Memory{UInt64}
    size::Int               # the chain's, where its patches start
    offset::Int             # of this structure, in bytes
end

# --- Building: the same walk twice, once to count and once to write.

# Builds a chain, in two passes: one with no memory, which only counts the
# bytes and patches, and one that writes them into memory of that size.
mutable struct _VkBuilder
    data::Memory{UInt64}    # empty while counting
    size::Int               # bytes before the patches, once writing
    bytes::Int
    patches::Int
end
_VkBuilder(start::Int) = _VkBuilder(Memory{UInt64}(), 0, start, 0)
_vk_writing(b::_VkBuilder) = b.size > 0

# From counting to writing: the memory, and back to the start.
function _vk_start_writing!(b::_VkBuilder, start::Int)
    size = cld(b.bytes, 8) * 8
    size < typemax(UInt32) || throw(ArgumentError("a Vulkan structure of more than 4 GB"))
    b.data = fill!(Memory{UInt64}(undef, size ÷ 8 + b.patches), 0)
    b.size, b.bytes, b.patches = size, start, 0
    return b
end

# Room for `bytes` more at `align`; returns where it starts.
@inline function _vk_reserve!(b::_VkBuilder, bytes::Integer, align::Integer)
    at = cld(b.bytes, align) * align
    b.bytes = at + bytes
    return at
end

@inline function _vk_patch!(b::_VkBuilder, where::Int, target::Int)
    b.patches += 1
    _vk_writing(b) || return nothing
    (where < b.size && target < b.size) || error("VkChain: a patch outside the chain")
    b.data[b.size ÷ 8 + b.patches] = (UInt64(where) << 32) | UInt64(target)
    return nothing
end

@inline function _vk_store!(b::_VkBuilder, offset::Int, value::T) where {T}
    isbitstype(T) || throw(ArgumentError("cannot lay out a `$T` for C"))
    _vk_writing(b) || return nothing
    data = Base.cconvert(Ptr{UInt64}, b.data)
    GC.@preserve data unsafe_store!(Ptr{T}(Base.unsafe_convert(Ptr{UInt64}, data) + offset), value)
    return nothing
end

# Copy `n` elements of type `T` from a Julia array into the block.
@inline function _vk_copy!(b::_VkBuilder, offset::Int, ::Type{T}, source, n::Int) where {T}
    (n == 0 || !_vk_writing(b)) && return nothing
    data = Base.cconvert(Ptr{UInt64}, b.data)
    from = Base.cconvert(Ptr{T}, source)
    GC.@preserve data from unsafe_copyto!(Ptr{T}(Base.unsafe_convert(Ptr{UInt64}, data) + offset),
                                          Base.unsafe_convert(Ptr{T}, from), n)
    return nothing
end

# A chain whose type is forgotten, for copying its bytes into another.
struct _VkBytes
    data::Memory{UInt64}
    count::Int
    size::Int
    root::Int               # bytes of its structures, before what they point at
end
_vk_bytes(c::VkChain{H}) where {H} = _VkBytes(getfield(c, :data), getfield(c, :count), getfield(c, :size),
                                              getfield(c, :count) * _vk_size(H))
_vk_patches(c::_VkBytes) = (c.data[i] for i in c.size ÷ 8 + 1:length(c.data))

# Copy a chain into the one being built: its structures to `root`, which is
# reserved already, and what they point at to wherever there is room. Returns
# where its first structure's last `pNext` link is, or -1 if it has none.
# Where `offset` in a chain copied with its structures at `root` and the rest at `tail` ends up.
_vk_moved(c::_VkBytes, offset::Int, root::Int, tail::Int) = offset < c.root ? root + offset : tail + (offset - c.root)

function _vk_put_chain!(b, c::_VkBytes, root::Int, next_offset::Int)
    tail = _vk_reserve!(b, c.size - c.root, 8)
    if _vk_writing(b)
        data = Base.cconvert(Ptr{UInt64}, b.data)
        from = Base.cconvert(Ptr{UInt64}, c.data)
        GC.@preserve data from begin
            to = Base.unsafe_convert(Ptr{UInt64}, data)
            source = Ptr{UInt8}(Base.unsafe_convert(Ptr{UInt64}, from))
            unsafe_copyto!(Ptr{UInt8}(to + root), source, c.root)
            unsafe_copyto!(Ptr{UInt8}(to + tail), source + c.root, c.size - c.root)
        end
    end
    for i in c.size ÷ 8 + 1:length(c.data)
        patch = c.data[i]
        _vk_patch!(b, _vk_moved(c, Int(patch >> 32), root, tail),
                   _vk_moved(c, Int(patch & 0xffffffff), root, tail))
    end
    next_offset < 0 && return -1
    # Follow the first structure's chain to its end.
    slot = next_offset
    while true
        target = _vk_target(c, slot)
        target === nothing && return _vk_moved(c, slot, root, tail)
        slot = target + next_offset
    end
end

# A structure written inside `@vkstruct`, `VkFoo(field = value, ...)`: laid out
# in place, rather than built on its own and copied.
struct _VkDescription{T,names,V<:Tuple}
    values::V
end
_VkDescription{T,names}(values::Tuple) where {T,names} = _VkDescription{T,names,typeof(values)}(values)
# The values come as arguments, not a tuple, so that one whose type is a
# `Union` (`cond ? VkFoo(...) : nothing`) is split on at the call.
_vk_describe(::Type{T}, ::Val{names}, values::Vararg{Any,N}) where {T,names,N} = _VkDescription{T,names}(values)

# --- Writing one structure.

_vk_member(::Type{T}, name::Symbol) where {T} =
    something(findfirst(m -> m.name === name, LibVulkan.members(T)), 0)

const _VK_NEXT_OFFSET = 8       # where `pNext` is, in every structure that has one

# Lay out a structure of type `T` at `offset`, from the fields `names` and
# their `values`. Returns where its last `pNext` link is (see `_vk_put_chain!`).
@generated function _vk_write!(b, ::Type{T}, offset::Int, ::Val{names}, values::Tuple) where {T,names}
    members = LibVulkan.members(T)
    code = Expr[]
    next = :(-1)
    lengths = Dict{Symbol,Vector{Any}}()    # the arrays each count member counts
    for (k, m) in enumerate(members)
        at = :(offset + $(m.offset))
        i = findfirst(==(m.name), names)
        if m.name === :sType
            stype = LibVulkan.structure_type(T)
            stype === nothing || push!(code, :(_vk_store!(b, $at, $stype)))
            continue
        end
        if m.name === :pNext && m.pointers == 1
            next = i === nothing ? :($at) : :(_vk_put_next!(b, $T, $at, values[$i]))
            continue
        end
        i === nothing && continue
        if m.pointers == 0
            if m.type <: VkStructure
                push!(code, :(_vk_put_value!(b, $(m.type), $at, values[$i])))
            else
                push!(code, :(_vk_store!(b, $at, _vk_field($(m.type), values[$i]))))
            end
        else
            n = gensym(:length)
            # `void*` with no length, such as `pUserData` or `pHostPointer`, is
            # memory that C keeps or writes: only an address of C's is taken.
            if m.type === Cvoid && m.count === Symbol()
                push!(code, :($n = _vk_put_opaque!(b, $at, values[$i])))
            else
                push!(code, :($n = _vk_put_pointer!(b, $(m.type), Val($(m.pointers)), $at, values[$i])))
            end
            # A count in bytes of what is not bytes, such as `codeSize` of `pCode`.
            m.count_in_bytes && m.type !== Cvoid && push!(code, :($n = $n === nothing ? nothing : $n * $(sizeof(m.type))))
            m.count === Symbol() || push!(get!(lengths, m.count, Any[]), (n, m.count_in_bytes, m.name))
        end
    end
    # Counts: from the arrays, or checked against them when given too.
    for (count, arrays) in lengths
        c = findfirst(m -> m.name === count, members)
        C = members[c].type
        at = :(offset + $(members[c].offset))
        i = findfirst(==(count), names)
        # An address for an array, with no count: most likely `pointer(x)` of
        # Julia's memory, which would be left unseen, counted as nothing.
        if i === nothing
            for (n, _, name) in arrays
                j = findfirst(==(name), names)
                push!(code, :(values[$j] isa Ptr && values[$j] != C_NULL &&
                              _vk_raw_array_error($(QuoteNode(T)), $(QuoteNode(name)), $(QuoteNode(count)))))
            end
        end
        for (n, bytes, name) in arrays
            if i === nothing
                push!(code, :($n === nothing || _vk_store!(b, $at, convert($C, $n))))
            else
                push!(code, :($n === nothing || convert(Int, values[$i]) == $n ||
                              _vk_count_error($(QuoteNode(T)), $(QuoteNode(count)), values[$i],
                                              $(QuoteNode(name)), $n)))
            end
        end
        # An array that shares the count, and that the registry does not let
        # be left out, is needed when one is given: `pWaitDstStageMask` with
        # `pWaitSemaphores`.
        if i === nothing
            for other in members
                (other.count === count && !other.optional && !(other.name in names)) || continue
                for (n, _, name) in arrays
                    push!(code, :(($n === nothing || $n == 0) ||
                                  _vk_missing_array_error($(QuoteNode(T)), $(QuoteNode(other.name)), $(QuoteNode(name)))))
                end
            end
        end
        # Arrays that share a count have the same length.
        if i === nothing && length(arrays) > 1
            for (n, _, name) in arrays[2:end]
                (n1, _, name1) = arrays[1]
                push!(code, :(($n1 === nothing || $n === nothing || $n1 == $n) ||
                              _vk_count_error($(QuoteNode(T)), $(QuoteNode(count)), $n1, $(QuoteNode(name)), $n)))
            end
        end
    end
    return quote
        $(code...)
        return $next
    end
end

@noinline _vk_missing_array_error(T, missing, name) = throw(ArgumentError(
    "`$(nameof(T))`: `$missing` is needed with `$name`, of the same length"))
@noinline _vk_raw_array_error(T, name, count) = throw(ArgumentError(
    "`$(nameof(T))`: `$name` is given an address, so its length, `$count`, must be given too. " *
    "For Julia's memory, give the array itself, which is copied in and counted; never `pointer(x)`"))
@noinline _vk_count_error(T, count, given, name, n) =
    throw(ArgumentError("`$(nameof(T))`: `$count` is $given, but `$name` has $n"))

# A value for a member that is not a pointer.
@inline _vk_field(::Type{T}, value::T) where {T} = value
@inline _vk_field(::Type{T}, value) where {T} = convert(T, value)
@inline _vk_field(::Type{T}, value::Bool) where {T<:Integer} = T(value)
# Text for a fixed-size array of `char`, with a NUL after it.
function _vk_field(::Type{NTuple{N,Cchar}}, text::AbstractString) where {N}
    bytes = codeunits(String(text))
    (length(bytes) < N && !(0x00 in bytes)) ||
        throw(ArgumentError("$(repr(text)) does not fit in $N C characters with a NUL"))
    return ntuple(i -> i <= length(bytes) ? bytes[i] % Cchar : Cchar(0), Val(N))
end

# Fixed-size arrays of `char` hold text, read as a `String` up to the NUL.
_vk_is_text(@nospecialize(T)) = T isa DataType && T <: Tuple && T !== Tuple{} &&
                                 all(==(Cchar), fieldtypes(T))

# A structure held by value, such as the `stage` of a compute pipeline.
_vk_put_value!(b, ::Type{T}, at::Int, d::_VkDescription{T,names}) where {T,names} =
    (_vk_write!(b, T, at, Val(names), d.values); nothing)
_vk_put_value!(b, ::Type{T}, at::Int, c::VkChain{T}) where {T} =
    (_vk_one(c); _vk_put_chain!(b, _vk_bytes(c), at, -1); nothing)
_vk_put_value!(b, ::Type{T}, at::Int, value) where {T} =
    throw(ArgumentError("`$(nameof(T))` is given as `$T(...)` inside `@vkstruct`, or as a VkChain{$T}, not a `$(typeof(value))`"))

_vk_one(c::VkChain) = getfield(c, :count) == 1 ||
    throw(ArgumentError("a chain of $(getfield(c, :count)) structures where one is expected"))

# --- What a pointer member points at. Each returns the length of what it laid
# out, for the member that counts it, or `nothing` where there is no length.

# What a `void*` member with no length points at: memory C owns or keeps past
# the call, which Julia's would not outlive.
_vk_put_opaque!(b, ::Int, ::Nothing) = nothing
_vk_put_opaque!(b, at::Int, p::Ptr) = (_vk_store!(b, at, p); nothing)
_vk_put_opaque!(b, ::Int, value) =
    throw(ArgumentError("this `void*` field is kept or written by Vulkan, so it takes an address of " *
                        "memory that C owns, or `nothing`; not a `$(typeof(value))`"))

# Nothing: a null pointer. An address: memory that C owns, taken as it is.
for N in (1, 2)
    @eval _vk_put_pointer!(b, ::Type, ::Val{$N}, ::Int, ::Nothing) = nothing
    @eval _vk_put_pointer!(b, ::Type, ::Val{$N}, at::Int, p::Ptr) = (_vk_store!(b, at, p); nothing)
end

# A C string.
function _vk_put_pointer!(b, ::Type{Cchar}, ::Val{1}, at::Int, s::AbstractString)
    _vk_put_string!(b, at, s)
    return nothing
end
function _vk_put_string!(b, at::Int, s::AbstractString)
    text = String(s)
    '\0' in text && throw(ArgumentError("a C string with a NUL in it: $(repr(text))"))
    n = ncodeunits(text)
    to = _vk_reserve!(b, n + 1, 1)
    _vk_copy!(b, to, UInt8, codeunits(text), n)
    _vk_store!(b, to + n, 0x00)
    _vk_patch!(b, at, to)
    return nothing
end

# A list of C strings.
function _vk_put_pointer!(b, ::Type{Cchar}, ::Val{2}, at::Int,
                          strings::Union{AbstractVector{<:AbstractString},Tuple{Vararg{AbstractString}}})
    n = length(strings)
    n == 0 && return 0
    array = _vk_reserve!(b, n * _VK_POINTER, _VK_POINTER)
    for (i, s) in enumerate(strings)
        _vk_put_string!(b, array + (i - 1) * _VK_POINTER, s)
    end
    _vk_patch!(b, at, array)
    return n
end

# Data with no type: the bytes of any array or value of plain data.
function _vk_put_pointer!(b, ::Type{Cvoid}, ::Val{1}, at::Int, data::Union{AbstractArray,Base.RefValue})
    T = eltype(data)
    isbitstype(T) || throw(ArgumentError("cannot lay out `$T`s for C"))
    n = length(data)
    to = _vk_reserve!(b, n * sizeof(T), max(Base.datatype_alignment(T), 1))
    _vk_put_elements!(b, to, T, data)
    _vk_patch!(b, at, to)
    return n * sizeof(T)
end

# The elements of an array, one after another from `to`: copied at once from
# an `Array` or a `Memory`, whose layout is known, and one by one from
# anything else, which needs no layout at all.
_vk_put_elements!(b, to::Int, ::Type{T}, values::Union{Array{T},Memory{T}}) where {T} =
    _vk_copy!(b, to, T, values, length(values))
function _vk_put_elements!(b, to::Int, ::Type{T}, values) where {T}
    for (i, v) in enumerate(values isa Base.RefValue ? (values[],) : values)
        _vk_store!(b, to + (i - 1) * sizeof(T), _vk_field(T, v))
    end
    return nothing
end
_vk_put_pointer!(b, ::Type{Cvoid}, ::Val{1}, at::Int, value) =
    isbitstype(typeof(value)) ? _vk_put_pointer!(b, Cvoid, Val(1), at, Ref(value)) :
    throw(ArgumentError("cannot lay out a `$(typeof(value))` for C"))

# An array of plain values: copied, after conversion to the element type.
function _vk_put_pointer!(b, ::Type{T}, ::Val{1}, at::Int,
                          values::Union{AbstractArray,Tuple,Base.RefValue}) where {T}
    T <: VkStructure && return _vk_put_structures!(b, T, at, values)
    n = length(values)
    to = _vk_reserve!(b, n * sizeof(T), Base.datatype_alignment(T))
    _vk_put_elements!(b, to, T, values)
    _vk_patch!(b, at, to)
    return n
end
# One value: an array of one.
function _vk_put_pointer!(b, ::Type{T}, ::Val{1}, at::Int, value) where {T}
    T <: VkStructure && return _vk_put_structures!(b, T, at, (value,))
    return _vk_put_pointer!(b, T, Val(1), at, (value,))
end

# Structures, one or an array of them, from descriptions or chains.
function _vk_put_structures!(b, ::Type{T}, at::Int, structures) where {T}
    items = structures isa Base.RefValue ? (structures[],) : structures
    n = length(items)
    n == 0 && return 0
    size = _vk_size(T)
    to = _vk_reserve!(b, n * size, _vk_align(T))
    for (i, s) in enumerate(items)
        _vk_put_value!(b, T, to + (i - 1) * size, s)
    end
    _vk_patch!(b, at, to)
    return n
end

# Arrays of pointers to single structures (the registry's `len="count,1"`).
function _vk_put_pointer!(b, ::Type{T}, ::Val{2}, at::Int,
                          structures::Union{AbstractVector,Tuple}) where {T<:VkStructure}
    n = length(structures)
    n == 0 && return 0
    array = _vk_reserve!(b, n * _VK_POINTER, _VK_POINTER)
    for (i, s) in enumerate(structures)
        _vk_put_structures!(b, T, array + (i - 1) * _VK_POINTER, (s,))
    end
    _vk_patch!(b, at, array)
    return n
end

_vk_put_pointer!(b, ::Type{T}, ::Val{N}, at::Int, value) where {T,N} =
    throw(ArgumentError("cannot lay out a `$(typeof(value))` where C takes a " *
                        "$("pointer to " ^ N)`$T`"))

# --- pNext: what is chained to the structure of type `H` at `at`.

_vk_put_next!(b, ::Type{H}, at::Int, ::Nothing) where {H} = at
_vk_put_next!(b, ::Type{H}, at::Int, links::Tuple{}) where {H} = at
_vk_put_next!(b, ::Type{H}, at::Int, links::Tuple) where {H} =
    _vk_put_next!(b, H, _vk_put_next!(b, H, at, first(links)), Base.tail(links))
function _vk_put_next!(b, ::Type{H}, at::Int, links::AbstractVector) where {H}
    for link in links
        at = _vk_put_next!(b, H, at, link)
    end
    return at
end
function _vk_put_next!(b, ::Type{H}, at::Int, d::_VkDescription{L,names}) where {H,L,names}
    _vk_check_extends(H, L)
    to = _vk_reserve!(b, _vk_size(L), _vk_align(L))
    _vk_patch!(b, at, to)
    last = _vk_write!(b, L, to, Val(names), d.values)
    return last
end
function _vk_put_next!(b, ::Type{H}, at::Int, c::VkChain{L}) where {H,L}
    _vk_check_extends(H, L)
    _vk_one(c)
    to = _vk_reserve!(b, _vk_size(L), _vk_align(L))
    _vk_patch!(b, at, to)
    return _vk_put_chain!(b, _vk_bytes(c), to, _VK_NEXT_OFFSET)
end
_vk_put_next!(b, ::Type{H}, at::Int, p::Ptr{Cvoid}) where {H} = (_vk_store!(b, at, p); -1)

# A structure to chain whose type is forgotten, so that structures of several
# types can be in one vector: the device features an application gives.
# Checked against the structure it is for when it is made.
struct _VkLink
    bytes::_VkBytes
    structure_type::VkStructureType
end
function _vk_link(::Type{H}, c::VkChain{L}) where {H,L}
    _vk_check_extends(H, L)
    _vk_one(c)
    return _VkLink(_vk_bytes(c), LibVulkan.structure_type(L))
end
function _vk_put_next!(b, ::Type{H}, at::Int, link::_VkLink) where {H}
    to = _vk_reserve!(b, link.bytes.root, 8)
    _vk_patch!(b, at, to)
    return _vk_put_chain!(b, link.bytes, to, _VK_NEXT_OFFSET)
end
_vk_put_next!(b, ::Type{H}, at::Int, value) where {H} =
    throw(ArgumentError("`pNext` takes structures, as `VkFoo(...)` inside `@vkstruct` or as " *
                        "VkChains, not a `$(typeof(value))`"))

_vk_check_extends(::Type{H}, ::Type{L}) where {H,L} =
    H in LibVulkan.extends(L) ||
        throw(ArgumentError("`$(nameof(L))` is not one of the structures that extend `$(nameof(H))`"))

# --- Building a chain.

function _vk_build(::Type{H}, ::Val{names}, values::Vararg{Any,N}) where {H,names,N}
    b = _VkBuilder(_vk_size(H))
    _vk_write!(b, H, 0, Val(names), values)
    _vk_start_writing!(b, _vk_size(H))
    _vk_write!(b, H, 0, Val(names), values)
    return VkChain{H}(b.data, 1, b.size)
end

"""
    VkChain{H}(n = 1)

`n` structures of type `H`, zero but for their `sType`, for Vulkan to fill
in: an output of a function, such as `vkGetPhysicalDeviceProperties2`'s.
"""
function VkChain{H}(n::Integer = 1) where {H}
    size = cld(n * _vk_size(H), 8) * 8
    data = fill!(Memory{UInt64}(undef, size ÷ 8), 0)
    chain = VkChain{H}(data, Int(n), size)
    stype = LibVulkan.structure_type(H)
    if stype !== nothing
        writer = _VkBuilder(data, size, 0, 0)
        for i in 1:n
            _vk_store!(writer, (i - 1) * _vk_size(H), stype)
        end
    end
    return chain
end

# Several chains, one after the other: an array of structures.
function _vk_join(::Type{H}, chains) where {H}
    n = length(chains)
    root = n * _vk_size(H)
    b = _VkBuilder(root)
    for (i, c) in enumerate(chains)
        _vk_put_value!(b, H, (i - 1) * _vk_size(H), c)
    end
    _vk_start_writing!(b, root)
    for (i, c) in enumerate(chains)
        _vk_put_value!(b, H, (i - 1) * _vk_size(H), c)
    end
    return VkChain{H}(b.data, n, b.size)
end
VkChain{H}(chains::Union{AbstractVector{VkChain{H}},Tuple{Vararg{VkChain{H}}}}) where {H} = _vk_join(H, chains)

# --- Passing a chain to C.

struct _VkConvertedChain{H}
    data::Memory{UInt64}    # what `cconvert` made of the chain's memory
    size::Int
end

function _vk_cconvert(c::VkChain{H}) where {H}
    _VkConvertedChain{H}(Base.cconvert(Ptr{UInt64}, getfield(c, :data)), getfield(c, :size))
end

Base.cconvert(::Type{Ptr{H}}, c::VkChain{H}) where {H} = _vk_cconvert(c)
Base.cconvert(::Type{Ptr{Cvoid}}, c::VkChain) = _vk_cconvert(c)
Base.cconvert(::Type{Ptr{H}}, chains::Union{AbstractVector{VkChain{H}},Tuple{Vararg{VkChain{H}}}}) where {H} =
    _vk_cconvert(_vk_join(H, chains))
# More precise than Base's method for any `Array`.
Base.cconvert(::Type{Ptr{H}}, chains::Vector{VkChain{H}}) where {H} = _vk_cconvert(_vk_join(H, chains))

function Base.unsafe_convert(::Type{P}, c::_VkConvertedChain) where {P<:Ptr}
    data = c.data
    base = Base.unsafe_convert(Ptr{UInt64}, data)
    for i in c.size ÷ 8 + 1:length(data)
        patch = @inbounds data[i]
        where, target = Int(patch >> 32), Int(patch & 0xffffffff)
        (where + _VK_POINTER <= c.size && target <= c.size) || error("VkChain: a patch outside the chain")
        # Atomic, though plain on x86-64 and AArch64: two threads passing the
        # same chain write the same addresses, and with this that is no race.
        unsafe_store!(Ptr{UInt}(base + where), UInt(base + target), :monotonic)
    end
    return P(base)
end

# --- Reading and writing.

Base.length(c::VkChain) = getfield(c, :count)
Base.eltype(::Type{VkChain{H}}) where {H} = VkView{H}
Base.iterate(c::VkChain, i::Int = 1) = i > length(c) ? nothing : (c[i], i + 1)
Base.firstindex(::VkChain) = 1
Base.lastindex(c::VkChain) = length(c)

function Base.getindex(c::VkChain{H}, i::Integer) where {H}
    1 <= i <= length(c) || throw(BoundsError(c, i))
    return VkView{H}(getfield(c, :data), getfield(c, :size), (i - 1) * _vk_size(H))
end
_vk_root(c::VkChain{H}) where {H} = (_vk_one(c); VkView{H}(getfield(c, :data), getfield(c, :size), 0))

Base.getproperty(c::VkChain, name::Symbol) = getproperty(_vk_root(c), name)
Base.setproperty!(c::VkChain, name::Symbol, value) = setproperty!(_vk_root(c), name, value)
Base.propertynames(::VkChain{H}) where {H} = map(m -> m.name, LibVulkan.members(H))
Base.propertynames(::VkView{T}) where {T} = map(m -> m.name, LibVulkan.members(T))

# The structure of type `L` chained to the first one.
Base.getindex(c::VkChain{H}, ::Type{L}) where {H,L<:VkStructure} = _vk_root(c)[L]
function Base.getindex(v::VkView{H}, ::Type{L}) where {H,L<:VkStructure}
    L === H && return v
    _vk_check_extends(H, L)
    stype = UInt32(LibVulkan.structure_type(L))
    slot = getfield(v, :offset) + _VK_NEXT_OFFSET
    while true
        target = _vk_target(v, slot)
        target === nothing && throw(KeyError(L))
        _vk_load(v, target, UInt32) == stype && return VkView{L}(getfield(v, :data), getfield(v, :size), target)
        slot = target + _VK_NEXT_OFFSET
    end
end

# Where in the block the pointer at `slot` points; `nothing` if not into it.
function _vk_target(v::Union{VkView,_VkBytes}, slot::Int)
    data, size = getfield(v, :data), getfield(v, :size)
    for i in size ÷ 8 + 1:length(data)
        patch = @inbounds data[i]
        Int(patch >> 32) == slot && return Int(patch & 0xffffffff)
    end
    return nothing
end

function _vk_load(v::VkView, offset::Int, ::Type{T}) where {T}
    data = Base.cconvert(Ptr{UInt64}, getfield(v, :data))
    return GC.@preserve data unsafe_load(Ptr{T}(Base.unsafe_convert(Ptr{UInt64}, data) + offset))
end

function _vk_store!(v::VkView, offset::Int, value::T) where {T}
    data = Base.cconvert(Ptr{UInt64}, getfield(v, :data))
    GC.@preserve data unsafe_store!(Ptr{T}(Base.unsafe_convert(Ptr{UInt64}, data) + offset), value)
    return nothing
end

@inline Base.getproperty(v::VkView{T}, name::Symbol) where {T} = _vk_get(v, Val(name))
@inline Base.setproperty!(v::VkView{T}, name::Symbol, value) where {T} = _vk_set!(v, Val(name), value)

@generated function _vk_get(v::VkView{T}, ::Val{name}) where {T,name}
    i = _vk_member(T, name)
    i == 0 && return :(throw(ArgumentError($("`$(nameof(T))` has no field `$name`"))))
    m = LibVulkan.members(T)[i]
    at = :(getfield(v, :offset) + $(m.offset))
    if m.pointers == 0
        m.type <: VkStructure && return :(VkView{$(m.type)}(getfield(v, :data), getfield(v, :size), $at))
        _vk_is_text(m.type) && return :(LibVulkan.fixed_string(_vk_load(v, $at, $(m.type))))
        return :(_vk_load(v, $at, $(m.type)))
    end
    name === :pNext && return :(throw(ArgumentError(
        "read the structures chained to a `$($(nameof(T)))` with `chain[VkFoo]`")))
    # With no count, a pointer points at one thing, which is read as itself.
    count = m.count === Symbol() ? :(nothing) :
        :(Int(_vk_get(v, Val($(QuoteNode(m.count))))) ÷ $(m.count_in_bytes ? :(_vk_size_of($(m.type))) : 1))
    return :(_vk_read_pointer(v, $at, $(m.type), Val($(m.pointers)), $count))
end

_vk_size_of(::Type{Cvoid}) = 1
_vk_size_of(::Type{T}) where {T} = _vk_size(T)

# What a pointer member points at: a copy of it, or a view of structures; the
# address only where it is C's own memory.
function _vk_read_pointer(v::VkView, at::Int, ::Type{T}, ::Val{N}, n) where {T,N}
    target = _vk_target(v, at)
    if target === nothing
        address = _vk_load(v, at, Ptr{Cvoid})
        return address == C_NULL ? nothing : address        # C's own memory, or null
    end
    n === nothing && N == 1 && T !== Cchar && T !== Cvoid &&
        return first(_vk_read_at(v, target, T, Val(1), 1))
    return _vk_read_at(v, target, T, Val(N), something(n, 1))
end

function _vk_read_at(v::VkView, target::Int, ::Type{Cchar}, ::Val{1}, ::Int)
    bytes = UInt8[]
    while (c = _vk_load(v, target + length(bytes), UInt8)) != 0x00
        push!(bytes, c)
    end
    return String(bytes)
end
_vk_read_at(v::VkView, target::Int, ::Type{Cchar}, ::Val{2}, n::Int) =
    String[_vk_read_at(v, _vk_target(v, target + (i - 1) * _VK_POINTER), Cchar, Val(1), 1) for i in 1:n]
_vk_read_at(v::VkView, target::Int, ::Type{Cvoid}, ::Val{1}, n::Int) =
    UInt8[_vk_load(v, target + i - 1, UInt8) for i in 1:n]
function _vk_read_at(v::VkView, target::Int, ::Type{T}, ::Val{1}, n::Int) where {T}
    T <: VkStructure && return [VkView{T}(getfield(v, :data), getfield(v, :size), target + (i - 1) * _vk_size(T))
                                for i in 1:n]
    return T[_vk_load(v, target + (i - 1) * sizeof(T), T) for i in 1:n]
end
_vk_read_at(v::VkView, target::Int, ::Type{T}, ::Val{2}, n::Int) where {T<:VkStructure} =
    [VkView{T}(getfield(v, :data), getfield(v, :size), _vk_target(v, target + (i - 1) * _VK_POINTER)) for i in 1:n]

@generated function _vk_set!(v::VkView{T}, ::Val{name}, value) where {T,name}
    i = _vk_member(T, name)
    i == 0 && return :(throw(ArgumentError($("`$(nameof(T))` has no field `$name`"))))
    m = LibVulkan.members(T)[i]
    # Counts too: they say how much was laid out.
    is_count = any(other -> other.count === name, LibVulkan.members(T))
    (m.pointers == 0 && !(m.type <: VkStructure) && name !== :sType && !is_count) ||
        return :(throw(ArgumentError($("`$(nameof(T))`'s `$name` is set when the chain is built, with `@vkstruct`"))))
    return :(_vk_store!(v, getfield(v, :offset) + $(m.offset), _vk_field($(m.type), value)); value)
end

# For a field whose name is only known while running: a feature, which is a
# `VkBool32`. That is a `UInt32`, as `sType` is, so `sType` is ruled out by name.
_vk_is_feature(m::LibVulkan.VkMember, name::Symbol) =
    m.name === name && name !== :sType && m.pointers == 0 && m.type === VkBool32

function _vk_bool(v::VkView{T}, name::Symbol) where {T}
    for m in LibVulkan.members(T)
        _vk_is_feature(m, name) &&
            return _vk_load(v, getfield(v, :offset) + m.offset, VkBool32) != 0
    end
    throw(ArgumentError("`$(nameof(T))` has no feature `$name`"))
end
function _vk_set_bool!(v::VkView{T}, name::Symbol, value::Bool) where {T}
    for m in LibVulkan.members(T)
        if _vk_is_feature(m, name)
            _vk_store!(v, getfield(v, :offset) + m.offset, VkBool32(value))
            return v
        end
    end
    throw(ArgumentError("`$(nameof(T))` has no feature `$name`"))
end

# --- Structures in C's memory.

"""
    OpenWindows.VkCView{T}(p::Ptr)

A structure of type `T` (a `LibVulkan.VkStructure`) in memory that C owns,
such as the callback data a debug messenger's callback is given. It reads
like a [`VkChain`](@ref) does, copying what it reads out: strings as
`String`s, arrays as `Vector`s, structures as `VkCView`s, and `nothing` for a
null pointer. It is valid as long as C keeps that memory, which for a
callback is until it returns.

A debug messenger's callback, made with `@cfunction` for `pfnUserCallback`:

```julia
function on_message(severity::UInt32, types::UInt32,
                    data::Ptr{VkDebugUtilsMessengerCallbackDataEXT}, user::Ptr{Cvoid})::UInt32
    @warn something(VkCView{VkDebugUtilsMessengerCallbackDataEXT}(data).pMessage, "")
    return VK_FALSE
end
info = @vkstruct VkDebugUtilsMessengerCreateInfoEXT(
    messageSeverity = VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT,
    messageType = VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT,
    pfnUserCallback = @cfunction(on_message, UInt32,
        (UInt32, UInt32, Ptr{VkDebugUtilsMessengerCallbackDataEXT}, Ptr{Cvoid})))
```

Vulkan keeps `pUserData` past the call, so it is not given Julia's memory. To
reach Julia objects from a callback, keep them in a global, and give
`pUserData` a number to find them by, `Ptr{Cvoid}(UInt(id))`.
"""
struct VkCView{T}
    pointer::Ptr{Cvoid}
    VkCView{T}(p::Ptr) where {T} = new{T}(Ptr{Cvoid}(p))
end

@inline Base.getproperty(v::VkCView{T}, name::Symbol) where {T} = _vk_c_get(v, Val(name))
Base.propertynames(::VkCView{T}) where {T} = map(m -> m.name, LibVulkan.members(T))
Base.show(io::IO, v::VkCView{T}) where {T} = print(io, "VkCView{", nameof(T), "}(", getfield(v, :pointer), ")")

@generated function _vk_c_get(v::VkCView{T}, ::Val{name}) where {T,name}
    i = _vk_member(T, name)
    i == 0 && return :(throw(ArgumentError($("`$(nameof(T))` has no field `$name`"))))
    m = LibVulkan.members(T)[i]
    at = :(getfield(v, :pointer) + $(m.offset))
    if m.pointers == 0
        m.type <: VkStructure && return :(VkCView{$(m.type)}($at))
        _vk_is_text(m.type) && return :(LibVulkan.fixed_string(unsafe_load(Ptr{$(m.type)}($at))))
        return :(unsafe_load(Ptr{$(m.type)}($at)))
    end
    count = m.count === Symbol() ? :(nothing) :
        :(Int(_vk_c_get(v, Val($(QuoteNode(m.count))))) ÷ $(m.count_in_bytes ? :(_vk_size_of($(m.type))) : 1))
    return :(_vk_c_read(unsafe_load(Ptr{Ptr{Cvoid}}($at)), $(m.type), Val($(m.pointers)), $count))
end

function _vk_c_read(p::Ptr{Cvoid}, ::Type{T}, ::Val{N}, count) where {T,N}
    p == C_NULL && return nothing
    count === nothing && N == 1 && T <: VkStructure && return VkCView{T}(p)
    count === nothing && N == 1 && T !== Cchar && T !== Cvoid && return unsafe_load(Ptr{T}(p))
    n = something(count, 1)
    T === Cchar && N == 1 && return unsafe_string(Ptr{UInt8}(p))
    T === Cchar && N == 2 && return String[unsafe_string(unsafe_load(Ptr{Ptr{UInt8}}(p), i)) for i in 1:n]
    N == 1 && T <: VkStructure && return [VkCView{T}(p + (i - 1) * _vk_size(T)) for i in 1:n]
    N == 1 && T === Cvoid && return UInt8[unsafe_load(Ptr{UInt8}(p), i) for i in 1:n]
    N == 1 && return T[unsafe_load(Ptr{T}(p), i) for i in 1:n]
    return p
end

# --- Printing.

function Base.show(io::IO, c::VkChain{H}) where {H}
    length(c) == 1 ? (print(io, "VkChain{", nameof(H), "}"); _vk_show_fields(io, c[1])) :
        print(io, "VkChain{", nameof(H), "} of ", length(c), " structures")
end
Base.show(io::IO, v::VkView{T}) where {T} = (print(io, "VkView{", nameof(T), "}"); _vk_show_fields(io, v))

function _vk_show_fields(io::IO, v::VkView{T}) where {T}
    print(io, "(")
    first = true
    for m in LibVulkan.members(T)
        (m.name === :sType || m.name === :pNext) && continue
        first || print(io, ", ")
        first = false
        print(io, m.name, " = ")
        show(io, getproperty(v, m.name))
    end
    print(io, ")")
end

# --- @vkstruct.

# Whether `name` is, in `mod`, a type that `@vkstruct` lays out.
function _vk_structure_type(mod::Module, @nospecialize(name))
    (name isa Symbol || Meta.isexpr(name, :.)) || return nothing
    T = try
        Core.eval(mod, name)
    catch
        return nothing
    end
    return T isa Type && (T <: VkStructure || (isstructtype(T) && isconcretetype(T) && T isa DataType &&
                                                  parentmodule(T) === LibVulkan)) ? T : nothing
end

# The fields of a `Vk...(field = value, ...)` written in `@vkstruct`.
function _vk_fields(@nospecialize(T), @nospecialize(call))
    given = Pair{Symbol,Any}[]
    for argument in call.args[2:end]
        Meta.isexpr(argument, :parameters) && error("`@vkstruct`: write the fields without a `;`")
        if argument isa Symbol          # `f(; x)` style shorthand: the variable `x` for field `x`
            name, value = argument, argument
        elseif Meta.isexpr(argument, :kw) || Meta.isexpr(argument, :(=))
            name, value = argument.args
        else
            error("`@vkstruct`: expected `field = value`, got `", argument, "`")
        end
        names = T <: VkStructure ? map(m -> m.name, LibVulkan.members(T)) :
            haskey(LibVulkan.UNION_MEMBERS, T) ? map(first, LibVulkan.UNION_MEMBERS[T]) :
            (fieldnames(T)..., map(first, get(LibVulkan.BIT_FIELDS, T, ()))...)
        name in names || error("`@vkstruct`: `", nameof(T), "` has no field `", name, "`; it has ",
                               join(names, ", "))
        any(p -> p.first === name, given) && error("`@vkstruct`: the field `", name, "` is given twice")
        name === :sType && T <: VkStructure && LibVulkan.structure_type(T) !== nothing &&
            error("`@vkstruct`: `sType` is filled in")
        push!(given, name => value)
    end
    return given
end

# The code for a value given in `@vkstruct`: structures written in it, as
# `VkFoo(...)`, in tuples and vectors too, are laid out in place.
function _vk_value(mod::Module, @nospecialize(value), @nospecialize(parent), member::Symbol)
    if Meta.isexpr(value, :call)
        T = _vk_structure_type(mod, value.args[1])
        T === nothing && return esc(value)
        # A plain structure made the usual way, `VkExtent2D(w, h)`, is Julia's to call.
        !(T <: VkStructure) && !all(a -> Meta.isexpr(a, (:kw, :(=))), value.args[2:end]) &&
            return esc(value)
        if T <: VkStructure
            member === :pNext && parent !== nothing && !(parent in LibVulkan.extends(T)) &&
                error("`@vkstruct`: `", nameof(T), "` is not one of the structures that extend `",
                      nameof(parent), "`")
            return _vk_description(mod, T, value)
        end
        return _vk_plain(mod, T, value)
    elseif Meta.isexpr(value, (:if, :elseif))
        # `cond ? VkFoo(...) : nothing`: either branch may be a structure.
        return Expr(value.head, esc(value.args[1]),
                    (_vk_value(mod, branch, parent, member) for branch in value.args[2:end])...)
    elseif Meta.isexpr(value, :comprehension) && Meta.isexpr(value.args[1], :generator)
        # `[VkFoo(binding = i, ...) for i in 0:2]`: the structures are laid out
        # in place; what the loop runs over is the caller's.
        generator = value.args[1]
        body = _vk_value(mod, generator.args[1], parent, member)
        Meta.isexpr(body, :escape) && return esc(value)
        return Expr(:comprehension, Expr(:generator, body, map(esc, generator.args[2:end])...))
    elseif Meta.isexpr(value, :tuple) || Meta.isexpr(value, :vect)
        # A vector of structures written out is laid out as a tuple: its
        # elements' types differ, as the fields given do.
        items = [_vk_value(mod, item, parent, member) for item in value.args]
        return any(item -> !Meta.isexpr(item, :escape), items) || Meta.isexpr(value, :tuple) ?
            Expr(:tuple, items...) : esc(value)
    end
    return esc(value)
end

function _vk_description(mod::Module, @nospecialize(T), @nospecialize(call))
    given = _vk_fields(T, call)
    names = Tuple(p.first for p in given)
    values = [_vk_value(mod, p.second, T, p.first) for p in given]
    return :(_vk_describe($T, Val($names), $(values...)))
end

function _vk_plain(mod::Module, @nospecialize(T), @nospecialize(call))
    given = Dict(_vk_fields(T, call))
    # A union, such as `VkClearValue(color = ...)`, from the one member given.
    if haskey(LibVulkan.UNION_MEMBERS, T)
        length(given) == 1 || error("`@vkstruct`: give one member of the union `", nameof(T), "`")
        name, value = only(given)
        M = LibVulkan.UNION_MEMBERS[T][findfirst(m -> m[1] === name, LibVulkan.UNION_MEMBERS[T])][2]
        return :($T(_vk_field($M, $(_vk_value(mod, value, nothing, name)))))
    end
    bits = get(LibVulkan.BIT_FIELDS, T, ())
    values = map(fieldnames(T), fieldtypes(T)) do name, type
        # Bit fields are packed into the field that stores them.
        packed = [:(_vk_bits($type, $(QuoteNode(b[1])), $(_vk_value(mod, given[b[1]], nothing, b[1])), $(b[3]), $(b[4])))
                  for b in bits if b[2] === name && haskey(given, b[1])]
        if !isempty(packed)
            haskey(given, name) && error("`@vkstruct`: `", name, "` is given as a whole and by its bits")
            return Expr(:call, :|, :(zero($type)), packed...)
        end
        haskey(given, name) ? :(_vk_field($type, $(_vk_value(mod, given[name], nothing, name)))) :
            :(_vk_zero($type))
    end
    return :($T($(values...)))
end

# A bit field's value, shifted into place in the integer of type `T` that stores it.
function _vk_bits(::Type{T}, name::Symbol, value, shift::Int, width::Int) where {T<:Integer}
    v = convert(UInt64, value)
    v < (UInt64(1) << width) || throw(ArgumentError("`$name` is $width bits; $value does not fit"))
    return T(v) << shift
end

"""
    OpenWindows.@vkstruct VkStructure(field = value, ...)

Make a Vulkan structure from the fields that matter. Every field that is not
given is zero (a null pointer, `VK_FALSE`, no flags), `sType` is filled in,
and so is the count of every array that is given. Naming a field the
structure does not have is an error when the code is compiled. `LibVulkan`
names the field `module` as `_module`.

Zero is not always "none" in Vulkan: a barrier that transfers no queue
family ownership needs `srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED` and
`dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED`, and a pipeline with no base,
`basePipelineIndex = -1`.

Counts:

- The count of an array is its length in elements, or in bytes where the
  registry counts bytes: `codeSize` of `pCode`, `dataSize` of `pData`.
- A count given as well must agree with the array, or it is an error.
- A count given with no array stays as given: `descriptorCount` of a
  `VkDescriptorSetLayoutBinding`, which has no `pImmutableSamplers`.
- Arrays that share a count have the same length, and one the registry
  requires is needed when another is given: `pWaitDstStageMask` with
  `pWaitSemaphores` in a `VkSubmitInfo`.
- Only the structure's own arrays count. Where the count is the length of
  something in a structure chained to it (`descriptorCount` of a
  `VkWriteDescriptorSet` with a `VkWriteDescriptorSetInlineUniformBlock`),
  give it.

A plain structure, with no pointers and no `sType` (`VkExtent2D`,
`VkViewport`, `VkPhysicalDeviceFeatures`), is returned as it is. Any other is
returned as a [`VkChain`](@ref): the structure with everything it points at
copied in with it, which is passed to Vulkan where a function takes a pointer
to it.

```julia
info = @vkstruct VkBufferCreateInfo(size = 1024, usage = VK_BUFFER_USAGE_VERTEX_BUFFER_BIT,
                                    pQueueFamilyIndices = UInt32[0])   # queueFamilyIndexCount = 1
buffer = @vkout VkBuffer vkCreateBuffer(window, device, info, C_NULL)
```

A pointer field takes what to point at, which is copied:

- a `String` for a C string, and strings (a vector or tuple) for an array of them;
- for an array of plain values: a vector, a tuple, a `Ref` or one value;
- for an array of structures: `VkFoo(...)` written in place, a tuple or vector
  of them, or `VkChain`s;
- for `void*` data: any array or value of plain data;
- `nothing`, a null pointer; or a `Ptr`, taken as it is, for memory that C
  owns (never `pointer(x)` of Julia's). An array given as a `Ptr` needs its
  count given too.

`void*` fields with no length, which Vulkan keeps or writes, such as
`pUserData` and `pHostPointer`, take only a `Ptr` or `nothing`.

Inside `@vkstruct`, structures are written as `VkFoo(field = value, ...)`,
also in tuples, vectors and either branch of `cond ? VkFoo(...) : nothing`.
That keyword form, for plain structures too, works only there: outside, a
plain structure is made by position, `VkExtent2D(640, 480)`, or with
`@vkstruct VkExtent2D(width = 640)`.

A field that holds a structure, such as the `stage` of a
`VkComputePipelineCreateInfo`, takes `VkPipelineShaderStageCreateInfo(...)`
written in place, or a `VkChain` of one.

`pNext` takes the structures to chain, written in place, one or a tuple:

```julia
features = @vkstruct VkPhysicalDeviceFeatures2(pNext = (
    VkPhysicalDeviceVulkan12Features(), VkPhysicalDeviceVulkan13Features()))
vkGetPhysicalDeviceFeatures2(window, physical_device, features)
features[VkPhysicalDeviceVulkan12Features].bufferDeviceAddress
```

What Vulkan writes is read through the chain, as above: the structures in it
are copies, not the ones they were made from.
"""
macro vkstruct(call)
    Meta.isexpr(call, :call) ||
        error("`@vkstruct` takes a structure and its fields, such as `VkExtent2D(width = 1, height = 1)`")
    T = _vk_structure_type(__module__, call.args[1])
    T === nothing && error("`@vkstruct`: `", call.args[1], "` is not a Vulkan structure")
    T <: VkStructure || return _vk_plain(__module__, T, call)
    given = _vk_fields(T, call)
    names = Tuple(p.first for p in given)
    values = [_vk_value(__module__, p.second, T, p.first) for p in given]
    return :(_vk_build($T, Val($names), $(values...)))
end

# --- @vkout and @vklist with structures that are laid out.

_vk_out(::Type{T}) where {T} = Ref{T}()
_vk_out(::Type{T}) where {T<:VkStructure} = VkChain{T}(1)
_vk_out_value(out::Base.RefValue) = out[]
_vk_out_value(out::VkChain) = out

_vk_list_items(::Type{T}, n::Integer) where {T} = Vector{T}(undef, n)
_vk_list_items(::Type{T}, n::Integer) where {T<:VkStructure} = VkChain{T}(n)
_vk_list_resize(items::Vector, n::Integer) = resize!(items, n)
_vk_list_resize(items::VkChain{T}, n::Integer) where {T} =
    VkChain{T}(getfield(items, :data), Int(n), getfield(items, :size))

# Structures that are laid out have no Julia values to make.
(::Type{T})(args...; kwargs...) where {T<:VkStructure} = throw(ArgumentError(
    "`$(nameof(T))` is laid out in memory by `@vkstruct`: write `@vkstruct $(nameof(T))(field = value, ...)`, " *
    "or `$(nameof(T))(...)` inside another `@vkstruct`"))
