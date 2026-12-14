# Every type of the fonts: they come first, so that the rest of the package,
# and the other files here, can use them in their own definitions.

# The text that the font functions lay out, one line of it at a time: a
# `String`, or a `StringView` of bytes that are UTF-8, such as part of a
# longer text, which is then laid out where it is, without a copy.
const StringOrView = Union{String,StringView}

"""
    FontMetrics

Vertical measurements of a font at one size, in whole pixels, as returned by
[`font_metrics`](@ref).

- `ascent`: from the top of a line of text down to the baseline.
- `descent`: from the baseline down to the bottom of the line.
- `line_height`: from one baseline to the next; never less than
  `ascent + descent`.
"""
struct FontMetrics
    ascent::Float64
    descent::Float64
    line_height::Float64
end

# One table of the file: `length` bytes from the zero-based `offset`. Reads
# are relative to the start of the table and checked against its length, so
# a damaged file gives an error rather than a read out of bounds.
struct SfntTable
    data::Vector{UInt8}
    offset::Int
    length::Int
    tag::String
end

# Which glyph each character has, as ranges of characters whose glyphs are
# consecutive. A character that is not in any range has no glyph (glyph 0).
struct CharMap
    starts::Vector{UInt32}      # the first character of each range, sorted
    stops::Vector{UInt32}       # the last character
    glyphs::Vector{UInt32}      # the glyph of the first character
end

# Collects characters in increasing order, joining them into ranges.
struct CharMapBuilder
    starts::Vector{UInt32}
    stops::Vector{UInt32}
    glyphs::Vector{UInt32}
    glyph_count::Int
end

# Glyphs that an OpenType lookup applies to (a "coverage" table), as ranges of
# glyph numbers. Each covered glyph has an index, which the lookup's other
# arrays are in; the index goes up by one from glyph to glyph in a range.
struct Coverage
    starts::Vector{UInt16}      # the first glyph of each range, sorted
    stops::Vector{UInt16}       # the last glyph
    indices::Vector{Int32}      # the index of the first glyph
end

# Glyphs sorted into classes (a "class definition" table), as ranges of glyph
# numbers that are all in one class. A glyph in no range is in class 0.
struct ClassDef
    starts::Vector{UInt16}      # the first glyph of each range, sorted
    stops::Vector{UInt16}       # the last glyph
    classes::Vector{UInt16}
end

# One subtable of pair adjustment ('GPOS' lookup type 2), as far as kerning
# goes: how far to move the pen after the first glyph of a pair, in design
# units. Format 1 lists pairs of glyphs; format 2 pairs of classes of them,
# which are kept by glyph, so that finding a pair's adjustment takes three
# reads of arrays.
struct PairAdjustments
    format::Int8
    pairs::Dict{UInt32,Int16}           # format 1: by `_kern_key(first, second)`
    first_classes::Vector{UInt16}       # format 2, by glyph: the class of a first glyph, plus 1;
                                        # 0 for a glyph that cannot be first
    second_classes::Vector{UInt16}      # format 2, by glyph: the class of a second glyph
    second_class_count::Int32
    by_class::Vector{Int16}             # format 2: by first class * second_class_count + second class
end

# One subtable of mark attachment ('GPOS' lookup types 4, 5 and 6): where
# marks go on the glyph they follow, as points ("anchors") in design units, one
# on the mark and one on the glyph, that are put on top of each other. For a
# ligature (type 5), the anchors are those of its last component, which is
# where marks after it go when no glyphs have been substituted.
struct MarkAttachments
    marks::Coverage
    mark_classes::Vector{UInt16}            # by coverage index of the mark
    mark_anchors::Vector{NTuple{2,Int16}}   # (x, y), by coverage index of the mark
    bases::Coverage                         # what marks attach to: letters (type 4), or marks (type 6)
    class_count::Int32
    base_anchors::Vector{NTuple{2,Int16}}   # by coverage index of the base * class_count + mark class;
                                            # `NO_ANCHOR` where the base has none for that class
