# Positioning glyphs with OpenType's 'GPOS' table: kerning, and attaching
# marks to letters and to other marks. It is read when a `Font` is made, into
# `PositioningLookup`s of plain arrays, and applied by `layout_text`.
#
# The lookups are those of the 'kern', 'mark' and 'mkmk' features, chosen by
# script as HarfBuzz chooses them, and applied in the order of the lookup
# list, with their flags. Of them, pair adjustment (lookup type 2) is read as
# far as the first glyph's advance goes, and mark-to-base (4) and mark-to-mark
# (6) attachment as their anchors' x and y. Mark-to-ligature (5) and the
# contextual lookups are not read.

# The class of marks in the 'GDEF' table's glyph classes.
const MARK_CLASS = 3

# A base glyph's anchor for a class of marks it has none for.
const NO_ANCHOR = (typemin(Int16), typemin(Int16))

const NO_MARKS = RecentMarks(0, (0, 0, 0, 0), (0, 0, 0, 0), (0, 0, 0, 0))

# Scripts, as far as choosing lookups goes: the indices of
# `FontFace.script_lookups`, and the OpenType tags of the scripts.
const SCRIPT_DEFAULT = 1
const SCRIPT_LATIN = 2
const SCRIPT_GREEK = 3
const SCRIPT_CYRILLIC = 4
const SCRIPT_TAGS = ("DFLT", "latn", "grek", "cyrl")

# The script of `character`, or 0 if it has none of its own and takes that of
# the text before it. Only letters have one: Latin, Greek and Cyrillic ones
# theirs, and all others the default.
_script(character::Char) = _script(character, isletter(character))
function _script(character::Char, letter::Bool)         # `letter`: whether it is a letter
    letter || return 0
    code = UInt32(character)
    (code < 0x370 || 0x1d00 <= code <= 0x1eff || 0x2c60 <= code <= 0x2c7f || 0xa720 <= code <= 0xa7ff ||
     0xab30 <= code <= 0xab6f || 0xff21 <= code <= 0xff5a) && return SCRIPT_LATIN
    (code <= 0x3ff || 0x1f00 <= code <= 0x1fff) && return SCRIPT_GREEK
    (0x400 <= code <= 0x52f || 0x1c80 <= code <= 0x1c8f || 0xa640 <= code <= 0xa69f) && return SCRIPT_CYRILLIC
    return SCRIPT_DEFAULT
end

# ---------------------------------------------------------------------------
# Applying the lookups.

# The coverage index of `glyph`, or -1 if it is not covered.
function _coverage_index(coverage::Coverage, glyph::UInt32)
    i = searchsortedlast(coverage.starts, glyph)
    (i == 0 || glyph > coverage.stops[i]) && return -1
    return Int(coverage.indices[i]) + Int(glyph - coverage.starts[i])
end

function _glyph_class(classes::ClassDef, glyph::UInt32)
    i = searchsortedlast(classes.starts, glyph)
    (i == 0 || glyph > classes.stops[i]) && return 0
    return Int(classes.classes[i])
end

# The same, from classes by glyph, as `FontFace` keeps those of 'GDEF'.
_glyph_class(classes::Vector{<:Unsigned}, glyph::UInt32) = glyph < length(classes) ? Int(classes[glyph + 1]) : 0

_is_mark(face::FontFace, glyph::UInt32) = _glyph_class(face.glyph_classes, glyph) == MARK_CLASS

# The lookup flags that make a lookup pass over glyphs: those that
# `_passes_over` reads.
const PASSING_FLAGS = 0xff1e

# Whether `lookup` passes over `glyph` as if it were not there, by the
# glyph's classes in 'GDEF' and the lookup's flags.
_passes_over(face::FontFace, lookup::PositioningLookup, glyph::UInt32) =
    _passes_over(face.glyph_classes, face.mark_classes, face.mark_sets, lookup, glyph)
function _passes_over(glyph_classes::Vector{UInt8}, mark_classes::Vector{UInt8}, mark_sets::Vector{Coverage},
                      lookup::PositioningLookup, glyph::UInt32)
    flags = lookup.flags
    class = _glyph_class(glyph_classes, glyph)
    class == 1 && return flags & 0x0002 != 0           # IgnoreBaseGlyphs
    class == 2 && return flags & 0x0004 != 0           # IgnoreLigatures
    class == MARK_CLASS || return false
    flags & 0x0008 != 0 && return true                 # IgnoreMarks
    if flags & 0x0010 != 0                             # UseMarkFilteringSet: only the marks in it
        set = Int(lookup.mark_set)
        return !(0 <= set < length(mark_sets) && _coverage_index(mark_sets[set + 1], glyph) >= 0)
    end
    type = Int(flags >> 8)                             # MarkAttachmentType: only the marks of that class
    return type != 0 && _glyph_class(mark_classes, glyph) != type
