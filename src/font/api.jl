# What the rest of the package uses of the fonts: making them, measuring
# and laying out text, and rendering glyphs. The rest of the files here
# are their helpers: reading font files (sfnt.jl), kerning and marks from
# their 'GPOS' tables (gpos.jl), choosing glyphs and advancing the pen
# (layout.jl), and FreeType (render.jl).

# ---------------------------------------------------------------------------
# Fonts.

"""
    Font(path; index = 0)
    Font(bytes::AbstractVector{UInt8}; index = 0)
    Font(fonts::Font...)

A font for drawing and measuring text, containing one or more TrueType or
OpenType faces. The window's default font is `window.gui.font`.

Load a face from a file or a byte vector (which is copied). For a font
collection (`.ttc`), `index` selects the face, counting from 0.
Combine fonts to provide fallback faces in order:

```julia
font = Font(Font("Inter.ttf"), Font("NotoSansCJK.ttc"; index = 2), JULIAMONO)
```

Each character uses the first face that has it. Spaces, punctuation, numbers,
symbols and combining marks prefer the preceding text's face when possible.
Most emoji (pictographs from U+1F000 onward) always follow face order.
Color glyphs do not change the preferred face for the text after them.

Blank glyphs are skipped when another face can draw the character, except
for spaces. Characters absent from every face use the first face's missing
glyph.

Create fonts once and reuse them. They need no closing and can be shared
between windows and tasks.

See also [`JULIAMONO`](@ref), [`DEJAVU_SANS`](@ref), [`font_metrics`](@ref),
[`measure_text`](@ref), [`measure_ink`](@ref), [`layout_text`](@ref),
[`islinebreak`](@ref), [`GlyphBitmaps`](@ref), [`ColorGlyphBitmaps`](@ref).
"""
Font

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

Base.:(==)(a::FontFace, b::FontFace) = a.id == b.id
Base.hash(face::FontFace, h::UInt) = hash(face.id, hash(FontFace, h))

"""
    font_metrics(font, size) -> FontMetrics

The vertical measurements of `font` at `size` pixels: `ascent`, `descent` and
`line_height`, in whole pixels. They are those of its first face.

Here they are for two lines of text, drawn by [`draw_text!`](@ref) at `y` and
at `y + line_height`:

```text
            y -> --------------------  --+--
                   |   |                 |
                   |   |   ____          |
                   |___|  |    |         |  ascent
                   |   |  |    |         |
                   |   |  |____|         |
     baseline -> --------------|-----  --+--         --+--
                           ____|         |  descent    |
                 --------------------  --+--           |
                                         |  line gap   |
       next y -> --------------------  --+--           |
                   |   |                               |  line_height
                   |   |   ____                        |
                   |___|  |    |                       |
                   |   |  |    |                       |
                   |   |  |____|                       |
next baseline -> --------------|-----                --+--
                           ____|
```

The line gap is what is left of `line_height` below the descent; it is 0 for
many fonts.
"""
function font_metrics(font::Font, size::Real)
    key = Int64(font_size_key(size))
    face = font.faces[1]
    unit = _pixel_unit(face)
    # Rounded outward, as FreeType does, so that the line holds the font.
    ascent = cld(face.ascender * key, unit)
    descent = cld(-face.descender * key, unit)
    height = div(2 * (face.ascender - face.descender + face.line_gap) * key + unit, 2 * unit)
    return FontMetrics(ascent, descent, max(height, ascent + descent))
end

"""
    font_size_key(size::Real) -> Int32

Convert a font size in pixels to an integer number of 1/64 pixels.
Sizes that round to the same key share cached glyphs.
Throws an `ArgumentError` unless `size` is finite and between 1 and 2000.
"""
function font_size_key(size::Real)
    (isfinite(size) && 1 <= size <= 2000) ||
        throw(ArgumentError("the font size must be between 1 and 2000 pixels, got $size"))
    return round(Int32, 64 * size)
end

# ---------------------------------------------------------------------------
# Measuring and laying out text.

"""
    measure_text(font::Font, text::Union{String,StringView}; size::Real) -> (width::Float64, height::Float64)

Return the layout width and line height in pixels for `text` at `size`.
The width is how far the pen moves; the height is independent of the text.
Glyphs may extend beyond these bounds; use [`measure_ink`](@ref) for their
bounding rectangle.

Text occupies one line. Line breaks count as spaces, with `"\\r\\n"` counting
as one. Tabs advance to stops four spaces apart from the start of the text.
Other control characters take no room.
"""
function measure_text(font::Font, text::StringOrView; size::Real)
    width = layout_text(Returns(nothing), Returns(nothing), font, text, font_size_key(size))
    return width, font_metrics(font, size).line_height
