# The ligatures of OpenType's 'GSUB' table that make color glyphs: emoji that
# are sequences of characters, such as flags (two regional indicators),
# keycaps ('#' and U+20E3), skin tones, and people and families joined by
# zero-width joiners. They are read when a `Font` is made, and `layout_text`
# draws such a sequence as its ligature (see `_match_ligature`).
#
# Nothing else of 'GSUB' is read: not its other substitutions, and not the
# ligatures of plain glyphs, such as those of programming fonts, which text is
# drawn without, as there is no shaping. The ligatures are those of the
# features that are on by default, of every script, with their lookup flags
# not heeded, which emoji fonts do not use.

# The features whose ligatures are read.
const LIGATURE_FEATURES = ("ccmp", "liga", "rlig", "clig")

# The ligatures of `tables`' 'GSUB' whose glyph is drawn in color, by `color`
# (see `FontFace`), by first glyph, the longest of each first. A face whose
# 'GSUB' is damaged is read as if it had none.
function _read_ligatures(tables::Dict{String,SfntTable}, glyph_count::Int, color::Vector{Bool})
    ligatures = Dict{UInt32,Vector{Ligature}}()
    gsub = get(tables, "GSUB", nothing)
    (isempty(color) || gsub === nothing) && return ligatures
    try
        _u16(gsub, 0) == 1 || return ligatures
        feature_list, lookup_list = Int(_u16(gsub, 6)), Int(_u16(gsub, 8))
        indices = Int[]
        for f in 0:Int(_u16(gsub, feature_list)) - 1
            _tag(gsub, feature_list + 2 + 6f) in LIGATURE_FEATURES || continue
            feature = feature_list + Int(_u16(gsub, feature_list + 6 + 6f))
            append!(indices, Int(_u16(gsub, feature + 4 + 2k)) for k in 0:Int(_u16(gsub, feature + 2)) - 1)
        end
        lookup_count = Int(_u16(gsub, lookup_list))
        for index in unique!(sort!(indices))
            index < lookup_count || continue
            at = lookup_list + Int(_u16(gsub, lookup_list + 2 + 2index))
            type = Int(_u16(gsub, at))
            for k in 0:Int(_u16(gsub, at + 4)) - 1
                subtable, kind = at + Int(_u16(gsub, at + 6 + 2k)), type
                if type == 7                # an extension: a subtable of another type, further away
                    kind = Int(_u16(gsub, subtable + 2))
                    subtable += Int(_u32(gsub, subtable + 4))
                end
                kind == 4 && _u16(gsub, subtable) == 1 &&
                    _read_ligature_subtable!(ligatures, gsub, subtable, glyph_count, color)
            end
        end
    catch e
        e isa ArgumentError || rethrow()
        return Dict{UInt32,Vector{Ligature}}()
    end
    # A font has the longer ligatures of a glyph first, so that they are tried
    # first, but only within one subtable.
    foreach(list -> sort!(list; by = l -> -length(l.components)), values(ligatures))
    return ligatures
end

# Add the ligatures of the ligature substitution subtable at `at` (lookup
# type 4, format 1) whose glyphs are in color.
function _read_ligature_subtable!(ligatures::Dict{UInt32,Vector{Ligature}}, t::SfntTable, at::Int,
                                  glyph_count::Int, color::Vector{Bool})
    coverage = _read_coverage(t, at + Int(_u16(t, at + 2)))
    set_count = Int(_u16(t, at + 4))
    for (first, last, index) in zip(coverage.starts, coverage.stops, coverage.indices)
        for glyph in Int(first):Int(last)
            i = Int(index) + glyph - Int(first)
            i < set_count || continue
            set = at + Int(_u16(t, at + 6 + 2i))
            for l in 0:Int(_u16(t, set)) - 1
                ligature = set + Int(_u16(t, set + 2 + 2l))
                result, count = Int(_u16(t, ligature)), Int(_u16(t, ligature + 2))
                (count >= 2 && result < glyph_count && color[result + 1]) || continue
                components = [UInt32(_u16(t, ligature + 4 + 2c)) for c in 0:count - 2]
                push!(get!(Vector{Ligature}, ligatures, UInt32(glyph)), Ligature(components, UInt32(result)))
            end
        end
    end
    return
end