end

# For each script, the lookups of `script_lookups` that can place each mark,
# in order: the mark attachment lookups that do not pass over it and that
# have it among the marks of a subtable. The others do nothing to it, so
# `_attach_mark` goes through these alone. Scripts that use the same lookups
# share what is found.
function _mark_lookups(glyph_classes::Vector{UInt8}, mark_classes::Vector{UInt8}, mark_sets::Vector{Coverage},
                       lookups::Vector{PositioningLookup}, script_lookups::Vector{Vector{Int32}})
    found = Dict{UInt32,Vector{Int32}}[]
    for (n, indices) in enumerate(script_lookups)
        same = findfirst(==(indices), view(script_lookups, 1:n - 1))
        if same !== nothing
            push!(found, found[same])
            continue
        end
        by_mark = Dict{UInt32,Vector{Int32}}()
        for i in indices
            lookup = lookups[i]
            lookup.type in (4, 5, 6) || continue
            for subtable in lookup.marks, (first, last) in zip(subtable.marks.starts, subtable.marks.stops)
                for mark in UInt32(first):UInt32(last)
                    _passes_over(glyph_classes, mark_classes, mark_sets, lookup, mark) && continue
                    list = get!(() -> Int32[], by_mark, mark)
                    (isempty(list) || list[end] != i) && push!(list, i)
                end
            end
        end
        push!(found, by_mark)
    end
    return found
end

# The glyph that `lookup` sees before the one being placed, which follows the
# letter `letter` and the marks `recent`: `i` for mark `i` of `recent`, 0 for
# the letter, or -1 for none.
function _glyph_before(face::FontFace, lookup::PositioningLookup, letter::UInt32, recent::RecentMarks)
    for i in recent.count:-1:1
        _passes_over(face, lookup, recent.glyphs[i]) || return i
    end
    return _passes_over(face, lookup, letter) ? -1 : 0
end

# The adjustment of the first subtable of `lookup` that has the pair, in
# design units.
function _pair_value(lookup::PositioningLookup, first::UInt32, second::UInt32)
    for subtable in lookup.pairs
        if subtable.format == 1
            value = get(subtable.pairs, _kern_key(first, second), nothing)
            value === nothing && continue
            return Int(value)
        end
        firsts, seconds = subtable.first_classes, subtable.second_classes
        first < length(firsts) || continue
        first_class = Int(firsts[first + 1]) - 1
        first_class < 0 && continue                     # not covered
        class = second < length(seconds) ? Int(seconds[second + 1]) : 0
        count = Int(subtable.second_class_count)
        index = first_class * count + class + 1
        (class < count && index <= length(subtable.by_class)) || continue
        return Int(subtable.by_class[index])
    end
    return 0
end

# How far to move the pen before `glyph`, which follows the letter `letter`
# and the marks `recent` in text of `script`, in design units: the
# adjustments of the script's pair lookups that see the letter right before
# the glyph. A pair whose first glyph is a mark moves nothing, as marks take
# no room. A script without kerning in 'GPOS' uses the 'kern' table, whose
# pairs marks break.
@inline function _kerning(face::FontFace, script::Int, letter::UInt32, recent::RecentMarks, glyph::UInt32)
    if !face.gpos_kerning[script]
        recent.count == 0 || return 0
        return Int(get(face.kerning, _kern_key(letter, glyph), Int32(0)))
    end
    total = 0
    for i in face.kern_lookups[script]
        lookup = face.lookups[i]
        if lookup.flags & PASSING_FLAGS == 0
            # It passes over no glyph, as most do: it sees the letter right
            # before the glyph unless a mark is between them.
            recent.count == 0 || continue
        elseif _passes_over(face, lookup, glyph) || _glyph_before(face, lookup, letter, recent) != 0
            continue
        end
        total += _pair_value(lookup, letter, glyph)
    end
    return total
end

