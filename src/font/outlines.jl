# Glyph outlines, read from the font file: the quadratic ones of the 'glyf'
# table, and the cubic ones of 'CFF ' and 'CFF2', whose glyphs are small
# programs ("charstrings"). An outline is read as FreeType reads it unscaled
# and unhinted: in design units, as whole numbers, with every point where
# FreeType puts it, so that each glyph's box is FreeType's. A variable font's
# outlines are those of its default instance.
#
# Where each glyph is in the file is found when the face is made
# (`GlyphOutlines`), and its outline is read from there each time it is
# needed: once for its box, when the face is made, and again whenever it is
# rendered (see render.jl).
#
# A glyph that cannot be read, because it is damaged, has no outline, as a
# glyph that FreeType cannot load has none.

const OUTLINES_NONE = Int8(0)
const OUTLINES_GLYF = Int8(1)
const OUTLINES_CFF = Int8(2)
const OUTLINES_CFF2 = Int8(3)

# The tags of points.
const POINT_ON = 0x01           # on the outline
const POINT_CUBIC = 0x02        # off it: a control point of a cubic Bézier curve

Outline() = Outline(Int32[], Int32[], UInt8[], Int32[], Ref(0), CffStack(), Int[], zeros(Int32, CFF_STORAGE))

function Base.empty!(o::Outline)
    foreach(empty!, (o.xs, o.ys, o.tags, o.ends))
    o.components[] = 0
    return o
end

_damaged() = _bad_font("a glyph's outline is damaged")

# The most points, and contours, that an outline can have, as FreeType has
# it; and the most components a glyph can be made of, counting those of its
# components, which keeps a small damaged font from taking forever.
const OUTLINE_POINTS = 0xffff
const OUTLINE_CONTOURS = 0xffff
const OUTLINE_COMPONENTS = 0xffff

# Read `glyph`'s outline into `outline`, which is left empty if the glyph has
# nothing to draw. Returns false, with `outline` empty, if it is damaged.
function _load_outline!(outline::Outline, s::GlyphOutlines, glyph::Integer)
    empty!(outline)
    0 <= glyph < s.glyph_count || return false
    try
        if s.format == OUTLINES_GLYF
            # As FreeType does, the outline is moved so that its left side
            # bearing is the one 'hmtx' gives, where the two differ.
            shift = _read_glyf!(outline, s, Int(glyph), 0)
            if shift != 0
                xs = outline.xs
                for i in eachindex(xs)
                    xs[i] = _to_int32(xs[i] - shift)
                end
            end
        elseif s.format != OUTLINES_NONE
            _read_charstring!(outline, s, Int(glyph))
        end
    catch e
        e isa ArgumentError || rethrow()
        empty!(outline)
        return false
    end
    return true
end

# The box around all the points of `outline`, on the outline or not, as
# (left, bottom, right, top); all zeros if it has none.
function _control_box(outline::Outline)
    xs, ys = outline.xs, outline.ys
    isempty(xs) && return (Int32(0), Int32(0), Int32(0), Int32(0))
    left, right = extrema(xs)
    bottom, top = extrema(ys)
    return (left, bottom, right, top)
end

# The control box of every glyph of a face, as `FontFace` keeps them.
function _outline_boxes(s::GlyphOutlines)
    boxes = fill((Int32(0), Int32(0), Int32(0), Int32(0)), s.glyph_count)
    s.format == OUTLINES_NONE && return boxes
    outline = Outline()
    for glyph in 0:s.glyph_count - 1
        _load_outline!(outline, s, glyph) && (boxes[glyph + 1] = _control_box(outline))
    end
    return boxes
end

# Where the outlines of the face of `tables` are, from 'glyf' if it has one,
# as FreeType's TrueType driver comes first, else from 'CFF2' or 'CFF '.
function GlyphOutlines(data::Vector{UInt8}, tables::Dict{String,SfntTable}, glyph_count::Int)
    none = GlyphOutlines(OUTLINES_NONE, data, glyph_count, 0, 0, 0, 0, 0, UInt32[], UInt32[], UInt32[], Vector{UInt32}[],
                         UInt16[], UInt16[], Vector{Bool}[], 0, Int32[])
    glyf, loca = get(tables, "glyf", nothing), get(tables, "loca", nothing)
    if glyf !== nothing && loca !== nothing
        long = _i16(_required(tables, "head"), 50) != 0
        count = min(glyph_count + 1, loca.length ÷ (long ? 4 : 2))
        locations = [long ? _u32(loca, 4i) : 2 * UInt32(_u16(loca, 2i)) for i in 0:count - 1]
        hmtx = get(tables, "hmtx", nothing)
        metric_count = Int(_u16(_required(tables, "hhea"), 34))
        return GlyphOutlines(OUTLINES_GLYF, data, glyph_count, glyf.offset, glyf.length,
                             hmtx === nothing ? 0 : hmtx.offset, hmtx === nothing ? 0 : hmtx.length, metric_count,
                             locations, UInt32[],
                             UInt32[], Vector{UInt32}[], UInt16[], UInt16[], Vector{Bool}[], 0, Int32[])
    end
    cff2 = get(tables, "CFF2", nothing)
    cff2 === nothing || return _read_cff(data, cff2, glyph_count, true)
    cff = get(tables, "CFF ", nothing)
    cff === nothing || return _read_cff(data, cff, glyph_count, false)
    return none
end

# Multiply `a` by the 16.16 fixed point number `b`, rounding half away from
# zero, as FreeType's `FT_MulFix` does.
function _mul_fix(a::Int64, b::Int64)
    product = (abs(a) * abs(b) + 0x8000) >> 16
    return (a < 0) != (b < 0) ? -product : product
end

# Divide 16.16 fixed point numbers, as FreeType's `FT_DivFix` does.
function _div_fix(a::Int64, b::Int64)
    b == 0 && return Int64(0x7fffffff)
    quotient = ((abs(a) << 16) + (abs(b) >> 1)) ÷ abs(b)
    return (a < 0) != (b < 0) ? -quotient : quotient
end

# ---------------------------------------------------------------------------
# TrueType outlines: 'glyf'.

# Each byte of a glyph is read with a check that it is before `limit`, the
# end of the glyph.
function _byte(data::Vector{UInt8}, at::Int, limit::Int)
    at < limit || _damaged()
    return data[at + 1]
