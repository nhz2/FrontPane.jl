# `TextArea`: the text of a text area and what goes with it from frame to
# frame, which the application keeps; and the part of a text area's work
# that needs no window: finding the lines of its text, wrapping the ones that
# are looked at, and scrolling over the ones that are not. The widgets are in
# `widgets/text_area.jl`.
#
# The text is UTF-8 in a `Vector{UInt8}`. Places in it are counted in bytes:
# an *offset* is how many bytes are before a place, so it runs from 0 to the
# length of the text, and the bytes from offset `from` to offset `to` are
# `bytes[from + 1:to]`. The text is cut up three ways:
#
# - A *line* ends with a line break (see `islinebreak`), or with the text.
#   Line numbers count these.
# - A *piece* is what is wrapped at once: a line, or, where a line is longer
#   than `PIECE_BYTES`, one of the parts it is cut into. So that nothing takes
#   long because a line is long, a megabyte without a line break included,
#   everything here works on pieces.
# - A *row* is what is drawn on one row: a piece wrapped to the width has one
#   or more. In a text area that does not wrap, a row is a line: its pieces
#   are side by side, each where the ones before it end, and of a long line
#   only those that are in view, which is scrolled sideways, are laid out.
#
# Where the pieces start is found once, by going through the bytes, and kept
# up to date as the text is edited. Wrapping a piece is much slower than that,
# so only the pieces that are looked at are wrapped, and the wrapped ones are
# kept. Every other piece has an estimate of how many rows it has, from its
# length, which is what the scroll bar goes by; scrolling itself goes by the
# piece at the top of the view, so that an estimate that turns out wrong moves
# the bar a little, and never the text.

# No piece is longer than this, in bytes, not counting its line break. Wrapping
# a piece, or laying it out, takes time in proportion to its length, and it
# is done to a whole piece.
const PIECE_BYTES = 4096

# The rows of pieces are added up in groups of this many, so that the rows
# before a piece are a sum over the groups and over part of one.
const PIECE_GROUP = 128

# A text area keeps the row starts of this many wrapped pieces.
const WRAPPED_PIECES_KEPT = 1024

# What a row of a text area shows: some of its bytes, as a string.
const RowText = StringView{SubArray{UInt8,1,Vector{UInt8},Tuple{UnitRange{Int}},true}}

# The bytes of `bytes` from offset `from` to offset `to`, as a string.
_text_between(bytes::Vector{UInt8}, from::Int, to::Int) = StringView(view(bytes, from + 1:to))

# A row of a text area that is in view.
struct TextRow
    piece::Int
    number::Int                 # which of its piece's rows it is, from 1
    count::Int                  # how many rows its piece has
    from::Int                   # the offset in what its piece shows of its start
    to::Int                     # ... and of its end
    y::Float64                  # its top, in rows down from the top of the view
    x::Float64                  # its start, in pixels from where its line starts: 0, unless its piece
                                # continues a line that is not wrapped (see `_show_line!`)
end

# One step of a text area's undo history: at offset `at`, `removed` was
# replaced with `inserted`.
struct TextEdit
    at::Int
    removed::Vector{UInt8}
    inserted::Vector{UInt8}
    caret_before::Int           # where the caret and the other end of the selection were
    anchor_before::Int
    caret_after::Int            # ... and where they are after it
    anchor_after::Int
    kind::Symbol                # :typing, :backspace or :delete, which join the step before
                                # if it is of the same kind and next to it; :other
end

"""
    TextArea(text = "")

The text of a [`text_area!`](@ref) or a [`selectable_text!`](@ref), with what
goes with it from frame to frame: the caret and the selection, how far it is
scrolled, and the undo history. The application makes one for each text and
keeps it, as it keeps the offset of a scroll area, and gives it to the widget
in every frame.

```julia
notes = TextArea("Things to do:\\n")
...
text_area!(window, ID(NOTES), rect, notes)
```

`text` is a `String`, or UTF-8 in a `Vector{UInt8}`, which is then the text
itself, not a copy of it.

`bytes` is the text as it is now, as UTF-8: `String(copy(notes.bytes))` is a
`String` of it, `StringView(notes.bytes)`, from StringViews.jl, the same
without a copy, and `write(io, notes.bytes)` saves it. Do not change them:
[`set_text!`](@ref) and [`append_text!`](@ref) do, and keep up what is known
about the text, which is where its lines start. That is found by going
through the text once; after that only the part in view is laid out, however
long the text or any line of it.

The other fields are the widgets' own.
"""
Base.@kwdef mutable struct TextArea
    bytes::Vector{UInt8} = UInt8[]
    length::Int = 0                     # of the text that the pieces were found in

    # Its pieces, in order: the index of the first byte of each (one past the
    # end of the text, for an empty last line), whether it continues the line
    # of the piece before, and how many rows it has: counted if it has been
    # wrapped at this width, estimated otherwise.
    const starts::Vector{Int} = [1]
    const continues::Vector{Bool} = [false]
    const rows::Vector{Int32} = Int32[1]
    # How wide each is, in pixels, which is what puts the pieces of a line
    # that is not wrapped side by side; -1 until it is measured (see
    # `_piece_width!`).
    const widths::Vector{Int32} = Int32[-1]
    # For each `PIECE_GROUP` pieces: their rows, and how many of them start a line.
    const group_rows::Vector{Int} = [1]
    const group_lines::Vector{Int} = [1]
    # ... and the longest of the lines that start among them, in bytes; and
    # the longest line of all, which is what says how far rows that are not
    # wrapped go to the right, until they are seen.
    const group_longest::Vector{Int} = [0]
    longest_line::Int = 0
    total_rows::Int = 1
    lines::Int = 1
    # Scratch for finding pieces.
    const found_starts::Vector{Int} = Int[]
    const found_continues::Vector{Bool} = Bool[]
    const found_rows::Vector{Int32} = Int32[]

    # How it is laid out: the font (none until it is first drawn, when
    # nothing is laid out yet), its size (see `font_size_key`), the width of
    # the view, in pixels, and whether the rows are wrapped to that, or go on
    # past it; and what a byte is taken to be wide, in pixels, for estimating
    # what has not been laid out.
    font::Union{Nothing,Font} = nothing
    size_key::Int32 = Int32(0)
    view_width::Float64 = 0.0
    wraps::Bool = true
    byte_width::Float64 = 1.0
    # The row starts (see `_wrap_rows!`) of the pieces wrapped so far, by the
    # hash and length of their text: a piece that has changed is another piece.
    const wrapped::Dict{Tuple{UInt,Int},Vector{Int}} = Dict{Tuple{UInt,Int},Vector{Int}}()
    # How many rows the whole text has at a width that it is not laid out
    # for, as last counted (see `_rows_within!`): what was counted, which is
    # the text, as `revision` numbers it, in a font at a size, wrapped to a
    # width, with the most rows that were counted; and how many there were.
    revision::Int = 0                   # goes up whenever the text changes
    counted_font::Union{Nothing,Font} = nothing
    counted_for::Tuple{Int,Int32,Float64,Int} = (-1, Int32(0), 0.0, 0)
    counted_rows::Int = 0
    const counted::Vector{Int} = Int[]  # scratch: the row starts of a piece

    # The caret and the other end of the selection, as offsets; equal if
    # nothing is selected.
    caret::Int = 0
    anchor::Int = 0
    # Where a piece is wrapped, the end of one row and the start of the next
    # are the same offset: whether the caret there is at the end of the row.
    caret_ends_row::Bool = false
    goal_x::Float64 = NaN               # where Up and Down try to keep the caret, in pixels; NaN: where it is
    selecting::Bool = false             # the mouse is extending the selection
    # What the mouse was pressed on: the scroll bar that goes `:down`, the
    # one that goes `:across`, at the bottom of rows that are not wrapped,
    # or `:none` of them, the text.
    held_bar::Symbol = :none
    bar_grab::Float64 = NaN             # where on the bar's thumb it is being dragged, in pixels; NaN: it is not
    reveal_caret::Bool = false          # scroll to where the caret is, in this frame

    # What an input method is composing at the caret, which is shown there
    # but is not in the text: the piece it is in (0 for none), the offset in
    # that piece, and what the piece then shows, with how it is wrapped.
    composing::String = ""
    composing_piece::Int = 0
    composing_at::Int = 0
    const composed::Vector{UInt8} = UInt8[]
    const composed_rows::Vector{Int} = Int[]
    composed_width::Float64 = 0.0       # and how wide it is, if it is not wrapped

    # Scrolling: the piece at the top of the view, and how many rows of it
    # are above the top. And the rows in view, as last laid out.
    top_piece::Int = 1
    top_row::Float64 = 0.0
    # Rows that are not wrapped are scrolled sideways too: how far to the
    # left, in pixels, and how far right the rows drawn so far went, which
    # may be farther than their bytes let on.
    scroll_x::Float64 = 0.0
    widest_seen::Float64 = 0.0
    at_end::Bool = true                 # the end of the text is in view
    follows_end::Bool = false           # text was added while it was: keep it in view, in the next frame
    const shown::Vector{TextRow} = TextRow[]
    const digits::Vector{UInt8} = UInt8[]   # scratch: a line number
    const pens::Vector{Float64} = Float64[] # scratch: pen positions, for wrapping
    const cluster_pens::Vector{Float64} = Float64[]     # scratch: the same, for finding clusters
    const joined::Vector{Bool} = Bool[]     # scratch: the characters that are part of the one before

    # The undo history: the steps that can be undone, the last one last, and
    # those that were, which can be done again; and the bytes they hold.
    const undo::Vector{TextEdit} = TextEdit[]
    const redo::Vector{TextEdit} = TextEdit[]
    history_bytes::Int = 0
    joins_typing::Bool = false          # the next step may join the last (see `TextEdit`)

    changed::Bool = false               # the user changed the text in this frame
