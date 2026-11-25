# Reading Vulkan's registry (vk.xml, and video.xml for the video codecs'
# types) and defining from it, in the module this is included in, what the C
# header `vulkan.h` declares: the types, enumerations and constants, and the
# functions with what they take and return. This runs when OpenWindows is
# precompiled, not when it is loaded.
#
# Only what the API `vulkan` has is defined: the registry also describes
# Vulkan SC, and extensions that are reserved but disabled.

# How C's own types are written in Julia.
const C_TYPES = Dict{String,Any}(
    "void" => Cvoid, "char" => Cchar, "float" => Cfloat, "double" => Cdouble,
    "int8_t" => Int8, "uint8_t" => UInt8, "int16_t" => Int16, "uint16_t" => UInt16,
    "int32_t" => Int32, "uint32_t" => UInt32, "int64_t" => Int64, "uint64_t" => UInt64,
    "size_t" => Csize_t, "int" => Cint)

# The types of the window systems' headers that Vulkan's refer to. Those that
# are only ever pointed at are `Cvoid`; a structure that holds one of those
# itself, or another type not listed here, is left out.
const PLATFORM_TYPES = Dict{String,Any}(
    "Display" => Cvoid, "VisualID" => Culong, "Window" => Culong, "RROutput" => Culong,
    "wl_display" => Cvoid, "wl_surface" => Cvoid,
    "HINSTANCE" => Ptr{Cvoid}, "HWND" => Ptr{Cvoid}, "HMONITOR" => Ptr{Cvoid}, "HANDLE" => Ptr{Cvoid},
    "SECURITY_ATTRIBUTES" => Cvoid, "DWORD" => UInt32, "LPCWSTR" => Ptr{UInt16},
    "xcb_connection_t" => Cvoid, "xcb_visualid_t" => UInt32, "xcb_window_t" => UInt32,
    "IDirectFB" => Cvoid, "IDirectFBSurface" => Cvoid, "zx_handle_t" => UInt32,
    "GgpStreamDescriptor" => UInt32, "GgpFrameToken" => UInt64,
    "_screen_context" => Cvoid, "_screen_window" => Cvoid, "_screen_buffer" => Cvoid,
    "NvSciSyncAttrList" => Ptr{Cvoid}, "NvSciSyncObj" => Ptr{Cvoid},
    "NvSciBufAttrList" => Ptr{Cvoid}, "NvSciBufObj" => Ptr{Cvoid})

# The names this module defines; other types are written out where they are used.
_named(name::AbstractString) = startswith(name, "Vk") || startswith(name, "PFN_") || startswith(name, "StdVideo")

_for_vulkan(e::XElement) = (api = attribute(e, "api"); api === nothing || "vulkan" in split(api, ','))

# A C name in Julia: one that is a keyword of Julia's, such as `module`, gets
# an underscore in front, as it can not be written otherwise.
const JULIA_KEYWORDS = Set(["baremodule", "begin", "break", "catch", "const", "continue", "do", "else",
    "elseif", "end", "export", "false", "finally", "for", "function", "global", "if", "import", "let",
    "local", "macro", "module", "quote", "return", "struct", "true", "try", "using", "while"])
_field_name(name::AbstractString) = name in JULIA_KEYWORDS ? Symbol("_", name) : Symbol(name)

# A member of a structure, or a parameter of a function.
struct CDecl
    name::String
    type::String                # the C type, without pointers or `const`
    pointers::Int
    dims::Vector{String}        # the lengths of an array, numbers or names of constants
    bits::Int                   # the width of a bit field; 0 for other members
    stype::Union{Nothing,String}  # what an `sType` member is to be set to
    len::Union{Nothing,String}  # the registry's `len`: how long the array it points at is
    optional::Bool              # whether it may be null, or left out of what shares its count
end
CDecl(name, type, pointers, dims, bits, stype) = CDecl(name, type, pointers, dims, bits, stype, nothing, true)