# Whether `face` has any kerning for text of `script`. Many faces have none,
# those whose characters are all one width among them, and `layout_text`
# then asks for none.
_has_kerning(face::FontFace, script::Int) = face.gpos_kerning[script] || !isempty(face.kerning)

# Where the first subtable among `subtables` that attaches `mark` to `base`
# puts it: whether one does, and the offset of the mark's origin from the
# base's, in design units.
function _attachment(subtables::Vector{MarkAttachments}, base::UInt32, mark::UInt32)
    for subtable in subtables
        m = _coverage_index(subtable.marks, mark)
        (0 <= m < length(subtable.mark_classes)) || continue
        b = _coverage_index(subtable.bases, base)
        class = Int(subtable.mark_classes[m + 1])
        index = b * Int(subtable.class_count) + class + 1
        (b >= 0 && class < subtable.class_count && index <= length(subtable.base_anchors)) || continue
        anchor = subtable.base_anchors[index]
        anchor == NO_ANCHOR && continue
        mark_anchor = subtable.mark_anchors[m + 1]
        return true, Int(anchor[1]) - Int(mark_anchor[1]), Int(anchor[2]) - Int(mark_anchor[2])
    end
    return false, 0, 0
end

# Where `mark` goes when it follows the letter `letter` and the marks
# `recent` in text of `script`: whether one of the script's mark lookups
# attaches it, and its offset from the letter's origin, in design units. Each
# lookup that attaches it puts it somewhere new, so the last one decides.
# Mark-to-base and mark-to-ligature lookups attach it to the letter, passing
# over the marks between them; mark-to-mark lookups to the mark that they see
# right before it.
function _attach_mark(face::FontFace, script::Int, letter::UInt32, recent::RecentMarks, mark::UInt32)
    found, x, y = false, 0, 0
    placing = get(face.mark_lookups[script], mark, nothing)     # the lookups that can place it
    placing === nothing && return found, x, y
    for i in placing
        lookup = face.lookups[i]
        if lookup.type != 6
            attached, dx, dy = _attachment(lookup.marks, letter, mark)
            attached && ((found, x, y) = (true, dx, dy))
        else
            k = _glyph_before(face, lookup, letter, recent)
            k > 0 || continue
            attached, dx, dy = _attachment(lookup.marks, recent.glyphs[k], mark)
            attached && ((found, x, y) = (true, Int(recent.xs[k]) + dx, Int(recent.ys[k]) + dy))
        end
    end
    return found, x, y
end

function _push_mark(recent::RecentMarks, glyph::UInt32, x::Integer, y::Integer)
    if recent.count == 4                # forget the oldest
        glyphs, xs, ys = recent.glyphs, recent.xs, recent.ys
        recent = RecentMarks(3, (glyphs[2], glyphs[3], glyphs[4], UInt32(0)),
                             (xs[2], xs[3], xs[4], Int32(0)), (ys[2], ys[3], ys[4], Int32(0)))
    end
    n = recent.count + 1
    return RecentMarks(n, Base.setindex(recent.glyphs, glyph, n), Base.setindex(recent.xs, Int32(x), n),
                       Base.setindex(recent.ys, Int32(y), n))
end

# ---------------------------------------------------------------------------
# Reading.

function _read_coverage(t::SfntTable, at::Int)
    format = _u16(t, at)
    ranges = Tuple{UInt16,UInt16,Int32}[]
    if format == 1
        for i in 0:Int(_u16(t, at + 2)) - 1
            glyph = _u16(t, at + 4 + 2i)
            push!(ranges, (glyph, glyph, Int32(i)))
        end
    elseif format == 2
        for i in 0:Int(_u16(t, at + 2)) - 1
            record = at + 4 + 6i
            first, last = _u16(t, record), _u16(t, record + 2)
            first <= last && push!(ranges, (first, last, Int32(_u16(t, record + 4))))
        end
    else
        _bad_font("its '$(t.tag)' table has a coverage table of unknown format $format")
    end
    sort!(ranges)                       # a well-formed file has them in order already
    coverage = Coverage(UInt16[], UInt16[], Int32[])
    for (first, last, index) in ranges
        if !isempty(coverage.stops) && Int(coverage.stops[end]) + 1 == first &&
           coverage.indices[end] + (first - coverage.starts[end]) == index
            coverage.stops[end] = last
        else
            push!(coverage.starts, first); push!(coverage.stops, last); push!(coverage.indices, index)
        end
    end
    return coverage