end

"""
    measure_ink(font::Font, text::Union{String,StringView}; size::Real) -> PixelRect

Return the glyphs' bounding rectangle at `size` pixels, relative to the
text's top-left corner. For text placed at whole pixels `(x, y)`, the
rectangle starts at `(x + box.x, y + box.y)`.

Unlike [`measure_text`](@ref), the bounds depend on the characters, including accents
and descenders. All four values are whole pixels. Empty text and text with
no ink return `PixelRect(0, 0, 0, 0)`.
"""
function measure_ink(font::Font, text::StringOrView; size::Real)
    left = top = typemax(Int)
    right = bottom = typemin(Int)
    ascent = Int(font_metrics(font, size).ascent)
    layout_text(Returns(nothing), font, text, font_size_key(size)) do _, _, _, x, y, w, h
        left, right = min(left, x), max(right, x + w)
        top, bottom = min(top, ascent - y), max(bottom, ascent - y + h)
        return
    end
    left > right && return PixelRect(0, 0, 0, 0)
    return PixelRect(left, top, right - left, bottom - top)
end

"""
    layout_text(place, font::Font, text::Union{String,StringView}, size_key::Int32, options = LayoutOptions()) -> width::Float64
    layout_text(place, pen_at, font::Font, text::Union{String,StringView}, size_key::Int32, options = LayoutOptions()) -> width::Float64

Lay out text on one line and return its width in pixels. Use
[`font_size_key`](@ref) to convert a pixel size to `size_key`.

For each visible glyph, call
`place(face::Int, glyph::UInt32, color::Bool, x::Int, y::Int, width::Int, height::Int)`:

- `face`: index into `font.faces`.
- `glyph`: glyph number within that face; 0 is its missing glyph.
- `color`: use [`render_color_glyphs!`](@ref) when true, or
  [`render_glyphs!`](@ref) when false. Always false with `options.color = false`.
- `x`, `y`: bitmap top-left corner, measured right from the text's start
  and up from the baseline.
- `width`, `height`: bitmap dimensions, both positive.

Positions, dimensions and pen advances are whole pixels. The bitmap bounds
match the rendering functions at the same size, so space can be allocated
before rendering.

The second form also calls `pen_at(pen::Int, joined::Bool)` once for every
character, in order, including those with no visible glyph. `pen` is its
position before drawing; `joined` means it belongs with the preceding
character and has no separate caret stop. See [`text_pens!`](@ref).

Face selection follows [`Font`](@ref). Supported emoji sequences, such as
flags, keycaps and joined emoji, use one color glyph from the first face
that supports the sequence. Unsupported sequences are laid out character by
character. U+FE0E requests a plain glyph using normal fallback; U+FE0F
requests a color glyph from the first face that has one. If the requested
form is unavailable, normal fallback applies.

Combining marks attach to the preceding letter when possible. A leading
mark, or one after a tab, uses its face's dotted circle (U+25CC). Without a
dotted circle, it is placed at the pen with no advance.

Line breaks, tabs and controls follow [`measure_text`](@ref). Invisible
formatting characters, such as variation selectors and zero-width joiners,
draw nothing and take no room.

Use the same [`LayoutOptions`](@ref) for measuring, drawing and caret
positions, since options can change the width.
"""
layout_text(place::F, font::Font, text::StringOrView, size_key::Int32,
            options::LayoutOptions = LayoutOptions()) where {F} =
    layout_text(place, Returns(nothing), font, text, size_key, options)

"""
    LayoutOptions(; color::Bool = true)

Options for [`layout_text`](@ref) and [`text_pens!`](@ref).

Set `color = false` when rendering plain glyphs only. Color glyphs are
excluded from fallback, so characters use an available plain glyph or the
first face's missing glyph. Emoji sequences are laid out character by
character.
"""
LayoutOptions