function CDecl(e::XElement)
    type, name, mid, post = "", "", IOBuffer(), IOBuffer()
    state = 0                   # 0: before the type, 1: before the name, 2: after it
    for c in e.children
        if c isa String
            state == 1 && print(mid, c)
            state == 2 && print(post, c)
        elseif c.tag == "type"
            type, state = text(c), 1
        elseif c.tag == "name"
            name, state = text(c), 2
        elseif c.tag == "enum" && state == 2
            print(post, text(c))
        end
    end
    post = String(take!(post))
    dims = String[m.captures[1] for m in eachmatch(r"\[\s*([^\]]+?)\s*\]", post)]
    bits = (m = match(r"^\s*:\s*(\d+)", post); m === nothing ? 0 : parse(Int, m.captures[1]))
    stype = name == "sType" ? attribute(e, "values") : nothing
    optional = startswith(something(attribute(e, "optional"), "false"), "true") ||
               attribute(e, "noautovalidity") == "true"
    return CDecl(name, type, count('*', String(take!(mid))), dims, bits, stype, attribute(e, "len"), optional)
end

_type_name(e::XElement) = something(attribute(e, "name"), (text(n) for n in elements(e, "name"))...)

# A value as the registry writes it.
function _parse_value(value::AbstractString, type::Union{Nothing,AbstractString} = nothing)
    v = strip(value)
    startswith(v, '"') && return String(strip(v, '"'))
    v == "(~0U)" && return typemax(UInt32)
    v == "(~1U)" && return ~UInt32(1)
    v == "(~2U)" && return ~UInt32(2)
    v == "(~0ULL)" && return typemax(UInt64)
    endswith(v, 'F') && occursin('.', v) && return parse(Float32, chop(v))
    Base.isidentifier(v) && return Alias(v)        # another constant's name
    v = replace(v, r"U?L*$"i => "")
    n = startswith(v, "0x") ? parse(Int64, v[3:end]; base = 16) : parse(Int64, v)
    type == "uint32_t" && return UInt32(n)
    type == "uint64_t" && return UInt64(n)
    type == "int32_t" && return Int32(n)
    return n
end

struct Alias
    target::String
end

# The value of an `<enum>` that a feature or an extension adds.
function _enum_value(e::XElement, extnumber)
    haskey(e.attributes, "alias") && return Alias(e.attributes["alias"])
    haskey(e.attributes, "bitpos") && return Int64(1) << parse(Int, e.attributes["bitpos"])
    if haskey(e.attributes, "offset")
        n = parse(Int, something(attribute(e, "extnumber"), extnumber))
        v = 1_000_000_000 + (n - 1) * 1000 + parse(Int, e.attributes["offset"])
        return attribute(e, "dir") == "-" ? -v : v
    end
    return _parse_value(e.attributes["value"], attribute(e, "type"))
end

Base.@kwdef struct Registry
    types::Dict{String,XElement} = Dict{String,XElement}()
    enums::Dict{String,XElement} = Dict{String,XElement}()        # `<enums>` blocks
    added::Dict{String,Vector{Pair{String,Any}}} = Dict{String,Vector{Pair{String,Any}}}()
    constants::Vector{Pair{String,Any}} = Pair{String,Any}[]
    commands::Dict{String,XElement} = Dict{String,XElement}()
    command_aliases::Dict{String,String} = Dict{String,String}()
    required_types::Vector{String} = String[]
    required_commands::Vector{String} = String[]
end

function _read!(r::Registry, root::XElement)
    registry = first_element(root, "registry")
    for section in elements(registry)
        if section.tag == "types"
            for t in elements(section, "type")
                _for_vulkan(t) || continue
                name = _type_name(t)
                # vk.xml names the video codecs' types; video.xml defines them.
                previous = get(r.types, name, nothing)
                if previous === nothing || attribute(previous, "category") === nothing
                    r.types[name] = t
                end
            end
        elseif section.tag == "enums"
            _for_vulkan(section) || continue
            if attribute(section, "type") in ("enum", "bitmask")
                r.enums[section.attributes["name"]] = section
            else                                    # the API's constants
                for e in elements(section, "enum")
                    _for_vulkan(e) || continue
                    push!(r.constants, e.attributes["name"] =>
                        haskey(e.attributes, "alias") ? Alias(e.attributes["alias"]) :
                        _parse_value(e.attributes["value"], attribute(e, "type")))
                end
            end
        elseif section.tag == "commands"
            for c in elements(section, "command")
                _for_vulkan(c) || continue
                if haskey(c.attributes, "alias")
                    r.command_aliases[c.attributes["name"]] = c.attributes["alias"]
                else
                    name = text(first_element(first_element(c, "proto"), "name"))
                    haskey(r.commands, name) || (r.commands[name] = c)
                end
            end
        elseif section.tag == "feature" || section.tag == "extensions"
            blocks = section.tag == "feature" ? (section,) : elements(section, "extension")
            for block in blocks
                apis = something(attribute(block, "api"), attribute(block, "supported"), "vulkan")
                "vulkan" in split(apis, ',') || continue
                extnumber = attribute(block, "number")
                for require in elements(block, "require")
                    _for_vulkan(require) || continue
                    for item in elements(require)
                        _for_vulkan(item) || continue
                        if item.tag == "type"
                            push!(r.required_types, item.attributes["name"])
                        elseif item.tag == "command"
                            push!(r.required_commands, item.attributes["name"])
                        elseif item.tag == "enum"
                            name = item.attributes["name"]
                            extends = attribute(item, "extends")
                            if extends !== nothing
                                push!(get!(r.added, extends, Pair{String,Any}[]), name => _enum_value(item, extnumber))
                            elseif haskey(item.attributes, "value") || haskey(item.attributes, "alias")
                                push!(r.constants, name => _enum_value(item, extnumber))
                            end
                        end
                    end
                end
            end
        end
    end
    return r
