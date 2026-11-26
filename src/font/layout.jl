# Laying out and measuring text, from the font alone.

# Characters that belong to no script of their own (Unicode's "Common" and
# "Inherited"), near enough: everything but letters, so spaces, punctuation,
# symbols, numbers and combining marks. They stay in the face of the text
# around them. Private-use characters mean whatever each font makes them
# mean, so they follow the order of the faces instead.
function _neutral(character::Char)
    code = UInt32(character)
    private = 0xe000 <= code <= 0xf8ff || code >= 0xf0000
    return !isletter(character) && !private
end

# The face (its number in `font.faces`) and glyph that draw `character`, when
# the text before it is in face `current` (0 for none).
function _choose_glyph(font::Font, current::Int, character::Char)
    isvalid(character) || return 1, UInt32(0)
    code = UInt32(character)
    if current != 0 && _neutral(character)
        glyph = _glyph_index(font.faces[current].charmap, code)
        glyph == 0 || return current, glyph
    end
    for (number, face) in enumerate(font.faces)
        glyph = _glyph_index(face.charmap, code)
        glyph == 0 || return number, glyph
    end
    return 1, UInt32(0)                 # the first face's "missing glyph"
end

function _advance(face::FontFace, glyph::UInt32, size_key::Int64)
    advances = face.advances
    units = @inbounds advances[min(Int(glyph) + 1, length(advances))]
    return _whole_pixels(units * size_key, _pixel_unit(face))
end

# Characters that end a line, as Unicode has them: line feed, vertical tab,
# form feed, carriage return, next line, line separator and paragraph
# separator. A carriage return followed by a line feed is one line break.
_line_break(character::Char) = character in ('\n', '\v', '\f', '\r', '\u85', '\u2028', '\u2029')

# Tab stops are this many spaces apart, from the start of the line.
const TAB_SPACES = 4

function _tab_stop(font::Font, size_key::Int64)
    number, glyph = _choose_glyph(font, 0, ' ')
    return max(1, TAB_SPACES * _advance(font.faces[number], glyph, size_key))
end

# Call `place(face, glyph, pen, line)` for every character of `text`, in
# order: the number of the face in `font.faces`, the glyph in that face, the
# pen position on the line before the character in whole pixels, and the
# zero-based line number. `face` is 0 for characters that draw nothing: line
# breaks, tabs and other control characters. Returns the width of the widest
# line, in pixels, and the number of lines.
#
# Line breaks start a new line if `multiline`, and are laid out as spaces
# otherwise ("\r\n" as one). A tab moves the pen to the next tab stop, and
# other control characters take no room. Glyphs are placed on whole pixels and
# each advances the pen by a whole number of them, so the same letters are
# evenly spaced and a string is the same pixels wherever it is drawn.
function _layout(place::F, font::Font, text::String, size_key::Int32, multiline::Bool) where {F}
    key = Int64(size_key)
    pen = 0
    widest = 0
    line = 0
    tab = 0                             # the distance between tab stops, once needed
    current = 0                         # the face of the text so far
    previous = UInt32(0)                # the glyph before, for kerning; 0 for none
    after_return = false                # whether the character before was '\r'
    for character in text
        if character == '\n' && after_return       # the rest of "\r\n"
            after_return = false
            place(0, UInt32(0), pen, line)
            continue
        end
        after_return = character == '\r'
        if _line_break(character)
            if multiline
                place(0, UInt32(0), pen, line)
                widest = max(widest, pen)
                pen = 0
                line += 1
                previous = UInt32(0)
                continue
            end
            character = ' '
        elseif character == '\t'
            place(0, UInt32(0), pen, line)
            tab == 0 && (tab = _tab_stop(font, key))
            pen = (fld(pen, tab) + 1) * tab
            previous = UInt32(0)
            continue
        elseif isvalid(character) && iscntrl(character)
            # Invisible, and the letters on either side are still kerned.
            place(0, UInt32(0), pen, line)
            continue
        end
        number, glyph = _choose_glyph(font, current, character)
        face = font.faces[number]
        # Kerning is between glyphs of one face. It is rounded up like the
        # advances, to keep the pen on whole pixels.
        if number == current && previous != 0 && glyph != 0 && !isempty(face.kerning)
            units = get(face.kerning, _kern_key(previous, glyph), Int32(0))
            units == 0 || (pen += _whole_pixels(units * key, _pixel_unit(face)))
        end
        place(number, glyph, pen, line)
        pen += _advance(face, glyph, key)
        current, previous = number, glyph
    end
    return Float64(max(widest, pen)), line + 1
end

"""
    measure_text(font, text; size) -> (width, height)

The size in pixels that `text` takes up when drawn with [`draw_text!`](@ref)
in `font` at `size` pixels. The width is that of the longest line, and the
height is the number of lines times the font's line height, so it does not
depend on which characters the text happens to contain. Line breaks, tabs
and other control characters are as described for [`draw_text!`](@ref).

This needs no window: it works from the font alone.

See also [`measure_text_line`](@ref).
"""
function measure_text(font::Font, text::String; size::Real)
    width, lines = _layout((face, glyph, pen, line) -> nothing, font, text, _size_key(size), true)
    return width, lines * font_metrics(font, size).line_height
end

"""
    measure_text_line(font, text; size) -> (width, height)

The size in pixels that `text` takes up when drawn with
[`draw_text_line!`](@ref): like [`measure_text`](@ref), but with every line
break laid out as a space, so the height is always one line's.
"""
function measure_text_line(font::Font, text::String; size::Real)
    width, _ = _layout((face, glyph, pen, line) -> nothing, font, text, _size_key(size), false)
    return width, font_metrics(font, size).line_height
end