"""
    text_pens!(pens::Vector{Float64}, font::Font, text::Union{String,StringView}, size_key::Int32, options = LayoutOptions()) -> pens
    text_pens!(pens::Vector{Float64}, joined::Vector{Bool}, font::Font, text, size_key::Int32, options = LayoutOptions()) -> pens

Replace `pens` with the pen position before each character and the final
position: `length(text) + 1` entries in whole pixels from the text's start.
`pens[i + 1]` is the position after `i` characters. Layout uses the given
`options`, as in [`layout_text`](@ref).

Positions include kerning. Characters with no advance can share a position;
control characters are recorded before any kerning of the following letter.

The second form also fills `joined` with one Boolean per character. A true
entry means there is no separate caret stop before that character: it is
an attached combining mark, a later character of an emoji sequence drawn as
one glyph, an invisible character after another character, or the line feed
in `"\\r\\n"`. Missing or unattached combining marks are not joined.
"""
function text_pens!(pens::Vector{Float64}, font::Font, text::StringOrView, size_key::Int32,
                    options::LayoutOptions = LayoutOptions())
    empty!(pens)
    width = layout_text(Returns(nothing), (pen, _) -> push!(pens, pen), font, text, size_key, options)
    return push!(pens, width)
end
function text_pens!(pens::Vector{Float64}, joined::Vector{Bool}, font::Font, text::StringOrView, size_key::Int32,
                    options::LayoutOptions = LayoutOptions())
    empty!(pens)
    empty!(joined)
    width = layout_text(Returns(nothing), (pen, joins) -> (push!(joined, joins); push!(pens, pen)), font, text,
                        size_key, options)
    return push!(pens, width)
end

# What a combining mark with no letter before it is drawn on.
const DOTTED_CIRCLE = '\u25cc'