end
_word(data::Vector{UInt8}, at::Int, limit::Int) = (UInt16(_byte(data, at, limit)) << 8) | _byte(data, at + 1, limit)
_short(data::Vector{UInt8}, at::Int, limit::Int) = reinterpret(Int16, _word(data, at, limit))

# Where `glyph` is in the file, as its first byte and the one after its last;
# the same if it has no outline. A damaged 'loca' is read as FreeType reads it.
function _glyf_range(s::GlyphOutlines, glyph::Int)
    locations = s.locations
    glyph + 2 <= length(locations) || return 0, 0
    first, last = Int(locations[glyph + 1]), Int(locations[glyph + 2])
    first > s.glyf_length && return 0, 0
    if last > s.glyf_length
        glyph + 2 == length(locations) || return 0, 0
        last = s.glyf_length
    end
    bytes = last >= first ? last - first : s.glyf_length - first
    return s.glyf + first, s.glyf + first + bytes
end

# Composite glyphs nest no deeper than this.
const MAX_COMPONENT_DEPTH = 32

# The left side bearing of `glyph`, from 'hmtx'; 0 if it has none.
function _left_bearing(s::GlyphOutlines, glyph::Int)
    count = s.metric_count
    at = glyph < count ? 4glyph + 2 : 4count + 2(glyph - count)
    at + 2 <= s.hmtx_length || return 0
    return Int(reinterpret(Int16, (UInt16(s.data[s.hmtx + at + 1]) << 8) | s.data[s.hmtx + at + 2]))
end

# Add `glyph`'s points to `o`. Returns how far its points are right of where
# its left side bearing would put them: FreeType's first "phantom point".
function _read_glyf!(o::Outline, s::GlyphOutlines, glyph::Int, depth::Int)
    (depth <= MAX_COMPONENT_DEPTH && 0 <= glyph < s.glyph_count) || _damaged()
    at, limit = _glyf_range(s, glyph)
    at == limit && return -_left_bearing(s, glyph)
    limit - at >= 10 || _damaged()
    contours = Int(_short(s.data, at, limit))
    shift = Int(_short(s.data, at + 2, limit)) - _left_bearing(s, glyph)
    if contours > 0
        _read_simple_glyph!(o, s.data, at + 10, limit, contours)
    elseif contours < 0
        shift = _read_composite_glyph!(o, s, at + 10, limit, depth, shift)
    end
    return shift
end

# Flags of the points of a simple glyph.
const GLYF_ON_CURVE = 0x01
const GLYF_X_SHORT = 0x02
const GLYF_Y_SHORT = 0x04
const GLYF_REPEAT = 0x08
const GLYF_X_SAME = 0x10        # or, with GLYF_X_SHORT, positive
const GLYF_Y_SAME = 0x20

function _read_simple_glyph!(o::Outline, data::Vector{UInt8}, at::Int, limit::Int, contours::Int)
    base = length(o.xs)
    length(o.ends) + contours <= OUTLINE_CONTOURS || _damaged()
    previous = -1
    for c in 0:contours - 1
        last = Int(_short(data, at + 2c, limit))
        last > previous || _damaged()
        push!(o.ends, base + last + 1)
        previous = last
    end
    at += 2contours
    count = previous + 1
    base + count <= OUTLINE_POINTS || _damaged()
    at += 2 + Int(_word(data, at, limit))       # past the instructions
    at <= limit || _damaged()
    xs, ys, tags = o.xs, o.ys, o.tags
    resize!(xs, base + count); resize!(ys, base + count); resize!(tags, base + count)
    i = 1
    while i <= count
        flag = _byte(data, at, limit)
        at += 1
        tags[base + i] = flag
        i += 1
        if flag & GLYF_REPEAT != 0
            repeats = Int(_byte(data, at, limit))
            at += 1
            i + repeats - 1 <= count || _damaged()
            for _ in 1:repeats
                tags[base + i] = flag
                i += 1
            end
        end
    end
    x = 0
    for i in base + 1:base + count
        flag = tags[i]
        if flag & GLYF_X_SHORT != 0
            delta = Int(_byte(data, at, limit))
            at += 1
            x += flag & GLYF_X_SAME != 0 ? delta : -delta
        elseif flag & GLYF_X_SAME == 0
            x += Int(_short(data, at, limit))
            at += 2
        end
        xs[i] = x
    end
    y = 0
    for i in base + 1:base + count
        flag = tags[i]
        if flag & GLYF_Y_SHORT != 0
            delta = Int(_byte(data, at, limit))
            at += 1
            y += flag & GLYF_Y_SAME != 0 ? delta : -delta
        elseif flag & GLYF_Y_SAME == 0
            y += Int(_short(data, at, limit))
            at += 2
        end
        ys[i] = y
        tags[i] &= POINT_ON
    end
    return
end

# Flags of a component of a composite glyph.
const COMPONENT_WORDS = 0x0001          # its arguments are 16 bits, not 8
const COMPONENT_XY = 0x0002             # they are an offset, not points to match
const COMPONENT_SCALE = 0x0008
const COMPONENT_MORE = 0x0020
const COMPONENT_XY_SCALE = 0x0040
const COMPONENT_2X2 = 0x0080
const COMPONENT_MY_METRICS = 0x0200     # the glyph has this component's side bearing
const COMPONENT_SCALED_OFFSET = 0x0800  # the offset is scaled too