end

function _read_classes(t::SfntTable, at::Int)
    format = _u16(t, at)
    ranges = Tuple{UInt16,UInt16,UInt16}[]
    if format == 1
        start = Int(_u16(t, at + 2))
        for i in 0:Int(_u16(t, at + 4)) - 1
            glyph = start + i
            glyph <= 0xffff || break
            push!(ranges, (glyph, glyph, _u16(t, at + 6 + 2i)))
        end
    elseif format == 2
        for i in 0:Int(_u16(t, at + 2)) - 1
            record = at + 4 + 6i
            first, last = _u16(t, record), _u16(t, record + 2)
            first <= last && push!(ranges, (first, last, _u16(t, record + 4)))
        end
    else
        _bad_font("its '$(t.tag)' table has a class definition of unknown format $format")
    end
    sort!(ranges)
    classes = ClassDef(UInt16[], UInt16[], UInt16[])
    for (first, last, class) in ranges
        class == 0 && continue          # the class of every glyph in no range
        if !isempty(classes.stops) && Int(classes.stops[end]) + 1 == first && classes.classes[end] == class
            classes.stops[end] = last
        else
            push!(classes.starts, first); push!(classes.stops, last); push!(classes.classes, class)
        end
    end
    return classes
end

# An anchor: a point in design units. Formats 2 and 3 add a contour point and
# device tables, for hinting, which are not used.
_read_anchor(t::SfntTable, at::Int) = (_i16(t, at + 2), _i16(t, at + 4))

# Where the x advance is in a value record of `format`, or -1 if it has none.
function _x_advance_at(format::UInt16)
    format & 0x0004 == 0 && return -1
    return 2 * count_ones(format & 0x0003)
end

function _read_pair_adjustments(t::SfntTable, at::Int, glyph_count::Int)
    format = _u16(t, at)
    format in (1, 2) || return nothing
    coverage = _read_coverage(t, at + Int(_u16(t, at + 2)))
    format1, format2 = _u16(t, at + 4), _u16(t, at + 6)
    advance = _x_advance_at(format1)
    record_size = 2 * count_ones(format1) + 2 * count_ones(format2)
    if format == 1
        pairs = Dict{UInt32,Int16}()
        set_count = Int(_u16(t, at + 8))
        # Pair set `i` is that of the first glyph whose coverage index is `i`.
        for (first, last, start) in zip(coverage.starts, coverage.stops, coverage.indices), glyph in first:last
            i = Int(start) + (glyph - first)
            i < set_count || continue
            set = at + Int(_u16(t, at + 10 + 2i))
            for p in 0:Int(_u16(t, set)) - 1
                record = set + 2 + p * (2 + record_size)
                key = _kern_key(UInt32(glyph), UInt32(_u16(t, record)))
                # A pair with no adjustment still counts: it stops the search.
                haskey(pairs, key) || (pairs[key] = advance < 0 ? Int16(0) : _i16(t, record + 2 + advance))
            end
        end
        return PairAdjustments(1, pairs, UInt16[], UInt16[], 0, Int16[])
    end
    first_count, second_count = Int(_u16(t, at + 12)), Int(_u16(t, at + 14))
    # The first glyph's class is that of the class definition, for the
    # glyphs that are covered.
    classes = _read_classes(t, at + Int(_u16(t, at + 8)))
    first_classes = zeros(UInt16, glyph_count)
    for (first, last, start) in zip(coverage.starts, coverage.stops, coverage.indices), glyph in first:last
        glyph < glyph_count || break
        class = _glyph_class(classes, UInt32(glyph))
        class < first_count && (first_classes[glyph + 1] = class + 1)
    end
    second_classes = _classes_by_glyph(_read_classes(t, at + Int(_u16(t, at + 10))), glyph_count)
    by_class = zeros(Int16, first_count * second_count)
    if advance >= 0
        for i in eachindex(by_class)
            by_class[i] = _i16(t, at + 16 + (i - 1) * record_size + advance)
        end
    end
    return PairAdjustments(2, Dict{UInt32,Int16}(), first_classes, second_classes, second_count, by_class)
end