end

# One lookup of the 'GPOS' table that `FontFace` keeps: its subtables, and
# which glyphs it passes over (see `_passes_over`).
struct PositioningLookup
    type::Int8                          # 2: pair adjustment; 4: mark to base; 5: mark to
                                        # ligature; 6: mark to mark
    flags::UInt16                       # the lookup flags
    mark_set::Int32                     # the mark glyph set it applies to, counting from 0; -1 for none
    pairs::Vector{PairAdjustments}      # type 2
    marks::Vector{MarkAttachments}      # types 4, 5 and 6
end

# The marks that `layout_text` has placed after the letter it placed last,
# the most recent last, so that kerning and marks after them can look back
# at them. Their positions are relative to the letter's origin, in design
# units. Only the last four are kept.
struct RecentMarks
    count::Int
    glyphs::NTuple{4,UInt32}
    xs::NTuple{4,Int32}
    ys::NTuple{4,Int32}
end

# A ligature of the 'GSUB' table: a glyph that is followed by `components`
# is drawn as `glyph` instead of them all (see gsub.jl).
struct Ligature
    components::Vector{UInt32}  # the glyphs after the first
    glyph::UInt32
end

# A layer of a color glyph of the 'COLR' table: a glyph whose outline is drawn
# in a color of the face's first palette in 'CPAL' (see `_color_layers`).
struct ColorLayer
    glyph::UInt32
    color::NTuple{4,UInt8}      # red, green, blue and alpha, sRGB, not premultiplied
end

# The color glyphs of 'COLR' version 1, each a graph of paints: glyphs whose
# outlines clip what is painted under them, solid colors, gradients,
# transforms and ways of compositing. The paints are read from the file as a
# glyph is rendered (see colr.jl); what is kept here is where they are.
struct ColorPaints
    colr::SfntTable             # the 'COLR' table, of no length for a face without these
    palette::Vector{NTuple{4,UInt8}}    # the first palette of 'CPAL', as `ColorLayer` has colors
    layers::Int                 # where its list of layers is in `colr`, or 0
    roots::Dict{UInt32,Int}     # by glyph: where the paint at the top of its graph is in `colr`,
                                # for every graph that can be drawn. Some are drawn only in
                                # others' (see `PAINT_COLR_GLYPH`); those in `color_glyphs` alone.
    clips::Dict{UInt32,NTuple{4,Int32}} # by glyph of `roots`: its clip box, (left, bottom, right,
                                        # top) in design units, outside of which nothing of it is
                                        # drawn
end

# What checking a paint of a graph of `ColorPaints`, and the paints under
# it, found (see `_check_paint!`).
struct PaintCheck
    cost::Int                   # how many paints drawing it takes; 0 if it cannot be drawn
    height::Int                 # how many paints there are from it to the deepest under it, both
                                # counted
    clips::Int                  # the most paints that clip what is under them there are on a
                                # path from it down: glyphs, glyphs of other graphs, composites
    composites::Int             # the most composites there are on a path from it down
end

# Checking the graphs of a face's 'COLR' version 1 (see `_check_paint!`).
# Positions are in `colr`.
struct PaintChecker
    colr::SfntTable
    palette_size::Int
    layers::Int                 # where the list of layers is
    layer_count::Int
    roots::Dict{UInt32,Int}     # by glyph: where its paint is, for all that have one
    glyph_count::Int
    checked::Dict{Int,PaintCheck}   # by paint: those checked
    too_deep::Dict{Int,Int}     # by paint: the least depth at which it was too deep to draw
    path::Set{Int}              # the paints from the top of the graph to the one being checked
    stack::Vector{Int}          # the paints under those of `path`, to be checked
    work_left::Base.RefValue{Int}   # how many more paints checking and finding boxes (see
                                    # `_bounds_box`) can go through, for all the face's glyphs
end