# Add the points of the components of a composite glyph, each moved and
# transformed as FreeType does, in its 16.16 fixed point. Returns the
# glyph's phantom point (see `_read_glyf!`): `shift`, its own, or that of a
# component which has the glyph's metrics.
function _read_composite_glyph!(o::Outline, s::GlyphOutlines, at::Int, limit::Int, depth::Int, shift::Int)
    data = s.data
    start = length(o.xs)
    while true
        flags, glyph = _word(data, at, limit), Int(_word(data, at + 2, limit))
        at += 4
        if flags & COMPONENT_WORDS != 0
            a, b = _word(data, at, limit), _word(data, at + 2, limit)
            at += 4
            first, second = flags & COMPONENT_XY != 0 ? (Int(reinterpret(Int16, a)), Int(reinterpret(Int16, b))) :
                                                          (Int(a), Int(b))
        else
            a, b = _byte(data, at, limit), _byte(data, at + 1, limit)
            at += 2
            first, second = flags & COMPONENT_XY != 0 ? (Int(reinterpret(Int8, a)), Int(reinterpret(Int8, b))) :
                                                          (Int(a), Int(b))
        end
        # The transform, from 2.14 fixed point to 16.16: x' = xx x + xy y,
        # y' = yx x + yy y.
        xx = yy = Int64(0x10000)
        xy = yx = Int64(0)
        if flags & COMPONENT_SCALE != 0
            xx = yy = 4 * Int64(_short(data, at, limit))
            at += 2
        elseif flags & COMPONENT_XY_SCALE != 0
            xx, yy = 4 * Int64(_short(data, at, limit)), 4 * Int64(_short(data, at + 2, limit))
            at += 4
        elseif flags & COMPONENT_2X2 != 0
            xx, yx = 4 * Int64(_short(data, at, limit)), 4 * Int64(_short(data, at + 2, limit))
            xy, yy = 4 * Int64(_short(data, at + 4, limit)), 4 * Int64(_short(data, at + 6, limit))
            at += 8
        end
        scaled = flags & (COMPONENT_SCALE | COMPONENT_XY_SCALE | COMPONENT_2X2) != 0
        component = length(o.xs)
        (o.components[] += 1) <= OUTLINE_COMPONENTS || _damaged()
        component_shift = _read_glyf!(o, s, glyph, depth + 1)
        flags & COMPONENT_MY_METRICS != 0 && (shift = component_shift)
        xs, ys = o.xs, o.ys
        if scaled
            for i in component + 1:length(xs)
                x, y = Int64(xs[i]), Int64(ys[i])
                xs[i] = _to_int32(_mul_fix(x, xx) + _mul_fix(y, xy))
                ys[i] = _to_int32(_mul_fix(x, yx) + _mul_fix(y, yy))
            end
        end
        if flags & COMPONENT_XY == 0
            # Point `second` of this component goes onto point `first` of
            # those before it.
            k, l = start + first + 1, component + second + 1
            (k <= component && l <= length(xs)) || _damaged()
            dx, dy = Int64(xs[k]) - xs[l], Int64(ys[k]) - ys[l]
        else
            dx, dy = Int64(first), Int64(second)
            if scaled && flags & COMPONENT_SCALED_OFFSET != 0
                dx = _mul_fix(dx, _hypot_fix(xx, xy))
                dy = _mul_fix(dy, _hypot_fix(yy, yx))
            end
        end
        if dx != 0 || dy != 0
            for i in component + 1:length(xs)
                xs[i] = _to_int32(xs[i] + dx)
                ys[i] = _to_int32(ys[i] + dy)
            end
        end
        flags & COMPONENT_MORE == 0 && break
    end
    return shift
end

_to_int32(x::Integer) = typemin(Int32) <= x <= typemax(Int32) ? x % Int32 : _bad_font("a glyph is too large")

# The length of the 16.16 vector (a, b).
function _hypot_fix(a::Int64, b::Int64)
    a == 0 && return abs(b)
    b == 0 && return abs(a)
    return round(Int64, hypot(Float64(a), Float64(b)))
end

# ---------------------------------------------------------------------------
# CFF and CFF2: where things are.

_bad_cff() = _bad_font("its CFF data is damaged")

# An INDEX: where each of its objects starts in the file and where the last
# ends, and where the INDEX itself ends in the table.
function _read_cff_index(t::SfntTable, at::Int, cff2::Bool)
    count = cff2 ? Int(_u32(t, at)) : Int(_u16(t, at))
    header = cff2 ? 4 : 2
    count == 0 && return UInt32[], at + header
    size = Int(_u8(t, at + header))
    1 <= size <= 4 || _bad_cff()
    offsets = at + header + 1
    _check_read(t, offsets, (count + 1) * size)
    base = offsets + (count + 1) * size - 1     # offsets count from 1
    starts = Vector{UInt32}(undef, count + 1)
    data = t.data
    previous = 1
    for i in 0:count
        value = 0
        for k in 0:size - 1
            value = (value << 8) | data[t.offset + offsets + i * size + k + 1]
        end
        value >= previous || _bad_cff()
        previous = value
        starts[i + 1] = t.offset + base + value
    end
    base + previous <= t.length || _bad_cff()
    return starts, base + previous
end

# A DICT, from `at` to `stop` in the table: the operands of each operator, by
# operator; one of two bytes, 12 x, is 1200 + x.
function _read_cff_dict(t::SfntTable, at::Int, stop::Int)
    dict = Dict{Int,Vector{Float64}}()
    operands = Float64[]
    while at < stop
        b = Int(_u8(t, at))
        at += 1
        if b == 28
            push!(operands, _i16(t, at))
            at += 2
        elseif b == 29
            push!(operands, reinterpret(Int32, _u32(t, at)))
            at += 4
        elseif b == 30
            value, at = _read_cff_real(t, at)
            push!(operands, value)
        elseif 32 <= b <= 246
            push!(operands, b - 139)
        elseif 247 <= b <= 250
            push!(operands, (b - 247) * 256 + _u8(t, at) + 108)
            at += 1
        elseif 251 <= b <= 254
            push!(operands, -(b - 251) * 256 - _u8(t, at) - 108)
            at += 1
        elseif b == 23
            # CFF2's blend, which varies the operands: those of the default
            # instance are where they are.
        elseif b <= 27
            operator = b
            if b == 12
                operator = 1200 + Int(_u8(t, at))
                at += 1
            end
            dict[operator] = copy(operands)
            empty!(operands)
        else
            _bad_cff()
        end
    end
    return dict
end

# A real number of a DICT, in decimal digits, two to a byte.
function _read_cff_real(t::SfntTable, at::Int)
    text = IOBuffer()
    while true
        byte = _u8(t, at)
        at += 1
        for nibble in (byte >> 4, byte & 0x0f)
            nibble == 0x0f && return something(tryparse(Float64, String(take!(text))), 0.0), at
            nibble <= 0x09 ? write(text, UInt8('0') + nibble) :
            nibble == 0x0a ? write(text, '.') :
            nibble == 0x0b ? write(text, 'e') :
            nibble == 0x0c ? write(text, "e-") :
            nibble == 0x0e ? write(text, '-') : _bad_cff()
        end
    end
end

function _dict_int(dict::Dict{Int,Vector{Float64}}, key::Int, i::Int = 1)
    operands = get(dict, key, Float64[])
    (i <= length(operands) && abs(operands[i]) < 2.0^31) || _bad_cff()
    return round(Int, operands[i])
end