end

TextArea(text::Union{String,Vector{UInt8}}) = set_text!(TextArea(), text)

# The font that `area` is wrapped for, which it has once it is drawn.
_wrapping_font(area::TextArea) = area.font::Font

# ---------------------------------------------------------------------------
# Pieces.

# Where the piece after the one that starts at index `start` of `bytes`
# starts, and whether it continues the line: after the line break that the
# piece ends with, or where its line, too long for one piece, is cut. 0 if
# the text, which ends at index `to`, ends before another piece starts.
#
# Where a piece ends depends on nothing before where it starts, so the pieces
# can be found from any of them on (see `_pieces_replaced!`).
function _next_piece(bytes::Vector{UInt8}, start::Int, to::Int)
    space = 0                   # the index after the last space or tab
    i = start
    @inbounds while i <= to
        byte = bytes[i]
        if byte <= 0x20
            if 0x0a <= byte <= 0x0d
                return i + (byte == 0x0d && i < to && bytes[i + 1] == 0x0a ? 2 : 1), false
            elseif byte == 0x20 || byte == 0x09
                space = i + 1
            end
        elseif byte == 0xc2                             # U+0085
            i < to && bytes[i + 1] == 0x85 && return i + 2, false
        elseif byte == 0xe2                             # U+2028 and U+2029
            i + 1 < to && bytes[i + 1] == 0x80 && (bytes[i + 2] == 0xa8 || bytes[i + 2] == 0xa9) &&
                return i + 3, false
        end
        i += 1
        if i - start > PIECE_BYTES
            # Too long: cut after its last space, unless that is in its first
            # half; failing that, where it is full, but not inside a character.
            space > start + PIECE_BYTES ÷ 2 && return space, true
            cut = start + PIECE_BYTES
            back = 0
            while back < 3 && (bytes[cut - back] & 0xc0) == 0x80
                back += 1
            end
            (bytes[cut - back] & 0xc0) == 0x80 || (cut -= back)
            return cut, true
        end
    end
    return 0, false
end

# Go through `bytes[from:to]`, which starts where a piece starts, and push to
# `starts` and `continues` each piece that starts after `from`: after every
# line break, including one that ends at `to`, and where a line that is too
# long for one piece is cut.
function _find_pieces!(starts::Vector{Int}, continues::Vector{Bool}, bytes::Vector{UInt8}, from::Int, to::Int)
    (1 <= from && to <= length(bytes)) || throw(BoundsError(bytes, from:to))
    piece = from
    while true
        piece, continues_line = _next_piece(bytes, piece, to)
        piece == 0 && break
        push!(starts, piece)
        push!(continues, continues_line)
    end
    return
end

# The width in bytes of the line break that `bytes[start:stop]` ends with; 0
# if it ends with none.
function _line_break_width(bytes::Vector{UInt8}, start::Int, stop::Int)
    stop < start && return 0
    last = bytes[stop]
    if last == 0x0a
        return stop > start && bytes[stop - 1] == 0x0d ? 2 : 1
    elseif 0x0b <= last <= 0x0d
        return 1
    elseif last == 0x85
        return stop > start && bytes[stop - 1] == 0xc2 ? 2 : 0
    elseif last == 0xa8 || last == 0xa9
        return stop > start + 1 && bytes[stop - 1] == 0x80 && bytes[stop - 2] == 0xe2 ? 3 : 0
    end
    return 0
end

_piece_count(area::TextArea) = length(area.starts)

# The offset where `piece` starts, and the offset where it ends, its line
# break included.
_piece_start(area::TextArea, piece::Int) = area.starts[piece] - 1
_piece_stop(area::TextArea, piece::Int) =
    piece < length(area.starts) ? area.starts[piece + 1] - 1 : area.length

# Whether `piece` is the last of its line.
_ends_line(area::TextArea, piece::Int) = piece == length(area.starts) || !area.continues[piece + 1]

# The offset where the text of `piece` ends: before its line break, if it has one.
function _piece_text_stop(area::TextArea, piece::Int)
    stop = _piece_stop(area, piece)
    _ends_line(area, piece) || return stop
    return stop - _line_break_width(area.bytes, area.starts[piece], stop)
end

# The piece that the byte after `offset` is in: for the end of the text, the last.
_piece_at(area::TextArea, offset::Int) =
    clamp(searchsortedlast(area.starts, offset + 1), 1, length(area.starts))