# The box of a glyph's bitmap that a graph of paints is drawn into, as
# `_glyph_box` gives it, at `size_key`.
struct PaintTarget
    size_key::Int64
    left::Int
    top::Int
    width::Int
    height::Int
end

# A color glyph of the 'CBDT' table: where its PNG image is in the font file,
# and its box in the pixels of its size (see bitmaps.jl).
struct BitmapGlyph
    png::Int                    # where the image starts in the file, counting from 0
    png_length::Int
    left::Int16                 # from the pen right to its left edge
    top::Int16                  # from the baseline up to its top edge
    width::Int16
    height::Int16
end

# The color bitmaps of a face of one size, from 'CBLC' and 'CBDT': made for
# `ppem_x` by `ppem_y` pixels to the em, and scaled to the size of the text.
struct BitmapStrike
    ppem_x::Int32
    ppem_y::Int32
    glyphs::Dict{UInt32,BitmapGlyph}    # by glyph; not those 'COLR' draws
end

# Where the outlines of a face's glyphs are in its file, found when the face
# is made, so that a glyph's outline can be read from the file when it is
# needed (see outlines.jl). Offsets are from the start of the file, counting
# from 0.
struct GlyphOutlines
    format::Int8                        # OUTLINES_NONE, OUTLINES_GLYF, OUTLINES_CFF or OUTLINES_CFF2
    data::Vector{UInt8}                 # the whole file
    glyph_count::Int
    glyf::Int                           # 'glyf': where the table is
    glyf_length::Int
    hmtx::Int                           # 'hmtx', for the left side bearings
    hmtx_length::Int
    metric_count::Int                   # how many glyphs have an advance width there
    locations::Vector{UInt32}           # 'loca': where each glyph starts in 'glyf', and where the last
                                        # one ends; fewer if the table is short
    charstrings::Vector{UInt32}         # CFF: where each glyph's charstring starts, and where the last
                                        # one ends
    global_subrs::Vector{UInt32}        # CFF: where each subroutine all glyphs share starts, and so on
    local_subrs::Vector{Vector{UInt32}} # CFF, by font dict: the subroutines of its glyphs
    font_dicts::Vector{UInt16}          # CFF, by glyph: its font dict, counting from 0; empty if
                                        # there is only one
    vsindex::Vector{UInt16}             # CFF2, by font dict: the variation data its glyphs use
    regions::Vector{Vector{Bool}}       # CFF2, by variation data, and then by region it varies
                                        # over: whether the region applies to the default instance
    stack_limit::Int                    # CFF: how many operands a charstring can have
    standard_glyphs::Vector{Int32}      # CFF, by character code of Adobe's standard encoding: its
                                        # glyph, or -1, for glyphs made of two others ("seac");
                                        # empty for CFF2, or a charset that is not read
end

# The operands of a charstring, as FreeType keeps them: in 16.16 fixed point,
# of which some are integers. Room for the most there can be is made once.
mutable struct CffStack
    values::Vector{Int32}               # the first `count` are the operands, from the bottom
    integers::Vector{Bool}              # whether each is an integer
    count::Int
end

# A glyph's outline, in design units, as FreeType has it: points in contours.
# It is also room for reading one (see `_load_outline!`), kept between glyphs.
struct Outline
    xs::Vector{Int32}
    ys::Vector{Int32}
    tags::Vector{UInt8}                 # by point: POINT_ON, POINT_CUBIC, or 0 for a control
                                        # point of a quadratic Bézier curve
    ends::Vector{Int32}                 # by contour: its last point
    components::Base.RefValue{Int}      # glyf: how many components of the glyph have been read
    stack::CffStack                     # CFF: a charstring's operands
    calls::Vector{Int}                  # CFF: where to return to from each subroutine called
    transient::Vector{Int32}            # CFF: the charstrings' "transient array"
end