# The subroutines of the Private DICT at `at`, `bytes` long, and the
# variation data its glyphs use.
function _read_private(t::SfntTable, bytes::Int, at::Int, cff2::Bool)
    (bytes >= 0 && at >= 0) || _bad_cff()
    dict = _read_cff_dict(t, at, at + bytes)
    subrs = haskey(dict, 19) ? first(_read_cff_index(t, at + _dict_int(dict, 19), cff2)) : UInt32[]
    vsindex = haskey(dict, 22) ? _dict_int(dict, 22) : 0
    0 <= vsindex <= typemax(UInt16) || _bad_cff()
    return subrs, UInt16(vsindex)
end

# The font dict of each glyph, from an FDSelect.
function _read_fd_select(t::SfntTable, at::Int, glyph_count::Int)
    format = _u8(t, at)
    dicts = zeros(UInt16, glyph_count)
    if format == 0
        for glyph in 0:glyph_count - 1
            dicts[glyph + 1] = _u8(t, at + 1 + glyph)
        end
    elseif format == 3 || format == 4
        # Ranges, from the first glyph of each to that of the next; read
        # in order, as FreeType reads them, glyphs before a range's first
        # have dict 0.
        wide = format == 4
        count = wide ? Int(_u32(t, at + 1)) : Int(_u16(t, at + 1))
        record = at + (wide ? 5 : 3)
        size = wide ? 6 : 3
        _check_read(t, record, size * count + (wide ? 4 : 2))
        first_of(r) = wide ? Int(_u32(t, record + size * r)) : Int(_u16(t, record + size * r))
        for glyph in 0:glyph_count - 1
            first = first_of(0)
            for r in 0:count - 1
                glyph < first && break
                last = first_of(r + 1)
                if glyph < last
                    dicts[glyph + 1] = wide ? _u16(t, record + size * r + 4) : UInt16(_u8(t, record + size * r + 2))
                    break
                end
                first = last
            end
        end
    else
        _bad_cff()
    end
    return dicts
end

# How many regions each variation data of CFF2's variation store varies over.
# The regions of each variation data of CFF2's variation store at `at`, and
# whether each applies to the default instance: whether it has no axis whose
# peak it is not at there. An axis does not count whose peak is 0, or which
# is not in order, or which goes from below 0 to above it, as FreeType has
# it.
function _read_regions(t::SfntTable, at::Int)
    store = at + 2                              # after its length
    list = store + Int(_u32(t, store + 2))
    axes, count = Int(_u16(t, list)), Int(_u16(t, list + 2))
    applies = map(0:count - 1) do r
        all(0:axes - 1) do a
            record = list + 4 + 6 * (r * axes + a)
            start, peak, stop = _i16(t, record), _i16(t, record + 2), _i16(t, record + 4)
            start > peak || peak > stop || (start < 0 && stop > 0) || peak == 0
        end
    end
    return map(0:Int(_u16(t, store + 6)) - 1) do i
        data = store + Int(_u32(t, store + 8 + 4i))
        Bool[(r = Int(_u16(t, data + 6 + 2k))) < count && applies[r + 1] for k in 0:Int(_u16(t, data + 4)) - 1]
    end
end

function _read_cff(data::Vector{UInt8}, t::SfntTable, glyph_count::Int, cff2::Bool)
    if cff2
        _u8(t, 0) == 2 || _bad_cff()
        top_at = Int(_u8(t, 2))
        top = _read_cff_dict(t, top_at, top_at + Int(_u16(t, 3)))
        global_subrs, _ = _read_cff_index(t, top_at + Int(_u16(t, 3)), true)
    else
        _u8(t, 0) == 1 || _bad_cff()
        _, at = _read_cff_index(t, Int(_u8(t, 2)), false)             # the names
        tops, at = _read_cff_index(t, at, false)
        isempty(tops) && _bad_cff()
        _, at = _read_cff_index(t, at, false)                          # the strings
        global_subrs, _ = _read_cff_index(t, at, false)
        top = _read_cff_dict(t, Int(tops[1]) - t.offset, Int(tops[2]) - t.offset)
    end
    get(top, 1206, [2.0]) == [2.0] || _bad_font("its CFF glyphs are not of charstring type 2")
    matrix = get(top, 1207, [0.001, 0.0, 0.0, 0.001, 0.0, 0.0])
    length(matrix) == 6 || _bad_cff()
    matrix[1:4] == [matrix[4], 0.0, 0.0, matrix[4]] && matrix[5:6] == [0, 0] ||
        _bad_font("its CFF glyphs are transformed")
    charstrings, _ = _read_cff_index(t, _dict_int(top, 17), cff2)
    # The glyphs past the last charstring have none.
    length(charstrings) > glyph_count + 1 && resize!(charstrings, glyph_count + 1)
    local_subrs = Vector{UInt32}[]
    vsindex = UInt16[]
    font_dicts = UInt16[]
    if haskey(top, 1236)                        # font dicts: CID-keyed CFF, or CFF2
        dicts, _ = _read_cff_index(t, _dict_int(top, 1236), cff2)
        for d in 1:length(dicts) - 1
            dict = _read_cff_dict(t, Int(dicts[d]) - t.offset, Int(dicts[d + 1]) - t.offset)
            subrs, v = haskey(dict, 18) ? _read_private(t, _dict_int(dict, 18, 1), _dict_int(dict, 18, 2), cff2) :
                                          (UInt32[], UInt16(0))
            push!(local_subrs, subrs)
            push!(vsindex, v)
        end
        isempty(local_subrs) && _bad_cff()
        haskey(top, 1237) && (font_dicts = _read_fd_select(t, _dict_int(top, 1237), glyph_count))
    else
        subrs, v = haskey(top, 18) ? _read_private(t, _dict_int(top, 18, 1), _dict_int(top, 18, 2), cff2) :
                                     (UInt32[], UInt16(0))
        push!(local_subrs, subrs)
        push!(vsindex, v)
    end
    regions = cff2 && haskey(top, 24) ? _read_regions(t, _dict_int(top, 24)) : Vector{Bool}[]
    standard_glyphs = cff2 ? Int32[] :
                      _standard_glyphs(t, haskey(top, 15) ? _dict_int(top, 15) : 0, length(charstrings) - 1)
    return GlyphOutlines(cff2 ? OUTLINES_CFF2 : OUTLINES_CFF, data, glyph_count, 0, 0, 0, 0, 0, UInt32[], charstrings,
                         global_subrs, local_subrs, font_dicts, vsindex, regions,
                         cff2 ? CFF2_STACK : CFF_STACK, standard_glyphs)