end

function read_registry(paths::Vector{String})
    r = Registry()
    for path in paths
        _read!(r, parse_xml(read(path, String)))
    end
    unique!(r.required_types)
    unique!(r.required_commands)
    return r
end

function _command(r::Registry, name::String)
    while haskey(r.command_aliases, name)
        name = r.command_aliases[name]
    end
    return r.commands[name]
end

_category(r::Registry, name::String) =
    haskey(r.types, name) ? attribute(r.types[name], "category") : nothing

_members(r::Registry, name::String) =
    [CDecl(m) for m in elements(r.types[name], "member") if _for_vulkan(m)]

function _parameters(c::XElement)
    [CDecl(p) for p in elements(c, "param") if _for_vulkan(p)]
end

# Every type that what is required needs, by name.
function _needed_types(r::Registry)
    needed = Set{String}()
    work = copy(r.required_types)
    for name in r.required_commands
        c = _command(r, name)
        push!(work, CDecl(first_element(c, "proto")).type)
        append!(work, (p.type for p in _parameters(c)))
    end
    while !isempty(work)
        name = pop!(work)
        (name in needed || !haskey(r.types, name)) && continue
        push!(needed, name)
        t = r.types[name]
        haskey(t.attributes, "alias") && push!(work, t.attributes["alias"])
        category = attribute(t, "category")
        if category in ("struct", "union")
            haskey(t.attributes, "alias") || append!(work, (m.type for m in _members(r, name)))
        elseif category == "bitmask"
            for key in ("requires", "bitvalues")
                haskey(t.attributes, key) && push!(work, t.attributes[key])
            end
        end
    end
    return needed
end

# ---------------------------------------------------------------------------
# Defining it all.

mutable struct Generator
    const mod::Module
    const r::Registry
    const needed::Set{String}
    const constants::Dict{String,Any}           # every constant's value, for the lengths of arrays
    const defined::Set{String}                  # names defined so far
    const names::Vector{Symbol}                 # to export
    const tags::Set{String}                     # the structures and unions that are `VkStructure`s
    const layouts::Dict{String,Tuple{Int,Int,Vector{Int}}}   # theirs: size, alignment, offsets
end
Generator(mod, r, needed, constants, defined, names) =
    Generator(mod, r, needed, constants, defined, names, Set{String}(), Dict{String,Tuple{Int,Int,Vector{Int}}}())

function _define!(g::Generator, name::Union{Symbol,AbstractString}, expr)
    Core.eval(g.mod, expr)
    push!(g.defined, String(name))
    push!(g.names, Symbol(name))
    return
end

# The Julia type of a C type that is held by value; `nothing` if there is none.
function _value_type(g::Generator, type::String)
    haskey(C_TYPES, type) && return C_TYPES[type]
    haskey(PLATFORM_TYPES, type) && return PLATFORM_TYPES[type]
    type in g.defined && return Base.invokelatest(getglobal, g.mod, Symbol(type))
    t = get(g.r.types, type, nothing)
    if t !== nothing && attribute(t, "category") == "basetype" && !_named(type)
        return _basetype(t)
    end
    return nothing
end

