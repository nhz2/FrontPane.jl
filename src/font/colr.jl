# Color glyphs of 'COLR' version 1 (see `ColorPaints`): each a graph of
# paints, from the paint of its base glyph down. A paint fills what the
# glyphs above it in the graph clip it to (`PAINT_GLYPH`), with a solid color
# or a gradient, in the transforms above it; or it is made of the paints
# below it, composited. What is drawn of a glyph is clipped to its clip box,
# if it has one; a glyph without one must be bounded by the outlines of its
# glyphs, and its box is the box around them.
#
# The graphs are checked when the face is made. A glyph whose graph is
# damaged, has a cycle, uses the color of the text, or is too deep or too big
# to draw is not drawn in color, as with `_color_layers`. A paint of a kind
# that is not known draws nothing. A variable font is drawn as its default
# instance: what the paints are before their variations.
#
# As the spec has it, colors are interpolated, and composited, in linear
# light with alpha multiplied in.

const PAINT_COLR_LAYERS = 0x01
const PAINT_SOLID = 0x02
const PAINT_LINEAR_GRADIENT = 0x04
const PAINT_RADIAL_GRADIENT = 0x06
const PAINT_SWEEP_GRADIENT = 0x08
const PAINT_GLYPH = 0x0a
const PAINT_COLR_GLYPH = 0x0b
const PAINT_TRANSFORM = 0x0c
const PAINT_TRANSLATE = 0x0e
const PAINT_SCALE = 0x10
const PAINT_SCALE_AROUND_CENTER = 0x12
const PAINT_SCALE_UNIFORM = 0x14
const PAINT_SCALE_UNIFORM_AROUND_CENTER = 0x16
const PAINT_ROTATE = 0x18
const PAINT_ROTATE_AROUND_CENTER = 0x1a
const PAINT_SKEW = 0x1c
const PAINT_SKEW_AROUND_CENTER = 0x1e
const PAINT_COMPOSITE = 0x20

# What kind of paint a format is. Each of formats 2 to 9, and 12 to 31, has a
# variable form, one more, which starts as it does, with the paint's values
# before their variations.
_paint_kind(format::UInt8) = (0x02 <= format <= 0x09 || 0x0c <= format <= 0x1f) ? format & 0xfe : format

# How a color line goes on past its first and last stops.
const EXTEND_PAD = 0x00
const EXTEND_REPEAT = 0x01
const EXTEND_REFLECT = 0x02

# Ways of compositing, of `PAINT_COMPOSITE`: Porter and Duff's, then the
# blend modes of W3C's Compositing and Blending Level 1.
const COMPOSITE_CLEAR = 0x00
const COMPOSITE_SRC = 0x01
const COMPOSITE_DEST = 0x02
const COMPOSITE_SRC_OVER = 0x03
const COMPOSITE_DEST_OVER = 0x04
const COMPOSITE_SRC_IN = 0x05
const COMPOSITE_DEST_IN = 0x06
const COMPOSITE_SRC_OUT = 0x07
const COMPOSITE_DEST_OUT = 0x08
const COMPOSITE_SRC_ATOP = 0x09
const COMPOSITE_DEST_ATOP = 0x0a
const COMPOSITE_XOR = 0x0b
const COMPOSITE_PLUS = 0x0c
const COMPOSITE_SCREEN = 0x0d
const COMPOSITE_OVERLAY = 0x0e
const COMPOSITE_DARKEN = 0x0f
const COMPOSITE_LIGHTEN = 0x10
const COMPOSITE_COLOR_DODGE = 0x11
const COMPOSITE_COLOR_BURN = 0x12
const COMPOSITE_HARD_LIGHT = 0x13
const COMPOSITE_SOFT_LIGHT = 0x14
const COMPOSITE_DIFFERENCE = 0x15
const COMPOSITE_EXCLUSION = 0x16
const COMPOSITE_MULTIPLY = 0x17
const COMPOSITE_HUE = 0x18
const COMPOSITE_SATURATION = 0x19
const COMPOSITE_COLOR = 0x1a
const COMPOSITE_LUMINOSITY = 0x1b

# The most paints a graph can have from its top to its bottom, counting both;
# the most it takes to draw it, counting a paint each time it is drawn, as a
# graph can use a paint many times, and the paints under it each time, and
# a gradient once more for each stop of its color line; the most paints on a
# path down it that clip what is under them, each of which keeps a mask
# while it is drawn; and the most composites on a path down it, each of
# which keeps two bitmaps. Noto Color Emoji's deepest graph is 10 paints,
# its biggest takes 6688 to draw, and it has 4 paints that clip on a path,
# of which 3 composites, at most.
const MAX_PAINT_DEPTH = 64
const MAX_PAINT_COST = 1 << 14
const MAX_CLIP_DEPTH = 16
const MAX_COMPOSITE_DEPTH = 8

# How many paints checking a face's graphs and finding the boxes of those
# without clip boxes can go through, all together, glyph by glyph; those
# after are drawn plain. Noto's take 162786, and would take 473936 if none
# had clip boxes.
const MAX_LOAD_WORK = 1 << 21

# The biggest box a glyph that is a graph can have, in square ems: its
# bitmap, and those it keeps while it is drawn, are as big. Noto's biggest
# is 1.9.
const MAX_BOX_AREA = 4

_u24(table::SfntTable, at::Integer) = (UInt32(_u8(table, at)) << 16) | _u16(table, at + 1)
_f2dot14(table::SfntTable, at::Integer) = _i16(table, at) / 16384.0
_fixed(table::SfntTable, at::Integer) = reinterpret(Int32, _u32(table, at)) / 65536.0

# ---------------------------------------------------------------------------
# Transforms, as (xx, yx, xy, yy, dx, dy): (x, y) to
# (xx * x + xy * y + dx, yx * x + yy * y + dy).

const Affine = NTuple{6,Float64}
const IDENTITY = (1.0, 0.0, 0.0, 1.0, 0.0, 0.0)

# `a` after `b`.
_compose(a::Affine, b::Affine) =
    (a[1] * b[1] + a[3] * b[2], a[2] * b[1] + a[4] * b[2], a[1] * b[3] + a[3] * b[4], a[2] * b[3] + a[4] * b[4],
     a[1] * b[5] + a[3] * b[6] + a[5], a[2] * b[5] + a[4] * b[6] + a[6])