# One face of a font file, and what layout needs from it, in the font's design
# units. A face is identified by `id`: faces with the same bytes and index have
# the same one, whichever `Font` they are in.
struct FontFace
    data::Vector{UInt8}         # the whole file; the face's own, never changed
    index::Int32                # the face's number in a collection; 0 otherwise
    id::UInt128                 # from a SHA-256 of `data` and `index`
    family::String
    style::String
    units_per_em::Int32
    ascender::Int32             # above the baseline
    descender::Int32            # below it, so usually negative, as in the file
    line_gap::Int32
    glyph_count::Int32
    charmap::CharMap
    low_glyphs::Vector{UInt32}  # the glyphs of the first characters of Unicode, by character, as
                                # `charmap` has them: most text is of these, and reading one is
                                # faster than finding it (see `_glyph_of`)
    advances::Vector{UInt16}    # by glyph; glyphs past the end have the last one
    outlines::GlyphOutlines     # where the glyphs' outlines are in `data`
    boxes::Vector{NTuple{4,Int32}}  # by glyph: (left, bottom, right, top) of the control box of
                                    # its outline (see `_outline_boxes`), all zeros for a glyph
                                    # with nothing to draw; bitmaps are rendered into this box,
                                    # scaled (see `_glyph_box`). A color glyph's is the box
                                    # around its layers' boxes, or its images', or its clip box
                                    # (see colr.jl), instead.
    color_glyphs::Vector{Bool}  # by glyph: whether it is drawn in color, from 'COLR' (see
                                # `color_layers` and `paints`) or 'CBDT' (see `bitmaps`); empty
                                # for a face with no color glyphs
    color_layers::Dict{UInt32,Vector{ColorLayer}}   # by glyph, from 'COLR' version 0: the layers
                                                    # of each color glyph that has them, bottom
                                                    # first
    paints::ColorPaints         # from 'COLR' version 1: the color glyphs that are graphs of paints,
                                # which are not in `color_layers`
    bitmaps::Vector{BitmapStrike}   # the color glyphs that are images, from 'CBDT', a size each
    ligatures::Dict{UInt32,Vector{Ligature}}    # by first glyph, from 'GSUB': those that make a
                                                # color glyph, in the order they are tried
    kerning::Dict{UInt32,Int32} # from the 'kern' table, by `_kern_key(left, right)`
    gpos_kerning::Vector{Bool}  # by script: whether 'GPOS' has its kerning, or else `kerning` does
    glyph_classes::Vector{UInt8}    # by glyph, from the 'GDEF' table: `MARK_CLASS` for marks
    mark_classes::Vector{UInt8}     # by glyph, from 'GDEF': marks' attachment classes, for the
                                    # lookup flags
    mark_sets::Vector{Coverage} # from 'GDEF': sets of marks, for the lookup flags
    lookups::Vector{PositioningLookup}      # the 'GPOS' lookups of kerning and marks
    script_lookups::Vector{Vector{Int32}}   # by `SCRIPT_DEFAULT` and the other scripts: the
                                            # indices in `lookups` of those it uses, in order
    kern_lookups::Vector{Vector{Int32}}     # by script: those of `script_lookups` that kern
    mark_lookups::Vector{Dict{UInt32,Vector{Int32}}}    # by script, and then by mark: those of
                                            # `script_lookups` that can place the mark, in order
                                            # (see `_mark_lookups`); a font can have a hundred
                                            # lookups for marks, of which a mark is in a few
end

# See the docstring in api.jl.
struct Font
    faces::Vector{FontFace}
    function Font(faces::Vector{FontFace})
        isempty(faces) && throw(ArgumentError("a font needs at least one face"))
        return new(faces)
    end
end

# See the docstring in api.jl.
Base.@kwdef struct LayoutOptions
    color::Bool = true
end

# See the docstring in api.jl.
struct GlyphBitmaps
    pixels::Vector{RGBA{N0f8}}
    offsets::Vector{Int}
    widths::Vector{Int32}       # zero for a glyph with nothing to draw, such as a space
    heights::Vector{Int32}
end
