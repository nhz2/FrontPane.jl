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

close_to(pixel, color; tolerance = 2 / 255) =
    all(abs(Float64(getfield(pixel, f)) - Float64(getfield(convert(RGBA{Float64}, color), f))) <= tolerance
        for f in (:r, :g, :b, :alpha))

# A small enum of our own, to test the macro apart from `Button`.
module Fruits
    using OpenWindows: @namespaced_enum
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
