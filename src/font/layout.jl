# Helpers of `layout_text` (in api.jl): choosing each character's face and
# glyph, and how far it moves the pen.

# Characters that belong to no script of their own (Unicode's "Common" and
# "Inherited"), near enough: everything but letters, so spaces, punctuation,
# symbols, numbers and combining marks. They stay in the face of the text
# around them. Private-use characters mean whatever each font makes them
# mean, so they follow the order of the faces instead, and so do the
# pictographs from U+1F000 on, which are most emoji: a text face's plain
# smiley does not hide an emoji font's.
_neutral(character::Char) = _neutral(character, isletter(character))
function _neutral(character::Char, letter::Bool)        # `letter`: whether it is a letter
    letter && return false
    code = UInt32(character)
    return !(0xe000 <= code <= 0xf8ff || 0x1f000 <= code <= 0x1ffff || code >= 0xf0000)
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
#
# A face's glyph for a character that is not a space is passed over if it has
# nothing to draw, for a later face's that has: emoji fonts have digits, '#'
# and '*' that are blank, there only to be made into keycaps, which would
# otherwise hide the digits of the faces after them. If no face
# draws anything for the character, as for a zero-width joiner, it is the face
# it would be without this: the current one if it is neutral and that face has
# it, else the first face that has it.
#
# Without `color`, color glyphs are not used: a face whose glyph for the
# character is one is taken not to have it.
_choose_glyph(font::Font, current::Int, character::Char) =
    _choose_glyph(font, current, character, _is_letter(character))
function _choose_glyph(font::Font, current::Int, character::Char, letter::Bool, color::Bool = true)
    isvalid(character) || return 1, UInt32(0)
    code = UInt32(character)
    found, found_glyph = 0, UInt32(0)
    if current != 0 && _neutral(character, letter)
        face = font.faces[current]
        glyph = _glyph_of(face, code, color)
        if glyph != 0
            _draws(face, glyph, character) && return current, glyph
            found, found_glyph = current, glyph
        end
    end
    for (number, face) in enumerate(font.faces)
        glyph = _glyph_of(face, code, color)
        glyph == 0 && continue
        _draws(face, glyph, character) && return number, glyph
        found == 0 && ((found, found_glyph) = (number, glyph))
    end
    found == 0 || return found, found_glyph
    return 1, UInt32(0)                 # the first face's "missing glyph"
end

# The glyph of the character `code` in `face`, or 0 if it has none, or if it
# is a color glyph and `color` is false.
function _glyph_of(face::FontFace, code::UInt32, color::Bool)
    glyph = _glyph_of(face, code)
    return color || !_is_color(face, glyph) ? glyph : UInt32(0)
end

# Whether `glyph` will do for `character`: it has something to draw, or the
# character is a space, which has nothing to draw.
function _draws(face::FontFace, glyph::UInt32, character::Char)
    x0, _, x1, _ = face.boxes[Int(glyph) + 1]
    return x0 != x1 || isspace(character)
end

# How far `glyph` moves the pen, in design units, and in whole pixels at
# `size_key`.
function _advance_units(face::FontFace, glyph::UInt32)
    advances = face.advances
    return Int(advances[min(Int(glyph) + 1, length(advances))])
end

_advance(face::FontFace, glyph::UInt32, size_key::Int64) =
    _whole_pixels(_advance_units(face, glyph) * size_key, _pixel_unit(face))

# Whether `glyph` is drawn in color: rendered by `render_color_glyphs!`, not
# `render_glyphs!`. See `_color_layers` and `_add_bitmap_glyphs!`.
function _is_color(face::FontFace, glyph::UInt32)
    color = face.color_glyphs
    return !isempty(color) && color[Int(glyph) + 1]
end

# The pixels that `glyph`'s bitmap covers at `size_key`: its left edge from
# the pen, its top edge above the baseline, and its width and height, zero
# for a glyph with nothing to draw. It is the glyph's box in design units,
# scaled, and made bigger to whole pixels; `render_glyphs!` and
# `render_color_glyphs!` render into exactly this. Scaling never makes one
# length smaller than a shorter one, so the box of a color glyph has its
# layers' boxes in it, as scaled.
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

# ---------------------------------------------------------------------------
# Emoji: variation selectors and sequences.

# Variation selectors 15 and 16, which ask for the character before them to
# be drawn as text, with a plain glyph, or as an emoji, with a color one.
const TEXT_PRESENTATION = '︎'
const EMOJI_PRESENTATION = '️'

# Whether `character` is a variation selector: one that asks for the
# character before it to be drawn a certain way, and draws nothing itself.
_is_variation_selector(character::Char) =
    isvalid(character) && ('\ufe00' <= character <= '\ufe0f' || '\U000e0100' <= character <= '\U000e01ef')