# The first and the last piece of the line that `piece` is in.
function _line_first_piece(area::TextArea, piece::Int)
    while piece > 1 && area.continues[piece]
        piece -= 1
    end
    return piece
end
function _line_last_piece(area::TextArea, piece::Int)
    while !_ends_line(area, piece)
        piece += 1
    end
    return piece
end

# How many rows `piece` is taken to have until it is wrapped, from its
# length. Without wrapping that is no estimate: a line is a row, which is
# counted where the line starts.
function _estimated_rows_of(area::TextArea, piece::Int)
    area.wraps || return Int32(!area.continues[piece])
    area.view_width > 0 || return Int32(1)
    bytes = _piece_stop(area, piece) - _piece_start(area, piece) - (_ends_line(area, piece) ? 1 : 0)
    return Int32(clamp(cld(bytes * area.byte_width, area.view_width), 1.0, 1.0e9))
end

_piece_group(piece::Int) = (piece - 1) ÷ PIECE_GROUP + 1

# Add up the rows and the lines of the groups `first` to `last` again, with
# the longest line of each, and the totals.
function _sum_groups!(area::TextArea, first::Int, last::Int)
    rows, continues, starts = area.rows, area.continues, area.starts
    count = length(rows)
    groups = _piece_group(count)
    resize!(area.group_rows, groups)
    resize!(area.group_lines, groups)
    resize!(area.group_longest, groups)
    # A line is of the group that it starts in, and the first of these pieces
    # may continue one that starts in a group before.
    first = _piece_group(_line_first_piece(area, min(count, (first - 1) * PIECE_GROUP + 1)))
    for group in first:min(last, groups)
        row_sum = line_sum = longest = 0
        @inbounds for piece in (group - 1) * PIECE_GROUP + 1:min(group * PIECE_GROUP, count)
            row_sum += rows[piece]
            continues[piece] && continue
            line_sum += 1
            next = piece + 1                # where the next line starts
            while next <= count && continues[next]
                next += 1
            end
            longest = max(longest, (next <= count ? starts[next] : area.length + 1) - starts[piece])
        end
        area.group_rows[group], area.group_lines[group], area.group_longest[group] = row_sum, line_sum, longest
    end
    area.total_rows, area.lines = sum(area.group_rows), sum(area.group_lines)
    area.longest_line = maximum(area.group_longest)
    return
end

# Find the pieces of the whole text again, with estimates of their rows.
function _find_all_pieces!(area::TextArea)
    bytes = area.bytes
    area.length = length(bytes)
    area.revision += 1
    starts, continues = area.starts, area.continues
    push!(empty!(starts), 1)
    push!(empty!(continues), false)
    _find_pieces!(starts, continues, bytes, 1, area.length)
    fill!(resize!(area.widths, length(starts)), -1)
    _estimate_all_rows!(area)
    return
end

# Estimate the rows of every piece again: what is known about them was for
# another text, or another width.
function _estimate_all_rows!(area::TextArea)
    rows = resize!(area.rows, length(area.starts))
    for piece in eachindex(rows)
        rows[piece] = _estimated_rows_of(area, piece)
    end
    _sum_groups!(area, 1, typemax(Int))
    return
end

# Bring the pieces up to date after the `removed` bytes at offset `at` of the
# text were replaced with `inserted` bytes, which `area.bytes` now has.
#
# Only the pieces around the change are found again. Those from two before it
# on: where a piece ends is decided by the bytes up to a little past its end,
# where a "\r" may have met a "\n", or a space come to cut a long line at.
# And those after it only until one starts where one did before, as from
# there on the bytes, and so the pieces, are the ones there were. So typing
# in a line of many megabytes goes through a few thousand bytes of it.
function _pieces_replaced!(area::TextArea, at::Int, removed::Int, inserted::Int)
    bytes, starts, continues = area.bytes, area.starts, area.continues
    count = length(starts)
    delta = inserted - removed
    first = max(1, _piece_at(area, at) - 2)
    area.length = length(bytes)
    area.revision += 1
    if starts[first] > area.length + 1
        _find_all_pieces!(area)             # they were not those of this text
        return
    end
    # The first piece that started after what was removed, and so may start
    # where it did, which is `delta` on in the bytes now.
    kept = searchsortedfirst(starts, at + removed + 1)
    kept <= first && (kept = first + 1)
    found_starts, found_continues = empty!(area.found_starts), empty!(area.found_continues)
    piece = starts[first]
    while true
        piece, continues_line = _next_piece(bytes, piece, area.length)
        if piece == 0
            kept = count + 1                # the text ends: none are kept
            break
        end
        while kept <= count && starts[kept] + delta < piece
            kept += 1
        end
        if kept <= count && starts[kept] + delta == piece
            continues[kept] = continues_line
            break
        end
        push!(found_starts, piece)
        push!(found_continues, continues_line)
    end
    for piece in kept:count
        starts[piece] += delta
    end
    last = kept - 1                         # the pieces `first` to `last` are replaced
    splice!(starts, first + 1:last, found_starts)
    splice!(continues, first + 1:last, found_continues)
    now_last = first + length(found_starts)
    found_rows = fill!(resize!(area.found_rows, now_last - first + 1), -1)
    splice!(area.widths, first:last, found_rows)        # not measured
    splice!(area.rows, first:last, found_rows)
    for piece in first:now_last
        area.rows[piece] = _estimated_rows_of(area, piece)
    end
    # The piece after them may continue a line now, or no longer: without
    # wrapping, that is whether it has a row.
    area.wraps || now_last == length(starts) || (area.rows[now_last + 1] = _estimated_rows_of(area, now_last + 1))
    # With as many pieces as before, only the groups of those have changed,
    # and that of the one after them, which may continue a line now.
    _sum_groups!(area, _piece_group(first), now_last == last ? _piece_group(min(last + 1, count)) : typemax(Int))
    return
end

# How many rows the pieces before `piece` have.
function _rows_before(area::TextArea, piece::Int)
    group = _piece_group(piece)
    total = 0
    @inbounds for g in 1:group - 1
        total += area.group_rows[g]
    end
    @inbounds for p in (group - 1) * PIECE_GROUP + 1:piece - 1
        total += area.rows[p]
    end
    return total
end

# The piece that row `row` of the text is in, counting from 0, and how many
# rows of that piece are before it: for a row past the end, the last piece.
function _piece_at_row(area::TextArea, row::Float64)
    count = length(area.starts)
    row = clamp(row, 0.0, Float64(area.total_rows))
    before = 0
    group = 1
    @inbounds while group < length(area.group_rows) && before + area.group_rows[group] <= row
        before += area.group_rows[group]
        group += 1
    end
    piece = (group - 1) * PIECE_GROUP + 1
    @inbounds while piece < count && before + area.rows[piece] <= row
        before += area.rows[piece]
        piece += 1
    end
    return piece, row - before
end

# The number of the line that `piece` is in, from 1.
function _line_number(area::TextArea, piece::Int)
    group = _piece_group(piece)
    number = 0
    @inbounds for g in 1:group - 1
        number += area.group_lines[g]
    end
    @inbounds for p in (group - 1) * PIECE_GROUP + 1:piece
        number += !area.continues[p]
    end
    return number
