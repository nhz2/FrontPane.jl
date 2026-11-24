# Arithmetic on rectangles, for laying things out by hand.
#
# There is no layout engine: every widget is given the rectangle it occupies.
# These functions make it easy to work those rectangles out, by taking pieces
# off a larger one or dividing it up. They only compute; nothing is drawn or
# remembered, and they do not care what the numbers measure: they serve the
# relative coordinates of widgets and the pixels of the drawing functions
# alike.

"""
    inset(rect, amount) -> Rect
    inset(rect, horizontal, vertical) -> Rect

`rect` made smaller by `amount` on every side, or by `horizontal` on the left
and right and `vertical` on the top and bottom. Negative amounts make it larger.
"""
inset(rect::Rect, amount::Real) = inset(rect, amount, amount)
inset(rect::Rect, horizontal::Real, vertical::Real) =
    Rect(rect.x + horizontal, rect.y + vertical,
         max(0.0f0, rect.width - 2 * Float32(horizontal)),
         max(0.0f0, rect.height - 2 * Float32(vertical)))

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
everything has been taken.
"""
function cut_top(rect::Rect, height::Real; gap::Real = 0)
    taken = clamp(Float32(height), 0.0f0, rect.height)
    used = min(rect.height, taken + Float32(gap))
    return Rect(rect.x, rect.y, rect.width, taken),
           Rect(rect.x, rect.y + used, rect.width, rect.height - used)
end

function cut_bottom(rect::Rect, height::Real; gap::Real = 0)
    taken = clamp(Float32(height), 0.0f0, rect.height)
    used = min(rect.height, taken + Float32(gap))
    return Rect(rect.x, rect.y + rect.height - taken, rect.width, taken),
           Rect(rect.x, rect.y, rect.width, rect.height - used)
end

function cut_left(rect::Rect, width::Real; gap::Real = 0)
    taken = clamp(Float32(width), 0.0f0, rect.width)
    used = min(rect.width, taken + Float32(gap))
    return Rect(rect.x, rect.y, taken, rect.height),
           Rect(rect.x + used, rect.y, rect.width - used, rect.height)
end

function cut_right(rect::Rect, width::Real; gap::Real = 0)
    taken = clamp(Float32(width), 0.0f0, rect.width)
    used = min(rect.width, taken + Float32(gap))
    return Rect(rect.x + rect.width - taken, rect.y, taken, rect.height),
           Rect(rect.x, rect.y, rect.width - used, rect.height)
end

@doc (@doc cut_top) cut_bottom
@doc (@doc cut_top) cut_left
@doc (@doc cut_top) cut_right

"""
    split_columns(rect, count; gap = 0) -> Vector{Rect}
    split_rows(rect, count; gap = 0) -> Vector{Rect}

Divide `rect` into `count` columns side by side, or rows one below the other,
of equal size, with `gap` between neighbors.
"""
function split_columns(rect::Rect, count::Integer; gap::Real = 0)
    count >= 0 || throw(ArgumentError("the number of columns cannot be negative"))
    width = count == 0 ? 0.0f0 : max(0.0f0, (rect.width - (count - 1) * Float32(gap)) / count)
    return [Rect(rect.x + (i - 1) * (width + Float32(gap)), rect.y, width, rect.height) for i in 1:count]
end

function split_rows(rect::Rect, count::Integer; gap::Real = 0)
    count >= 0 || throw(ArgumentError("the number of rows cannot be negative"))
    height = count == 0 ? 0.0f0 : max(0.0f0, (rect.height - (count - 1) * Float32(gap)) / count)
    return [Rect(rect.x, rect.y + (i - 1) * (height + Float32(gap)), rect.width, height) for i in 1:count]
end

@doc (@doc split_columns) split_rows

"""
    Rows(area, height; gap = 0)

Rows handed out from the top of `area`, one below the other, each `height`
high unless [`row!`](@ref) is given another height, with `gap` between them.
`rows.area` is what is left of `area`. Like the other layout functions, this
only computes rectangles.

[`begin_scroll!`](@ref) and [`scroll!`](@ref) give rows that do not run out,
for content of any height.

```julia
rows = Rows(panel, 0.05; gap = 0.01)
button!(window, ID(1), row!(rows), "Reset")
name, control = cut_left(row!(rows), 0.1; gap = 0.01)   # a row splits like any rectangle
```
"""
mutable struct Rows
    area::Rect
    const height::Float32
    const gap::Float32
end
Rows(area::Rect, height::Real; gap::Real = 0) = Rows(area, Float32(height), Float32(gap))

"""
    row!(rows::Rows, height = rows.height) -> Rect

The next row of `rows`, `height` high: the top of what is left of its area,
which is then taken off, with the gap below it. Once a fixed area has run out,
the rows are empty.
"""
function row!(rows::Rows, height::Real = rows.height)
    piece, rows.area = cut_top(rows.area, height; gap = rows.gap)
    return piece
end