_apply(m::Affine, x::Real, y::Real) = (m[1] * x + m[3] * y + m[5], m[2] * x + m[4] * y + m[6])

# `m` about the point (x, y) instead of the origin.
_around(m::Affine, x::Real, y::Real) =
    (m[1], m[2], m[3], m[4], x - m[1] * x - m[3] * y, y - m[2] * x - m[4] * y)

# The inverse of `m`, or `nothing` if it flattens the plane onto a line, or
# nearly enough that its inverse is not finite.
function _inverse(m::Affine)
    det = m[1] * m[4] - m[3] * m[2]
    (det != 0 && isfinite(det)) || return nothing
    xx, yx, xy, yy = m[4] / det, -m[2] / det, -m[3] / det, m[1] / det
    inverse = (xx, yx, xy, yy, -(xx * m[5] + xy * m[6]), -(yx * m[5] + yy * m[6]))
    return all(isfinite, inverse) ? inverse : nothing
end

# The transform of the paint at `at`, of `kind`, from `PAINT_TRANSFORM` to
# `PAINT_SKEW_AROUND_CENTER`. Angles are in half turns, counterclockwise.
function _paint_transform(colr::SfntTable, at::Int, kind::UInt8)
    if kind == PAINT_TRANSFORM
        t = at + Int(_u24(colr, at + 4))
        return (_fixed(colr, t), _fixed(colr, t + 4), _fixed(colr, t + 8), _fixed(colr, t + 12),
                _fixed(colr, t + 16), _fixed(colr, t + 20))
    elseif kind == PAINT_TRANSLATE
        return (1.0, 0.0, 0.0, 1.0, Float64(_i16(colr, at + 4)), Float64(_i16(colr, at + 6)))
    elseif kind == PAINT_SCALE || kind == PAINT_SCALE_AROUND_CENTER
        m = (_f2dot14(colr, at + 4), 0.0, 0.0, _f2dot14(colr, at + 6), 0.0, 0.0)
        kind == PAINT_SCALE && return m
        return _around(m, _i16(colr, at + 8), _i16(colr, at + 10))
    elseif kind == PAINT_SCALE_UNIFORM || kind == PAINT_SCALE_UNIFORM_AROUND_CENTER
        s = _f2dot14(colr, at + 4)
        kind == PAINT_SCALE_UNIFORM && return (s, 0.0, 0.0, s, 0.0, 0.0)
        return _around((s, 0.0, 0.0, s, 0.0, 0.0), _i16(colr, at + 6), _i16(colr, at + 8))
    elseif kind == PAINT_ROTATE || kind == PAINT_ROTATE_AROUND_CENTER
        angle = _f2dot14(colr, at + 4)
        s, c = sinpi(angle), cospi(angle)
        kind == PAINT_ROTATE && return (c, s, -s, c, 0.0, 0.0)
        return _around((c, s, -s, c, 0.0, 0.0), _i16(colr, at + 6), _i16(colr, at + 8))
    else
        # A skew of the x axis turns the y axis counterclockwise, and of the
        # y axis the x axis.
        m = (1.0, tanpi(_f2dot14(colr, at + 6)), -tanpi(_f2dot14(colr, at + 4)), 1.0, 0.0, 0.0)
        kind == PAINT_SKEW && return m
        return _around(m, _i16(colr, at + 8), _i16(colr, at + 10))
    end
end

# ---------------------------------------------------------------------------
# Reading the table, and checking the graphs.

# The color glyphs of 'COLR' version 1 in `tables`, and the box of each, in
# design units, by glyph, from `boxes`, those of the outlines.
function _color_paints(tables::Dict{String,SfntTable}, boxes::Vector{NTuple{4,Int32}}, units_per_em::Integer)
    paint_boxes = Dict{UInt32,NTuple{4,Int32}}()
    none = (ColorPaints(SfntTable(UInt8[], 0, 0, "COLR"), NTuple{4,UInt8}[], 0, Dict{UInt32,Int}(),
                        Dict{UInt32,NTuple{4,Int32}}()), paint_boxes)
    colr, cpal = get(tables, "COLR", nothing), get(tables, "CPAL", nothing)
    (colr === nothing || cpal === nothing) && return none
    glyph_count = length(boxes)
    try
        _u16(colr, 0) == 1 || return none
        list = Int(_u32(colr, 14))
        list == 0 && return none
        layers, clip_list = Int(_u32(colr, 18)), Int(_u32(colr, 22))
        palette = _first_palette(cpal)
        roots = Dict{UInt32,Int}()
        for k in 0:Int(_u32(colr, list)) - 1
            record = list + 4 + 6k
            glyph = UInt32(_u16(colr, record))
            # Glyph 0, the "missing glyph" box, is what is drawn when nothing
            # else is, so it is always one that can be.
            0 < glyph < glyph_count && !haskey(roots, glyph) && (roots[glyph] = list + Int(_u32(colr, record + 2)))
        end
        clips = _clip_boxes(colr, clip_list, roots)
        checker = PaintChecker(colr, length(palette), layers, layers == 0 ? 0 : Int(_u32(colr, layers)), roots,
                               glyph_count, Dict{Int,PaintCheck}(), Dict{Int,Int}(), Set{Int}(), Int[],
                               Ref(MAX_LOAD_WORK))
        # Those that can be drawn, by themselves or in others' graphs, and
        # of those, the boxes of the ones that can be drawn by themselves:
        # bounded, with something to draw, and not too big (see
        # `MAX_BOX_AREA`).
        good = Dict{UInt32,Int}()
        for glyph in sort!(collect(keys(roots)))
            root = roots[glyph]
            check = try
                _check_paint!(checker, root, 1)
            catch e
                e isa ArgumentError || rethrow()
                empty!(checker.path)
                empty!(checker.stack)
                BROKEN_PAINT
            end
            check.cost > 0 || continue
            good[glyph] = root
            clip = get(clips, glyph, nothing)
            box = clip === nothing ? _bounds_box(checker, clips, boxes, root) : clip
            box === nothing && continue
            area = (Float64(box[3]) - box[1]) * (Float64(box[4]) - box[2])
            area <= MAX_BOX_AREA * Float64(units_per_em)^2 && (paint_boxes[glyph] = box)
        end
        # Those checked in others' graphs, as they were, though not by
        # themselves once `checker.work_left` ran out.
        for (glyph, root) in roots
            check = get(checker.checked, root, BROKEN_PAINT)
            check.cost > 0 && (good[glyph] = root)
        end
        isempty(good) && return none
        filter!(((glyph, _),) -> haskey(good, glyph), clips)
        return ColorPaints(colr, palette, layers, good, clips), paint_boxes
    catch e
        e isa ArgumentError || rethrow()
        empty!(paint_boxes)
        return none
    end
