# Shapes with smooth edges, drawn from the window's atlas.

# A filled disc of the given radius, kept in the atlas like a glyph. Rounded
# corners are quarters of it, so their edges are anti-aliased like text.
function _disc(atlas::GlyphAtlas, radius::Int)
    return get!(atlas.discs, radius) do
        side = 2 * radius
        x0, y0 = _allocate!(atlas, side, side)
        for row in 1:side, column in 1:side
            distance = hypot(column - 0.5 - radius, row - 0.5 - radius)
            coverage = clamp(radius - distance + 0.5, 0.0, 1.0)
            atlas.pixels[x0 + column, y0 + row] = _coverage_texel(round(UInt8, 255 * coverage))
        end
        _filled!(atlas, x0, y0, side)
        Glyph(x0, y0, side, side)
    end
end

# A check mark that fits a square of the given side, also kept in the atlas.
# It is drawn here rather than taken from the font, so that it is there
# whatever font is in use.
function _check_mark(atlas::GlyphAtlas, side::Int)
    return get!(atlas.checks, side) do
        x0, y0 = _allocate!(atlas, side, side)
        # Two strokes: down to the low point, then up to the right.
        a, b, c = (0.24, 0.53) .* side, (0.43, 0.72) .* side, (0.77, 0.30) .* side
        half = max(0.75, 0.065 * side)
        function distance(p, q, r)                 # from point p to the segment q-r
            d = r .- q
            t = clamp(sum((p .- q) .* d) / sum(d .* d), 0.0, 1.0)
            return hypot((p .- (q .+ t .* d))...)
        end
        for row in 1:side, column in 1:side
            p = (column - 0.5, row - 0.5)
            coverage = clamp(half - min(distance(p, a, b), distance(p, b, c)) + 0.5, 0.0, 1.0)
            atlas.pixels[x0 + column, y0 + row] = _coverage_texel(round(UInt8, 255 * coverage))
        end
        _filled!(atlas, x0, y0, side)
        Glyph(x0, y0, side, side)
    end
end

function _quad!(out::Vector{Vertex}, x0, y0, x1, y1, u0, v0, u1, v1, color::RGBA{N0f8})
    a, b = Vertex(x0, y0, u0, v0, color), Vertex(x1, y0, u1, v0, color)
    c, d = Vertex(x1, y1, u1, v1, color), Vertex(x0, y1, u0, v1, color)
    push!(out, a, b, c, a, c, d)
    return
end

const ROUNDED_RECT_VERTICES = 42

# Append the triangles of a rounded rectangle: always the same number of
# vertices, so that one can be overwritten by another later.
function _rounded_rect!(out::Vector{Vertex}, atlas::GlyphAtlas, rect::PixelRect, radius::Real,
                        color::RGBA{N0f8})
    x0, y0 = round(rect.x), round(rect.y)
    x1, y1 = round(rect.x + rect.width), round(rect.y + rect.height)
    x1, y1 = max(x0, x1), max(y0, y1)
    r = clamp(floor(Int, min(radius, (x1 - x0) / 2, (y1 - y0) / 2)), 0, 64)
    # Assigned once, so that `corner` below captures plain numbers.
    u, v = if r > 0
        disc = _disc(atlas, r)
        Float32(disc.u), Float32(disc.v)
    else
        0.0f0, 0.0f0
    end
    # With no radius the corners are empty and sample the atlas's opaque white.
    corner(ax, ay, bx, by, du, dv) = r > 0 ?
        _quad!(out, ax, ay, bx, by, u + du, v + dv, u + du + r, v + dv + r, color) :
        _quad!(out, ax, ay, bx, by, 0, 0, 0, 0, color)
    corner(x0, y0, x0 + r, y0 + r, 0, 0)
    corner(x1 - r, y0, x1, y0 + r, r, 0)
    corner(x0, y1 - r, x0 + r, y1, 0, r)
    corner(x1 - r, y1 - r, x1, y1, r, r)
    _quad!(out, x0 + r, y0, x1 - r, y0 + r, 0, 0, 0, 0, color)
    _quad!(out, x0, y0 + r, x1, y1 - r, 0, 0, 0, 0, color)
    _quad!(out, x0 + r, y1 - r, x1 - r, y1, 0, 0, 0, 0, color)
    return
end

"""
    draw_rect!(window, rect::PixelRect, color; radius = 0)

Fill `rect` with `color`, with corners rounded to `radius` pixels. The edges
of rounded corners are smooth. The rectangle is placed on whole pixels.
"""
function draw_rect!(window::Window, rect::PixelRect, color::Colorant; radius::Real = 0)
    _check_drawing(window)
    shape = empty!(window.gui.shape)
    _rounded_rect!(shape, window.gui.atlas, rect, radius, _rgba8(color))
    draw_tri!(window, shape)
    return
end