end

# The string (SID) of each character code of Adobe's standard encoding, the
# encoding that the components of a "seac" glyph are given in; 0 for none.
const STANDARD_ENCODING = let sids = zeros(UInt16, 256)
    sids[33:127] .= 1:95                                    # ' ' to '~'
    for (codes, first) in ((161:175, 96), (177:180, 111), (182:189, 115), (191:191, 123), (193:200, 124),
                           (202:203, 132), (205:208, 134), (225:225, 138), (227:227, 139), (232:235, 140),
                           (241:241, 144), (245:245, 145), (248:251, 146))
        sids[codes .+ 1] .= first:first + length(codes) - 1
    end
    sids
end

# The glyph of each code of the standard encoding (see `standard_glyphs` of
# `GlyphOutlines`): the first whose name, in the charset at `at`, is the
# code's; in a CID-keyed font, whose CID is, as FreeType has it. The charsets
# that CFF predefines for expert fonts are not read.
function _standard_glyphs(t::SfntTable, at::Int, glyph_count::Int)
    sids = zeros(UInt16, glyph_count)
    if at == 0                                              # ISOAdobe: each glyph's SID is its number
        glyph_count <= 229 || return Int32[]
        sids .= 0:glyph_count - 1
    elseif at <= 2
        return Int32[]
    else
        try
            format = _u8(t, at)
            glyph, at = 1, at + 1
            while glyph < glyph_count
                if format == 0
                    sids[glyph + 1] = _u16(t, at)
                    glyph, at = glyph + 1, at + 2
                elseif format == 1 || format == 2
                    first = _u16(t, at)
                    left = format == 1 ? Int(_u8(t, at + 2)) : Int(_u16(t, at + 2))
                    left = min(left, 0xffff - Int(first))       # as FreeType trims SIDs past the last
                    for k in 0:min(left, glyph_count - 1 - glyph)
                        sids[glyph + k + 1] = first + k
                    end
                    glyph, at = glyph + left + 1, at + (format == 1 ? 3 : 4)
                else
                    return Int32[]
                end
            end
        catch e
            e isa ArgumentError || rethrow()
            return Int32[]
        end
    end
    return Int32[something(findfirst(==(sid), sids), 0) - 1 for sid in STANDARD_ENCODING]
end

# ---------------------------------------------------------------------------
# CFF and CFF2: charstrings.
#
# They are run as FreeType's CFF engine (Adobe's) runs them, in 16.16 fixed
# point, with what does not change the outline (hints, widths) skipped.
# Each point, in 16.16 fixed point design units, ends up in whole ones as
# FreeType gets it there: scaled by 1/64, rounded, and then truncated by
# 1024 (see `_cff_units`).

# The most operands of a charstring. CFF2's top DICT can say, but FreeType
# allows this many whatever it says.
const CFF_STACK = 48
const CFF2_STACK = 513

_cff_units(v::Int32) = Int32(_mul_fix(Int64(v), Int64(1024)) >> 10)

function _push_point!(o::Outline, x::Int32, y::Int32, tag::UInt8)
    length(o.xs) < OUTLINE_POINTS || _damaged()
    push!(o.xs, _cff_units(x)); push!(o.ys, _cff_units(y)); push!(o.tags, tag)
    return
end

# The first point of the contour that is open, if one is.
_contour_start(o::Outline) = isempty(o.ends) ? 1 : Int(o.ends[end]) + 1

# Where a charstring's path is: whether a contour is open, and the state of
# its hints as FreeType keeps it, which decides which hints count and which
# lines of no length are kept. Hints are not used, but FreeType reads them.
# It is one number, flags and a count, which stays in a register through the
# interpreter's loop, where a struct of five fields was copied in memory at
# every step and made it more than twice as slow.
struct CffPath
    bits::UInt64        # how many stem hints there are, times 16, and the flags below
end

const PATH_OPEN = UInt64(1)     # whether a contour is open
const PATH_MASKED = UInt64(2)   # whether there is a hint mask, after which stems are not added
const PATH_FRESH = UInt64(4)    # whether the hint mask is new, not yet put to use
const PATH_MAPPED = UInt64(8)   # whether hints have been put to use, at the first move or drawing

CffPath(open::Bool, stems::Int, masked::Bool, fresh::Bool, mapped::Bool) =
    CffPath(UInt64(stems) << 4 | ifelse(open, PATH_OPEN, UInt64(0)) | ifelse(masked, PATH_MASKED, UInt64(0)) |
            ifelse(fresh, PATH_FRESH, UInt64(0)) | ifelse(mapped, PATH_MAPPED, UInt64(0)))
CffPath() = CffPath(UInt64(0))

# Its parts, by name: p.open, p.stems, p.masked, p.fresh and p.mapped.
function Base.getproperty(p::CffPath, name::Symbol)
    bits = getfield(p, :bits)
    name === :stems && return Int(bits >> 4)
    name === :open && return bits & PATH_OPEN != 0
    name === :masked && return bits & PATH_MASKED != 0
    name === :fresh && return bits & PATH_FRESH != 0
    name === :mapped && return bits & PATH_MAPPED != 0
    return getfield(p, name)
end

# A path after a move or drawing, after which a contour is open or not
# (`open`): FreeType puts its hints to use first, if it has none in use or
# its hint mask is new; with no hint mask, all of them, which can be too
# many.
function _drawn(p::CffPath, open::Bool)
    p.mapped && !p.fresh && return CffPath(open, p.stems, p.masked, false, true)
    p.masked || p.stems <= CFF_HINTS || _damaged()
    return CffPath(open, p.stems, true, false, true)
end

# End the contour that is open, if one is. As FreeType does, its last point
# is left out if it is on the first.
function _close_contour!(o::Outline, p::CffPath)
    p.open || return p
    first, last = _contour_start(o), length(o.xs)
    if last > first && o.xs[last] == o.xs[first] && o.ys[last] == o.ys[first] && o.tags[last] == POINT_ON
        pop!(o.xs); pop!(o.ys); pop!(o.tags)
        last -= 1
    end
    length(o.ends) < OUTLINE_CONTOURS || _damaged()
    push!(o.ends, last)
    return CffPath(false, p.stems, p.masked, p.fresh, p.mapped)
end

# Where a contour starts if none is open and the pen is at (x, y): there,
# unless nothing has moved it yet. FreeType's path then starts at the
# origin, even in an accent of a "seac" glyph that the pen starts away from.
_contour_origin(p::CffPath, x::Int32, y::Int32) = p.mapped ? (x, y) : (Int32(0), Int32(0))