end

# The clip boxes of the glyphs of `roots`, from the clip list at `at`, if it
# is one there is. Of two boxes of a glyph, the later one is read; a box
# that is not one, or not in the table, is not, nor are records past its end.
function _clip_boxes(colr::SfntTable, at::Int, roots::Dict{UInt32,Int})
    clips = Dict{UInt32,NTuple{4,Int32}}()
    (at == 0 || at + 5 > colr.length || _u8(colr, at) != 1) && return clips
    count = min(Int(_u32(colr, at + 1)), (colr.length - at - 5) ÷ 7)
    starts, stops, boxes = UInt16[], UInt16[], NTuple{4,Int32}[]
    for k in 0:count - 1
        record = at + 5 + 7k
        offset = Int(_u24(colr, record + 4))
        box = at + offset
        (offset != 0 && box + 9 <= colr.length && _u8(colr, box) in (0x01, 0x02)) || continue
        left, bottom = Int32(_i16(colr, box + 1)), Int32(_i16(colr, box + 3))
        right, top = Int32(_i16(colr, box + 5)), Int32(_i16(colr, box + 7))
        (left <= right && bottom <= top) || continue
        push!(starts, _u16(colr, record)); push!(stops, _u16(colr, record + 2))
        push!(boxes, (left, bottom, right, top))
    end
    order = sortperm(starts)
    starts, stops, boxes = starts[order], stops[order], boxes[order]
    for glyph in keys(roots)
        i = searchsortedlast(starts, glyph)
        i > 0 && glyph <= stops[i] && (clips[glyph] = boxes[i])
    end
    return clips
end

const BROKEN_PAINT = PaintCheck(0, 0, 0, 0)
const TOO_DEEP_PAINT = PaintCheck(0, -1, 0, 0)

# Check the paint at `at`, `depth` paints from the top of the graph, and
# those under it: how much drawing it takes, or that it cannot be drawn.
# Throws an `ArgumentError` once `c.work_left` runs out.
function _check_paint!(c::PaintChecker, at::Int, depth::Int)
    c.work_left[] -= 1
    c.work_left[] < 0 && throw(ArgumentError("the graphs of paints take too much to check"))
    known = get(c.checked, at, nothing)
    if known !== nothing
        known.cost > 0 && depth + known.height - 1 > MAX_PAINT_DEPTH && return TOO_DEEP_PAINT
        return known
    end
    at in c.path && return BROKEN_PAINT                 # a cycle
    (depth > MAX_PAINT_DEPTH || get(c.too_deep, at, typemax(Int)) <= depth) && return TOO_DEEP_PAINT
    push!(c.path, at)
    first = length(c.stack)
    cost = _push_paints_under!(c, at)
    usable = cost > 0
    height, clips, composites, deep = 1, 0, 0, false
    if usable
        for i in first + 1:length(c.stack)
            under = _check_paint!(c, c.stack[i], depth + 1)
            if under === TOO_DEEP_PAINT
                deep = true
            elseif under.cost == 0
                usable = false
                break
            else
                cost = min(cost + under.cost, MAX_PAINT_COST + 1)
                height = max(height, under.height + 1)
                clips = max(clips, under.clips)
                composites = max(composites, under.composites)
            end
        end
    end
    resize!(c.stack, first)
    delete!(c.path, at)
    if usable && deep
        # It is too deep here, and could be drawn higher up in a graph.
        c.too_deep[at] = min(depth, get(c.too_deep, at, typemax(Int)))
        return TOO_DEEP_PAINT
    end
    format = _u8(c.colr, at)
    kind = _paint_kind(format)
    (kind == PAINT_GLYPH || kind == PAINT_COLR_GLYPH || format == PAINT_COMPOSITE) && (clips += 1)
    format == PAINT_COMPOSITE && (composites += 1)
    check = usable && cost <= MAX_PAINT_COST && clips <= MAX_CLIP_DEPTH && composites <= MAX_COMPOSITE_DEPTH ?
            PaintCheck(cost, height, clips, composites) : BROKEN_PAINT
    c.checked[at] = check
    return check
end

# Push the paints under the paint at `at` onto `c.stack`, after reading what
# it has. Returns what drawing it takes, without those under it (see
# `MAX_PAINT_COST`), or 0 if it cannot be drawn.
function _push_paints_under!(c::PaintChecker, at::Int)
    colr = c.colr
    format = _u8(colr, at)
    kind = _paint_kind(format)
    if kind == PAINT_COLR_LAYERS
        count, first = Int(_u8(colr, at + 1)), Int(_u32(colr, at + 2))
        first + count <= c.layer_count || return 0
        for l in first:first + count - 1
            push!(c.stack, c.layers + Int(_u32(colr, c.layers + 4 + 4l)))
        end
    elseif kind == PAINT_SOLID
        _f2dot14(colr, at + 3)
        return _usable_color(c, _u16(colr, at + 1)) ? 1 : 0
    elseif kind == PAINT_LINEAR_GRADIENT || kind == PAINT_RADIAL_GRADIENT || kind == PAINT_SWEEP_GRADIENT
        offset = Int(_u24(colr, at + 1))
        offset == 0 && return 0
        _i16(colr, at + (kind == PAINT_SWEEP_GRADIENT ? 10 : 14))     # its last value
        line = at + offset
        size = isodd(format) ? 10 : 6
        count = Int(_u16(colr, line + 1))
        for s in 0:count - 1
            stop = line + 3 + size * s
            _f2dot14(colr, stop + 4)
            _usable_color(c, _u16(colr, stop + 2)) || return 0
        end
        return 1 + count
    elseif kind == PAINT_GLYPH
        offset = Int(_u24(colr, at + 1))
        (offset != 0 && _u16(colr, at + 4) < c.glyph_count) || return 0
        push!(c.stack, at + offset)
    elseif kind == PAINT_COLR_GLYPH
        root = get(c.roots, UInt32(_u16(colr, at + 1)), 0)
        root == 0 && return 0
        push!(c.stack, root)
    elseif PAINT_TRANSFORM <= kind <= PAINT_SKEW_AROUND_CENTER
        offset = Int(_u24(colr, at + 1))
        offset == 0 && return 0
        _paint_transform(colr, at, kind)
        push!(c.stack, at + offset)
    elseif format == PAINT_COMPOSITE
        source, backdrop = Int(_u24(colr, at + 1)), Int(_u24(colr, at + 5))
        (source != 0 && backdrop != 0) || return 0
        push!(c.stack, at + source, at + backdrop)
    end
    return 1