# Whether `character` is one that Unicode has draw nothing unless something
# knows what to do with it (Default_Ignorable_Code_Point): joiners, variation
# selectors, invisible formatting and the tags of flags among them. Layout
# draws none of them, as HarfBuzz does not; like HarfBuzz, it leaves out the
# Hangul fillers and shorthand format controls, which take room.
function _is_ignorable(character::Char)
    isvalid(character) || return false
    c = UInt32(character)
    c < 0x00ad && return false
    return c == 0x00ad || c == 0x034f || c == 0x061c || 0x17b4 <= c <= 0x17b5 || 0x180b <= c <= 0x180f ||
           0x200b <= c <= 0x200f || 0x202a <= c <= 0x202e || 0x2060 <= c <= 0x206f || 0xfe00 <= c <= 0xfe0f ||
           c == 0xfeff || 0xfff0 <= c <= 0xfff8 || 0x1d173 <= c <= 0x1d17a || 0xe0000 <= c <= 0xe0fff
end

# Whether an emoji sequence passes over `character` where it has something
# else, as HarfBuzz's ligatures do: what is ignorable, but not the
# zero-width non-joiner, nor what HarfBuzz hides outright, the tags of flags
# and the Mongolian variation selectors. The zero-width joiner is passed over.
function _skipped_in_sequence(character::Char)
    _is_ignorable(character) || return false
    c = UInt32(character)
    return !(c == 0x200c || 0xe0020 <= c <= 0xe007f || 0x180b <= c <= 0x180d || c == 0x180f)
end

# As `_choose_glyph`, for `character` followed by `selector`, U+FE0E or
# U+FE0F. Followed by U+FE0E, it is drawn with a plain glyph, if a face has
# one; followed by U+FE0F, with a color glyph, the first face's that has one,
# if `color` allows them. Otherwise faces are in their order.
function _choose_presented(font::Font, current::Int, character::Char, letter::Bool, color::Bool, selector::Char)
    following = selector
    if following === TEXT_PRESENTATION && color
        number, glyph = _choose_glyph(font, current, character, letter, false)
        glyph != 0 && return number, glyph
    elseif following === EMOJI_PRESENTATION && color && isvalid(character)
        code = UInt32(character)
        for (number, face) in enumerate(font.faces)
            glyph = _glyph_of(face, code)
            glyph != 0 && _is_color(face, glyph) && return number, glyph
        end
    end
    return _choose_glyph(font, current, character, letter, color)
end

# The ligature that `character`, and characters after it from `state` of
# `text` on, are drawn as: an emoji of a sequence of them (see gsub.jl). It
# is the first face's that has one for them, the longest of that face's:
# `(face, glyph, count)`, with the number of characters after `character`
# that it takes in; or a face of 0 for none.
function _match_ligature(font::Font, character::Char, text::StringOrView, state::Int)
    isvalid(character) || return 0, UInt32(0), 0
    code = UInt32(character)
    # The character after it, and the first after it that a sequence does
    # not pass over: what a sequence's next glyph can be, if at most one is
    # passed over between them. A face can have hundreds of sequences that
    # start with the same glyph.
    next = iterate(text, state)
    next === nothing && return 0, UInt32(0), 0
    after = next[1]
    beyond = after
    passed = 0
    while _skipped_in_sequence(beyond)
        next = iterate(text, next[2])
        next === nothing && break
        beyond = next[1]
        passed += 1
    end
    for (number, face) in enumerate(font.faces)
        isempty(face.ligatures) && continue
        glyph = _glyph_of(face, code)
        glyph == 0 && continue
        ligatures = get(face.ligatures, glyph, nothing)
        ligatures === nothing && continue
        first, then = _glyph_or_none(face, after), _glyph_or_none(face, beyond)
        for ligature in ligatures
            component = ligature.components[1]
            (passed > 1 || component == first || component == then) || continue
            count = _match_components(face, ligature.components, text, state)
            count > 0 && return number, ligature.glyph, count
        end
    end
    return 0, UInt32(0), 0
end

# `face`'s glyph for `character`, or one no glyph is if it is not a character.
_glyph_or_none(face::FontFace, character::Char) = isvalid(character) ? _glyph_of(face, UInt32(character)) : typemax(UInt32)

# Whether the characters from `state` of `text` on are `components`, glyphs
# of `face`: how many characters they are, or 0 if they are not. As HarfBuzz
# matches them, characters that the sequence passes over (see
# `_skipped_in_sequence`), such as a variation selector that the font's
# sequence does not have, are taken in where they are not a component; a
# component is never left out.
function _match_components(face::FontFace, components::Vector{UInt32}, text::StringOrView, state::Int)
    count = 0
    for component in components
        while true
            next = iterate(text, state)
            next === nothing && return 0
            character, state = next
            isvalid(character) || return 0
            count += 1
            _glyph_of(face, UInt32(character)) == component && break
            _skipped_in_sequence(character) || return 0
        end
    end
    return count
end