# What a base type that is not Vulkan's own is: the platform's.
function _basetype(t::XElement)
    inner = collect(elements(t, "type"))
    T = isempty(inner) ? Cvoid : get(C_TYPES, text(inner[1]), nothing)
    T === nothing && return nothing
    return occursin('*', text(t)) ? Ptr{T} : T
end

function _julia_type(g::Generator, d::CDecl)
    T = _value_type(g, d.type)
    if d.pointers > 0
        (T === nothing || (d.type in keys(g.r.types) && !(d.type in g.defined) && _named(d.type))) && (T = Cvoid)
        for _ in 1:d.pointers
            T = Ptr{T}
        end
    elseif T === nothing || T === Cvoid
        return nothing
    end
    for dim in reverse(d.dims)
        n = something(tryparse(Int, dim), get(g.constants, dim, nothing))
        n isa Integer || return nothing
        T = NTuple{Int(n),T}
    end
    return T
end

function _define_scalars!(g::Generator)
    r = g.r
    for name in sort!(collect(g.needed))
        (_named(name) && !(name in g.defined)) || continue
        t = r.types[name]
        haskey(t.attributes, "alias") && continue
        category = attribute(t, "category")
        if category == "basetype"
            T = _basetype(t)
            T === nothing || T === Cvoid || _define!(g, name, :(const $(Symbol(name)) = $T))
        elseif category == "handle"
            # Every handle is pointer-sized: OpenWindows is for 64-bit systems.
            H = Symbol(name)
            _define!(g, name, :(struct $H <: VkHandle
                handle::Ptr{Cvoid}
            end))
        elseif category == "funcpointer"
            _define!(g, name, :(const $(Symbol(name)) = Ptr{Cvoid}))
        end
    end
    # Bit masks are `VkFlags` or `VkFlags64`, defined above.
    for name in sort!(collect(g.needed))
        t = r.types[name]
        (attribute(t, "category") == "bitmask" && !haskey(t.attributes, "alias")) || continue
        flags = text(first_element(t, "type"))
        _define!(g, name, :(const $(Symbol(name)) = $(Symbol(flags))))
    end
end

function _enum_values(g::Generator, name::String)
    values = Pair{String,Any}[]
    block = get(g.r.enums, name, nothing)
    if block !== nothing
        for e in elements(block, "enum")
            _for_vulkan(e) || continue
            push!(values, e.attributes["name"] =>
                haskey(e.attributes, "alias") ? Alias(e.attributes["alias"]) :
                haskey(e.attributes, "bitpos") ? Int64(1) << parse(Int, e.attributes["bitpos"]) :
                _parse_value(e.attributes["value"]))
        end
    end
    append!(values, get(g.r.added, name, Pair{String,Any}[]))
    seen = Set{String}()
    return filter(p -> !(p.first in seen) && (push!(seen, p.first); true), values)
end

function _define_enums!(g::Generator)
    r = g.r
    for name in sort!(collect(g.needed))
        t = r.types[name]
        (attribute(t, "category") == "enum" && !haskey(t.attributes, "alias")) || continue
        values = _enum_values(g, name)
        block = get(r.enums, name, nothing)
        T = Symbol(name)
        if block !== nothing && attribute(block, "bitwidth") == "64"
            # 64-bit flags are plain constants in C too.
            _define!(g, name, :(const $T = UInt64))
            for (n, v) in values
                v isa Alias || _define!(g, n, :(const $(Symbol(n)) = $(UInt64(v))))
            end
        else
            # An enumeration is a 32-bit integer and its values are constants,
            # as in C: signed if any value is negative.
            B = any(p -> p.second isa Integer && p.second < 0, values) ? Int32 : UInt32
            _define!(g, name, :(const $T = $B))
            for (n, v) in values
                v isa Alias || _define!(g, n, :(const $(Symbol(n)) = $(B(v))))
            end
        end
        for (n, v) in values
            v isa Alias && v.target in g.defined && _define!(g, n, :(const $(Symbol(n)) = $(Symbol(v.target))))
        end
    end
end

function _define_constants!(g::Generator)
    for (name, value) in g.r.constants
        name in g.defined && continue
        if value isa Alias
            value.target in g.defined && _define!(g, name, :(const $(Symbol(name)) = $(Symbol(value.target))))
        else
            _define!(g, name, :(const $(Symbol(name)) = $value))
        end
    end
end