# A line from (x, y) to (x1, y1), which starts a contour if none is open.
# FreeType leaves out lines of no length, unless the hint mask is new.
function _cff_line!(o::Outline, p::CffPath, x::Int32, y::Int32, x1::Int32, y1::Int32)
    x, y = _contour_origin(p, x, y)
    x == x1 && y == y1 && !p.fresh && return p
    p.open || _push_point!(o, x, y, POINT_ON)
    _push_point!(o, x1, y1, POINT_ON)
    return _drawn(p, true)
end

function _cff_curve!(o::Outline, p::CffPath, x::Int32, y::Int32, x1::Int32, y1::Int32, x2::Int32, y2::Int32,
                     x3::Int32, y3::Int32)
    x, y = _contour_origin(p, x, y)
    p.open || _push_point!(o, x, y, POINT_ON)
    _push_point!(o, x1, y1, POINT_CUBIC)
    _push_point!(o, x2, y2, POINT_CUBIC)
    _push_point!(o, x3, y3, POINT_ON)
    return _drawn(p, true)
end

# The two curves of a flex, from (x, y), with the operands of the stack read
# where `read` says, as FreeType's `cf2_doFlex` reads them. Returns the path
# and where the pen is.
function _cff_flex!(o::Outline, p::CffPath, stack::CffStack, x::Int32, y::Int32,
                    read::NTuple{12,Bool}, conditional_last::Bool)
    v = _flex_values(x, y)
    i = 1
    horizontal = !read[10]
    top = horizontal ? 9 : 10
    for j in 1:top
        value = v[j]
        if read[j]
            value += _operand(stack, i)
            i += 1
        end
        v = setindex(v, value, j + 2)
    end
    horizontal && (v = setindex(v, y, 12))
    if conditional_last
        if abs(v[11] - x) > abs(v[12] - y)
            v = setindex(setindex(v, v[11] + _operand(stack, i), 13), y, 14)
        else
            v = setindex(setindex(v, x, 13), v[12] + _operand(stack, i), 14)
        end
    else
        if read[11]
            v = setindex(v, v[11] + _operand(stack, i), 13)
            i += 1
        else
            v = setindex(v, x, 13)
        end
        v = setindex(v, read[12] ? v[12] + _operand(stack, i) : y, 14)
    end
    p = _cff_curve!(o, p, x, y, v[3], v[4], v[5], v[6], v[7], v[8])
    p = _cff_curve!(o, p, v[7], v[8], v[9], v[10], v[11], v[12], v[13], v[14])
    return p, v[13], v[14]
end

# The 14 numbers of a flex: where it starts, and the six points after.
const FlexValues = NTuple{14,Int32}
_flex_values(x::Int32, y::Int32)::FlexValues = (x, y, ntuple(_ -> Int32(0), Val(12))...)
setindex(v::FlexValues, value::Int32, i::Int) = Base.setindex(v, value, i)

const HFLEX = (true, false, true, true, true, false, true, false, true, false, true, false)
const FLEX = ntuple(_ -> true, Val(12))
const HFLEX1 = (true, true, true, true, true, false, true, false, true, true, true, false)
const FLEX1 = (true, true, true, true, true, true, true, true, true, true, false, false)

# A byte of a charstring, or 0 past its end, as FreeType reads it; and two
# and four bytes, big-endian.
_charstring_byte(data::Vector{UInt8}, at::Int, stop::Int) = at < stop ? data[at + 1] : 0x00
_charstring_u16(data::Vector{UInt8}, at::Int, stop::Int) =
    (UInt16(_charstring_byte(data, at, stop)) << 8) | _charstring_byte(data, at + 1, stop)
_charstring_u32(data::Vector{UInt8}, at::Int, stop::Int) =
    (UInt32(_charstring_u16(data, at, stop)) << 16) | _charstring_u16(data, at + 2, stop)

# The bias of subroutine numbers, which depends on how many there are.
_subr_bias(count::Int) = count < 1240 ? 107 : count < 33900 ? 1131 : 32768

# The operand stack, as FreeType's: numbers in 16.16 fixed point, of which
# some are integers. Using too many operands, or ones that are not there, or
# a fixed point one where an integer is needed, makes the glyph unreadable.
CffStack() = CffStack(zeros(Int32, CFF2_STACK), zeros(Bool, CFF2_STACK), 0)

function _push!(st::CffStack, limit::Int, value::Int32, integer::Bool)
    st.count < limit || _damaged()
    st.count += 1
    st.values[st.count] = value
    st.integers[st.count] = integer
    return
end
_push_integer!(st::CffStack, limit::Int, value::Integer) = _push!(st, limit, Int32(value) << 16, true)

function _pop_fixed!(st::CffStack)
    st.count > 0 || _damaged()
    st.count -= 1
    return st.values[st.count + 1]
end

function _pop_integer!(st::CffStack)
    st.count > 0 && st.integers[st.count] || _damaged()
    st.count -= 1
    return Int(st.values[st.count + 1] >> 16)
end

# Operand `i`, counting from 1 at the bottom of the stack.
function _operand(st::CffStack, i::Int)
    i <= st.count || _damaged()
    return st.values[i]
end

_clear!(st::CffStack) = (st.count = 0; nothing)

# The deepest that subroutine calls nest, and the size of the transient
# array, as FreeType has them.
const CFF_CALLS = 16
const CFF_STORAGE = 32
# The most hints a glyph can have.
const CFF_HINTS = 96

_read_charstring!(o::Outline, s::GlyphOutlines, glyph::Int) = _run_charstring!(o, s, glyph, Int32(0), Int32(0), false)

