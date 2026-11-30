# Shared by the test files.

headless(; kwargs...) = open_window(; headless = true, software = true, validation = VALIDATION, kwargs...)

const WHITE = RGBA(1, 1, 1, 1)

# Two triangles covering the rectangle, with a constant color and texel.
function rect!(window, x, y, w, h, color; u = 0, v = 0)
    a, b = Vertex(x, y, u, v, color), Vertex(x + w, y, u, v, color)
    c, d = Vertex(x + w, y + h, u, v, color), Vertex(x, y + h, u, v, color)
    draw_tri!(window, a, b, c)
    draw_tri!(window, a, c, d)
end

# Call `f` with the address of what `x` holds, as `ccall` would pass it as a
# `P`: converted with `cconvert`, which is kept alive while `f` runs.
function with_pointer(f, ::Type{P}, x) where {P<:Ptr}
    converted = Base.cconvert(P, x)
    return GC.@preserve converted f(Base.unsafe_convert(P, converted))
end

close_to(pixel, color; tolerance = 2 / 255) =
    all(abs(Float64(getfield(pixel, f)) - Float64(getfield(convert(RGBA{Float64}, color), f))) <= tolerance
        for f in (:r, :g, :b, :alpha))

# A small enum of our own, to test the macro apart from `Button`.
module Fruits
    using FrontPane: @namespaced_enum
    @namespaced_enum Fruit::UInt8 Basket begin
        apple
        pear = 5
        plum; fig
    end
end

# The keys held for shortcuts (select all, copy, ...) and for moving by words,
# which macOS has on other keys than the rest.
const COMMAND = Sys.isapple() ? Buttons.key_left_super : Buttons.key_left_control
const WORDS = Sys.isapple() ? Buttons.key_left_alt : Buttons.key_left_control

# The file the default font is read from.
const ARTIFACTS_TOML = joinpath(dirname(@__DIR__), "Artifacts.toml")
const JULIAMONO_PATH = joinpath(artifact_path(artifact_hash("JuliaMono", ARTIFACTS_TOML)), "JuliaMono-Regular.ttf")

# The fonts of the DejaVu release, whose contents the tests know.
const DEJAVU = joinpath(artifact_path(artifact_hash("DejaVu", ARTIFACTS_TOML)), "dejavu-fonts-ttf-2.37", "ttf")
dejavu(name) = joinpath(DEJAVU, name * ".ttf")

# A font collection (a .ttc file) made of the given font files' bytes, in order.
function font_collection(fonts::Vector{UInt8}...)
    u32(x) = reinterpret(UInt8, [hton(UInt32(x))])
    padded(n) = 4 * cld(n, 4)
    bases = Int[]
    cursor = padded(12 + 4 * length(fonts))
    for font in fonts
        push!(bases, cursor)
        cursor += padded(length(font))
    end
    out = vcat(Vector{UInt8}("ttcf"), u32(0x00010000), u32(length(fonts)), map(u32, bases)...)
    for (font, base) in zip(fonts, bases)
        append!(out, zeros(UInt8, base - length(out)))
        copy = Base.copy(font)
        # Offsets in the table directory are from the start of the file.
        for i in 0:Int(ntoh(reinterpret(UInt16, font[5:6])[1])) - 1
            at = 12 + 16i + 8
            offset = ntoh(reinterpret(UInt32, font[at + 1:at + 4])[1])
            copy[at + 1:at + 4] = u32(offset + base)
        end
        append!(out, copy)
    end
    return out
end
