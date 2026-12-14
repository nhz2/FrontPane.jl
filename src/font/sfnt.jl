# Reading TrueType and OpenType files ("sfnt", the container both use): the
# table directory, and the tables that layout needs. Everything is read once,
# when a `Font` is made, into plain Julia arrays; layout never reads the file.
# The outlines of glyphs are read from the file again each time they are
# rendered (see outlines.jl).

_bad_font(what::String) = throw(ArgumentError("not a usable TrueType or OpenType font: $what"))

function _check_read(table::SfntTable, at::Integer, bytes::Integer)
    (at >= 0 && at + bytes <= table.length) ||
        _bad_font("its '$(table.tag)' table is cut short")
    return table.offset + Int(at)
end

_u8(table::SfntTable, at::Integer) = table.data[_check_read(table, at, 1) + 1]
function _u16(table::SfntTable, at::Integer)
    i = _check_read(table, at, 2)
    return (UInt16(table.data[i + 1]) << 8) | table.data[i + 2]
end
_i16(table::SfntTable, at::Integer) = reinterpret(Int16, _u16(table, at))
_u32(table::SfntTable, at::Integer) = (UInt32(_u16(table, at)) << 16) | _u16(table, at + 2)
_tag(table::SfntTable, at::Integer) = String([_u8(table, at + k) for k in 0:3])

const TAG_TTCF = 0x74746366     # 'ttcf': a collection of faces
const TAG_OTTO = 0x4f54544f     # 'OTTO': OpenType with CFF outlines
const TAG_TRUE = 0x74727565     # 'true': Apple's TrueType
const TAG_WOFF = 0x774f4646     # 'wOFF'
const TAG_WOF2 = 0x774f4632     # 'wOF2'

# The tables of face `index` (zero-based) of a file, by tag.
function _sfnt_tables(data::Vector{UInt8}, index::Int)
    file = SfntTable(data, 0, length(data), "file header")
    length(data) >= 12 || _bad_font("the file is too short")
    start = 0
    if _u32(file, 0) == TAG_TTCF
        count = Int(_u32(file, 8))
        0 <= index < count || throw(ArgumentError(
            "the font collection has $count faces, numbered from 0; there is no face $index"))
        start = Int(_u32(file, 12 + 4 * index))
    else
        index == 0 || throw(ArgumentError(
            "the font file has one face, number 0; there is no face $index"))
    end
    version = _u32(file, start)
    version in (TAG_WOFF, TAG_WOF2) && _bad_font("WOFF files are compressed; decompress it first")
    version in (0x00010000, TAG_OTTO, TAG_TRUE) || _bad_font("it does not start like one")
    count = Int(_u16(file, start + 4))
    tables = Dict{String,SfntTable}()
    for i in 0:count - 1
        record = start + 12 + 16 * i
        tag = _tag(file, record)
        offset, bytes = Int(_u32(file, record + 8)), Int(_u32(file, record + 12))
        offset + bytes <= length(data) || _bad_font("its '$tag' table runs past the end of the file")
        tables[tag] = SfntTable(data, offset, bytes, tag)
    end
    return tables
end

_required(tables::Dict{String,SfntTable}, tag::String) =
    get(() -> _bad_font("it has no '$tag' table"), tables, tag)

# ---------------------------------------------------------------------------
# The character map.

# Characters below this are in `FontFace.low_glyphs`: Latin, Greek and
# Cyrillic, with the combining marks between them.
const LOW_CODES = 0x0530

_low_glyphs(map::CharMap) = [_glyph_index(map, code) for code in UInt32(0):UInt32(LOW_CODES - 1)]

# The glyph of the character `code` in `face`, or 0 if it has none.
function _glyph_of(face::FontFace, code::UInt32)
    low = face.low_glyphs
    code < length(low) && return low[code + 1]
    return _glyph_index(face.charmap, code)
end