# Structures and unions, each after the ones it holds, and if it can be,
# after the ones it points at, so that its pointers have their type.
function _composite_order(g::Generator)
    r = g.r
    composites = sort!([n for n in g.needed if _category(r, n) in ("struct", "union") &&
                                              !haskey(r.types[n].attributes, "alias")])
    is_composite = Set(composites)
    order, state = String[], Dict{String,Int}()
    function visit(name)
        s = get(state, name, 0)
        s == 2 && return true
        s == 1 && return false
        state[name] = 1
        members = _members(r, name)
        for m in members
            if m.pointers == 0 && m.type in is_composite && !visit(m.type)
                state[name] = 0
                return false
            end
        end
        for m in members
            m.pointers > 0 && m.type in is_composite && m.type != name && visit(m.type)
        end
        state[name] = 2
        push!(order, name)
        return true
    end
    foreach(visit, composites)
    return order
end

function _define_struct!(g::Generator, name::String)
    S = Symbol(name)
    fields = Expr[]
    bitfields = Tuple{Symbol,Symbol,Int,Int}[]      # member, storage field, shift, width
    unit, used, unit_names = nothing, 0, String[]
    function close_unit!()
        unit === nothing && return
        field = Symbol(join(unit_names, "_"))
        push!(fields, :($field::$unit))
        for (i, b) in enumerate(bitfields)
            b[2] === :pending && (bitfields[i] = (b[1], field, b[3], b[4]))
        end
        unit, used, unit_names = nothing, 0, String[]
    end
    stype = nothing
    texts = Symbol[]        # fixed-size arrays of `char`: names that Vulkan writes
    for m in _members(g.r, name)
        T = _julia_type(g, CDecl(m.name, m.type, m.pointers, String[], 0, nothing))
        T === nothing && return false
        m.type == "char" && m.pointers == 0 && !isempty(m.dims) && push!(texts, _field_name(m.name))
        if m.bits > 0
            if unit === nothing || used + m.bits > 8 * sizeof(unit)
                close_unit!()
                unit = T
            end
            push!(bitfields, (_field_name(m.name), :pending, used, m.bits))
            push!(unit_names, m.name)
            used += m.bits
            continue
        end
        close_unit!()
        T = _julia_type(g, m)
        T === nothing && return false
        push!(fields, :($(_field_name(m.name))::$T))
        m.stype === nothing || (stype = m.stype)
    end
    close_unit!()
    _define!(g, name, :(struct $S; $(fields...); end))
    # Bit fields read by their names; text read as a `String`, up to its NUL.
    if !isempty(bitfields) || !isempty(texts)
        branches = [:(f === $(QuoteNode(b[1])) &&
                      return (getfield(x, $(QuoteNode(b[2]))) >> $(b[3])) & $((one(UInt64) << b[4]) - 1))
                    for b in bitfields]
        append!(branches, [:(f === $(QuoteNode(t)) && return fixed_string(getfield(x, $(QuoteNode(t)))))
                           for t in texts])
        Core.eval(g.mod, :(function Base.getproperty(x::$S, f::Symbol)
            $(branches...)
            return getfield(x, f)
        end))
    end
    isempty(bitfields) || (getglobal(g.mod, :BIT_FIELDS)[Base.invokelatest(getglobal, g.mod, S)] = Tuple(bitfields))
    stype === nothing || Core.eval(g.mod, :(structure_type(::Type{$S}) = $(Symbol(stype))))
    return true
end

# A union is as many bytes as its largest member, aligned as its most aligned
# one, and is read as any of them.
function _define_union!(g::Generator, name::String)
    S = Symbol(name)
    members = _members(g.r, name)
    types = Any[_julia_type(g, m) for m in members]
    any(isnothing, types) && return false
    align = maximum(T -> Base.datatype_alignment(T), types)
    size = cld(maximum(sizeof, types), align) * align
    U = (UInt8, UInt16, nothing, UInt32, nothing, nothing, nothing, UInt64)[align]
    D = NTuple{size ÷ align,U}
    _define!(g, name, :(struct $S
        data::$D
        $S(x) = new(_union_bits($D, x))
    end))
    branches = [:(f === $(QuoteNode(_field_name(m.name))) && return _union_get($T, getfield(x, :data)))
                for (m, T) in zip(members, types)]
    Core.eval(g.mod, :(function Base.getproperty(x::$S, f::Symbol)
        $(branches...)
        return getfield(x, f)
    end))
    Core.eval(g.mod, :(Base.propertynames(::$S) = $(Tuple(_field_name(m.name) for m in members))))
    getglobal(g.mod, :UNION_MEMBERS)[Base.invokelatest(getglobal, g.mod, S)] =
        Tuple((_field_name(m.name), T) for (m, T) in zip(members, types))
    return true