end

# ---------------------------------------------------------------------------
# Rows.

# Whether `character` is room between words for wrapping: a space, a tab, or
# a line break, which is laid out as a space.
_is_wrap_space(character::Char) = character == ' ' || character == '\t' || islinebreak(character)

# Chinese, Japanese and Korean characters, near enough: ideographs, kana,
# Hangul, and their punctuation and full-width forms. They are written
# without spaces between words, so rows are broken between any two of them.
function _is_cjk(character::Char)
    code = UInt32(character)
    return 0x2e80 <= code <= 0x9fff || 0xac00 <= code <= 0xd7af || 0xf900 <= code <= 0xfaff ||
           0xfe30 <= code <= 0xfe4f || 0xff00 <= code <= 0xffef || 0x20000 <= code <= 0x3ffff
end

# What a row does not start with, and what it does not end with, among those.
const CJK_NO_ROW_START = ('、', '。', '，', '．', '：', '；', '！', '？', '）', '］', '｝', '〉', '》', '」', '』',
                          '】', '〕', '〗', '〙', '〛', '〜', 'ー', '々', '・', '゛', '゜', 'ゝ', 'ゞ', 'ヽ', 'ヾ')
const CJK_NO_ROW_END = ('（', '［', '｛', '〈', '《', '「', '『', '【', '〔', '〖', '〘', '〚')

# Whether a row may start with `character`, which comes after `before` in
# the row it is in: after a space, and between Chinese, Japanese or Korean
# characters, punctuation that stays with its neighbor aside.
function _wraps_between(before::Char, character::Char)
    _is_wrap_space(character) && return false
    _is_wrap_space(before) && return true
    return (_is_cjk(before) || _is_cjk(character)) && !(character in CJK_NO_ROW_START) &&
           !(before in CJK_NO_ROW_END)
end

# Replace the contents of `rows` with where each row starts when the text
# from offset `from` to offset `to` of `bytes`, a piece, is wrapped to the
# width of `area`: the index of the first byte of each row, counted from 1
# at `from`. There is always a first row, which starts at 1.
#
# A row is one line to the font functions, laid out by itself: its pens are
# those of `text_pens!` for its own text, as drawing it and placing the caret
# in it use them too, so they all agree to the pixel. It holds as many
# characters as end within the width, and is broken:
#
# - after a space or a tab, if it has one to break after. Those are never
#   what does not fit: at the end of a row they reach past the width, where
#   they are not seen, so that no row starts with the space between two words.
# - between Chinese, Japanese and Korean characters (see `_wraps_between`).
# - failing that, in a word too long for a row, before the first character
#   that does not fit. A row always has at least one character.
#
# How much text a row holds is not known until it is laid out, so a stretch
# that should be enough is, and a longer one if the row turns out to hold it all.
function _wrap_rows!(rows::Vector{Int}, area::TextArea, bytes::Vector{UInt8}, from::Int, to::Int)
    # Until it is first drawn there is no font, and no width, to wrap it for.
    (area.wraps && area.view_width > 0) || return push!(empty!(rows), 1)
    return _wrap_rows!(rows, area.pens, _wrapping_font(area), area.size_key, area.view_width, area.byte_width,
                       bytes, from, to)
end

# The same for a row `width` pixels wide of text in `font` at `size_key`, a
# byte of which is taken to be `byte_width` wide. `pens` is scratch space.
function _wrap_rows!(rows::Vector{Int}, pens::Vector{Float64}, font::Font, size_key::Int32, width::Float64,
                     byte_width::Float64, bytes::Vector{UInt8}, from::Int, to::Int)
    push!(empty!(rows), 1)
    width > 0 || return rows
    whole = _text_between(bytes, 0, length(bytes))
    enough = 2 * ceil(Int, width / byte_width) + 16         # bytes, most likely more than a row's
    row = from                                              # the offset where the row being filled starts
    stretch = enough
    while row < to
        stop = row + stretch >= to ? to : max(row + 1, thisind(whole, row + stretch + 1) - 1)
        text = _text_between(bytes, row, stop)
        text_pens!(pens, font, text, size_key)
        next = 0                    # the index in `text` that the next row starts at; 0: not found
        opening = 0                 # the last index a row may start at, so far
        before = ' '
        for (number, (index, character)) in enumerate(pairs(text))
            index > 1 && _wraps_between(before, character) && (opening = index)
            if pens[number + 1] > width && index > 1 && !_is_wrap_space(character)
                next = opening > 1 ? opening : index
                break
            end
            before = character
        end
        if next > 0
            row += next - 1
            push!(rows, row - from + 1)
            stretch = enough
        elseif stop < to
            stretch *= 2            # it all fits: the row may hold more
        else
            break
        end
    end
    return rows
end

# What a byte of text in `font` at `size_key` is taken to be wide, in pixels,
# where it has not been laid out: as wide as a digit, which is right for
# plain text in a font whose characters are all one width, and near enough
# otherwise.
_byte_width(font::Font, size_key::Int32) = max(1.0, layout_text(Returns(nothing), font, "0", size_key))

# Lay out for `font` at `size_key` and a view `view_width` wide from now on,
# with rows that are wrapped to that width if `wraps`, and that go on past it
# otherwise. If what the rows depend on has changed, which the width is not
# unless they are wrapped to it, what was laid out no longer holds.
function _set_wrapping!(area::TextArea, font::Font, size_key::Int32, view_width::Float64, wraps::Bool)
    holds = font === area.font && size_key == area.size_key && wraps == area.wraps &&
            (!wraps || view_width == area.view_width)
    area.view_width = view_width
    holds && return
    area.font, area.size_key, area.wraps = font, size_key, wraps
    area.byte_width = _byte_width(font, size_key)
    area.widest_seen = 0.0
    empty!(area.wrapped)
    fill!(area.widths, -1)
    _estimate_all_rows!(area)
    return
end

# The row starts of `piece`, as indices in its text (see `_wrap_rows!`),
# wrapping it now if it has not been. Its rows are then counted, not
# estimated. They are not to be changed.
function _piece_rows!(area::TextArea, piece::Int)
    area.wraps || return _ONE_ROW                   # and its line has the row
    text = _text_between(area.bytes, _piece_start(area, piece), _piece_text_stop(area, piece))
    key = (hash(text), ncodeunits(text))
    wrapped = area.wrapped
    rows = get(wrapped, key, nothing)
    if rows === nothing
        length(wrapped) >= WRAPPED_PIECES_KEPT && empty!(wrapped)
        rows = _wrap_rows!(Int[], area, area.bytes, _piece_start(area, piece), _piece_text_stop(area, piece))
        length(rows) == 1 && (rows = _ONE_ROW)       # as most lines have: all share it
        wrapped[key] = rows
    end
    _set_row_count!(area, piece, length(rows))
    return rows
end

const _ONE_ROW = [1]