function _glyph_index(map::CharMap, code::UInt32)
    i = searchsortedlast(map.starts, code)
    (i == 0 || code > map.stops[i]) && return UInt32(0)
    return map.glyphs[i] + (code - map.starts[i])
end

CharMapBuilder(glyph_count::Int) = CharMapBuilder(UInt32[], UInt32[], UInt32[], glyph_count)

function _add!(b::CharMapBuilder, first::UInt32, last::UInt32, glyph::UInt32)
    # Glyphs that the font does not have are left out, as if not mapped.
    glyph == 0 && return
    glyph >= b.glyph_count && return
    last = min(last, first + UInt32(b.glyph_count - 1 - glyph))
    if !isempty(b.starts) && b.stops[end] + 1 == first &&
       b.glyphs[end] + (first - b.starts[end]) == glyph
        b.stops[end] = last
    else
        push!(b.starts, first); push!(b.stops, last); push!(b.glyphs, glyph)
    end
    return
end

function CharMap(b::CharMapBuilder)
    order = sortperm(b.starts)              # a well-formed file is in order already
    return CharMap(b.starts[order], b.stops[order], b.glyphs[order])
end

# Format 4: the Basic Multilingual Plane, in segments.
function _read_cmap4!(b::CharMapBuilder, t::SfntTable, at::Int)
    segments = Int(_u16(t, at + 6)) ÷ 2
    ends, starts = at + 14, at + 16 + 2 * segments
    deltas, range_offsets = starts + 2 * segments, starts + 4 * segments
    for s in 0:segments - 1
        first, last = _u16(t, starts + 2s), _u16(t, ends + 2s)
        delta, range_offset = _u16(t, deltas + 2s), _u16(t, range_offsets + 2s)
        first > last && continue
        for code in first:last
            if range_offset == 0
                glyph = (code + delta) % UInt16          # arithmetic is modulo 65536
            else
                # The offset is from where it is stored, in bytes.
                glyph = _u16(t, range_offsets + 2s + range_offset + 2 * (code - first))
                glyph == 0 || (glyph = (glyph + delta) % UInt16)
            end
            _add!(b, UInt32(code), UInt32(code), UInt32(glyph))
        end
    end
    return
end

# Format 12: all of Unicode, in groups of consecutive glyphs.
function _read_cmap12!(b::CharMapBuilder, t::SfntTable, at::Int)
    groups = Int(_u32(t, at + 12))
    for g in 0:groups - 1
        record = at + 16 + 12 * g
        first, last, glyph = _u32(t, record), _u32(t, record + 4), _u32(t, record + 8)
        (first <= last <= 0x10ffff) || continue
        _add!(b, first, last, glyph)
    end
    return
end

# The Unicode subtable to use: one that covers all of Unicode (format 12) if
# there is one, else one for the Basic Multilingual Plane (format 4).
function _read_cmap(t::SfntTable, glyph_count::Int)
    best, best_score = -1, 0
    for i in 0:Int(_u16(t, 2)) - 1
        platform, encoding = _u16(t, 4 + 8i), _u16(t, 6 + 8i)
        at = Int(_u32(t, 8 + 8i))
        unicode = platform == 0 || (platform == 3 && encoding in (1, 10))
        unicode || continue
        format = _u16(t, at)
        score = format == 12 ? 2 : format == 4 ? 1 : 0
        score > best_score && ((best, best_score) = (at, score))
    end
    best_score == 0 && _bad_font("it has no Unicode character map of format 4 or 12")
    b = CharMapBuilder(glyph_count)
    best_score == 2 ? _read_cmap12!(b, t, best) : _read_cmap4!(b, t, best)
    return CharMap(b)
end

# ---------------------------------------------------------------------------
# Kerning, from the 'kern' table (the one FreeType's `FT_Get_Kerning` reads),
# for scripts that the 'GPOS' table has no kerning for (see gpos.jl).

_kern_key(left::UInt32, right::UInt32) = (left << 16) | right

