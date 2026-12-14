# Rendering outlines: how much of each pixel an outline covers, as FreeType's
# "smooth" rasterizer computes it. The outline is cut into lines: a quadratic
# Bézier curve into as many pieces as FreeType cuts it into, and a cubic one
# where FreeType would cut it. Each line adds to the pixels it passes through
# the area it covers, exactly, signed by which way it goes (up or down), and
# where it leaves a row of pixels, the rest of the row to its right. Summed
# along a row from the left, that is how many times the outline covers each
# pixel, counting its contours' directions: as FreeType has it, coverage is
# that made positive, and at most one, which is the nonzero winding rule.
#
# Coordinates here are in pixels, from the top-left corner of the bitmap,
# with y down; the lines are added to `cells`, a row of `stride` numbers for
# each row of pixels, of which the first `width` are the row's pixels and
# the rest room for lines that end on its right edge.

# Add the line from (x0, y0) to (x1, y1) to `cells`. What of it is above or
# below the bitmap adds nothing, nor does what is right of it; what is left
# of it adds as much as if it were on the left edge. The outline of a glyph
# is inside its box, but a glyph that a clip box cuts (see colr.jl) is not.
function _add_line!(cells::Vector{Float32}, stride::Int, width::Int, height::Int,
                    x0::Float32, y0::Float32, x1::Float32, y1::Float32)
    w, h = Float32(width), Float32(height)
    if 0.0f0 <= min(x0, x1) && max(x0, x1) <= w && 0.0f0 <= min(y0, y1) && max(y0, y1) <= h
        _add_line_inside!(cells, stride, width, height, x0, y0, x1, y1)
        return
    end
    y0 == y1 && return
    # The part from `low` to `high` along it is between the top and the
    # bottom, and is cut where it crosses the left and right edges.
    dx, dy = x1 - x0, y1 - y0
    low, high = minmax(-y0 / dy, (h - y0) / dy)
    low, high = max(low, 0.0f0), min(high, 1.0f0)
    low < high || return
    left, right = dx == 0 ? (low, low) : minmax(clamp(-x0 / dx, low, high), clamp((w - x0) / dx, low, high))
    for (from, to) in ((low, left), (left, right), (right, high))
        from < to || continue
        middle = x0 + dx * (from + to) / 2
        middle > w && continue
        ya, yb = y0 + dy * from, y0 + dy * to
        if middle < 0
            _add_line_inside!(cells, stride, width, height, 0.0f0, ya, 0.0f0, yb)
        else
            _add_line_inside!(cells, stride, width, height, x0 + dx * from, ya, x0 + dx * to, yb)
        end
    end
    return
end

# The same, for a line inside the bitmap; a point a little outside, by
# rounding, is moved onto its edge.
function _add_line_inside!(cells::Vector{Float32}, stride::Int, width::Int, height::Int,
                           x0::Float32, y0::Float32, x1::Float32, y1::Float32)
    w, h = Float32(width), Float32(height)
    x0, x1 = clamp(x0, 0.0f0, w), clamp(x1, 0.0f0, w)
    y0, y1 = clamp(y0, 0.0f0, h), clamp(y1, 0.0f0, h)
    y0 == y1 && return
    direction = 1.0f0
    if y0 > y1
        x0, y0, x1, y1 = x1, y1, x0, y0
        direction = -1.0f0
    end
    slope = (x1 - x0) / (y1 - y0)
    x = x0
    for row in unsafe_trunc(Int, y0):min(unsafe_trunc(Int, ceil(y1)), height) - 1
        dy = min(Float32(row + 1), y1) - max(Float32(row), y0)
        next = clamp(x + slope * dy, 0.0f0, w)         # which rounding could put outside
        d = dy * direction
        left, right = minmax(x, next)
        line = row * stride
        floor_left = floor(left)
        ceil_right = ceil(right)
        i, j = unsafe_trunc(Int, floor_left), unsafe_trunc(Int, ceil_right)
        if j <= i + 1
            # Within one column: what is right of the line's middle there,
            # and all of the next.
            middle = 0.5f0 * (x + next) - floor_left
            cells[line + i + 1] += d - d * middle
            cells[line + i + 2] += d * middle
        else
            # Across columns: a triangle in the first, a trapezoid in each
            # one after, and what is left of the last's in it, then all of
            # the next.
            s = 1.0f0 / (right - left)
            from_left = left - floor_left
            first = 0.5f0 * s * (1.0f0 - from_left)^2
            to_right = right - ceil_right + 1.0f0
            last = 0.5f0 * s * to_right^2
            cells[line + i + 1] += d * first
            if j == i + 2
                cells[line + i + 2] += d * (1.0f0 - first - last)
            else
                second = s * (1.5f0 - from_left)
                cells[line + i + 2] += d * (second - first)
                for k in i + 2:j - 2
                    cells[line + k + 1] += d * s
                end
                before_last = second + (j - i - 3) * s
                cells[line + j] += d * (1.0f0 - before_last - last)
            end
            cells[line + j + 1] += d * last
        end
        x = next
    end
    return