# Run `glyph`'s charstring from (x, y), as a component of a "seac" glyph or
# not (`component`).
function _run_charstring!(o::Outline, s::GlyphOutlines, glyph::Int, x::Int32, y::Int32, component::Bool)
    charstrings = s.charstrings
    glyph + 2 <= length(charstrings) || return
    cff2 = s.format == OUTLINES_CFF2
    dicts = s.font_dicts
    dict = isempty(dicts) ? 1 : Int(dicts[glyph + 1]) + 1
    dict <= length(s.local_subrs) || _damaged()
    local_subrs, global_subrs = s.local_subrs[dict], s.global_subrs
    vsindex = Int(s.vsindex[dict])
    blended = false                 # whether `blend` has been used, after which `vsindex` cannot be
    data, stack, calls, limit = s.data, o.stack, o.calls, s.stack_limit
    values = stack.values
    _clear!(stack); empty!(calls)
    fill!(o.transient, 0)                   # FreeType's is new for each charstring, even a component's
    at, stop = Int(charstrings[glyph + 1]), Int(charstrings[glyph + 2])
    path = CffPath()
    while true
        if at >= stop
            # The end of a subroutine is its return, and the end of the
            # glyph its endchar.
            b = isempty(calls) ? 0x0e : 0x0b
        else
            b = data[at + 1]
            at += 1
            cff2 && (b == 0x0b || b == 0x0e) && (b = 0x00)      # which CFF2 does not have
        end
        # Numbers.
        if b >= 32
            if b <= 246
                _push_integer!(stack, limit, Int(b) - 139)
            elseif b <= 250
                _push_integer!(stack, limit, (Int(b) - 247) * 256 + Int(_charstring_byte(data, at, stop)) + 108)
                at += 1
            elseif b <= 254
                _push_integer!(stack, limit, -(Int(b) - 251) * 256 - Int(_charstring_byte(data, at, stop)) - 108)
                at += 1
            else                    # 16.16 fixed point
                _push!(stack, limit, reinterpret(Int32, _charstring_u32(data, at, stop)), false)
                at += 4
            end
            continue
        elseif b == 28
            _push_integer!(stack, limit, reinterpret(Int16, _charstring_u16(data, at, stop)))
            at += 2
            continue
        end
        n = stack.count
        if b == 1 || b == 3 || b == 18 || b == 23           # hstem, vstem, hstemhm, vstemhm
            # The masks' length depends on how many there are. An odd
            # operand is the width.
            path.masked || (path = CffPath(path.open, path.stems + n ÷ 2, false, path.fresh, path.mapped))
        elseif b == 19 || b == 20                           # hintmask, cntrmask
            if !(n > 1 && path.masked)
                stems = path.stems + n ÷ 2                  # vstems, if it has operands
                stems <= CFF_HINTS || _damaged()
                at += (stems + 7) ÷ 8
                path = b == 19 ? CffPath(path.open, stems, true, true, path.mapped) :
                                 CffPath(path.open, stems, path.masked, path.fresh, path.mapped)
            end
        elseif b == 21 || b == 22 || b == 4                 # rmoveto, hmoveto, vmoveto
            path = _drawn(_close_contour!(o, path), false)
            if b == 21
                y += _pop_fixed!(stack)
                x += _pop_fixed!(stack)
            elseif b == 22
                x += _pop_fixed!(stack)
            else
                y += _pop_fixed!(stack)
            end
        elseif b == 5                                       # rlineto
            for i in 1:2:n
                x1, y1 = x + _operand(stack, i), y + _operand(stack, i + 1)
                path = _cff_line!(o, path, x, y, x1, y1)
                x, y = x1, y1
            end
        elseif b == 6 || b == 7                             # hlineto, vlineto
            horizontal = b == 6
            for i in 1:n
                x1, y1 = horizontal ? (x + values[i], y) : (x, y + values[i])
                path = _cff_line!(o, path, x, y, x1, y1)
                x, y = x1, y1
                horizontal = !horizontal
            end
        elseif b == 8 || b == 24                            # rrcurveto, rcurveline
            i = 1
            while i + 5 <= n
                x1, y1 = x + values[i], y + values[i + 1]
                x2, y2 = x1 + values[i + 2], y1 + values[i + 3]
                x3, y3 = x2 + values[i + 4], y2 + values[i + 5]
                path = _cff_curve!(o, path, x, y, x1, y1, x2, y2, x3, y3)
                x, y = x3, y3
                i += 6
            end
            if b == 24
                x1, y1 = x + _operand(stack, i), y + _operand(stack, i + 1)
                path = _cff_line!(o, path, x, y, x1, y1)
                x, y = x1, y1
            end
        elseif b == 25                                      # rlinecurve
            i = 1
            while i + 6 < n + 1
                x1, y1 = x + values[i], y + values[i + 1]
                path = _cff_line!(o, path, x, y, x1, y1)
                x, y = x1, y1
                i += 2
            end
            while i <= n
                x1, y1 = x + _operand(stack, i), y + _operand(stack, i + 1)
                x2, y2 = x1 + _operand(stack, i + 2), y1 + _operand(stack, i + 3)
                x3, y3 = x2 + _operand(stack, i + 4), y2 + _operand(stack, i + 5)
                path = _cff_curve!(o, path, x, y, x1, y1, x2, y2, x3, y3)
                x, y = x3, y3
                i += 6
            end
        elseif b == 26 || b == 27 || b == 30 || b == 31     # vvcurveto, hhcurveto, vhcurveto, hvcurveto
            # Curves of four operands each, and one more first (vv, hh) or
            # last (vh, hv); surplus operands first are passed over.
            count = n & ~2
            i = n - count + 1
            horizontal = b == 31
            while i <= count
                if b == 26 || b == 27
                    extra = Int32(0)
                    if isodd(count - i + 1)
                        extra = _operand(stack, i)
                        i += 1
                    end
                    if b == 26
                        x1, y1 = x + extra, y + _operand(stack, i)
                        x2, y2 = x1 + _operand(stack, i + 1), y1 + _operand(stack, i + 2)
                        x3, y3 = x2, y2 + _operand(stack, i + 3)
                    else
                        x1, y1 = x + _operand(stack, i), y + extra
                        x2, y2 = x1 + _operand(stack, i + 1), y1 + _operand(stack, i + 2)
                        x3, y3 = x2 + _operand(stack, i + 3), y2
                    end
                else
                    last = Int32(0)
                    if count - i + 1 == 5
                        last = _operand(stack, i + 4)
                    end
                    if horizontal
                        x1, y1 = x + _operand(stack, i), y
                        x2, y2 = x1 + _operand(stack, i + 1), y1 + _operand(stack, i + 2)
                        x3, y3 = x2 + last, y2 + _operand(stack, i + 3)
                    else
                        x1, y1 = x, y + _operand(stack, i)
                        x2, y2 = x1 + _operand(stack, i + 1), y1 + _operand(stack, i + 2)
                        x3, y3 = x2 + _operand(stack, i + 3), y2 + last
                    end
                    count - i + 1 == 5 && (i += 1)
                    horizontal = !horizontal
                end
                path = _cff_curve!(o, path, x, y, x1, y1, x2, y2, x3, y3)
                x, y = x3, y3
                i += 4
            end
        elseif b == 10 || b == 29                           # callsubr, callgsubr
            length(calls) < 2CFF_CALLS || _damaged()         # two numbers a call
            subrs = b == 10 ? local_subrs : global_subrs
            count = length(subrs) - 1
            index = _pop_integer!(stack) + _subr_bias(count)
            0 <= index < count || _damaged()
            push!(calls, at, stop)
            at, stop = Int(subrs[index + 1]), Int(subrs[index + 2])
            continue
        elseif b == 11                                      # return
            isempty(calls) && _damaged()
            stop = pop!(calls); at = pop!(calls)
            continue
        elseif b == 14                                      # endchar
            _close_contour!(o, path)
            if !cff2 && n > 1
                # A glyph made of two of the standard encoding (seac): the
                # accent, moved by the first two operands, then the base.
                component && _damaged()
                accent, base = _pop_integer!(stack), _pop_integer!(stack)
                dy = _pop_fixed!(stack); dx = _pop_fixed!(stack)
                isempty(s.standard_glyphs) && _damaged()
                (0 <= base <= 255 && 0 <= accent <= 255) || _damaged()
                base, accent = Int(s.standard_glyphs[base + 1]), Int(s.standard_glyphs[accent + 1])
                (base >= 0 && accent >= 0) || _damaged()
                _run_charstring!(o, s, accent, dx, dy, true)
                _run_charstring!(o, s, base, Int32(0), Int32(0), true)
            end
            return
        elseif b == 15 && cff2                              # vsindex
            blended && _damaged()
            v = _pop_integer!(stack)
            v >= 0 && (vsindex = v)
        elseif b == 16 && cff2
            # blend: each of the last `count` operands, plus its differences
            # (which follow them) of the regions that apply to the default
            # instance; in most fonts none do.
            isempty(s.regions) && _damaged()
            count = _pop_integer!(stack)
            (0 <= count <= limit && 0 <= vsindex < length(s.regions)) || _damaged()
            applies = s.regions[vsindex + 1]
            regions = length(applies)
            stack.count >= count * (regions + 1) || _damaged()
            base = stack.count - count * (regions + 1)
            for i in 1:count
                for (r, apply) in enumerate(applies)
                    apply && (values[base + i] += values[base + count + (i - 1) * regions + r])
                end
                stack.integers[base + i] = false
            end
            stack.count = base + count
            blended = true
            continue
        elseif b == 12
            e = _charstring_byte(data, at, stop)
            at += 1
            if e == 35 || e == 34 || e == 36 || e == 37     # flex, hflex, hflex1, flex1
                read = e == 35 ? FLEX : e == 34 ? HFLEX : e == 36 ? HFLEX1 : FLEX1
                path, x, y = _cff_flex!(o, path, stack, x, y, read, e == 37)
            elseif !cff2 && _cff_arithmetic!(stack, o.transient, limit, e)
                continue
            end
        end
        # What is left of the operands is cleared after an operator, unless
        # it is one that leaves its result.
        _clear!(stack)
    end