function _read_kern(t::SfntTable)
    pairs = Dict{UInt32,Int32}()
    _u16(t, 0) == 0 || return pairs          # Apple's version of the table: not read, as FreeType
    at = 4
    for _ in 1:Int(_u16(t, 2))
        bytes, coverage = Int(_u16(t, at + 2)), _u16(t, at + 4)
        format = coverage >> 8
        # Horizontal, not minimum values, not across the line.
        usable = format == 0 && coverage & 0x07 == 0x01
        if format == 0
            count = Int(_u16(t, at + 6))
            # The length is 16 bits, too few for a large table, so it is
            # worked out from the number of pairs instead.
            bytes = 14 + 6 * count
            if usable
                override = coverage & 0x08 != 0
                for p in 0:count - 1
                    record = at + 14 + 6p
                    key = _kern_key(UInt32(_u16(t, record)), UInt32(_u16(t, record + 2)))
                    value = Int32(_i16(t, record + 4))
                    pairs[key] = override ? value : get(pairs, key, Int32(0)) + value
                end
            end
        end
        bytes > 0 || break
        at += bytes
    end
    return pairs
end

# ---------------------------------------------------------------------------
# Names.

# The best record for name `id` in the 'name' table: Windows English, then
# any Windows or Unicode one, then a Macintosh one.
function _read_name(t::SfntTable, id::Int)
    count, strings = Int(_u16(t, 2)), Int(_u16(t, 4))
    best, best_score = (0, 0, 0), 0
    for i in 0:count - 1
        record = 6 + 12i
        platform, encoding = _u16(t, record), _u16(t, record + 2)
        language, name = _u16(t, record + 4), _u16(t, record + 6)
        name == id || continue
        score = platform == 3 && encoding in (1, 10) ? (language == 0x0409 ? 4 : 3) :
                platform == 0 ? 2 : platform == 1 && encoding == 0 ? 1 : 0
        if score > best_score
            best = (Int(platform), strings + Int(_u16(t, record + 10)), Int(_u16(t, record + 8)))
            best_score = score
        end
    end
    best_score == 0 && return ""
    platform, at, bytes = best
    if platform == 1
        # Mac Roman, read as Latin-1, which agrees with it on ASCII.
        return String([Char(_u8(t, at + k)) for k in 0:bytes - 1])
    end
    return transcode(String, [_u16(t, at + 2k) for k in 0:bytes ÷ 2 - 1])   # UTF-16, big-endian
end

# ---------------------------------------------------------------------------
# Color glyphs, from the 'COLR' table: version 0, which makes a glyph of
# layers, each a glyph of its own in one of the colors of the 'CPAL' table.
# The layers are blended when the glyph is rendered (see `_blend_layers!`).
# Version 1 keeps such layers too, and adds glyphs that are graphs of paints,
# with gradients, transforms and more (see colr.jl), which come first.

# The palette index that stands for the color of the text.
const TEXT_COLOR = 0xffff

# The colors of the first palette of 'CPAL', as `ColorLayer` has them; none
# if it is damaged, as FreeType has none then either.
function _first_palette(cpal::SfntTable)
    entries, palettes, records = Int(_u16(cpal, 2)), Int(_u16(cpal, 4)), Int(_u16(cpal, 6))
    first = palettes > 0 ? Int(_u16(cpal, 12)) : records
    first + entries <= records || return NTuple{4,UInt8}[]
    at = Int(_u32(cpal, 8)) + 4first
    return [(_u8(cpal, at + 4k + 2), _u8(cpal, at + 4k + 1), _u8(cpal, at + 4k), _u8(cpal, at + 4k + 3))
            for k in 0:entries - 1]         # stored as blue, green, red, alpha
end