end

# The curves are cut into lines in FreeType's integer arithmetic, in 1/256
# pixel from the bottom-left corner, y up, so that they are cut where
# FreeType cuts them: whether a piece is close enough to a line can depend on
# how its ends were rounded, and one piece more or less can move the edge
# by a tenth of a pixel. The lines are added in floating point.

# The line from (x0, y0) to (x1, y1), in 1/256 pixel from the bottom-left
# corner, y up.
_add_line!(cells::Vector{Float32}, stride::Int, width::Int, height::Int, x0::Int, y0::Int, x1::Int, y1::Int) =
    _add_line!(cells, stride, width, height, x0 * 0.00390625f0, height - y0 * 0.00390625f0,
               x1 * 0.00390625f0, height - y1 * 0.00390625f0)

# A quadratic Bézier curve from (x0, y0), cut into lines as FreeType cuts it:
# into 2^n pieces of equal steps of its parameter, n being how many times it
# must be halved until it is within a sixteenth of a pixel of a line, as
# each halving brings it four times as close. The points between the pieces
# are found by adding differences, in 32.32 fixed point.
function _add_conic!(cells::Vector{Float32}, stride::Int, width::Int, height::Int, x0::Int, y0::Int,
                     cx::Int, cy::Int, x1::Int, y1::Int)
    bx, by = cx - x0, cy - y0
    ax, ay = x1 - cx - bx, y1 - cy - by
    deviation = max(abs(ax), abs(ay))
    if deviation <= 64
        _add_line!(cells, stride, width, height, x0, y0, x1, y1)
        return
    end
    shift = 16
    while true
        deviation >>= 2
        shift -= 1
        deviation > 64 || break
    end
    rx, ry = ax << 2shift, ay << 2shift
    qx, qy = (bx << (shift + 17)) + rx, (by << (shift + 17)) + ry
    rx, ry = 2rx, 2ry
    px, py = x0 << 32, y0 << 32
    x, y = x0, y0
    for _ in 1:0x10000 >> shift
        px += qx; py += qy
        qx += rx; qy += ry
        nx, ny = px >> 32, py >> 32
        _add_line!(cells, stride, width, height, x, y, nx, ny)
        x, y = nx, ny
    end
    return
end

# A cubic Bézier curve, halved until each piece's control points are within
# a sixth of a pixel of the points a third of the way along its chord, as
# FreeType halves it, rounding down.
function _add_cubic!(cells::Vector{Float32}, stride::Int, width::Int, height::Int, x0::Int, y0::Int,
                     x1::Int, y1::Int, x2::Int, y2::Int, x3::Int, y3::Int, depth::Int = 0)
    if depth < 16 && (abs(2x3 - 3x2 + x0) > 128 || abs(2y3 - 3y2 + y0) > 128 ||
                      abs(x3 - 3x1 + 2x0) > 128 || abs(y3 - 3y1 + 2y0) > 128)
        ax, bx, cx = x0 + x1, x1 + x2, x2 + x3
        ay, by, cy = y0 + y1, y1 + y2, y2 + y3
        mx, my = (ax + 2bx + cx) >> 3, (ay + 2by + cy) >> 3
        _add_cubic!(cells, stride, width, height, x0, y0, ax >> 1, ay >> 1, (ax + bx) >> 2, (ay + by) >> 2, mx, my,
                    depth + 1)
        _add_cubic!(cells, stride, width, height, mx, my, (bx + cx) >> 2, (by + cy) >> 2, cx >> 1, cy >> 1, x3, y3,
                    depth + 1)
        return
    end
    _add_line!(cells, stride, width, height, x0, y0, x3, y3)
    return
end