end

# Which structures and unions are `VkStructure`s rather than Julia structs:
# those with an `sType` (they can be chained), those that point at anything
# (what they point at is laid out with them), and those that hold one of these.
function _find_tags!(g::Generator, composites)
    is_composite = Set(composites)
    state = Dict{String,Bool}()
    function tag(name)
        haskey(state, name) && return state[name]
        state[name] = false                     # until found otherwise; structures do not hold themselves
        t = any(m -> m.name == "sType" || m.pointers > 0 || (m.type in is_composite && tag(m.type)),
                _members(g.r, name))
        return state[name] = t
    end
    foreach(tag, composites)
    union!(g.tags, (n for n in composites if state[n]))
end

# The size, alignment and member offsets of a `VkStructure`, as a C compiler
# lays it out: each member at the next multiple of its alignment, a union's
# all at 0, and the whole rounded up to the largest alignment.
function _layout(g::Generator, name::String)
    haskey(g.layouts, name) && return g.layouts[name]
    union = _category(g.r, name) == "union"
    offset, alignment, offsets = 0, 1, Int[]
    for m in _members(g.r, name)
        m.bits == 0 || error("LibVulkan: bit fields in `$name`, a structure laid out here")
        if m.pointers > 0
            size, align = sizeof(Ptr{Cvoid}), Base.datatype_alignment(Ptr{Cvoid})
        elseif m.type in g.tags
            isempty(m.dims) || error("LibVulkan: an array of `$(m.type)` in `$name`")
            inner = _layout(g, m.type)
            inner === nothing && return nothing
            size, align = inner
        else
            T = _julia_type(g, m)
            T === nothing && return nothing
            size, align = sizeof(T), Base.datatype_alignment(T)
        end
        at = union ? 0 : cld(offset, align) * align
        push!(offsets, at)
        offset = union ? max(offset, size) : at + size
        alignment = max(alignment, align)
    end
    return g.layouts[name] = (cld(offset, alignment) * alignment, alignment, offsets)
end

# What the registry's `len` of a member says, as (the member that holds the
# length, whether that is in bytes). The few lengths the registry writes as
# formulas are spelled out here; those with no member to set are left alone.
const COUNT_FORMULAS = Dict(("VkShaderModuleCreateInfo", "pCode") => ("codeSize", true))

function _count(g::Generator, structure::String, m::CDecl, names::Set{String})
    m.len === nothing && return Symbol(), false
    formula = get(COUNT_FORMULAS, (structure, m.name), nothing)
    if formula === nothing
        startswith(m.len, "latexmath") && return Symbol(), false
        count, bytes = String(first(split(m.len, ','))), false
    else
        count, bytes = formula
    end
    count in names || return Symbol(), false
    # A length of `void` data is a number of bytes.
    return _field_name(count), bytes || (m.type == "void" && m.pointers == 1)
end

function _define_tag_layout!(g::Generator, name::String)
    S = Symbol(name)
    layout = _layout(g, name)
    layout === nothing && return false
    size, alignment, offsets = layout
    members = _members(g.r, name)
    names = Set(m.name for m in members)
    entries = VkMember[]
    stype = nothing
    for (m, offset) in zip(members, offsets)
        if m.pointers == 0
            T = m.type in g.tags ? Base.invokelatest(getglobal, g.mod, Symbol(m.type)) : _julia_type(g, m)
        else
            T = _value_type(g, m.type)
            (T === nothing || (m.type in keys(g.r.types) && !(m.type in g.defined) && _named(m.type))) && (T = Cvoid)
        end
        count, bytes = m.pointers > 0 ? _count(g, name, m, names) : (Symbol(), false)
        push!(entries, VkMember(_field_name(m.name), offset, T, m.pointers, count, bytes, m.optional))
        m.stype === nothing || (stype = m.stype)
    end
    # A table, not a method each: they are read while compiling, not running.
    getglobal(g.mod, :MEMBERS)[Base.invokelatest(getglobal, g.mod, S)] = Tuple(entries)
    Core.eval(g.mod, :(layout(::Type{$S}) = ($size, $alignment)))
    stype === nothing || Core.eval(g.mod, :(structure_type(::Type{$S}) = $(Symbol(stype))))
    heads = attribute(g.r.types[name], "structextends")
    if heads !== nothing
        defined = [Symbol(h) for h in split(heads, ',') if h in g.tags]
        isempty(defined) || Core.eval(g.mod, :(extends(::Type{$S}) = ($(defined...),)))
    end
    return true
