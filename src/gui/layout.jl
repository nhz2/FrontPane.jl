# Arithmetic on rectangles, for laying things out by hand.
#
# There is no layout engine: every widget is given the rectangle it occupies.
# These functions make it easy to work those rectangles out, by taking pieces
# off a larger one or dividing it up. They only compute; nothing is drawn or
# remembered, and they do not care what the numbers measure: they serve the
# fractions of a `Rect`, which widgets take, and the pixels of a `PixelRect`,
# which the drawing functions take, alike, and give back the kind they were
# given.

"""
    inset(rect, amount)
    inset(rect, horizontal, vertical)

`rect` made smaller by `amount` on every side, or by `horizontal` on the left
and right and `vertical` on the top and bottom. Negative amounts make it
larger. `rect` is a [`Rect`](@ref) or a [`PixelRect`](@ref), and so is what
it gives.
"""
inset(rect::_AnyRect, amount::Real) = inset(rect, amount, amount)
inset(rect::R, horizontal::Real, vertical::Real) where {R<:_AnyRect} =
    R(rect.x + horizontal, rect.y + vertical,
      max(0.0, rect.width - 2 * horizontal),
      max(0.0, rect.height - 2 * vertical))

"""
    cut_top(rect, height; gap = 0) -> (piece, rest)
    cut_bottom(rect, height; gap = 0) -> (piece, rest)
    cut_left(rect, width; gap = 0) -> (piece, rest)
    cut_right(rect, width; gap = 0) -> (piece, rest)

Take a piece of the given height or width off one side of `rect`. Returns that
piece and what is left of `rect`, with `gap` left out between the two.

Laying out a column of rows is taking one off the top again and again:

```julia
row, area = cut_top(area, 0.05; gap = 0.01)
name, control = cut_left(row, 0.08; gap = 0.01)
```

A piece is never larger than what is there, and the rest is empty once
everything has been taken. Both are of the kind `rect` is, a [`Rect`](@ref)
or a [`PixelRect`](@ref).
"""
function cut_top(rect::R, height::Real; gap::Real = 0) where {R<:_AnyRect}
    taken = clamp(height, 0.0, rect.height)
    used = min(rect.height, taken + gap)
    return R(rect.x, rect.y, rect.width, taken),
           R(rect.x, rect.y + used, rect.width, rect.height - used)
end

function cut_bottom(rect::R, height::Real; gap::Real = 0) where {R<:_AnyRect}
    taken = clamp(height, 0.0, rect.height)
    used = min(rect.height, taken + gap)
    return R(rect.x, rect.y + rect.height - taken, rect.width, taken),
           R(rect.x, rect.y, rect.width, rect.height - used)
end

function cut_left(rect::R, width::Real; gap::Real = 0) where {R<:_AnyRect}
    taken = clamp(width, 0.0, rect.width)
    used = min(rect.width, taken + gap)
    return R(rect.x, rect.y, taken, rect.height),
           R(rect.x + used, rect.y, rect.width - used, rect.height)
end

function cut_right(rect::R, width::Real; gap::Real = 0) where {R<:_AnyRect}
    taken = clamp(width, 0.0, rect.width)
    used = min(rect.width, taken + gap)
    return R(rect.x + rect.width - taken, rect.y, taken, rect.height),
           R(rect.x, rect.y, rect.width - used, rect.height)
end

@doc (@doc cut_top) cut_bottom
@doc (@doc cut_top) cut_left
@doc (@doc cut_top) cut_right

"""
    split_columns(rect, count; gap = 0) -> Vector
    split_rows(rect, count; gap = 0) -> Vector

Divide `rect` into `count` columns side by side, or rows one below the other,
of equal size, with `gap` between neighbors. They are of the kind `rect` is.
"""
function split_columns(rect::R, count::Integer; gap::Real = 0) where {R<:_AnyRect}
    count >= 0 || throw(ArgumentError("the number of columns cannot be negative"))
    width = count == 0 ? 0.0 : max(0.0, (rect.width - (count - 1) * gap) / count)
    return [R(rect.x + (i - 1) * (width + gap), rect.y, width, rect.height) for i in 1:count]
end

function split_rows(rect::R, count::Integer; gap::Real = 0) where {R<:_AnyRect}
    count >= 0 || throw(ArgumentError("the number of rows cannot be negative"))
    height = count == 0 ? 0.0 : max(0.0, (rect.height - (count - 1) * gap) / count)
    return [R(rect.x, rect.y + (i - 1) * (height + gap), rect.width, height) for i in 1:count]
end

@doc (@doc split_columns) split_rows

"""
    Rows(area, height; gap = 0)

Rows handed out from the top of `area`, one below the other, each `height`
high unless [`row!`](@ref) is given another height, with `gap` between them.
`rows.area` is what is left of `area`, and the rows are of the same kind, a
[`Rect`](@ref) or a [`PixelRect`](@ref). Like the other layout functions,
this only computes rectangles.

[`begin_scroll!`](@ref) and [`scroll!`](@ref) give rows that do not run out,
for content of any height.

```julia
rows = Rows(panel, 0.05; gap = 0.01)
button!(window, ID(1), row!(rows), "Reset")
name, control = cut_left(row!(rows), 0.1; gap = 0.01)   # a row splits like any rectangle
```
"""
mutable struct Rows{R<:_AnyRect}
    area::R
    const height::Float64
    const gap::Float64
end
Rows(area::R, height::Real; gap::Real = 0) where {R<:_AnyRect} = Rows{R}(area, height, gap)

"""
    row!(rows::Rows, height = rows.height)

The next row of `rows`, `height` high: the top of what is left of its area,
which is then taken off, with the gap below it. Once a fixed area has run out,
the rows are empty.
"""
function row!(rows::Rows, height::Real = rows.height)
    piece, rows.area = cut_top(rows.area, height; gap = rows.gap)
    return piece
end