# How many rows the whole text has when it is wrapped to `width` pixels in
# `font` at `size_key`, counted and not estimated; or `most + 1`, if it has
# more than `most`, which is as far as they are counted. So it costs no more
# than wrapping `most` rows and a piece, however long the text.
#
# That need not be how `area` is laid out: whether a text area has a scroll
# bar is decided by whether its text fits without one, and with one, it is
# laid out for a narrower row. Wrapping for another width is kept nowhere
# but in the count, which holds until the text changes.
function _rows_within!(area::TextArea, font::Font, size_key::Int32, width::Float64, most::Int)
    count = length(area.starts)
    count > most && return most + 1         # a piece has a row at least
    rows = 0
    if area.wraps && font === area.font && size_key == area.size_key && width == area.view_width
        for piece in 1:count
            rows += length(_piece_rows!(area, piece))
            rows > most && return most + 1
        end
        return rows
    end
    key = (area.revision, size_key, width, most)
    font === area.counted_font && key == area.counted_for && return area.counted_rows
    byte_width = _byte_width(font, size_key)
    for piece in 1:count
        rows += length(_wrap_rows!(area.counted, area.pens, font, size_key, width, byte_width, area.bytes,
                                   _piece_start(area, piece), _piece_text_stop(area, piece)))
        rows > most && break
    end
    area.counted_font, area.counted_for, area.counted_rows = font, key, min(rows, most + 1)
    return area.counted_rows
end

function _set_row_count!(area::TextArea, piece::Int, count::Int)
    delta = count - area.rows[piece]
    delta == 0 && return
    area.rows[piece] = count
    area.group_rows[_piece_group(piece)] += delta
    area.total_rows += delta
    return
end

# The rows that `offset`, a place in the text of `piece`, can be in: the row
# that starts at or before it, and whether it is also the end of the row
# before that, which it is where the piece is wrapped.
function _row_at(rows::Vector{Int}, local_offset::Int)
    row = clamp(searchsortedlast(rows, local_offset + 1), 1, length(rows))
    return row, row > 1 && rows[row] == local_offset + 1
end

# The piece and the row of it that the caret is in.
function _caret_row!(area::TextArea)
    piece = _piece_at(area, area.caret)
    local_offset = area.caret - _piece_start(area, piece)
    if area.caret_ends_row && local_offset == 0 && piece > 1 && area.continues[piece]
        piece -= 1                      # at the end of the piece before, which this one continues
        return piece, length(_piece_rows!(area, piece))
    end
    row, also_ends = _row_at(_piece_rows!(area, piece), local_offset)
    return piece, also_ends && area.caret_ends_row ? row - 1 : row
end

# The offsets in the text where row `row` of `piece` starts and ends.
function _row_span!(area::TextArea, piece::Int, row::Int)
    rows = _piece_rows!(area, piece)
    row = clamp(row, 1, length(rows))
    start = _piece_start(area, piece)
    stop = row < length(rows) ? start + rows[row + 1] - 1 : _piece_text_stop(area, piece)
    return start + rows[row] - 1, max(stop, start + rows[row] - 1)
end

# Whether the end of row `row` of `piece` is also the start of another row:
# the piece is wrapped there, or another piece continues it.
_row_is_wrapped!(area::TextArea, piece::Int, row::Int) =
    row < length(_piece_rows!(area, piece)) || !_ends_line(area, piece)

# The offsets in the text where the row that the caret is in starts and
# ends, and whether its end is also the start of another row. Without
# wrapping, the row is the line.
function _caret_row_span!(area::TextArea)
    piece, row = _caret_row!(area)
    if !area.wraps
        return _piece_start(area, _line_first_piece(area, piece)),
               _piece_text_stop(area, _line_last_piece(area, piece)), false
    end
    from, to = _row_span!(area, piece, row)
    return from, to, _row_is_wrapped!(area, piece, row)
end

# How many bytes the first `count` characters of `text` take.
function _bytes_of_characters(text::RowText, count::Int)
    index = 1
    for _ in 1:count
        index = nextind(text, index)
    end
    return index - 1
end

# Where the pen is at `offset` in the row of the text from `from` to `to`, in
# pixels from the start of the row. `pens` is scratch space.
function _pen_in_row!(pens::Vector{Float64}, area::TextArea, from::Int, to::Int, offset::Int)
    bytes = area.bytes
    text_pens!(pens, _wrapping_font(area), _text_between(bytes, from, to), area.size_key)
    return _pen_at(pens, length(_text_between(bytes, from, clamp(offset, from, to))))
end

# The offset in the row of the text from `from` to `to` that is nearest to
# `x`, in pixels from the start of the row.
function _offset_in_row!(pens::Vector{Float64}, area::TextArea, from::Int, to::Int, x::Float64)
    text = _text_between(area.bytes, from, to)
    text_pens!(pens, area.joined, _wrapping_font(area), text, area.size_key)
    return from + _bytes_of_characters(text, _nearest_boundary(pens, area.joined, x))
end

# ---------------------------------------------------------------------------
# Lines that are not wrapped: their pieces, side by side.
#
# A piece is laid out by itself, as a row of a wrapped piece is, and starts
# where the pieces before it in its line end. So where a place far along a
# line is, is the widths of the pieces before it, which are measured once and
# kept, and what is laid out of the line in a frame is the pieces in view.
# The pieces are cut after spaces where they can be, where nothing of one
# reaches into the next; where they cannot, the two characters at the cut
# are not kerned, and tab stops are counted from the start of the piece.

# How wide `piece` is, in pixels, with what an input method is composing in
# it: measured now, if it has not been since it last changed.
function _piece_width!(area::TextArea, piece::Int)
    piece == area.composing_piece && return area.composed_width
    width = area.widths[piece]
    if width < 0
        text = _text_between(area.bytes, _piece_start(area, piece), _piece_text_stop(area, piece))
        measured = layout_text(Returns(nothing), _wrapping_font(area), text, area.size_key)
        width = area.widths[piece] = round(Int32, min(measured, Float64(typemax(Int32))))
    end
    return Float64(width)
end

# How far right of the start of its line `piece` starts, in pixels.
function _piece_x!(area::TextArea, piece::Int)
    x = 0.0
    for before in _line_first_piece(area, piece):piece - 1
        x += _piece_width!(area, before)
    end
    return x
end

# Push to `area.shown` what is in view of the line that starts at the piece
# `first`, which is not wrapped and is `y` rows below the top of the view:
# those of its pieces that are in view sideways, or its last, if it ends left
# of the view, so that every line in view has a row there. The pieces to the
# right of the view are not even measured. Returns the piece that the next
# line starts at.
function _show_line!(area::TextArea, first::Int, y::Float64)
    left, right = area.scroll_x, area.scroll_x + area.view_width
    x = 0.0
    piece = first
    while true
        width = _piece_width!(area, piece)
        ends_line = _ends_line(area, piece)
        if x + width >= left || ends_line
            _, start, stop, _ = _shown_piece!(area, piece)
            push!(area.shown, TextRow(piece, 1, 1, 0, stop - start, y, x))
        end
        (ends_line || x + width > right) && break
        x += width
        piece += 1
    end
    return _line_last_piece(area, piece) + 1
