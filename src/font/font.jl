# Fonts: plain Julia data, read from TrueType and OpenType files. A `Font` is
# a list of faces in the order they are tried for each character; layout and
# measuring work on it alone, and FreeType is used only to render glyphs (see
# render.jl).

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

# One face of a font file, and what layout needs from it, in the font's design
# units. A face is identified by `id`: faces with the same bytes and index have
# the same one, whichever `Font` they are in.
struct FontFace
    data::Vector{UInt8}         # the whole file, as FreeType reads it; the face's own, never changed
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
    advances::Vector{UInt16}    # by glyph; glyphs past the end have the last one
    kerning::Dict{UInt32,Int32} # by `_kern_key(left, right)`
end

Base.:(==)(a::FontFace, b::FontFace) = a.id == b.id
Base.hash(face::FontFace, h::UInt) = hash(face.id, hash(FontFace, h))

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
    return FontFace(data, Int32(index), _face_id(data, index), family, style, units_per_em,
                    ascender, descender, line_gap, glyph_count, charmap, advances, kerning)
end

"""
    Font(path; index = 0)
    Font(bytes::AbstractVector{UInt8}; index = 0)
    Font(fonts::Font...)

A font: one or more faces from TrueType or OpenType files, which is what
[`draw_text!`](@ref) and [`measure_text`](@ref) take, and what
`window.gui.font` holds.

The first two read one face from a file, or from the bytes of one, which are
copied. `index` chooses a face of a font collection (a `.ttc` file), counting
from 0.

The third combines fonts into one whose faces are theirs, in order. Each
character is drawn with the first face that has it, so later faces fill in
what earlier ones lack:

```julia
font = Font(Font("Inter.ttf"), Font("NotoSansCJK.ttc"; index = 2), default_font())
```

Spaces, punctuation, numbers, symbols and combining marks stay in the face of
the text around them if it has them, so that a space between two Chinese
words is the Chinese face's space. A character that no face has is drawn as
the first face's "missing glyph" box.

A font is plain data: it holds no resources, needs no closing, and can be
shared between windows and tasks. Making one reads and checks the whole file,
so make each font once and keep it, rather than making it every frame.

See also [`default_font`](@ref), [`font_metrics`](@ref).
"""
struct Font
    faces::Vector{FontFace}
    function Font(faces::Vector{FontFace})
        isempty(faces) && throw(ArgumentError("a font needs at least one face"))
        return new(faces)
    end
end

Font(bytes::AbstractVector{UInt8}; index::Integer = 0) = Font([FontFace(collect(UInt8, bytes), Int(index))])

# `read` gives a new array, which nothing else has, so the face can keep it.
Font(path::AbstractString; index::Integer = 0) = Font([FontFace(read(path), Int(index))])

Font(first::Font, rest::Font...) = Font(reduce(vcat, (font.faces for font in rest); init = copy(first.faces)))

Base.:(==)(a::Font, b::Font) = a.faces == b.faces
Base.hash(font::Font, h::UInt) = hash(font.faces, hash(Font, h))

function Base.show(io::IO, font::Font)
    print(io, "Font(")
    for (i, face) in enumerate(font.faces)
        i > 1 && print(io, ", ")
        print(io, isempty(face.family) ? "?" : face.family, isempty(face.style) ? "" : " ", face.style)
    end
    print(io, ")")
end

# The DejaVu release is an artifact (see Artifacts.toml), installed together
# with the package. The font is read here, while the package is precompiled,
# and stored with the compiled package: nothing looks for the artifact when a
# program runs, so a compiled program does not need it, and `juliac --trim`
# does not have to follow the artifact lookup.
const DEFAULT_FONT = Font(joinpath(artifact"DejaVu", "dejavu-fonts-ttf-2.37", "ttf", "DejaVuSans.ttf"))

"""
    default_font() -> Font

The bundled DejaVu Sans, a sans-serif face that also covers Greek, Cyrillic
and a wide range of mathematical symbols and arrows. This is the font a
window uses unless `open_window` is given another. It is always the same
`Font`.
"""
default_font() = DEFAULT_FONT

# Sizes are handled in 1/64 pixel, as FreeType takes them, so that nearly
# equal sizes share glyphs.
function _size_key(size::Real)
    (isfinite(size) && 1 <= size <= 2000) ||
        throw(ArgumentError("the font size must be between 1 and 2000 pixels, got $size"))
    return round(Int32, 64 * size)
end

# A distance of `value / unit` pixels as a whole number of them. It is
# rounded up, since letters that are a little too far apart read better than
# ones that touch, unless it is less than a tenth of a pixel over.
_whole_pixels(value::Integer, unit::Integer) = cld(value - unit ÷ 10, unit)

# A length in the face's design units, times `size_key`, is in units of
# 1/64 pixel per em; this is the unit that makes it pixels.
_pixel_unit(face::FontFace) = 64 * Int64(face.units_per_em)

"""
    font_metrics(font, size) -> FontMetrics

The vertical measurements of `font` at `size` pixels: `ascent`, `descent` and
`line_height`, in whole pixels. They are those of its first face.
"""
function font_metrics(font::Font, size::Real)
    key = Int64(_size_key(size))
    face = font.faces[1]
    unit = _pixel_unit(face)
    # Rounded outward, as FreeType does, so that the line holds the font.
    ascent = cld(face.ascender * key, unit)
    descent = cld(-face.descender * key, unit)
    height = div(2 * (face.ascender - face.descender + face.line_gap) * key + unit, 2 * unit)
    return FontMetrics(ascent, descent, max(height, ascent + descent))
end