function layout_text(place::F, pen_at::G, font::Font, text::StringOrView, size_key::Int32,
                     options::LayoutOptions = LayoutOptions()) where {F,G}
    color = options.color
    ligatures = color && any(face -> !isempty(face.ligatures), font.faces)
    key = Int64(size_key)
    pen = 0
    tab = 0                            # the distance between tab stops, once needed
    current = 0                         # the face of the last glyph
    text_face = 0                       # the face of the text so far: of the last glyph not in
                                        # color, as emoji are pictures in the text, not its letters
    script = SCRIPT_DEFAULT             # the script of the text so far, which chooses lookups
    previous = UInt32(0)                # the last letter (a glyph not a mark), for kerning and
                                        # marks; 0 for none
    letter_pen = 0                      # where `previous` was placed
    after = 0                           # the pen from there, in design units
    recent = NO_MARKS                   # the marks placed after it
    after_return = false                # whether the character before was '\r'
    at_start = true                     # whether it is the first character
    skip = 0                            # how many characters are left of an emoji sequence
    next = iterate(text)
    while next !== nothing
        character, state = next
        next = iterate(text, state)
        first_character, at_start = at_start, false
        if skip > 0                     # drawn already, as part of the first
            skip -= 1
            pen_at(pen, true)
            continue
        end
        # Most text is the ASCII that is printed, which is none of what is
        # looked for first.
        if !(' ' <= character <= '~')
            if character == '\n' && after_return       # the rest of "\r\n"
                after_return = false
                pen_at(pen, true)
                continue
            end
            after_return = character == '\r'
            if islinebreak(character)
                character = ' '
            elseif character == '\t'
                pen_at(pen, false)
                tab == 0 && (tab = _tab_stop(font, key))
                pen = (fld(pen, tab) + 1) * tab
                previous = UInt32(0)
                continue
            elseif _is_ignorable(character)
                # Invisible, and part of the character before it: a joiner
                # of a sequence that no face has, say, or a variation
                # selector, which says how to draw the character before it,
                # and that is drawn so already (see `_choose_presented`).
                pen_at(pen, !first_character)
                continue
            elseif isvalid(character) && iscntrl(character)
                # Invisible, and the letters on either side are still kerned.
                pen_at(pen, false)
                continue
            end
        else
            after_return = false
        end
        letter = _is_letter(character)
        # An emoji sequence is one glyph, and every sequence starts with
        # the character before something that is not ASCII.
        following = next === nothing ? nothing : next[1]
        number, glyph = 0, UInt32(0)
        if ligatures && following !== nothing && !(' ' <= following <= '~') && following !== TEXT_PRESENTATION
            number, glyph, skip = _match_ligature(font, character, text, state)
        end
        if number != 0
        elseif following === TEXT_PRESENTATION || following === EMOJI_PRESENTATION
            number, glyph = _choose_presented(font, text_face, character, letter, color, following)
        else
            number, glyph = _choose_glyph(font, text_face, character, letter, color)
        end
        face = font.faces[number]
        _is_color(face, glyph) || (text_face = number)
        unit = _pixel_unit(face)
        own_script = _script(character, letter)
        own_script == 0 || (script = own_script)
        after_letter = number == current && previous != 0 && glyph != 0
        # Kerning, rounded up like the advances to keep the pen on whole
        # pixels. It can be between a letter and a mark after it too.
        if after_letter && _has_kerning(face, script)
            units = _kerning(face, script, previous, recent, glyph)
            if units != 0
                pen += _whole_pixels(units * key, unit)
                after += units
            end
        end
        if glyph != 0 && skip == 0 && _is_mark(face, glyph)
            joined = previous != 0
            if !joined
                # A mark with nothing before it, as at the start of the
                # text, would be drawn over the letter after it. It is on a
                # dotted circle instead, which takes room as a letter does,
                # if its face has one. After a space it is on the space.
                pen_at(pen, false)
                circle = _glyph_of(face, UInt32(DOTTED_CIRCLE), color)
                if circle != 0
                    _place_glyph(place, face, number, circle, pen, 0, 0, key)
                    letter_pen = pen
                    after = _advance_units(face, circle)
                    pen += _advance(face, circle, key)
                    current, previous, recent = number, circle, NO_MARKS
                    after_letter = true
                end
            end
            # Marks take no room. One is drawn where it attaches, rounded to
            # whole pixels from the letter it is on, so that it is the same
            # pixels wherever the letter is.
            #
            # One that does not attach is drawn at the pen, which is right
            # for a mark that is made to be: one that moves the pen nowhere,
            # and is drawn left of it. A mark that has a width of its own, as
            # in a face whose characters are all one width, is drawn in
            # that width, so it is moved back by it, onto the letter before
            # it and not the one after.
            dx = joined ? -_advance(face, glyph, key) : 0
            dy = 0
            if after_letter
                attached, x, y = _attach_mark(face, script, previous, recent, glyph)
                if attached
                    dx = letter_pen + _nearest_pixels(x * key, unit) - pen
                    dy = _nearest_pixels(y * key, unit)
                else
                    x, y = after - _advance_units(face, glyph), 0
                end
                recent = _push_mark(recent, glyph, x, y)
            end
            joined && pen_at(pen, true)         # it is part of the letter it is drawn on
            _place_glyph(place, face, number, glyph, pen, dx, dy, key)
            current = number
            continue
        end
        pen_at(pen, false)
        _place_glyph(place, face, number, glyph, pen, 0, 0, key)
        letter_pen = pen
        after = _advance_units(face, glyph)
        pen += _advance(face, glyph, key)
        current, previous, recent = number, glyph, NO_MARKS
    end
    return Float64(pen)
end

# Call `place` for a glyph whose origin is (`dx`, `dy`) from the pen on the
# baseline: a mark's is where it attaches, a letter's is the pen.
function _place_glyph(place::F, face::FontFace, number::Int, glyph::UInt32, pen::Int,
                      dx::Int, dy::Int, size_key::Int64) where {F}
    left, top, width, height = _glyph_box(face, glyph, size_key)
    width == 0 && return
    return place(number, glyph, _is_color(face, glyph), pen + dx + left, dy + top, width, height)
end

# `measure_text` needs no boxes.
_place_glyph(::Returns{Nothing}, ::FontFace, ::Int, ::UInt32, ::Int, ::Int, ::Int, ::Int64) = nothing

# Line feed, vertical tab, form feed, carriage return, next line, line
# separator and paragraph separator.
const LINE_BREAKS = ('\n', '\v', '\f', '\r', Char(0x85), Char(0x2028), Char(0x2029))

"""
    islinebreak(character::Char) -> Bool

Whether `character` ends a line, as Unicode's mandatory line breaks do: line
feed, vertical tab, form feed, carriage return, next line (U+0085), line
separator (U+2028) and paragraph separator (U+2029). A carriage return
followed by a line feed is one line break, which `layout_text` takes care of.
"""
islinebreak(character::Char) = character in LINE_BREAKS

# ---------------------------------------------------------------------------
# Rendering glyphs.