end

function _define_composites!(g::Generator)
    r = g.r
    composites = sort!([n for n in g.needed if _category(r, n) in ("struct", "union") &&
                                               !haskey(r.types[n].attributes, "alias")])
    _find_tags!(g, composites)
    # The tags first, as abstract types: anything may point at them.
    for name in sort!(collect(g.tags))
        _define!(g, name, :(abstract type $(Symbol(name)) <: VkStructure end))
    end
    for name in _composite_order(g)
        name in g.tags && continue
        _category(r, name) == "union" ? _define_union!(g, name) : _define_struct!(g, name)
    end
    for name in sort!(collect(g.tags))
        _define_tag_layout!(g, name)
    end
end

function _define_type_aliases!(g::Generator)
    progress = true
    while progress
        progress = false
        for name in sort!(collect(g.needed))
            name in g.defined && continue
            target = attribute(g.r.types[name], "alias")
            (target !== nothing && target in g.defined) || continue
            _define!(g, name, :(const $(Symbol(name)) = $(Symbol(target))))
            progress = true
        end
    end
end

# The functions: which instance or device each belongs to, what it returns,
# and its parameters' names and types. The functions themselves are defined
# where what they are called through is (see `VulkanFunctions` in vulkan.jl).
const GLOBAL, INSTANCE, DEVICE = 1, 2, 3

function _commands(g::Generator)
    r = g.r
    dispatchable = Set(n for (n, t) in r.types if attribute(t, "category") == "handle" &&
                       !isempty(collect(elements(t, "type"))) && text(first_element(t, "type")) == "VK_DEFINE_HANDLE")
    commands = NamedTuple{(:name, :level, :result, :parameters, :types),Tuple{Symbol,Int,Any,Vector{Symbol},Vector{Any}}}[]
    for name in r.required_commands
        c = _command(r, name)
        result = _julia_type(g, CDecl(first_element(c, "proto")))
        parameters = _parameters(c)
        # An array parameter is a pointer to its first element, as in C.
        # `const char*` is a C string: `ccall` checks a `String` for NULs.
        types = Any[p.type == "char" && p.pointers == 1 && isempty(p.dims) ? Cstring :
                    _julia_type(g, isempty(p.dims) ? p : CDecl(p.name, p.type, p.pointers + 1, String[], 0, nothing))
                    for p in parameters]
        (result === nothing && CDecl(first_element(c, "proto")).type != "void") && continue
        any(isnothing, types) && continue
        # A `VkStructure` has no Julia value to pass by value.
        any(T -> T isa DataType && isabstracttype(T), (result, types...)) && continue
        first = isempty(parameters) ? "" : parameters[1].type
        level = first in ("VkInstance", "VkPhysicalDevice") ? INSTANCE : first in dispatchable ? DEVICE : GLOBAL
        names = [_field_name(p.name) for p in parameters]
        push!(commands, (name = Symbol(name), level, result = something(result, Cvoid), parameters = names, types))
        Core.eval(g.mod, :(function $(Symbol(name)) end))
        push!(g.names, Symbol(name))
    end
    return commands
end

function generate!(mod::Module, paths::Vector{String})
    r = read_registry(paths)
    constants = Dict{String,Any}()
    for (name, value) in r.constants
        value isa Alias || (constants[name] = value)
    end
    # Defined by hand in LibVulkan, before this runs.
    by_hand = Set(["VkBool32", "VK_TRUE", "VK_FALSE"])
    g = Generator(mod, r, _needed_types(r), constants, by_hand, Symbol[])
    _define_scalars!(g)
    _define_enums!(g)
    _define_constants!(g)
    _define_composites!(g)
    _define_type_aliases!(g)
    commands = _commands(g)
    return commands, g.names
end
