# A namespaced enum: a type that wraps an integer, and a namespace that holds
# its members, as in the type `Button` and the member `Buttons.key_a`.
#
# Compared to `Base.@enum`, the member names do not land in the surrounding
# namespace, so a large set of them can be exported as two names.
# Compared to plain integer constants, a member has its own type, prints as
# its name, and cannot be confused with an unrelated integer.
#
# The namespace is a value of a type of its own, and not the enum type
# itself, although `Button.key_a` would read well. That needs a method for
# property access on the type `Button`, and Base reads properties of types it
# does not know exactly (`T.name`) everywhere. Julia only resolves such a call
# ahead of time while few methods could apply: three enums defined that way
# turned every one of those into a dynamic call, for every program that
# loaded them.

"""
    @namespaced_enum Name::IntegerType Namespace begin
        first
        second
        third = 10
        fourth; fifth
    end

Define the type `Name`, an immutable wrapper around an `IntegerType`, and the
constant `Namespace`, with the members `Namespace.first`, `Namespace.second`,
... Like `@enum`, a member without a value gets the previous value plus one,
starting at zero.

- `Namespace.member` is a compile-time constant of type `Name`.
- `instances(Name)` is a tuple of every member, in order of definition.
- `Integer(x)` and `Int(x)` give the value, `Name(value)` gives the member with
  that value or throws an `ArgumentError`, and `Symbol(x)` gives the name.
- `propertynames(Namespace)` lists the member names, so they tab-complete.
"""
macro namespaced_enum(head, namespace, block)
    (Meta.isexpr(head, :(::), 2) && head.args[1] isa Symbol) ||
        error("@namespaced_enum: expected `Name::IntegerType`, got `$head`")
    namespace isa Symbol || error("@namespaced_enum: expected a name for the namespace, got `$namespace`")
    Meta.isexpr(block, :block) || error("@namespaced_enum: expected a `begin ... end` block of members")
    name = head.args[1]
    basetype = Core.eval(__module__, head.args[2])
    (basetype isa DataType && basetype <: Integer && isbitstype(basetype)) ||
        error("@namespaced_enum: `$(head.args[2])` is not a primitive integer type")

    names = Symbol[]
    values = basetype[]
    next = 0
    for member in block.args
        member isa LineNumberNode && continue
        if member isa Symbol
            member_name = member
        elseif Meta.isexpr(member, :(=), 2) && member.args[1] isa Symbol
            member_name = member.args[1]
            next = Core.eval(__module__, member.args[2])
            next isa Integer || error("@namespaced_enum: the value of `$member_name` is not an integer")
        else
            error("@namespaced_enum: expected `name` or `name = value`, got `$member`")
        end
        typemin(basetype) <= next <= typemax(basetype) ||
            error("@namespaced_enum: the value $next of `$member_name` does not fit in $basetype")
        member_name in names && error("@namespaced_enum: `$member_name` is defined twice")
        next in values && error("@namespaced_enum: the value $next is used twice")
        push!(names, member_name)
        push!(values, next)
        next += 1
    end
    isempty(names) && error("@namespaced_enum: `$name` has no members")

    name_tuple = Tuple(names)
    value_tuple = Tuple(values)
    members = gensym(Symbol(name, :_members))
    namespace_type = Symbol(namespace, :Namespace)
    return esc(quote
        # A docstring written above the macro call lands on the type.
        Base.@__doc__ struct $name
            value::$basetype
            function $name(value::Integer)
                any(==(value), $value_tuple) ||
                    throw(ArgumentError(string("invalid value for ", $name, ": ", value)))
                return new(value % $basetype)
            end
        end
        const $members = NamedTuple{$name_tuple}(map(value -> $name(value), $value_tuple))

        struct $namespace_type end
        Base.@__doc__ const $namespace = $namespace_type()
        # With a constant member name this folds to a constant.
        @inline function Base.getproperty(::$namespace_type, member::Symbol)
            haskey($members, member) || throw(ArgumentError(
                string($(string(namespace)), " has no member `", member, "`")))
            return getfield($members, member)
        end
        Base.propertynames(::$namespace_type, private::Bool = false) = $name_tuple
        Base.show(io::IO, ::$namespace_type) = print(io, $(string(namespace)))
        Base.instances(::Type{$name}) = values($members)

        Base.Integer(x::$name) = getfield(x, :value)
        Base.Int(x::$name) = Int(getfield(x, :value))
        Base.isless(a::$name, b::$name) = isless(Integer(a), Integer(b))
        function Base.Symbol(x::$name)
            for i in 1:$(length(names))
                $value_tuple[i] == Integer(x) && return $name_tuple[i]
            end
            error("unreachable")
        end
        Base.print(io::IO, x::$name) = print(io, Symbol(x))
        Base.show(io::IO, x::$name) = print(io, $(string(namespace)), '.', Symbol(x))
        nothing
    end)
end
