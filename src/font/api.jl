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
font = Font(Font("Inter.ttf"), Font("NotoSansCJK.ttc"; index = 2), JULIAMONO)
```

Spaces, punctuation, numbers, symbols and combining marks stay in the face of
the text around them if it has them, so that a space between two Chinese
words is the Chinese face's space. Pictographs from U+1F000 on, which are
most emoji, do not: they are the first face's that has them. Color glyphs, such as emoji, are pictures
in the text rather than its letters: what is after one stays in the face of
the text before it. A character that no face has is drawn as
the first face's "missing glyph" box. A face whose glyph for a character has
nothing to draw is passed over for a later one that draws it, unless the
character is a space: emoji fonts have blank digits, there to be made into
keycaps, which would otherwise hide the digits of the faces after them.

A font is plain data: it holds no resources, needs no closing, and can be
shared between windows and tasks. Making one reads and checks the whole file,
so make each font once and keep it, rather than making it every frame.

See also [`JULIAMONO`](@ref), [`DEJAVU_SANS`](@ref), [`font_metrics`](@ref), [`measure_ink`](@ref),
[`font_size_key`](@ref), [`measure_text`](@ref), [`layout_text`](@ref),
[`text_pens!`](@ref), [`islinebreak`](@ref), [`GlyphBitmaps`](@ref), [`render_glyphs!`](@ref),
[`ColorGlyphBitmaps`](@ref), [`render_color_glyphs!`](@ref), [`LayoutOptions`](@ref).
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

A font size in pixels as a whole number of 1/64 pixels, the unit FreeType
takes sizes in. Glyphs are kept in the atlas by it, so sizes that round to
the same 1/64 pixel share glyphs. Throws an `ArgumentError` unless `size` is
between 1 and 2000.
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

The size in pixels that `text` takes up when drawn with [`draw_text!`](@ref)
in `font` at `size` pixels: the width is how far the pen moves, and the
height is the font's line height, so it does not depend on which characters
the text happens to contain. Glyphs can reach a little past either, as
italics, accents and letters such as 'j' do.

Text is laid out on one line. Line breaks are laid out as spaces.
A tab moves to the next tab stop; they are four spaces apart,
counted from the start of the text. Other control characters take no room.
"""
function measure_text(font::Font, text::StringOrView; size::Real)
    width = layout_text(Returns(nothing), Returns(nothing), font, text, font_size_key(size))
    return width, font_metrics(font, size).line_height
end

"""
    measure_ink(font::Font, text::Union{String,StringView}; size::Real) -> PixelRect

The rectangle the glyphs of `text` cover when drawn with [`draw_text!`](@ref)
in `font` at `size` pixels, relative to the text's top-left corner: drawn at
whole pixels `(x, y)`, the ink is within `x + box.x` to
`x + box.x + box.width`, and likewise down from `y`. Unlike
[`measure_text`](@ref), this depends on the characters: it is usually shorter
than the line, starts a little right of the pen, and reaches below the
baseline for letters such as 'g'. Text with no ink, such as `""` or spaces,
gives `PixelRect(0, 0, 0, 0)`.

Use it to center text by how it looks rather than by its line, or to fit a
frame tightly around it. All four values are whole pixels.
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

Lay out `text` on one line in `font` at `size_key` (see `font_size_key`),
calling `place(face::Int, glyph::UInt32, color::Bool, x::Int, y::Int, width::Int, height::Int)`
for every glyph with something to draw, in order, all in whole pixels:

- `face`: the number in `font.faces` of the face the glyph is in.
- `glyph`: the glyph in that face; glyph 0 is the face's "missing glyph" box.
- `color`: whether the glyph is drawn in color, as an emoji is: rendered by
  [`render_color_glyphs!`](@ref), not [`render_glyphs!`](@ref). Whether it is
  depends only on the glyph. Never `true` if `options` has `color = false`.
- `x`, `y`: the top-left corner of the glyph's bitmap: `x` to the right of
  the start of the text, `y` up from the baseline.
- `width`, `height`: the size of the glyph's bitmap, both above zero.

The bitmap is exactly what [`render_glyphs!`](@ref) or
[`render_color_glyphs!`](@ref) renders for the glyph at `size_key`, so text
can be placed, measured to the pixel and given room in an atlas before any of
it is rendered.

Returns the width: where the pen ends, in pixels.

Line breaks are laid out as spaces, as described for [`measure_text`](@ref).
Spaces, tabs, other control characters and the line feed of a `"\\r\\n"`
draw nothing, so `place` is not called for them. The second form also calls
`pen_at(pen::Int, joined::Bool)` once for every character, these included, in
order, with where the pen is before it, and whether the character is laid out
as part of the one before it: a combining mark, which is drawn on its letter,
a character of an emoji sequence after the first, an invisible character
such as a variation selector or a zero-width joiner, or the line feed of a
`"\\r\\n"`. This is what [`text_pens!`](@ref) uses.

Emoji that are sequences of characters, such as flags, keycaps, skin tones
and those joined by zero-width joiners (U+200D), are drawn as the one color
glyph a face has for the sequence: the first face's that has one, which
`place` is called for, at the pen of the sequence's first character. The
rest of the sequence takes no room. As in HarfBuzz, a sequence in the text
can have invisible characters that the face's does not, such as variation
selectors and zero-width joiners, though not tags or zero-width non-joiners,
but cannot leave out any that it has. A sequence that no face has is
drawn a character at a time.

Characters that Unicode has draw nothing unless something knows what to do
with them (Default_Ignorable_Code_Point), such as variation selectors,
zero-width joiners and spaces, and the tags of flags, draw nothing and take
no room, in any face, as HarfBuzz lays them out; like HarfBuzz, not the
Hangul fillers, which take room. U+FE0E after a character
asks for it as text: it is drawn with a plain glyph, the first face's that
has one, if any does. U+FE0F asks for it as an emoji: it is drawn with a
color glyph, the first face's that has one, if any does. Without them,
faces are tried in their order, whatever glyphs they have.

A combining mark with nothing before it, as at the start of the text or
after a tab, is drawn on a dotted circle (U+25CC) of its face, which `place`
is called for and which takes room as a letter does. The mark
is then not joined to the character before it. If the face has no dotted
circle the mark is drawn at the pen and takes no room.

`options` changes how text is laid out (see [`LayoutOptions`](@ref)). Text
can then take a different width, so measure it with the same options it is
drawn with.

Glyphs are placed on whole pixels and each advances the pen by a whole number
of them, so the same letters are evenly spaced and a string is the same
pixels wherever it is drawn.

Measuring, drawing and the caret positions of text fields all come from the
same layout, so they agree to the pixel.
"""
layout_text(place::F, font::Font, text::StringOrView, size_key::Int32,
            options::LayoutOptions = LayoutOptions()) where {F} =
    layout_text(place, Returns(nothing), font, text, size_key, options)

"""
    LayoutOptions(; color::Bool = true)

How [`layout_text`](@ref) and [`text_pens!`](@ref) lay text out.

- `color`: whether color glyphs, such as emoji, are used. Without them, for
  what cannot draw them, a face whose glyph for a character is a color glyph
  is taken not to have the character, which is then drawn as if it did not:
  with a later face that has a plain glyph for it, or as the missing glyph
  box. Emoji sequences are drawn a character at a time.
"""
LayoutOptions

"""
    text_pens!(pens::Vector{Float64}, font::Font, text::Union{String,StringView}, size_key::Int32, options = LayoutOptions()) -> pens
    text_pens!(pens::Vector{Float64}, joined::Vector{Bool}, font::Font, text, size_key::Int32, options = LayoutOptions()) -> pens

Replace the contents of `pens` with where the pen is before each character of
`text`, and then where it ends, as [`layout_text`](@ref) lays `text` out with
`options`:
`length(text) + 1` positions in whole pixels from the start of the text, so
`pens[i + 1]` is where a caret after `i` characters goes.

A character that takes no room has the same position as the one after it:
a combining mark on a letter, a control character, an invisible character, a
character of an emoji sequence after the first, or the line feed of a
`"\\r\\n"`. A
letter's position is after any kerning with the letter before it, so it is
the left of the letter, and a control character's is before that kerning.

The second form also replaces the contents of `joined` with whether each
character of `text` is laid out as part of the one before it, `length(text)`
of them: a combining mark that `font` has, which is drawn on its letter, a
character of an emoji sequence after the first, an invisible character after
another character, and the line feed of a `"\\r\\n"`. A caret has no place of its own before such a
character, so a text field does not put it there. A mark that the font does
not have, or one with nothing before it, is drawn by itself, and is not
joined.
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

Rendered glyphs, as `render_glyphs!` fills them in. `GlyphBitmaps()` is an
empty one, to be reused from one call to the next.

Glyph `i`'s bitmap is `widths[i] * heights[i]` bytes of coverage (0 to 255)
in `pixels`, from `offsets[i]` on, row after row from the top. It is drawn
where [`layout_text`](@ref) places it. A glyph with nothing to draw, such as
a space, has a width and height of zero.
"""
GlyphBitmaps

GlyphBitmaps() = GlyphBitmaps(UInt8[], Int[], Int32[], Int32[])

"""
    render_glyphs!(out::GlyphBitmaps, face::FontFace, size_key::Int32, glyphs::AbstractVector{UInt32}) -> out

Replace the contents of `out` with the bitmaps of `glyphs`, glyph numbers of
`face`, at `size_key` (see `font_size_key`), in the same order. Throws an
`ArgumentError` for a glyph number the face does not have, and for a glyph
that is drawn in color, which [`render_color_glyphs!`](@ref) renders.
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

Rendered color glyphs, as `render_color_glyphs!` fills them in.
`ColorGlyphBitmaps()` is an empty one, to be reused from one call to the next.

Glyph `i`'s bitmap is `widths[i] * heights[i]` pixels of four bytes in
`pixels`, from `offsets[i]` on, row after row from the top. A pixel is red,
green, blue and alpha, 0 to 255, with the colors sRGB-encoded and multiplied
by alpha as they are: full red at half opacity is `(128, 0, 0, 128)`. It is
drawn where [`layout_text`](@ref) places the glyph.
"""
ColorGlyphBitmaps

ColorGlyphBitmaps() = ColorGlyphBitmaps(UInt8[], Int[], Int32[], Int32[])

"""
    render_color_glyphs!(out::ColorGlyphBitmaps, face::FontFace, size_key::Int32, glyphs::AbstractVector{UInt32}) -> out

Replace the contents of `out` with the bitmaps of `glyphs`, glyph numbers of
`face` that are drawn in color, at `size_key` (see `font_size_key`), in the
same order. Throws an `ArgumentError` for a glyph number the face does not
have, and for a glyph that is not drawn in color, which
[`render_glyphs!`](@ref) renders. [`layout_text`](@ref) tells which a glyph is.

A color glyph is made of layers, each a glyph in a color of the face's
palette, as the 'COLR' and 'CPAL' tables of the font file have them (version
0 of 'COLR'). Each is rendered as [`render_glyphs!`](@ref) renders a glyph,
and they are blended as FreeType blends them, in the colors of the face's
first palette.
A glyph with a layer that is meant to be in the color of the text is not drawn
in color, but as a glyph of its own outline, as a face without colors would
draw it.

Or it is a PNG image, as the 'CBLC' and 'CBDT' tables have them, as in Noto
Color Emoji. Of the sizes the face has images in, the smallest that is not
smaller than the text is used, else the largest, as HarfBuzz chooses, and its
image is scaled to the size of the text, each pixel the average of those of
the image it covers. An image that cannot be read draws nothing.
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