end

# The offset in the line that starts at the piece `first`, which is not
# wrapped, that is nearest to `x`, in pixels from the start of the line.
function _offset_in_line!(pens::Vector{Float64}, area::TextArea, first::Int, x::Float64)
    piece = first
    while !_ends_line(area, piece)
        width = _piece_width!(area, piece)
        x < width && break
        x -= width
        piece += 1
    end
    return _offset_in_row!(pens, area, _piece_start(area, piece), _piece_text_stop(area, piece), x)
end

# How far right of the start of its row the caret is, in pixels: after what
# an input method is composing, if that is shown (see `_compose!`).
function _caret_x!(pens::Vector{Float64}, area::TextArea)
    if area.wraps
        from, to, _ = _caret_row_span!(area)
        return _pen_in_row!(pens, area, from, to, area.caret)
    end
    piece = _piece_at(area, area.caret)
    place = area.caret - _piece_start(area, piece)
    piece == area.composing_piece && (place = area.composing_at + ncodeunits(area.composing))
    bytes, start, stop, _ = _shown_piece!(area, piece)
    text_pens!(pens, _wrapping_font(area), _text_between(bytes, start, stop), area.size_key)
    return _piece_x!(area, piece) + _pen_at(pens, length(_text_between(bytes, start, min(start + place, stop))))
end

# ---------------------------------------------------------------------------
# Scrolling, and the rows in view.

# Scroll so that row `row` of the text, counting from 0 and going by the
# estimates, is at the top of the view. A row before the first is as many
# rows of nothing above the text.
function _scroll_to_row!(area::TextArea, row::Float64)
    area.top_piece, area.top_row = row < 0 ? (1, row) : _piece_at_row(area, isnan(row) ? 0.0 : row)
    return
end

# What `piece` shows, and how that is wrapped: its text, or, if an input
# method is composing in it, its text with that at the caret. Returns the
# bytes, the offsets in them where what it shows starts and ends, and the row
# starts.
function _shown_piece!(area::TextArea, piece::Int)
    if piece == area.composing_piece
        return area.composed, 0, length(area.composed), area.composed_rows
    end
    rows = _piece_rows!(area, piece)
    return area.bytes, _piece_start(area, piece), _piece_text_stop(area, piece), rows
end

# Put what an input method is composing in the piece the caret is in, for
# showing; `composing` is "" if nothing is, or it is not to be shown.
function _compose!(area::TextArea, composing::String)
    area.composing_piece = 0
    isempty(composing) && return
    piece = _piece_at(area, area.caret)
    start, stop = _piece_start(area, piece), _piece_text_stop(area, piece)
    at = clamp(area.caret, start, stop)
    composed = empty!(area.composed)
    append!(composed, view(area.bytes, start + 1:at))
    append!(composed, codeunits(composing))
    append!(composed, view(area.bytes, at + 1:stop))
    _wrap_rows!(area.composed_rows, area, composed, 0, length(composed))
    area.composing_piece, area.composing_at = piece, at - start
    if area.wraps
        _set_row_count!(area, piece, length(area.composed_rows))
    else
        area.composed_width = layout_text(Returns(nothing), _wrapping_font(area),
                                          _text_between(composed, 0, length(composed)), area.size_key)
    end
    return
end

# The place in what `piece` shows of `offset`, a place in the text, counted
# from the start of the piece, and back. They differ after what is being
# composed, which is shown but is not in the text.
function _shown_offset(area::TextArea, piece::Int, offset::Int)
    local_offset = offset - _piece_start(area, piece)
    piece == area.composing_piece && local_offset > area.composing_at &&
        (local_offset += ncodeunits(area.composing))
    return local_offset
end
function _text_offset(area::TextArea, piece::Int, shown::Int)
    if piece == area.composing_piece && shown > area.composing_at
        shown = max(area.composing_at, shown - ncodeunits(area.composing))
    end
    return _piece_start(area, piece) + shown
end

# How many rows `piece` has, wrapped as it is shown; or, without wrapping,
# the line that starts at it, which has one.
_rows_from!(area::TextArea, piece::Int) = area.wraps ? length(_shown_piece!(area, piece)[4]) : 1

# Work out the rows in view, `area.shown`, for a view `view_rows` high, after
# bringing the scrolling within the text: the top of the text is never below
# the top of the view, and its end never above the bottom, unless it all fits.
# `area.top_row` may be anything before: scrolling is adding to it. What an
# input method is `composing` is shown with the text, if it is to be.
#
# A text area that scrolls past the ends of its text gives the room there may
# be: the top of the text as many as `top_room` rows below the top of the
# view, and its end `end_room` rows above the bottom.
function _lay_out_view!(area::TextArea, view_rows::Float64; composing::Bool, top_room::Float64 = 0.0,
                        end_room::Float64 = 0.0)
    _compose!(area, composing ? area.composing : "")
    shown = empty!(area.shown)
    count = length(area.starts)
    area.top_piece = clamp(area.top_piece, 1, count)
    isfinite(area.top_row) || (area.top_row = 0.0)
    if abs(area.top_row) > 256
        # Too far to go piece by piece, wrapping each: by the estimates.
        away, area.top_row = area.top_row, 0.0
        _scroll_to_row!(area, _rows_before(area, area.top_piece) + away)
    end
    # What has rows of its own is a piece, or, without wrapping, a line, as
    # the piece it starts at.
    wraps = area.wraps
    wraps || (area.top_piece = _line_first_piece(area, area.top_piece))
    for _ in 1:4
        # The one at the top is the one the top of the view is in.
        while true
            rows = _rows_from!(area, area.top_piece)
            next = wraps ? area.top_piece + 1 : _line_last_piece(area, area.top_piece) + 1
            if area.top_row >= rows && next <= count
                area.top_row -= rows
                area.top_piece = next
            elseif area.top_row < 0 && area.top_piece > 1
                area.top_piece = wraps ? area.top_piece - 1 : _line_first_piece(area, area.top_piece - 1)
                area.top_row += _rows_from!(area, area.top_piece)
            else
                # At an end of the text: the first piece, if it is negative.
                area.top_row = clamp(area.top_row, 0.0 - top_room, Float64(rows))
                break
            end
        end
        empty!(shown)
        y = -area.top_row
        piece = area.top_piece
        while y < view_rows && piece <= count
            if !wraps
                piece = y > -1 ? _show_line!(area, piece, y) : _line_last_piece(area, piece) + 1
                y += 1
                continue
            end
            _, start, stop, rows = _shown_piece!(area, piece)
            for (number, first) in enumerate(rows)
                if y > -1 && y < view_rows
                    to = number < length(rows) ? rows[number + 1] - 1 : stop - start
                    push!(shown, TextRow(piece, number, length(rows), first - 1, max(to, first - 1), y, 0.0))
                end
                y += 1
            end
            piece += 1
        end
        area.at_end = piece > count && y <= view_rows + 1.0e-6
        # More room left under the end of the text than there may be: scroll
        # back up to fill it, as far as the top of the text is above the view.
        spare = view_rows - y - end_room
        (piece > count && spare > 1.0e-6 && (area.top_piece > 1 || area.top_row > 0)) || break
        area.top_row -= spare
        top_room = 0.0
    end
    return