# Mark-to-base and mark-to-mark attachment have the same layout, and
# mark-to-ligature (`ligatures`) one with an array of anchors for each
# component of each ligature, of which the last component's are read.
function _read_mark_attachments(t::SfntTable, at::Int; ligatures::Bool = false)
    _u16(t, at) == 1 || return nothing
    marks = _read_coverage(t, at + Int(_u16(t, at + 2)))
    bases = _read_coverage(t, at + Int(_u16(t, at + 4)))
    class_count = Int(_u16(t, at + 6))
    mark_array, base_array = at + Int(_u16(t, at + 8)), at + Int(_u16(t, at + 10))
    mark_count = Int(_u16(t, mark_array))
    mark_classes = [_u16(t, mark_array + 2 + 4i) for i in 0:mark_count - 1]
    mark_anchors = [_read_anchor(t, mark_array + Int(_u16(t, mark_array + 4 + 4i))) for i in 0:mark_count - 1]
    base_count = Int(_u16(t, base_array))
    base_anchors = fill(NO_ANCHOR, base_count * class_count)
    for b in 0:base_count - 1
        # Where this base's anchors are, and what their offsets are from.
        if ligatures
            attach = base_array + Int(_u16(t, base_array + 2 + 2b))
            components = Int(_u16(t, attach))
            components == 0 && continue
            records, from = attach + 2 + 2 * class_count * (components - 1), attach
        else
            records, from = base_array + 2 + 2 * class_count * b, base_array
        end
        for class in 0:class_count - 1
            offset = Int(_u16(t, records + 2class))
            offset == 0 || (base_anchors[b * class_count + class + 1] = _read_anchor(t, from + offset))
        end
    end
    return MarkAttachments(marks, mark_classes, mark_anchors, bases, class_count, base_anchors)
end

_read_ligature_attachments(t::SfntTable, at::Int) = _read_mark_attachments(t, at; ligatures = true)

# The subtables at `subtables` that `read` can read; it returns `nothing` for
# those of a format it does not know.
function _read_subtables(read::F, ::Type{T}, t::SfntTable, subtables::Vector{Int}) where {F,T}
    out = T[]
    for at in subtables
        subtable = read(t, at)
        subtable === nothing || push!(out, subtable)
    end
    return out
end

# Lookup `index` of the lookup list at `lookup_list`, or `nothing` if it is
# not of a type that is read.
function _read_lookup(t::SfntTable, lookup_list::Int, index::Int, glyph_count::Int)
    index < Int(_u16(t, lookup_list)) || return nothing
    at = lookup_list + Int(_u16(t, lookup_list + 2 + 2index))
    type, flags, count = Int(_u16(t, at)), _u16(t, at + 2), Int(_u16(t, at + 4))
    subtables = [at + Int(_u16(t, at + 6 + 2k)) for k in 0:count - 1]
    mark_set = flags & 0x0010 == 0 ? -1 : Int(_u16(t, at + 6 + 2count))
    if type == 9                        # an extension: subtables of another type, further away
        isempty(subtables) && return nothing
        type = Int(_u16(t, subtables[1] + 2))
        subtables = [s + Int(_u32(t, s + 4)) for s in subtables]
    end
    if type == 2
        pairs = _read_subtables((t, at) -> _read_pair_adjustments(t, at, glyph_count), PairAdjustments, t, subtables)
        return PositioningLookup(type, flags, mark_set, pairs, MarkAttachments[])
    elseif type == 4 || type == 6
        marks = _read_subtables(_read_mark_attachments, MarkAttachments, t, subtables)
        return PositioningLookup(type, flags, mark_set, PairAdjustments[], marks)
    elseif type == 5
        marks = _read_subtables(_read_ligature_attachments, MarkAttachments, t, subtables)
        return PositioningLookup(type, flags, mark_set, PairAdjustments[], marks)
    end
    return nothing
end

# `classes` by glyph, for the first `glyph_count` glyphs, as `UInt16`s or
# `UInt8`s. Classes past 255 do not fit the latter, and become 0; they are of
# no use to lookup flags anyway, which have 8 bits for them.
function _classes_by_glyph(classes::ClassDef, glyph_count::Int, ::Type{T} = UInt16) where {T}
    by_glyph = zeros(T, glyph_count)
    for (first, last, class) in zip(classes.starts, classes.stops, classes.classes)
        class <= typemax(T) || continue
        for glyph in Int(first):min(Int(last), glyph_count - 1)
            by_glyph[glyph + 1] = class
        end
    end
    return by_glyph
end

