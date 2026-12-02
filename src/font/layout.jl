# Helpers of `layout_text` (in api.jl): choosing each character's face and
# glyph, and how far it moves the pen.

# Characters that belong to no script of their own (Unicode's "Common" and
# "Inherited"), near enough: everything but letters, so spaces, punctuation,
# symbols, numbers and combining marks. They stay in the face of the text
# around them. Private-use characters mean whatever each font makes them
# mean, so they follow the order of the faces instead.
_neutral(character::Char) = _neutral(character, isletter(character))
function _neutral(character::Char, letter::Bool)        # `letter`: whether it is a letter
    letter && return false
    code = UInt32(character)
    return !(0xe000 <= code <= 0xf8ff || code >= 0xf0000)
end

# Whether `character` is a letter, as `isletter` has it. Most text is ASCII,
# which need not be looked up. What is not a character is not a letter:
# `isletter` throws for some of it.
function _is_letter(character::Char)
    isascii(character) && return 'a' <= character <= 'z' || 'A' <= character <= 'Z'
    return isvalid(character) && isletter(character)
end

# The face (its number in `font.faces`) and glyph that draw `character`, when
# the text before it is in face `current` (0 for none).
_choose_glyph(font::Font, current::Int, character::Char) =
    _choose_glyph(font, current, character, _is_letter(character))
function _choose_glyph(font::Font, current::Int, character::Char, letter::Bool)
    isvalid(character) || return 1, UInt32(0)
    code = UInt32(character)
    if current != 0 && _neutral(character, letter)
        glyph = _glyph_of(font.faces[current], code)
        glyph == 0 || return current, glyph
    end
    for (number, face) in enumerate(font.faces)
        glyph = _glyph_of(face, code)
        glyph == 0 || return number, glyph
    end
    return 1, UInt32(0)                 # the first face's "missing glyph"
end

# How far `glyph` moves the pen, in design units, and in whole pixels at
# `size_key`.
function _advance_units(face::FontFace, glyph::UInt32)
    advances = face.advances
    return Int(@inbounds advances[min(Int(glyph) + 1, length(advances))])
end

_advance(face::FontFace, glyph::UInt32, size_key::Int64) =
    _whole_pixels(_advance_units(face, glyph) * size_key, _pixel_unit(face))

# The pixels that `glyph`'s bitmap covers at `size_key`: its left edge from
# the pen, its top edge above the baseline, and its width and height, zero
# for a glyph with nothing to draw. It is the glyph's box in design units,
# scaled, and made bigger to whole pixels; `render_glyphs!` renders into
# exactly this.
function _glyph_box(face::FontFace, glyph::UInt32, size_key::Int64)
    x0, y0, x1, y1 = face.boxes[Int(glyph) + 1]
    left = fld(_scale_units(x0, size_key, face), 64)
    right = cld(_scale_units(x1, size_key, face), 64)
    bottom = fld(_scale_units(y0, size_key, face), 64)
    top = cld(_scale_units(y1, size_key, face), 64)
    (right == left || top == bottom) && return 0, 0, 0, 0
    return Int(left), Int(top), Int(right - left), Int(top - bottom)
end

# Tab stops are this many spaces apart, from the start of the text.
const TAB_SPACES = 4

function _tab_stop(font::Font, size_key::Int64)
    number, glyph = _choose_glyph(font, 0, ' ')
    return max(1, TAB_SPACES * _advance(font.faces[number], glyph, size_key))
end

# A distance of `value / unit` pixels as a whole number of them. It is
# rounded up, since letters that are a little too far apart read better than
# ones that touch, unless it is less than a tenth of a pixel over.
#
# Dividing integers is slow, and this is done for every character. Dividing
# them as floating point numbers and rounding up is the same number as long
# as it is exact, which it is at the sizes of fonts: the quotient is then
# either a whole number, or further from one than rounding moves it.
function _whole_pixels(value::Integer, unit::Integer)
    over = Int64(value) - Int64(unit) ÷ 10
    (unit > 0 && -EXACT_PIXELS < over < EXACT_PIXELS) || return cld(over, Int64(unit))
    return unsafe_trunc(Int64, ceil(Float64(over) / Float64(unit)))
end

# Below this, with a unit that is far below it too, `_whole_pixels` is exact
# in floating point. Text is thousands of times smaller.
const EXACT_PIXELS = Int64(2)^50

# A distance of `value / unit` pixels as the nearest whole number of them.
_nearest_pixels(value::Integer, unit::Integer) = fld(2 * value + unit, 2 * unit)

# A length in the face's design units, times `size_key`, is in units of
# 1/64 pixel per em; this is the unit that makes it pixels.
_pixel_unit(face::FontFace) = 64 * Int64(face.units_per_em)