end

# Scroll just far enough that the row the caret is in is in a view
# `view_rows` high.
function _reveal_caret!(area::TextArea, view_rows::Float64)
    piece, row = _caret_row!(area)
    area.wraps || (piece = _line_first_piece(area, piece))      # the row is the line's
    above = row - 1.0                   # the rows of its piece above the caret's
    if piece < area.top_piece || (piece == area.top_piece && above < area.top_row)
        area.top_piece, area.top_row = piece, above
        return
    end
    # How far the top of the caret's row is below the top of the view, if
    # that is not too far to count. Lines are counted, however far.
    below = above - area.top_row
    if !area.wraps
        below += _rows_before(area, piece) - _rows_before(area, area.top_piece)
    elseif piece - area.top_piece <= view_rows + 1
        for between in area.top_piece:piece - 1
            below += length(_shown_piece!(area, between)[4])
        end
    else
        below = Inf
    end
    # Its bottom at the bottom of the view; a view lower than a row shows its top.
    below + 1 > view_rows && ((area.top_piece, area.top_row) = (piece, above - max(0.0, view_rows - 1)))
    return
end

# The row in view that the caret is in, as an index of `area.shown`, and the
# place in what its piece shows of the caret; 0 if that row is not in view.
function _caret_in_view(area::TextArea)
    piece = _piece_at(area, area.caret)
    place = area.caret - _piece_start(area, piece)
    ends_row = area.caret_ends_row
    if piece == area.composing_piece
        place = area.composing_at + ncodeunits(area.composing)    # after what is being composed
        ends_row = false
    elseif ends_row && place == 0 && piece > 1 && area.continues[piece]
        piece -= 1
        place = _piece_text_stop(area, piece) - _piece_start(area, piece)
    end
    for (index, row) in enumerate(area.shown)
        (row.piece == piece && row.from <= place <= row.to) || continue
        place == row.to && row.number < row.count && !ends_row && continue      # at the start of the next
        place == row.from && row.number > 1 && ends_row && continue             # at the end of the one before
        return index, place
    end
    return 0, place
end

# ---------------------------------------------------------------------------
# The caret.

# The offsets on either side of the cluster (see clusters.jl) that the byte
# after `offset`, which is in the text, is in: the last that the caret can be
# at that is not after `offset`, and the first that is.
#
# A piece is laid out by itself, so its clusters are found in it alone, in
# time in proportion to its length and not to its line's. A line break is one
# cluster. Until the text area is drawn there is no font to lay the text out
# in, and every character is one.
function _cluster_span(area::TextArea, offset::Int)
    bytes = area.bytes
    whole = _text_between(bytes, 0, length(bytes))
    offset = thisind(whole, offset + 1) - 1
    piece = _piece_at(area, offset)
    from, to = _piece_start(area, piece), _piece_text_stop(area, piece)
    offset >= to && return to, _piece_stop(area, piece)
    font = area.font
    font === nothing && return offset, nextind(whole, offset + 1) - 1
    text = _text_between(bytes, from, to)
    text_pens!(area.cluster_pens, area.joined, font, text, area.size_key)
    lower, upper = _cluster_span(area.joined, length(_text_between(bytes, from, offset)))
    return from + _bytes_of_characters(text, lower), from + _bytes_of_characters(text, upper)
end

# The nearest offset to `offset` that the caret can be at: in the text, and
# not inside a cluster, so not inside a character, between a letter and a
# mark on it, or between the two characters of a "\r\n".
function _caret_offset(area::TextArea, offset::Int)
    offset = clamp(offset, 0, length(area.bytes))
    return offset < length(area.bytes) ? first(_cluster_span(area, offset)) : offset
end

# The nearest offsets to `caret` and `anchor` that the caret can be at. They
# are most often the same, and then the piece is laid out once.
function _caret_offsets(area::TextArea, caret::Int, anchor::Int)
    near = _caret_offset(area, caret)
    return near, anchor == caret ? near : _caret_offset(area, anchor)
end

# The offsets one cluster before and after `offset`.
_offset_before(area::TextArea, offset::Int) = offset <= 0 ? 0 : first(_cluster_span(area, offset - 1))
_offset_after(area::TextArea, offset::Int) =
    offset >= length(area.bytes) ? length(area.bytes) : last(_cluster_span(area, offset))

# The offset one character before `offset`, which is what Backspace removes:
# the last mark on a letter, not the letter too. A "\r\n" is one.
function _character_before(area::TextArea, offset::Int)
    offset <= 0 && return 0
    bytes = area.bytes
    before = prevind(_text_between(bytes, 0, length(bytes)), offset + 1) - 1
    before > 0 && bytes[before + 1] == 0x0a && bytes[before] == 0x0d && (before -= 1)
    return before
end

# The start of the word at or before `offset`, and the end of the word at or
# after it, as `_word_start` and `_word_end` find them in a line of text.
function _word_start_offset(area::TextArea, offset::Int)
    text = _text_between(area.bytes, 0, length(area.bytes))
    index = offset + 1                  # of the character after the place
    while index > 1 && !_in_word(text[prevind(text, index)])
        index = prevind(text, index)
    end
    while index > 1 && _in_word(text[prevind(text, index)])
        index = prevind(text, index)
    end
    return index - 1
end
function _word_end_offset(area::TextArea, offset::Int)
    text = _text_between(area.bytes, 0, length(area.bytes))
    index, stop = offset + 1, ncodeunits(text)
    while index <= stop && !_in_word(text[index])
        index = nextind(text, index)
    end
    while index <= stop && _in_word(text[index])
        index = nextind(text, index)
    end
    return index - 1
end

# Where the caret goes from the row `row` of `piece`, `by` rows down, or up
# if negative, staying as near to `x` pixels from the start of its row as it
# can: the offset, and whether it is at the end of a row that is wrapped.
# Past the first row it goes to the start of the text, and past the last to
# its end.
function _offset_rows_away!(pens::Vector{Float64}, area::TextArea, piece::Int, row::Int, by::Int, x::Float64)
    count = length(area.starts)
    if !area.wraps
        # The rows are the lines.
        piece = _line_first_piece(area, piece)
        for _ in 1:abs(by)
            if by < 0
                piece > 1 || return 0, false
                piece = _line_first_piece(area, piece - 1)
            else
                piece = _line_last_piece(area, piece) + 1
                piece <= count || return area.length, false
            end
        end
        return _offset_in_line!(pens, area, piece, x), false
    end
    for _ in 1:abs(by)
        if by < 0
            if row > 1
                row -= 1
            elseif piece > 1
                piece -= 1
                row = length(_piece_rows!(area, piece))
            else
                return 0, false
            end
        elseif row < length(_piece_rows!(area, piece))
            row += 1
        elseif piece < count
            piece += 1
            row = 1
        else
            return area.length, false
        end
    end
    from, to = _row_span!(area, piece, row)
    offset = _offset_in_row!(pens, area, from, to, x)
    return offset, offset == to && to > from && _row_is_wrapped!(area, piece, row)