end

# The operators of charstrings that compute on the stack, as FreeType's CFF
# engine has them; returns false, leaving the stack, for any other.
function _cff_arithmetic!(stack::CffStack, transient::Vector{Int32}, limit::Int, e::UInt8)
    if e == 0x03 || e == 0x04 || e == 0x0f                  # and, or, eq: integers
        b = _pop_fixed!(stack); a = _pop_fixed!(stack)
        _push_integer!(stack, limit, e == 0x03 ? (a != 0 && b != 0) : e == 0x04 ? (a != 0 || b != 0) : a == b)
    elseif e == 0x05                                        # not
        _push_integer!(stack, limit, _pop_fixed!(stack) == 0)
    elseif e == 0x0a || e == 0x0b || e == 0x0c || e == 0x18 # add, sub, div, mul
        b = Int64(_pop_fixed!(stack)); a = Int64(_pop_fixed!(stack))
        value = e == 0x0a ? a + b : e == 0x0b ? a - b : e == 0x0c ? _div_fix(a, b) : _mul_fix(a, b)
        _push!(stack, limit, value % Int32, false)
    elseif e == 0x09 || e == 0x0e                           # abs, neg
        a = _pop_fixed!(stack)
        _push!(stack, limit, a == typemin(Int32) ? typemax(Int32) : e == 0x09 ? abs(a) : -a, false)
    elseif e == 0x1a                                        # sqrt
        a = _pop_fixed!(stack)
        _push!(stack, limit, a > 0 ? isqrt(UInt64(a) << 16) % Int32 : Int32(0), false)
    elseif e == 0x12                                        # drop
        _pop_fixed!(stack)
    elseif e == 0x1b                                        # dup
        a = _pop_fixed!(stack)
        _push!(stack, limit, a, false); _push!(stack, limit, a, false)
    elseif e == 0x1c                                        # exch
        b = _pop_fixed!(stack); a = _pop_fixed!(stack)
        _push!(stack, limit, b, false); _push!(stack, limit, a, false)
    elseif e == 0x14                                        # put
        i = _pop_integer!(stack); value = _pop_fixed!(stack)
        0 <= i < length(transient) && (transient[i + 1] = value)
    elseif e == 0x15                                        # get
        i = _pop_integer!(stack)
        0 <= i < length(transient) && _push!(stack, limit, transient[i + 1], false)
    elseif e == 0x16                                        # ifelse
        v2 = _pop_fixed!(stack); v1 = _pop_fixed!(stack); s2 = _pop_fixed!(stack); s1 = _pop_fixed!(stack)
        _push!(stack, limit, v1 <= v2 ? s1 : s2, false)
    elseif e == 0x17                                        # random, never needed for an outline
        _push!(stack, limit, Int32(0x8000), false)
    elseif e == 0x1d                                        # index
        i = _pop_integer!(stack)
        n = stack.count
        n > 0 && _push!(stack, limit, stack.values[i < 0 ? n : i >= n ? 1 : n - i], false)
    elseif e == 0x1e                                        # roll: the top `count` operands
        shift = _pop_integer!(stack); count = _pop_integer!(stack)
        if count >= 2
            count <= stack.count || _damaged()
            top = stack.count - count + 1:stack.count
            circshift!(view(stack.values, top), shift % count)
            circshift!(view(stack.integers, top), shift % count)
        end
    else
        return false
    end
    return true
end