end

# Whether a paint can have color `index` of the palette: one it has, and not
# the color of the text, since a color glyph's bitmap is made once for every
# color of text.
_usable_color(c::PaintChecker, index::UInt16) = index != TEXT_COLOR && index < c.palette_size

# ---------------------------------------------------------------------------
# Boxes around graphs without clip boxes, as (left, bottom, right, top), in
# design units.

const NO_BOX = (Inf, Inf, -Inf, -Inf)
const ALL_BOX = (-Inf, -Inf, Inf, Inf)

_is_empty_box(b::NTuple{4,Float64}) = !(b[1] < b[3] && b[2] < b[4])
_box_union(a::NTuple{4,Float64}, b::NTuple{4,Float64}) =
    _is_empty_box(a) ? b : _is_empty_box(b) ? a : (min(a[1], b[1]), min(a[2], b[2]), max(a[3], b[3]), max(a[4], b[4]))
function _box_intersection(a::NTuple{4,Float64}, b::NTuple{4,Float64})
    box = (max(a[1], b[1]), max(a[2], b[2]), min(a[3], b[3]), min(a[4], b[4]))
    return _is_empty_box(box) ? NO_BOX : box
end
function _transformed_box(m::Affine, b::NTuple{4,Float64})
    _is_empty_box(b) && return NO_BOX
    all(isfinite, b) || return ALL_BOX
    xs_ys = (_apply(m, b[1], b[2]), _apply(m, b[3], b[2]), _apply(m, b[1], b[4]), _apply(m, b[3], b[4]))
    box = (minimum(first, xs_ys), minimum(last, xs_ys), maximum(first, xs_ys), maximum(last, xs_ys))
    return all(isfinite, box) ? box : ALL_BOX
end
_float_box(b::NTuple{4,Int32}) = (Float64(b[1]), Float64(b[2]), Float64(b[3]), Float64(b[4]))

# The box, in whole design units, around what the graph from `root` draws,
# or `nothing` if it draws nothing, is not bounded by its glyphs, or
# `c.work_left` runs out before it is found.
function _bounds_box(c::PaintChecker, clips::Dict{UInt32,NTuple{4,Int32}}, boxes::Vector{NTuple{4,Int32}}, root::Int)
    b = _paint_bounds(c, clips, boxes, root, IDENTITY)
    c.work_left[] < 0 && return nothing
    (_is_empty_box(b) || !all(isfinite, b)) && return nothing
    left, bottom, right, top = floor(b[1]), floor(b[2]), ceil(b[3]), ceil(b[4])
    all(v -> -32768 <= v <= 32767, (left, bottom, right, top)) || return nothing
    return (Int32(left), Int32(bottom), Int32(right), Int32(top))
end

# The box around what the paint at `at` draws, in transform `m`, of a graph
# that has been checked.
function _paint_bounds(c::PaintChecker, clips::Dict{UInt32,NTuple{4,Int32}}, boxes::Vector{NTuple{4,Int32}}, at::Int,
                       m::Affine)
    c.work_left[] -= 1
    c.work_left[] < 0 && return NO_BOX
    colr = c.colr
    format = _u8(colr, at)
    kind = _paint_kind(format)
    if kind == PAINT_COLR_LAYERS
        box = NO_BOX
        first = Int(_u32(colr, at + 2))
        for l in first:first + Int(_u8(colr, at + 1)) - 1
            box = _box_union(box, _paint_bounds(c, clips, boxes, c.layers + Int(_u32(colr, c.layers + 4 + 4l)), m))
        end
        return box
    elseif kind == PAINT_SOLID || kind == PAINT_LINEAR_GRADIENT || kind == PAINT_RADIAL_GRADIENT ||
           kind == PAINT_SWEEP_GRADIENT
        return ALL_BOX
    elseif kind == PAINT_GLYPH
        outline = _transformed_box(m, _float_box(boxes[_u16(colr, at + 4) + 1]))
        _is_empty_box(outline) && return NO_BOX
        return _box_intersection(outline, _paint_bounds(c, clips, boxes, at + Int(_u24(colr, at + 1)), m))
    elseif kind == PAINT_COLR_GLYPH
        glyph = UInt32(_u16(colr, at + 1))
        box = _paint_bounds(c, clips, boxes, c.roots[glyph], m)
        clip = get(clips, glyph, nothing)
        return clip === nothing ? box : _box_intersection(box, _transformed_box(m, _float_box(clip)))
    elseif PAINT_TRANSFORM <= kind <= PAINT_SKEW_AROUND_CENTER
        return _paint_bounds(c, clips, boxes, at + Int(_u24(colr, at + 1)), _compose(m, _paint_transform(colr, at, kind)))
    elseif format == PAINT_COMPOSITE
        source = _paint_bounds(c, clips, boxes, at + Int(_u24(colr, at + 1)), m)
        backdrop = _paint_bounds(c, clips, boxes, at + Int(_u24(colr, at + 5)), m)
        mode = _u8(colr, at + 4)
        # Where the result is not transparent: where the source is, or the
        # backdrop is, or both, or either.
        mode in (COMPOSITE_SRC, COMPOSITE_SRC_OUT, COMPOSITE_DEST_ATOP) && return source
        mode in (COMPOSITE_DEST, COMPOSITE_DEST_OUT, COMPOSITE_SRC_ATOP) && return backdrop
        mode in (COMPOSITE_SRC_IN, COMPOSITE_DEST_IN) && return _box_intersection(source, backdrop)
        COMPOSITE_SRC_OVER <= mode <= COMPOSITE_LUMINOSITY && return _box_union(source, backdrop)
        return NO_BOX                                   # COMPOSITE_CLEAR, as is a mode not known
    end
    return NO_BOX
end

# ---------------------------------------------------------------------------
# Rendering.

# A buffer of `pool` for `index`, of `count` numbers, made if there is none.
# What it has is not cleared.
function _pooled!(pool::Vector{Vector{Float32}}, index::Int, count::Int)
    while length(pool) < index
        push!(pool, Float32[])
    end
    buffer = pool[index]
    resize!(buffer, count)
    return buffer