# Render an outline into the `width` by `height` bytes of `pixels` after
# `start`, rows from the top: its points `xs` and `ys`, in 1/64 pixel from the
# bottom-left corner of the bitmap, y up, with the tags and contours of
# `outline`. Contours are read as FreeType's `FT_Outline_Decompose` reads
# them, in its integer arithmetic.
#
# `cells` is all zeros before, and is left so after: only what it grows by
# needs to be cleared.
function _rasterize!(pixels::Vector{T}, start::Int, cells::Vector{Float32}, xs::Vector{Int32},
                     ys::Vector{Int32}, outline::Outline, width::Int, height::Int) where {T}
    stride = width + 2
    if length(cells) < stride * height
        before = length(cells)
        resize!(cells, stride * height)
        fill!(view(cells, before + 1:length(cells)), 0.0f0)
    end
    tags = outline.tags
    first = 1
    for contour_end in outline.ends
        last = Int(contour_end)
        if first > last
            first = last + 1
            continue
        end
        tags[first] == POINT_CUBIC && error("a contour of an outline starts with a cubic control point")
        sx, sy = xs[first], ys[first]
        i = first
        if tags[first] != POINT_ON
            # A quadratic control point: start at the last point if it is
            # on the outline, else between the two.
            if tags[last] == POINT_ON
                sx, sy = xs[last], ys[last]
                last -= 1
            else
                sx, sy = (sx + xs[last]) ÷ Int32(2), (sy + ys[last]) ÷ Int32(2)
            end
            i -= 1
        end
        # From here on in 1/256 pixel.
        x, y = 4 * Int(sx), 4 * Int(sy)
        start_x, start_y = x, y
        while i < last
            i += 1
            tag = tags[i]
            if tag == POINT_ON
                nx, ny = 4 * Int(xs[i]), 4 * Int(ys[i])
                _add_line!(cells, stride, width, height, x, y, nx, ny)
                x, y = nx, ny
            elseif tag == POINT_CUBIC
                (i + 1 <= last && tags[i + 1] == POINT_CUBIC) || error("an outline has a lone cubic control point")
                c1x, c1y, c2x, c2y = 4 * Int(xs[i]), 4 * Int(ys[i]), 4 * Int(xs[i + 1]), 4 * Int(ys[i + 1])
                i += 2
                nx, ny = i <= last ? (4 * Int(xs[i]), 4 * Int(ys[i])) : (start_x, start_y)
                _add_cubic!(cells, stride, width, height, x, y, c1x, c1y, c2x, c2y, nx, ny)
                x, y = nx, ny
            else
                # Quadratic control points, with a point on the outline
                # halfway between each two that are next to each other.
                cx, cy = xs[i], ys[i]
                while true
                    if i < last
                        i += 1
                        if tags[i] == POINT_ON
                            nx, ny = 4 * Int(xs[i]), 4 * Int(ys[i])
                            _add_conic!(cells, stride, width, height, x, y, 4 * Int(cx), 4 * Int(cy), nx, ny)
                            x, y = nx, ny
                            break
                        end
                        tags[i] == POINT_CUBIC && error("an outline mixes quadratic and cubic curves")
                        nx, ny = 4 * Int((cx + xs[i]) ÷ Int32(2)), 4 * Int((cy + ys[i]) ÷ Int32(2))
                        _add_conic!(cells, stride, width, height, x, y, 4 * Int(cx), 4 * Int(cy), nx, ny)
                        x, y = nx, ny
                        cx, cy = xs[i], ys[i]
                    else
                        _add_conic!(cells, stride, width, height, x, y, 4 * Int(cx), 4 * Int(cy), start_x, start_y)
                        x, y = start_x, start_y
                        break
                    end
                end
            end
        end
        _add_line!(cells, stride, width, height, x, y, start_x, start_y)     # closing it
        first = Int(contour_end) + 1
    end
    # The sum along each row, made positive and at most one, to a byte as
    # FreeType makes it one: 256 steps, rounded down, and the last two the
    # same. Each cell is cleared as it is read.
    for row in 0:height - 1
        sum = 0.0f0
        line = view(cells, row * stride + 1:(row + 1) * stride)
        out = view(pixels, start + row * width + 1:start + (row + 1) * width)
        for column in eachindex(out)
            sum += line[column]
            line[column] = 0.0f0
            out[column] = _from_coverage(T, unsafe_trunc(UInt8, min(abs(sum) * 256.0f0, 255.0f0)))
        end
        line[end - 1] = line[end] = 0.0f0
    end
    return
end

# What a pixel of `_rasterize!` is made of: coverage, or the texel of a plain
# glyph (see render.jl).
_from_coverage(::Type{UInt8}, coverage::UInt8) = coverage
_from_coverage(::Type{RGBA{N0f8}}, coverage::UInt8) = _coverage_texel(coverage)