# Which glyphs are drawn in color, by glyph, or an empty vector if none are,
# and the layers of each. The box in `boxes` of each one becomes the box
# around its layers': the glyph's own outline is what is drawn where color is
# not, and in many emoji fonts it is nothing. A face whose 'COLR' or 'CPAL' is
# damaged is read as if it had neither, with `boxes` as they were.
#
# A glyph is not drawn in color if a layer of it is in the color of the text:
# that layer is meant to match the text, so the bitmap would depend on the text
# color. It is drawn as its own outline instead, as a face without colors would
# draw it. Neither is a glyph whose layers are glyphs the face does not have,
# are in colors the palette does not have, or have nothing to draw. Of two
# records of a glyph, the first is read.
function _color_layers(tables::Dict{String,SfntTable}, boxes::Vector{NTuple{4,Int32}})
    none = (Bool[], Dict{UInt32,Vector{ColorLayer}}())
    colr, cpal = get(tables, "COLR", nothing), get(tables, "CPAL", nothing)
    (colr === nothing || cpal === nothing) && return none
    try
        _u16(colr, 0) <= 1 || return none
        palette = _first_palette(cpal)
        base_count, bases = Int(_u16(colr, 2)), Int(_u32(colr, 4))
        layers, layer_count = Int(_u32(colr, 8)), Int(_u16(colr, 12))
        glyph_count = length(boxes)
        found = Dict{UInt32,Vector{ColorLayer}}()
        found_boxes = Dict{UInt32,NTuple{4,Int32}}()
        for b in 0:base_count - 1
            record = bases + 6b
            glyph, first, count = Int(_u16(colr, record)), Int(_u16(colr, record + 2)), Int(_u16(colr, record + 4))
            # Glyph 0, the "missing glyph" box, is what is drawn when nothing
            # else is, so it is always one that can be.
            (0 < glyph < glyph_count && count > 0 && first + count <= layer_count &&
             !haskey(found, UInt32(glyph))) || continue
            left = bottom = typemax(Int32)
            right = top = typemin(Int32)
            glyph_layers = ColorLayer[]
            for l in first:first + count - 1
                layer, index = Int(_u16(colr, layers + 4l)), Int(_u16(colr, layers + 4l + 2))
                # A palette has at most 65535 colors, so this refuses the text color too.
                if layer >= glyph_count || index == TEXT_COLOR || index >= length(palette)
                    empty!(glyph_layers)
                    break
                end
                x0, y0, x1, y1 = boxes[layer + 1]   # its outline's, as `boxes` are not changed yet
                x0 == x1 && continue                # a layer with nothing to draw
                left, bottom = min(left, x0), min(bottom, y0)
                right, top = max(right, x1), max(top, y1)
                push!(glyph_layers, ColorLayer(layer, palette[index + 1]))
            end
            isempty(glyph_layers) && continue
            found[glyph] = glyph_layers
            found_boxes[glyph] = (left, bottom, right, top)
        end
        isempty(found) && return none
        color = fill(false, glyph_count)
        for (glyph, box) in found_boxes
            color[glyph + 1] = true
            boxes[glyph + 1] = box
        end
        return color, found
    catch e
        e isa ArgumentError || rethrow()
        return none
    end
end

# Make the glyphs of `paint_boxes`, those of 'COLR' version 1 (see colr.jl),
# color glyphs in `color`, with those boxes in `boxes`. They are drawn as
# version 1 has them, and not as `layers`, of version 0, has them. Returns
# `color`, made if it was empty.
function _add_paint_glyphs!(color::Vector{Bool}, boxes::Vector{NTuple{4,Int32}}, layers::Dict{UInt32,Vector{ColorLayer}},
                            paint_boxes::Dict{UInt32,NTuple{4,Int32}})
    isempty(paint_boxes) && return color
    isempty(color) && (color = fill(false, length(boxes)))
    for (glyph, box) in paint_boxes
        color[glyph + 1] = true
        boxes[glyph + 1] = box
        delete!(layers, glyph)
    end
    return color
end

# ---------------------------------------------------------------------------
# The face: everything layout needs from the file.