# The language system for script `tag` among the `systems` that
# `_read_positioning` gathers, as HarfBuzz chooses: the script's own, else the
# default one, else Latin, which some fonts use for everything; 0 for none.
function _language_system(systems::Dict{String,Int}, tag::String)
    for t in (tag, "DFLT", "dflt", "latn")
        haskey(systems, t) && return systems[t]
    end
    return 0
end

# What `FontFace` keeps of the 'GDEF' and 'GPOS' tables: for each script
# whether 'GPOS' has its kerning, the glyph classes, mark classes and mark
# sets, the lookups, and which of them each script uses. A face whose 'GDEF' or
# 'GPOS' is damaged is read as if it had neither.
function _read_positioning(tables::Dict{String,SfntTable}, glyph_count::Int)
    nothing_read = (fill(false, length(SCRIPT_TAGS)), UInt8[], UInt8[], Coverage[], PositioningLookup[],
                    [Int32[] for _ in SCRIPT_TAGS])
    try
        glyph_classes, mark_classes, mark_sets = UInt8[], UInt8[], Coverage[]
        gdef = get(tables, "GDEF", nothing)
        if gdef !== nothing && _u16(gdef, 0) == 1
            at = Int(_u16(gdef, 4))
            at == 0 || (glyph_classes = _classes_by_glyph(_read_classes(gdef, at), glyph_count, UInt8))
            at = Int(_u16(gdef, 10))
            at == 0 || (mark_classes = _classes_by_glyph(_read_classes(gdef, at), glyph_count, UInt8))
            if _u16(gdef, 2) >= 2 && (at = Int(_u16(gdef, 12))) != 0
                for i in 0:Int(_u16(gdef, at + 2)) - 1
                    push!(mark_sets, _read_coverage(gdef, at + Int(_u32(gdef, at + 4 + 4i))))
                end
            end
        end
        lookups, script_lookups = PositioningLookup[], [Int32[] for _ in SCRIPT_TAGS]
        # As HarfBuzz does, a script whose features in 'GPOS' have no kerning
        # uses the 'kern' table instead.
        gpos_kerning = fill(false, length(SCRIPT_TAGS))
        gpos = get(tables, "GPOS", nothing)
        (gpos === nothing || _u16(gpos, 0) != 1) &&
            return gpos_kerning, glyph_classes, mark_classes, mark_sets, lookups, script_lookups
        script_list, feature_list, lookup_list = Int(_u16(gpos, 4)), Int(_u16(gpos, 6)), Int(_u16(gpos, 8))
        feature_count = Int(_u16(gpos, feature_list))
        feature_tag(f) = _tag(gpos, feature_list + 2 + 6f)
        # Each script's default language system; 0 for a script without one.
        systems = Dict{String,Int}()
        for s in 0:Int(_u16(gpos, script_list)) - 1
            record = script_list + 2 + 6s
            script = script_list + Int(_u16(gpos, record + 4))
            default = Int(_u16(gpos, script))
            systems[_tag(gpos, record)] = default == 0 ? 0 : script + default
        end
        kept = Dict{Int,Int32}()        # lookup index in the file => index in `lookups`, or 0
        for (n, tag) in enumerate(SCRIPT_TAGS)
            system = _language_system(systems, tag)
            system == 0 && continue
            features = [Int(_u16(gpos, system + 6 + 2k)) for k in 0:Int(_u16(gpos, system + 4)) - 1]
            required = Int(_u16(gpos, system + 2))
            required == 0xffff || push!(features, required)
            indices = Int[]
            for f in features
                (f < feature_count && feature_tag(f) in ("kern", "mark", "mkmk")) || continue
                feature_tag(f) == "kern" && (gpos_kerning[n] = true)
                feature = feature_list + Int(_u16(gpos, feature_list + 6 + 6f))
                append!(indices, Int(_u16(gpos, feature + 4 + 2k)) for k in 0:Int(_u16(gpos, feature + 2)) - 1)
            end
            for index in unique!(sort!(indices))
                k = get!(kept, index) do
                    lookup = _read_lookup(gpos, lookup_list, index, glyph_count)
                    lookup === nothing && return Int32(0)
                    push!(lookups, lookup)
                    return Int32(length(lookups))
                end
                k == 0 || push!(script_lookups[n], k)
            end
        end
        return gpos_kerning, glyph_classes, mark_classes, mark_sets, lookups, script_lookups
    catch e
        e isa ArgumentError || rethrow()
        return nothing_read
    end
end