"""
    GlyphBitmaps()

Reusable storage filled by [`render_glyphs!`](@ref).

Bitmap `i` contains `widths[i] * heights[i]` coverage bytes (0–255), starting
at `pixels[offsets[i]]`, in rows from top to bottom. Place it at the position
reported by [`layout_text`](@ref). Empty glyphs, such as spaces, have zero
width and height.
"""
GlyphBitmaps

GlyphBitmaps() = GlyphBitmaps(UInt8[], Int[], Int32[], Int32[])

"""
    render_glyphs!(out::GlyphBitmaps, face::FontFace, size_key::Int32, glyphs::AbstractVector{UInt32}) -> out

Replace `out` with coverage bitmaps for `glyphs` in `face`, in the given
order. Use [`font_size_key`](@ref) to obtain `size_key`.

Throws an `ArgumentError` for invalid glyph numbers or color glyphs.
Use [`render_color_glyphs!`](@ref) for color glyphs.
"""
function render_glyphs!(out::GlyphBitmaps, face::FontFace, size_key::Int32,
                        glyphs::AbstractVector{UInt32})
    empty!(out)
    foreach(glyph -> _check_glyph(face, glyph, false), glyphs)
    key = Int64(size_key)
    if all(glyph -> _glyph_box(face, glyph, key)[3] == 0, glyphs)
        foreach(_ -> _push_bitmap!(out, 0, 0), glyphs)
        return out
    end
    _with_ft_face(face.data, face.index) do library, handle
        for glyph in glyphs
            _render_glyph!(out, library, handle, face, glyph, key)
        end
    end
    return out
end

"""
    ColorGlyphBitmaps()

Reusable storage filled by [`render_color_glyphs!`](@ref).

Bitmap `i` contains `widths[i] * heights[i]` pixels, starting at byte
`offsets[i]` in `pixels`, in rows from top to bottom. Each pixel is four bytes
of premultiplied sRGB RGBA: full red at half opacity is `(128, 0, 0, 128)`.
Place it at the position reported by [`layout_text`](@ref).
"""
ColorGlyphBitmaps

ColorGlyphBitmaps() = ColorGlyphBitmaps(UInt8[], Int[], Int32[], Int32[])

"""
    render_color_glyphs!(out::ColorGlyphBitmaps, face::FontFace, size_key::Int32, glyphs::AbstractVector{UInt32}) -> out

Replace `out` with color bitmaps for `glyphs` in `face`, in the given order.
Use [`font_size_key`](@ref) to obtain `size_key`.

Throws an `ArgumentError` for invalid glyph numbers or plain glyphs.
The `color` flag from [`layout_text`](@ref) selects this function or
[`render_glyphs!`](@ref).

Supports layered color glyphs (COLR version 0/CPAL, using the first palette)
and embedded PNG glyphs (CBDT/CBLC), scaled to the requested size.
Layered glyphs that use the text color are plain glyphs, which
[`render_glyphs!`](@ref) draws from their outline. Unreadable images render as
transparent pixels.
"""
function render_color_glyphs!(out::ColorGlyphBitmaps, face::FontFace, size_key::Int32,
                              glyphs::AbstractVector{UInt32})
    empty!(out)
    foreach(glyph -> _check_glyph(face, glyph, true), glyphs)
    isempty(glyphs) && return out
    key = Int64(size_key)
    coverage = UInt8[]
    if all(glyph -> _is_bitmap(face, glyph), glyphs)        # FreeType is not needed
        foreach(glyph -> _render_color_glyph!(out, coverage, FT.FT_Library(C_NULL), FT.FT_Face(C_NULL), face,
                                              glyph, key), glyphs)
        return out
    end
    _with_ft_face(face.data, face.index) do library, handle
        for glyph in glyphs
            _render_color_glyph!(out, coverage, library, handle, face, glyph, key)
        end
    end
    return out
end

# Throw unless `face` has `glyph`, and it is drawn in color or not as `color` says.
function _check_glyph(face::FontFace, glyph::UInt32, color::Bool)
    glyph < face.glyph_count || throw(ArgumentError(
        "glyph $glyph is not in the face, which has $(face.glyph_count)"))
    _is_color(face, glyph) == color || throw(ArgumentError(color ?
        "glyph $glyph is not drawn in color; `render_glyphs!` renders it" :
        "glyph $glyph is drawn in color; `render_color_glyphs!` renders it"))
    return
end