function _face_id(data::Vector{UInt8}, index::Int)
    digest = sha256(data)
    append!(digest, reinterpret(UInt8, [hton(UInt32(index))]))
    id = UInt128(0)
    for byte in view(sha256(digest), 1:16)
        id = (id << 8) | byte
    end
    return id
end

function FontFace(data::Vector{UInt8}, index::Int)
    tables = _sfnt_tables(data, index)
    head, hhea = _required(tables, "head"), _required(tables, "hhea")
    units_per_em = Int32(_u16(head, 18))
    16 <= units_per_em <= 16384 || _bad_font("its units per em, $units_per_em, are out of range")
    glyph_count = Int32(_u16(_required(tables, "maxp"), 4))
    glyph_count > 0 || _bad_font("it has no glyphs")

    # Vertical metrics, chosen as FreeType chooses them: the 'OS/2' table's
    # "typographic" ones if it says to use them, else the 'hhea' table's,
    # else whichever of the 'OS/2' table's are not zero.
    ascender, descender = Int32(_i16(hhea, 4)), Int32(_i16(hhea, 6))
    line_gap = Int32(_i16(hhea, 8))
    os2 = get(tables, "OS/2", nothing)
    if os2 !== nothing && os2.length >= 78
        typo = (Int32(_i16(os2, 68)), Int32(_i16(os2, 70)), Int32(_i16(os2, 72)))
        if _u16(os2, 62) & 0x0080 != 0              # USE_TYPO_METRICS
            ascender, descender, line_gap = typo
        elseif ascender == 0 && descender == 0
            if typo[1] != 0 || typo[2] != 0
                ascender, descender, line_gap = typo
            else
                ascender, descender, line_gap = Int32(_u16(os2, 74)), -Int32(_u16(os2, 76)), Int32(0)
            end
        end
    end

    metric_count = Int(_u16(hhea, 34))
    metric_count > 0 || _bad_font("it has no advance widths")
    hmtx = _required(tables, "hmtx")
    advances = [_u16(hmtx, 4i) for i in 0:metric_count - 1]

    charmap = _read_cmap(_required(tables, "cmap"), Int(glyph_count))
    kern = get(tables, "kern", nothing)
    kerning = kern === nothing ? Dict{UInt32,Int32}() : _read_kern(kern)

    names = get(tables, "name", nothing)
    family = style = ""
    if names !== nothing
        family = _read_name(names, 16)          # the typographic family, if it has one
        isempty(family) && (family = _read_name(names, 1))
        style = _read_name(names, 17)
        isempty(style) && (style = _read_name(names, 2))
    end
    gpos_kerning, glyph_classes, mark_classes, mark_sets, lookups, script_lookups = _read_positioning(tables, Int(glyph_count))
    outlines = GlyphOutlines(data, tables, Int(glyph_count))
    boxes = _outline_boxes(outlines)
    paints, paint_boxes = _color_paints(tables, boxes, units_per_em)
    color_glyphs, color_layers = _color_layers(tables, boxes)
    color_glyphs = _add_paint_glyphs!(color_glyphs, boxes, color_layers, paint_boxes)
    bitmaps = _read_color_bitmaps(tables, Int(glyph_count))
    color_glyphs = _add_bitmap_glyphs!(color_glyphs, boxes, bitmaps, units_per_em)
    ligatures = _read_ligatures(tables, Int(glyph_count), color_glyphs)
    kern_lookups = [filter(i -> lookups[i].type == 2, indices) for indices in script_lookups]
    mark_lookups = _mark_lookups(glyph_classes, mark_classes, mark_sets, lookups, script_lookups)
    return FontFace(data, Int32(index), _face_id(data, index), family, style, units_per_em,
                    ascender, descender, line_gap, glyph_count, charmap, _low_glyphs(charmap), advances, outlines, boxes,
                    color_glyphs, color_layers, paints, bitmaps, ligatures, kerning, gpos_kerning, glyph_classes, mark_classes, mark_sets, lookups, script_lookups,
                    kern_lookups, mark_lookups)
end
