# Fonts, loaded and rasterized with FreeType.

_check_ft(code, what::String) = code == 0 || error("FreeType: $what failed (error $code)")

"""
    FontMetrics

Vertical measurements of a font at one size, in pixels, as returned by
[`font_metrics`](@ref).

- `ascent`: from the top of a line of text down to the baseline.
- `descent`: from the baseline down to the bottom of the line.
- `line_height`: from one baseline to the next.
"""
struct FontMetrics
    ascent::Float32
    descent::Float32
    line_height::Float32
end

"""
    Font(path)
    Font(bytes::Vector{UInt8})

A font loaded from a TrueType or OpenType file, or from the contents of one.

A font is not thread-safe: use it from one task at a time. Its resources are
released when it is garbage collected, or at once by `close(font)`.

See also [`default_font`](@ref).
"""
mutable struct Font
    const data::Vector{UInt8}           # FreeType reads from this for as long as the face lives
    library::FT.FT_Library
    face::FT.FT_Face
    const has_kerning::Bool
    size::Int32                         # the size FreeType is currently set to, in 1/64 pixel; 0 if none
    const metrics::Dict{Int32,FontMetrics}

    function Font(data::Vector{UInt8})
        # A library of its own makes the font independent of every other font,
        # so two tasks can each use their own font at the same time.
        library = Ref{FT.FT_Library}(C_NULL)
        _check_ft(FT.FT_Init_FreeType(library), "FT_Init_FreeType")
        face = Ref{FT.FT_Face}(C_NULL)
        code = FT.FT_New_Memory_Face(library[], data, length(data), 0, face)
        if code != 0
            FT.FT_Done_FreeType(library[])
            error("could not load the font: FreeType error $code " *
                  "(is this a TrueType or OpenType font file?)")
        end
        has_kerning = unsafe_load(face[]).face_flags & FT.FT_FACE_FLAG_KERNING != 0
        font = new(data, library[], face[], has_kerning, 0, Dict{Int32,FontMetrics}())
        return finalizer(close, font)
    end
end

Font(path::AbstractString) = Font(read(path))

function Base.close(font::Font)
    if font.face != C_NULL
        FT.FT_Done_Face(font.face)
        FT.FT_Done_FreeType(font.library)
        font.face = C_NULL
        font.library = C_NULL
    end
    return nothing
end

Base.isopen(font::Font) = font.face != C_NULL

function Base.show(io::IO, font::Font)
    if isopen(font)
        record = unsafe_load(font.face)
        family = record.family_name == C_NULL ? "?" : unsafe_string(record.family_name)
        style = record.style_name == C_NULL ? "" : " " * unsafe_string(record.style_name)
        print(io, "Font(", family, style, ")")
    else
        print(io, "Font(closed)")
    end
end

# The DejaVu release is an artifact (see Artifacts.toml), installed together
# with the package. The font file is read here, while the package is
# precompiled, and its contents are stored with the compiled package: nothing
# looks for the artifact when a program runs, so a compiled program does not
# need it, and `juliac --trim` does not have to follow the artifact lookup.
const DEFAULT_FONT_DATA =
    read(joinpath(artifact"DejaVu", "dejavu-fonts-ttf-2.37", "ttf", "DejaVuSans.ttf"))

"""
    default_font() -> Font

A new [`Font`](@ref) for the bundled DejaVu Sans, a sans-serif face that also
covers Greek, Cyrillic and a wide range of mathematical symbols and arrows.
This is the font a window uses unless `open_window` is given another.
"""
default_font() = Font(DEFAULT_FONT_DATA)   # fonts only read their data, so it is shared

# Sizes are handled in FreeType's 1/64 pixel units, so that nearly equal sizes
# share glyphs.
_size_key(size::Real) = begin
    (isfinite(size) && 1 <= size <= 2000) ||
        throw(ArgumentError("the font size must be between 1 and 2000 pixels, got $size"))
    round(Int32, 64 * size)
end

function _set_size!(font::Font, key::Int32)
    isopen(font) || throw(ArgumentError("the font has been closed"))
    if font.size != key
        _check_ft(FT.FT_Set_Char_Size(font.face, 0, key, 72, 72), "FT_Set_Char_Size")
        font.size = key
    end
    return
end

"""
    font_metrics(font, size) -> FontMetrics

The vertical measurements of `font` at `size` pixels: `ascent`, `descent` and
`line_height`.
"""
function font_metrics(font::Font, size::Real)
    key = _size_key(size)
    return get!(font.metrics, key) do
        _set_size!(font, key)
        metrics = unsafe_load(unsafe_load(font.face).size).metrics
        FontMetrics(metrics.ascender / 64, -metrics.descender / 64, metrics.height / 64)
    end
end