end

# Render color glyph `glyph` of `face.paints` at `size_key` into `colors`,
# four numbers a pixel of its box, which are all zero (see `_render_glyph!`).
function _render_paints!(colors::Vector{Float32}, scratch::RenderScratch, face::FontFace, glyph::UInt32,
                         size_key::Int64, left::Int, top::Int, width::Int, height::Int)
    paints = face.paints
    target = PaintTarget(size_key, left, top, width, height)
    mask = _pooled!(scratch.masks, 1, width * height)
    fill!(mask, 1.0f0)
    clip = get(paints.clips, glyph, nothing)
    clip === nothing || _clip_to_box!(mask, mask, scratch, face, clip, IDENTITY, target)
    _paint!(colors, mask, 1, 0, scratch, face, target, paints.roots[glyph], IDENTITY)
    return
end

# Draw the paint at `at`, in transform `m`, and the paints under it, over
# `colors`, clipped to `mask`, the coverage of each pixel by the glyphs above
# it, from 0 to 1. Of `scratch.masks`, the first `masks` are kept by the
# paints above it, `mask` among them, and of `scratch.groups`, the first
# `2composites`.
function _paint!(colors::Vector{Float32}, mask::Vector{Float32}, masks::Int, composites::Int, scratch::RenderScratch,
                 face::FontFace, target::PaintTarget, at::Int, m::Affine)
    paints = face.paints
    colr = paints.colr
    format = _u8(colr, at)
    kind = _paint_kind(format)
    count = target.width * target.height
    if kind == PAINT_COLR_LAYERS
        first = Int(_u32(colr, at + 2))
        for l in first:first + Int(_u8(colr, at + 1)) - 1
            layer = paints.layers + Int(_u32(colr, paints.layers + 4 + 4l))
            _paint!(colors, mask, masks, composites, scratch, face, target, layer, m)
        end
    elseif kind == PAINT_SOLID
        r, g, b, a = _palette_color(paints, _u16(colr, at + 1), _f2dot14(colr, at + 3))
        a > 0 && _fill_over!(colors, mask, Float32(r), Float32(g), Float32(b), Float32(a))
    elseif kind == PAINT_LINEAR_GRADIENT || kind == PAINT_RADIAL_GRADIENT || kind == PAINT_SWEEP_GRADIENT
        _paint_gradient!(colors, mask, scratch, face, target, at, format, kind, m)
    elseif kind == PAINT_GLYPH
        coverage = scratch.coverage
        resize!(coverage, count)
        _render_paint_glyph!(coverage, scratch, face, _u16(colr, at + 4), m, target) || return
        clip = _pooled!(scratch.masks, masks + 1, count)
        for i in 1:count
            clip[i] = mask[i] * coverage[i] * (1.0f0 / 255.0f0)
        end
        _paint!(colors, clip, masks + 1, composites, scratch, face, target, at + Int(_u24(colr, at + 1)), m)
    elseif kind == PAINT_COLR_GLYPH
        glyph = UInt32(_u16(colr, at + 1))
        root = get(paints.roots, glyph, 0)      # (which a checked graph's always is)
        root == 0 && return
        box = get(paints.clips, glyph, nothing)
        if box !== nothing
            clip = _pooled!(scratch.masks, masks + 1, count)
            _clip_to_box!(clip, mask, scratch, face, box, m, target)
            _paint!(colors, clip, masks + 1, composites, scratch, face, target, root, m)
        else
            _paint!(colors, mask, masks, composites, scratch, face, target, root, m)
        end
    elseif PAINT_TRANSFORM <= kind <= PAINT_SKEW_AROUND_CENTER
        under = _compose(m, _paint_transform(colr, at, kind))
        all(isfinite, under) || return
        _paint!(colors, mask, masks, composites, scratch, face, target, at + Int(_u24(colr, at + 1)), under)
    elseif format == PAINT_COMPOSITE
        # The backdrop and the source, each drawn alone, composited, and the
        # result drawn over `colors`, clipped to `mask`: once, as what the
        # glyphs above clip is the result.
        backdrop = _pooled!(scratch.groups, 2composites + 1, 4count)
        source = _pooled!(scratch.groups, 2composites + 2, 4count)
        whole = _pooled!(scratch.masks, masks + 1, count)
        fill!(backdrop, 0.0f0)
        fill!(source, 0.0f0)
        fill!(whole, 1.0f0)
        _paint!(backdrop, whole, masks + 1, composites + 1, scratch, face, target, at + Int(_u24(colr, at + 5)), m)
        _paint!(source, whole, masks + 1, composites + 1, scratch, face, target, at + Int(_u24(colr, at + 1)), m)
        mode = _u8(colr, at + 4)
        for i in 1:count
            coverage = mask[i]
            coverage == 0.0f0 && continue
            k = 4(i - 1)
            s = (source[k + 1], source[k + 2], source[k + 3], source[k + 4])
            b = (backdrop[k + 1], backdrop[k + 2], backdrop[k + 3], backdrop[k + 4])
            r, g, bl, a = _composite(mode, s, b) .* coverage
            rest = 1.0f0 - a
            colors[k + 1] = r + colors[k + 1] * rest
            colors[k + 2] = g + colors[k + 2] * rest
            colors[k + 3] = bl + colors[k + 3] * rest
            colors[k + 4] = a + colors[k + 4] * rest
        end
    end
    return
end

# Color `index` of the palette, its alpha times `alpha`, in linear light with
# alpha multiplied in.
function _palette_color(paints::ColorPaints, index::UInt16, alpha::Float64)
    red, green, blue, opacity = paints.palette[index + 1]
    a = opacity / 255.0 * clamp(alpha, 0.0, 1.0)
    return (SRGB_DECODED[red + 1] * a, SRGB_DECODED[green + 1] * a, SRGB_DECODED[blue + 1] * a, a)
end

# Draw a color, with alpha multiplied in, over `colors`, where `mask` has it.
function _fill_over!(colors::Vector{Float32}, mask::Vector{Float32}, r::Float32, g::Float32, b::Float32, a::Float32)
    for i in eachindex(mask)
        coverage = mask[i]
        coverage == 0.0f0 && continue
        k = 4(i - 1)
        rest = 1.0f0 - a * coverage
        colors[k + 1] = colors[k + 1] * rest + r * coverage
        colors[k + 2] = colors[k + 2] * rest + g * coverage
        colors[k + 3] = colors[k + 3] * rest + b * coverage
        colors[k + 4] = colors[k + 4] * rest + a * coverage
    end
    return
