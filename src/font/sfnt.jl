# Reading TrueType and OpenType files ("sfnt", the container both use): the
# table directory, and the tables that layout needs. Everything is read once,
# when a `Font` is made, into plain Julia arrays; layout never reads the file.
# FreeType reads the same bytes on its own when it renders glyphs.

_bad_font(what::String) = throw(ArgumentError("not a usable TrueType or OpenType font: $what"))

# One table of the file: `length` bytes from the zero-based `offset`. Reads
# are relative to the start of the table and checked against its length, so
# a damaged file gives an error rather than a read out of bounds.
struct SfntTable
    data::Vector{UInt8}
    offset::Int
    length::Int
    tag::String
end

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

# Which glyph each character has, as ranges of characters whose glyphs are
# consecutive. A character that is not in any range has no glyph (glyph 0).
struct CharMap
    starts::Vector{UInt32}      # the first character of each range, sorted
    stops::Vector{UInt32}       # the last character
    glyphs::Vector{UInt32}      # the glyph of the first character
end

function _glyph_index(map::CharMap, code::UInt32)
    i = searchsortedlast(map.starts, code)
    (i == 0 || code > @inbounds map.stops[i]) && return UInt32(0)
    return @inbounds map.glyphs[i] + (code - map.starts[i])
end

# Collects characters in increasing order, joining them into ranges.
struct CharMapBuilder
    starts::Vector{UInt32}
    stops::Vector{UInt32}
    glyphs::Vector{UInt32}
    glyph_count::Int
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
# Kerning, from the 'kern' table (the one FreeType's `FT_Get_Kerning` reads).
# Kerning in OpenType's 'GPOS' table is not read.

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