end

# ---------------------------------------------------------------------------
# Editing.

# The undo history holds no more than this many bytes, unless its last step
# alone does, and no more than this many steps.
const UNDO_BYTES_KEPT = 64 * 1024 * 1024
const UNDO_STEPS_KEPT = 10_000

function _forget_history!(area::TextArea)
    empty!(area.undo)
    empty!(area.redo)
    area.history_bytes = 0
    area.joins_typing = false
    return
end

_history_bytes(edit::TextEdit) = length(edit.removed) + length(edit.inserted)

# Replace the bytes of the text from offset `from` to offset `to` with
# `inserted`, and bring the pieces up to date. Returns what was removed.
function _replace_bytes!(area::TextArea, from::Int, to::Int, inserted::AbstractVector{UInt8})
    removed = splice!(area.bytes, from + 1:to, inserted)
    _pieces_replaced!(area, from, length(removed), length(inserted))
    return removed
end

# What the user does to the text: replace it from offset `from` to offset
# `to` with `inserted`, leaving the caret after that unless it is given
# another place, and note it in the undo history, as a step of its own
# unless it is of a `kind` that joins the step before (see `TextEdit`).
# Returns whether anything changed.
function _edit!(area::TextArea, from::Int, to::Int, inserted::AbstractVector{UInt8}; kind::Symbol = :other,
                caret::Int = from + length(inserted), anchor::Int = caret)
    from == to && isempty(inserted) && return false
    caret_before, anchor_before = area.caret, area.anchor
    removed = _replace_bytes!(area, from, to, inserted)
    area.caret, area.anchor = _caret_offsets(area, caret, anchor)
    area.caret_ends_row = false
    area.goal_x = NaN
    area.reveal_caret = area.changed = true
    for edit in area.redo
        area.history_bytes -= _history_bytes(edit)
    end
    empty!(area.redo)
    undo = area.undo
    last = isempty(undo) ? nothing : undo[end]
    area.history_bytes += length(removed) + length(inserted)
    if last !== nothing && area.joins_typing && kind !== :other && last.kind === kind &&
       _joins(last, kind, from, to, inserted)
        if kind === :typing
            append!(last.inserted, inserted)
        elseif kind === :backspace
            prepend!(last.removed, removed)
        else
            append!(last.removed, removed)
        end
        undo[end] = TextEdit(min(last.at, from), last.removed, last.inserted, last.caret_before,
                             last.anchor_before, area.caret, area.anchor, kind)
    else
        push!(undo, TextEdit(from, removed, collect(UInt8, inserted), caret_before, anchor_before,
                             area.caret, area.anchor, kind))
    end
    area.joins_typing = kind !== :other
    while length(undo) > 1 && (area.history_bytes > UNDO_BYTES_KEPT || length(undo) > UNDO_STEPS_KEPT)
        area.history_bytes -= _history_bytes(popfirst!(undo))
    end
    return true
end

# Whether an edit of `kind` that replaces the text from `from` to `to` with
# `inserted` joins `last`, the step before, which is of the same kind: it is
# next to it, and typing does not start a new word, so that a word is undone
# with the spaces after it, and no more.
function _joins(last::TextEdit, kind::Symbol, from::Int, to::Int, inserted::AbstractVector{UInt8})
    if kind === :typing
        (from == to && from == last.at + length(last.inserted) && !isempty(last.inserted)) || return false
        any(byte -> 0x0a <= byte <= 0x0d, inserted) && return false
        was_space = last.inserted[end] == 0x20 || last.inserted[end] == 0x09
        return !was_space || inserted[1] == 0x20 || inserted[1] == 0x09
    elseif kind === :backspace
        return isempty(inserted) && to == last.at
    else
        return isempty(inserted) && from == last.at
    end
end

# Undo the last step of the history, or do the last undone step again.
# Returns whether the text changed. If the text is not what the step left,
# which it is not if the application changed it meanwhile, the history no
# longer applies, and is forgotten.
function _undo!(area::TextArea)
    isempty(area.undo) && return false
    edit = pop!(area.undo)
    if !_has_bytes_at(area.bytes, edit.at, edit.inserted)
        _forget_history!(area)
        return false
    end
    _replace_bytes!(area, edit.at, edit.at + length(edit.inserted), edit.removed)
    push!(area.redo, edit)
    _after_history_step!(area, edit.caret_before, edit.anchor_before)
    return true
end
function _redo!(area::TextArea)
    isempty(area.redo) && return false
    edit = pop!(area.redo)
    if !_has_bytes_at(area.bytes, edit.at, edit.removed)
        _forget_history!(area)
        return false
    end
    _replace_bytes!(area, edit.at, edit.at + length(edit.removed), edit.inserted)
    push!(area.undo, edit)
    _after_history_step!(area, edit.caret_after, edit.anchor_after)
    return true
end

function _after_history_step!(area::TextArea, caret::Int, anchor::Int)
    area.caret, area.anchor = _caret_offsets(area, caret, anchor)
    area.caret_ends_row = area.joins_typing = false
    area.goal_x = NaN
    area.reveal_caret = area.changed = true
    return
end

_has_bytes_at(bytes::Vector{UInt8}, at::Int, expected::Vector{UInt8}) =
    0 <= at && at + length(expected) <= length(bytes) && view(bytes, at + 1:at + length(expected)) == expected

# ---------------------------------------------------------------------------
# The text, changed by the application.

"""
    set_text!(area::TextArea, text) -> area

Make `text` the text of `area`: a `String`, or UTF-8 in a `Vector{UInt8}`,
which is then the text itself, not a copy of it. The caret and the scrolling
stay as near to where they were as the new text allows, and the undo history,
which was of the old text, is forgotten.

To a [`text_area!`](@ref) this is not the user's doing: it is not an edit
that its result tells of. [`use_text_area!`](@ref) is for that.
"""
function set_text!(area::TextArea, text::Union{String,Vector{UInt8}})
    area.bytes = text isa String ? Vector{UInt8}(text) : text
    _find_all_pieces!(area)
    _forget_history!(area)
    area.caret, area.anchor = _caret_offsets(area, area.caret, area.anchor)
    area.goal_x, area.composing = NaN, ""
    area.widest_seen = 0.0
    return area
end

"""
    append_text!(area::TextArea, text) -> area

Add `text`, a `String` or UTF-8 bytes, at the end of the text of `area`, as
to a log. Only what is added is gone through, not the text that was there.
If the end of the text was in view when it was last drawn, it stays in view:
the newest of a log goes on being shown, until the user scrolls away from it.
The caret, the selection and the undo history are left as they are.
"""
function append_text!(area::TextArea, text::Union{String,AbstractVector{UInt8}})
    added = text isa String ? codeunits(text) : text
    isempty(added) && return area
    # A text whose bytes were changed from outside is gone through again.
    length(area.bytes) == area.length || _find_all_pieces!(area)
    old = area.length
    append!(area.bytes, added)
    _pieces_replaced!(area, old, 0, length(added))
    area.at_end && (area.follows_end = true)        # when it is next drawn, and its height is known
    return area
end