end

# Where a point in design units is, in 1/64 pixel from the bottom-left corner
# of the box of `target`: scaled as `_scale_units` scales, which it agrees
# with where they are both whole numbers.
function _target_point(face::FontFace, target::PaintTarget, x::Float64, y::Float64)
    scale = target.size_key / face.units_per_em
    return floor(x * scale + 0.5) - 64.0 * target.left, floor(y * scale + 0.5) - 64.0 * (target.top - target.height)
end

# How far from the box of `target` a point of an outline `_rasterize!` is
# given can be, in 1/64 pixel, for its arithmetic not to overflow.
const TARGET_LIMIT = 16777216.0

# Render `glyph`'s outline, in transform `m`, into `coverage`, a byte a pixel
# of the box of `target`. Returns false, leaving `coverage` as it was, if it
# has nothing to draw, or is so far from the box, as no font has it, that
# it is not drawn.
function _render_paint_glyph!(coverage::Vector{UInt8}, scratch::RenderScratch, face::FontFace, glyph::UInt16, m::Affine,
                              target::PaintTarget)
    outline = scratch.outline
    (_load_outline!(outline, face.outlines, glyph) && !isempty(outline.xs)) || return false
    xs, ys = scratch.xs, scratch.ys
    count = length(outline.xs)
    resize!(xs, count); resize!(ys, count)
    for i in 1:count
        x, y = _target_point(face, target, _apply(m, outline.xs[i], outline.ys[i])...)
        (abs(x) <= TARGET_LIMIT && abs(y) <= TARGET_LIMIT) || return false
        xs[i], ys[i] = unsafe_trunc(Int32, x), unsafe_trunc(Int32, y)
    end
    _rasterize!(coverage, 0, scratch.cells, xs, ys, outline, target.width, target.height)
    return true
end

# `mask` clipped to `box` in transform `m`, into `clip`, which can be `mask`.
function _clip_to_box!(clip::Vector{Float32}, mask::Vector{Float32}, scratch::RenderScratch, face::FontFace,
                       box::NTuple{4,Int32}, m::Affine, target::PaintTarget)
    left, bottom, right, top = box
    corners = (_apply(m, left, bottom), _apply(m, right, bottom), _apply(m, right, top), _apply(m, left, top))
    points = map(corner -> _target_point(face, target, corner...), corners)
    # Far from the box of `target`, what is cut away is where it changes
    # nothing (see `_add_line!`).
    near = 1048576.0
    low_x, low_y, high_x, high_y = -near, -near, 64.0 * target.width + near, 64.0 * target.height + near
    if !all(p -> low_x <= p[1] <= high_x && low_y <= p[2] <= high_y, points)
        all(p -> all(isfinite, p), points) || return fill!(clip, 0.0f0)
        cut = _cut_polygon(_cut_polygon(collect(points), 1, -1.0, -low_x), 1, 1.0, high_x)
        cut = _cut_polygon(_cut_polygon(cut, 2, -1.0, -low_y), 2, 1.0, high_y)
        length(cut) < 3 && return fill!(clip, 0.0f0)
        _clip_to_polygon!(clip, mask, scratch, target, cut)
    else
        _clip_to_polygon!(clip, mask, scratch, target, points)
    end
    return clip
end

# `mask` clipped to the polygon of `points`, in 1/64 pixel from the
# bottom-left corner of the box of `target`, into `clip`.
function _clip_to_polygon!(clip::Vector{Float32}, mask::Vector{Float32}, scratch::RenderScratch, target::PaintTarget,
                           points::Union{NTuple{4,NTuple{2,Float64}},Vector{NTuple{2,Float64}}})
    xs, ys = scratch.xs, scratch.ys
    count = length(points)
    resize!(xs, count); resize!(ys, count)
    for i in 1:count
        xs[i], ys[i] = unsafe_trunc(Int32, points[i][1]), unsafe_trunc(Int32, points[i][2])
    end
    outline = scratch.box
    resize!(outline.tags, count)
    fill!(outline.tags, POINT_ON)
    resize!(outline.ends, 1)
    outline.ends[1] = count
    coverage = scratch.coverage
    resize!(coverage, length(mask))
    _rasterize!(coverage, 0, scratch.cells, xs, ys, outline, target.width, target.height)
    for i in eachindex(mask)
        clip[i] = mask[i] * coverage[i] * (1.0f0 / 255.0f0)
    end
    return
end

# The polygon of `points` cut to where `sign` times coordinate `axis` is at
# most `edge`.
function _cut_polygon(points::Vector{NTuple{2,Float64}}, axis::Int, sign::Float64, edge::Float64)
    cut = NTuple{2,Float64}[]
    for i in eachindex(points)
        p, q = points[i], points[mod1(i + 1, length(points))]
        a, b = sign * p[axis] - edge, sign * q[axis] - edge
        a <= 0 && push!(cut, p)
        if (a < 0 && b > 0) || (a > 0 && b < 0)
            f = a / (a - b)
            push!(cut, (p[1] + f * (q[1] - p[1]), p[2] + f * (q[2] - p[2])))
        end
    end
    return cut
end

# ---------------------------------------------------------------------------
# Gradients.

# Read the color line at `line`, whose stops are `size` bytes each, into
# `scratch.stops`, in order: each stop's offset, and its color in linear
# light with alpha multiplied in. Returns how it extends.
function _read_color_line!(scratch::RenderScratch, paints::ColorPaints, line::Int, size::Int)
    colr = paints.colr
    stops = scratch.stops
    empty!(stops)
    for s in 0:Int(_u16(colr, line + 1)) - 1
        at = line + 3 + size * s
        r, g, b, a = _palette_color(paints, _u16(colr, at + 2), _f2dot14(colr, at + 4))
        push!(stops, (_f2dot14(colr, at), r, g, b, a))
    end
    # In order of their offsets; those at the same offset in the order they
    # are in the font.
    sort!(stops; by = first, alg = Base.Sort.DEFAULT_STABLE)
    extend = _u8(colr, line)
    return extend == EXTEND_REPEAT || extend == EXTEND_REFLECT ? extend : EXTEND_PAD
end

_stop_color(stop::NTuple{5,Float64}) = (stop[2], stop[3], stop[4], stop[5])

# The color of a color line at `t`, of the line's `stops` and how it extends.
# Below the first stop's offset, and from the last one's on, they are its
# color, if it does not repeat. Of stops at the same offset, the first one
# is the color up to it, and the last from it on.
function _color_at(stops::Vector{NTuple{5,Float64}}, extend::UInt8, t::Float64)
    low, high = stops[1][1], stops[end][1]
    # Infinitely far, where a repeating line has no color, the end's.
    isfinite(t) || return _stop_color(t < low ? stops[1] : stops[end])
    span = high - low
    if span > 0 && extend == EXTEND_REPEAT && !(low <= t <= high)
        # Each repetition after the line is up to and with its end, and each
        # before it from and with its start.
        u = mod(t - low, span)
        t = u == 0 && t > high ? high : low + u
    elseif span > 0 && extend == EXTEND_REFLECT
        u = mod(t - low, 2span)
        t = low + (u > span ? 2span - u : u)
    end
    t < low && return _stop_color(stops[1])
    t >= high && return _stop_color(stops[end])
    k = searchsortedlast(stops, (t,); by = first, lt = <)     # with -0.0 not less than 0.0
    a, b = stops[k], stops[k + 1]
    f = (t - a[1]) / (b[1] - a[1])
    return (a[2] + f * (b[2] - a[2]), a[3] + f * (b[3] - a[3]), a[4] + f * (b[4] - a[4]), a[5] + f * (b[5] - a[5]))
end

# Draw the gradient of the paint at `at`, in transform `m`, over `colors`,
# where `mask` has it: each pixel the color of the gradient at its middle.
function _paint_gradient!(colors::Vector{Float32}, mask::Vector{Float32}, scratch::RenderScratch, face::FontFace,
                          target::PaintTarget, at::Int, format::UInt8, kind::UInt8, m::Affine)
    paints = face.paints
    colr = paints.colr
    extend = _read_color_line!(scratch, paints, at + Int(_u24(colr, at + 1)), isodd(format) ? 10 : 6)
    stops = scratch.stops
    isempty(stops) && return
    flat = stops[end][1] == stops[1][1]
    flat && length(stops) > 1 && extend != EXTEND_PAD && return
    v(k) = Float64(_i16(colr, at + 4 + 2k))
    if kind == PAINT_LINEAR_GRADIENT
        linear = _linear_gradient(v(0), v(1), v(2), v(3), v(4), v(5))
        linear === nothing && return
        g = linear
    elseif kind == PAINT_RADIAL_GRADIENT
        g = (v(0), v(1), Float64(_u16(colr, at + 8)), v(3), v(4), Float64(_u16(colr, at + 14)))
        (g[1] == g[4] && g[2] == g[5] && g[3] == g[6]) && return
    else
        # The angles, in degrees counterclockwise, have a bias of a half turn.
        g = (v(0), v(1), 180.0 * (_f2dot14(colr, at + 8) + 1), 180.0 * (_f2dot14(colr, at + 10) + 1), 0.0, 0.0)
        g[3] == g[4] && extend != EXTEND_PAD && return
    end
    # From the middle of a pixel to where it is in the gradient's units.
    s = target.size_key / 64 / Float64(face.units_per_em)
    to_pixels = (s, 0.0, 0.0, -s, -Float64(target.left), Float64(target.top))
    inverse = _inverse(_compose(to_pixels, m))
    inverse === nothing && return
    width = target.width
    for i in eachindex(mask)
        coverage = mask[i]
        coverage == 0.0f0 && continue
        row, column = divrem(i - 1, width)
        x, y = _apply(inverse, column + 0.5, row + 0.5)
        t = kind == PAINT_LINEAR_GRADIENT ? _linear_offset(g, x, y) :
            kind == PAINT_RADIAL_GRADIENT ? _radial_offset(g, x, y) : _sweep_offset(g, x, y)
        isnan(t) && continue
        r, gr, b, a = _color_at(stops, extend, t)
        a > 0 || continue
        k = 4(i - 1)
        rest = 1.0f0 - Float32(a) * coverage
        colors[k + 1] = colors[k + 1] * rest + Float32(r) * coverage
        colors[k + 2] = colors[k + 2] * rest + Float32(gr) * coverage
        colors[k + 3] = colors[k + 3] * rest + Float32(b) * coverage
        colors[k + 4] = colors[k + 4] * rest + Float32(a) * coverage
    end
    return
end

# A linear gradient from (x0, y0) to (x1, y1), whose lines of a color are
# parallel to the line from (x0, y0) to (x2, y2), as `_linear_offset` takes
# it; `nothing` if there is no such gradient, as when the two lines are one.
function _linear_gradient(x0::Float64, y0::Float64, x1::Float64, y1::Float64, x2::Float64, y2::Float64)
    vx, vy, ux, uy = x1 - x0, y1 - y0, x2 - x0, y2 - y0
    across = vx * uy - vy * ux
    ((vx != 0 || vy != 0) && (ux != 0 || uy != 0) && across != 0) || return nothing
    return (x0, y0, ux / across, uy / across, 0.0, 0.0)
end

# Where (x, y) is on the color line of linear gradient `g`: 0 on the line of
# (x0, y0), and 1 on that of (x1, y1).
_linear_offset(g::Affine, x::Float64, y::Float64) = (x - g[1]) * g[4] - (y - g[2]) * g[3]

# Where (x, y) is on the color line of a radial gradient, from circle
# (g[1], g[2]) of radius g[3] at 0 to circle (g[4], g[5]) of radius g[6] at 1,
# and between and past them: the greatest offset at whose circle, which
# has a radius greater than 0, it is. NaN where there is none.
function _radial_offset(g::Affine, x::Float64, y::Float64)
    cx, cy, dr = g[4] - g[1], g[5] - g[2], g[6] - g[3]
    px, py = x - g[1], y - g[2]
    a = cx^2 + cy^2 - dr^2
    b = px * cx + py * cy + g[3] * dr
    c = px^2 + py^2 - g[3]^2
    radius(t) = g[3] + t * dr
    if a == 0
        b == 0 && return NaN
        t = c / 2b
        return radius(t) > 0 ? t : NaN
    end
    discriminant = b^2 - a * c
    discriminant < 0 && return NaN
    root = sqrt(discriminant)
    low, high = minmax((b - root) / a, (b + root) / a)
    radius(high) > 0 && return high
    radius(low) > 0 && return low
    return NaN
end

# Where (x, y) is on the color line of a sweep gradient about (g[1], g[2]),
# from angle g[3] at 0 to g[4] at 1, in degrees: by its angle, from 0 up to
# 360. With the two angles the same, it is the first color below them and
# the last from them on.
function _sweep_offset(g::Affine, x::Float64, y::Float64)
    angle = atand(y - g[2], x - g[1])
    angle < 0 && (angle += 360.0)
    g[3] == g[4] && return angle < g[3] ? -Inf : Inf
    return (angle - g[3]) / (g[4] - g[3])
end

# ---------------------------------------------------------------------------
# Compositing (see `COMPOSITE_CLEAR` and the rest): of `s`, the source, and
# `b`, the backdrop, colors in linear light with alpha multiplied in.

function _composite(mode::UInt8, s::NTuple{4,Float32}, b::NTuple{4,Float32})
    as, ab = s[4], b[4]
    mode == COMPOSITE_PLUS && return min.(s .+ b, 1.0f0)
    if mode <= COMPOSITE_XOR
        fs, fb = mode == COMPOSITE_SRC ? (1.0f0, 0.0f0) :
                 mode == COMPOSITE_DEST ? (0.0f0, 1.0f0) :
                 mode == COMPOSITE_SRC_OVER ? (1.0f0, 1.0f0 - as) :
                 mode == COMPOSITE_DEST_OVER ? (1.0f0 - ab, 1.0f0) :
                 mode == COMPOSITE_SRC_IN ? (ab, 0.0f0) :
                 mode == COMPOSITE_DEST_IN ? (0.0f0, as) :
                 mode == COMPOSITE_SRC_OUT ? (1.0f0 - ab, 0.0f0) :
                 mode == COMPOSITE_DEST_OUT ? (0.0f0, 1.0f0 - as) :
                 mode == COMPOSITE_SRC_ATOP ? (ab, 1.0f0 - as) :
                 mode == COMPOSITE_DEST_ATOP ? (1.0f0 - ab, as) :
                 mode == COMPOSITE_XOR ? (1.0f0 - ab, 1.0f0 - as) : (0.0f0, 0.0f0)
        return s .* fs .+ b .* fb
    end
    mode > COMPOSITE_LUMINOSITY && return (0.0f0, 0.0f0, 0.0f0, 0.0f0)        # as COMPOSITE_CLEAR
    # A blend mode: the colors, without alpha, blended where both are, and
    # each alone where only it is.
    cs = as > 0 ? (s[1] / as, s[2] / as, s[3] / as) : (0.0f0, 0.0f0, 0.0f0)
    cb = ab > 0 ? (b[1] / ab, b[2] / ab, b[3] / ab) : (0.0f0, 0.0f0, 0.0f0)
    blended = mode >= COMPOSITE_HUE ? _blend_nonseparable(mode, cb, cs) :
              (_blend(mode, cb[1], cs[1]), _blend(mode, cb[2], cs[2]), _blend(mode, cb[3], cs[3]))
    both = as * ab
    return (s[1] * (1 - ab) + b[1] * (1 - as) + both * blended[1], s[2] * (1 - ab) + b[2] * (1 - as) + both * blended[2],
            s[3] * (1 - ab) + b[3] * (1 - as) + both * blended[3], as + ab - both)
end

# A separable blend mode, of a channel of the backdrop and of the source.
function _blend(mode::UInt8, b::Float32, s::Float32)
    if mode == COMPOSITE_MULTIPLY
        return b * s
    elseif mode == COMPOSITE_SCREEN
        return b + s - b * s
    elseif mode == COMPOSITE_OVERLAY
        return _blend(COMPOSITE_HARD_LIGHT, s, b)
    elseif mode == COMPOSITE_DARKEN
        return min(b, s)
    elseif mode == COMPOSITE_LIGHTEN
        return max(b, s)
    elseif mode == COMPOSITE_COLOR_DODGE
        b == 0 && return 0.0f0
        s >= 1 && return 1.0f0
        return min(1.0f0, b / (1 - s))
    elseif mode == COMPOSITE_COLOR_BURN
        b >= 1 && return 1.0f0
        s <= 0 && return 0.0f0
        return 1 - min(1.0f0, (1 - b) / s)
    elseif mode == COMPOSITE_HARD_LIGHT
        return s <= 0.5f0 ? b * 2s : _blend(COMPOSITE_SCREEN, b, 2s - 1)
    elseif mode == COMPOSITE_SOFT_LIGHT
        s <= 0.5f0 && return b - (1 - 2s) * b * (1 - b)
        d = b <= 0.25f0 ? ((16b - 12) * b + 4) * b : sqrt(b)
        return b + (2s - 1) * (d - b)
    elseif mode == COMPOSITE_DIFFERENCE
        return abs(b - s)
    else                                                # COMPOSITE_EXCLUSION
        return b + s - 2b * s
    end
end

_luminosity(c::NTuple{3,Float32}) = 0.3f0 * c[1] + 0.59f0 * c[2] + 0.11f0 * c[3]
_saturation(c::NTuple{3,Float32}) = maximum(c) - minimum(c)

function _with_luminosity(c::NTuple{3,Float32}, l::Float32)
    d = l - _luminosity(c)
    c = c .+ d
    l = _luminosity(c)
    low, high = minimum(c), maximum(c)
    low < 0 && (c = l .+ (c .- l) .* (l / (l - low)))
    high > 1 && (c = l .+ (c .- l) .* ((1 - l) / (high - l)))
    return c
end

function _with_saturation(c::NTuple{3,Float32}, s::Float32)
    low, high = minimum(c), maximum(c)
    high > low || return (0.0f0, 0.0f0, 0.0f0)
    return (c .- low) .* (s / (high - low))
end

# A blend mode that is not separable, of the backdrop's color and the
# source's.
function _blend_nonseparable(mode::UInt8, b::NTuple{3,Float32}, s::NTuple{3,Float32})
    mode == COMPOSITE_HUE && return _with_luminosity(_with_saturation(s, _saturation(b)), _luminosity(b))
    mode == COMPOSITE_SATURATION && return _with_luminosity(_with_saturation(b, _saturation(s)), _luminosity(b))
    mode == COMPOSITE_COLOR && return _with_luminosity(s, _luminosity(b))
    return _with_luminosity(b, _luminosity(s))          # COMPOSITE_LUMINOSITY
end
