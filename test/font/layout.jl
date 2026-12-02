# Laying out and measuring text, from the font alone.

# Characters beyond ASCII that several tests use.
const ESH = string(Char(0x01aa))     # LATIN LETTER REVERSED ESH LOOP; DejaVu Sans has it, ExtraLight does not
const HAN = string(Char(0x4e2d))     # the CJK ideograph "middle", which no DejaVu face has

# The face of each glyph `layout_text` places for `text`: not of spaces, which
# have nothing to draw. What face a space takes shows in a neutral character
# after it, which stays in that face.
faces_of(font, text) =
    (out = Int[]; FrontPane.layout_text((face, glyph, pen, _...) -> push!(out, face),
                                          font, text, Int32(64 * 20)); out)

@testset "measuring text" begin
    font = DEJAVU_SANS
    line = font_metrics(font, 20).line_height
    @test measure_text(font, ""; size = 20) == (0, line)
    width, height = measure_text(font, "Hello"; size = 20)
    @test width > 0 && height == line
    # Advances add up, and are whole pixels, so the same letters are evenly spaced.
    @test measure_text(font, "HelloHello"; size = 20)[1] == 2 * width
    @test all(size -> isinteger(measure_text(font, "i"; size)[1]), 9:0.5:24)
    @test measure_text(font, "iiiiiii"; size = 13)[1] == 7 * measure_text(font, "i"; size = 13)[1]
    # They scale with the size, each rounded up by less than a pixel, or down
    # by less than a tenth of one.
    @test 2 * width - 5 <= measure_text(font, "Hello"; size = 40)[1] <= 2 * width + 1
    whole = FrontPane._whole_pixels
    @test whole.((0, 64, 70, 71, 127, 128, -32, -57, -58, -64), 64) == (0, 1, 1, 2, 2, 2, 0, 0, -1, -1)
    # Kerning pulls some pairs together.
    a, v = measure_text(font, "A"; size = 40)[1], measure_text(font, "V"; size = 40)[1]
    @test measure_text(font, "AV"; size = 40)[1] < a + v
    @test measure_text(font, "HH"; size = 40)[1] == 2 * measure_text(font, "H"; size = 40)[1]
    # Spaces take room without having a bitmap.
    @test measure_text(font, "a b"; size = 20)[1] > measure_text(font, "ab"; size = 20)[1]
    @test_throws ArgumentError measure_text(font, "x"; size = -3)
    # Another face measures differently.
    @test measure_text(Font(dejavu("DejaVuSansMono")), "Hello"; size = 20)[1] != width
end

@testset "missing characters" begin
    font = DEJAVU_SANS
    missing_box = measure_text(font, HAN; size = 20)[1]
    @test missing_box > 0
    # Characters no face has, and bytes that are not UTF-8, are the first
    # face's missing glyph.
    @test measure_text(font, String(UInt8[0xff]); size = 20)[1] == missing_box
    glyphs = UInt32[]
    FrontPane.layout_text((face, glyph, pen, _...) -> push!(glyphs, glyph), font,
                            "a$(HAN)" * String(UInt8[0xff]), Int32(64 * 20))
    @test glyphs[1] != 0 && glyphs[2:3] == [0, 0]
    @test faces_of(Font(Font(dejavu("DejaVuSans-ExtraLight")), font), HAN) == [1]
end

@testset "line breaks, tabs and control characters" begin
    font = DEJAVU_SANS
    m(text) = measure_text(font, text; size = 20)
    line = font_metrics(font, 20).line_height
    # Text is on one line: every kind of line break is laid out as a space,
    # "\r\n" as one, and the height is always one line's.
    for line_break in ("\n", "\r\n", "\r", "\v", "\f", string(Char(0x85)), string(Char(0x2028)), string(Char(0x2029)))
        @test m("ab" * line_break * "cd") == (m("ab cd")[1], line)
    end
    @test m("a\r\n\nb") == m("a\r\rb") == m("a  b")
    @test m("") == (0, line) && m("\n") == (m(" ")[1], line)
    # `place` is called for every glyph with something to draw: not for a
    # space or line break, a tab, or another control character.
    glyphs = UInt32[]
    text = string("a\r\nb\tc\0d", Char(0x2028))
    FrontPane.layout_text((face, glyph, _...) -> push!(glyphs, glyph), font, text, Int32(64 * 20))
    @test length(glyphs) == 4
    # A line break is a space in the face of the text before it.
    @test faces_of(Font(Font(dejavu("DejaVuSans-ExtraLight")), font), "$(ESH)\na") == [2, 1]
    @test faces_of(Font(Font(dejavu("DejaVuSans-ExtraLight")), font), "$(ESH)\n,") == [2, 2]

    # Tabs go to the next stop, four spaces apart from the start of the text.
    stop = 4 * m(" ")[1]
    @test m("\t")[1] == m("a\t")[1] == stop
    @test m("\t\t")[1] == m("a\tb\t")[1] == 2 * stop
    long = "abcdefghijklmnop"
    @test m(long * "\t")[1] == (fld(m(long)[1], stop) + 1) * stop
    @test m(long * "\n\t")[1] == m(long * " \t")[1]              # the line break is a space
    @test m("\tx")[1] == stop + m("x")[1]

    # Other control characters take no room and do not get in the way of kerning.
    @test m("a\0b\e\x7f")[1] == m("ab")[1]
    @test m("A\x01V")[1] == m("AV")[1] < m("A")[1] + m("V")[1]
    # A byte that is not UTF-8 is a box even where it looks like a control character.
    @test m(String(UInt8[0xc2]))[1] == m(HAN)[1] > 0
end

@testset "fallback" begin
    light, sans = Font(dejavu("DejaVuSans-ExtraLight")), DEJAVU_SANS
    font = Font(light, sans)
    # ExtraLight lacks `ESH`, which DejaVu Sans has.
    @test faces_of(font, "a$(ESH)a") == [1, 2, 1]
    @test faces_of(Font(sans, light), "a$(ESH)a") == [1, 1, 1]
    # Neutral characters stay in the face of the text before them if it has
    # them; letters go back to the first face that has them.
    @test faces_of(font, "$(ESH) a") == [2, 1]
    @test faces_of(font, "$(ESH) ,") == [2, 2]
    @test faces_of(font, "$(ESH), 0.a") == [2, 2, 2, 2, 1]
    @test faces_of(font, string(ESH, Char(0x00b2), Char(0x00bd), Char(0x2192), Char(0x20ac), 'a')) == [2, 2, 2, 2, 2, 1]        # numbers and symbols
    # Private-use characters follow the order of the faces: both have U+F400.
    @test faces_of(font, string(ESH, Char(0xf400))) == [2, 1]
    @test faces_of(font, string(ESH, Char(0xf0000))) == [2, 1]               # neither has it: a box
    @test FrontPane._neutral(Char(0x10fffd)) == FrontPane._neutral(Char(0xe000)) == false
    @test faces_of(font, ", $(ESH)") == [1, 2]                   # nothing before: the first face
    @test faces_of(font, "a $(ESH)") == [1, 2]
    # Combining marks stay with the letter they are on, if its face has them.
    @test faces_of(font, string(ESH, Char(0x0301), 'a', Char(0x0301))) == [2, 2, 1, 1]
    # ... and come from another face if it does not (ExtraLight lacks U+0318).
    @test faces_of(font, string('a', Char(0x0318))) == [1, 2]
    # A line break counts as a space here too.
    @test faces_of(font, "$(ESH)\n a") == [2, 1]
    @test faces_of(font, "$(ESH)\n ,") == [2, 2]
    # Each face's glyphs are measured in that face.
    @test measure_text(font, ESH; size = 20) == measure_text(sans, ESH; size = 20)
    @test measure_text(font, "Hello"; size = 20) == measure_text(light, "Hello"; size = 20)
    @test measure_text(font, "Hello $(ESH)"; size = 20)[1] ==
          measure_text(light, "Hello "; size = 20)[1] + measure_text(sans, ESH; size = 20)[1]
end

@testset "pen positions" begin
    font = DEJAVU_SANS
    key = Int32(64 * 20)
    pens(text) = FrontPane.text_pens!(Float64[9.0], font, text, key)
    m(text) = measure_text(font, text; size = 20)[1]
    @test pens("") == [0]
    # Bytes that are not UTF-8 are laid out too, as missing glyphs: overlong
    # forms, surrogates, bytes that start nothing.
    for bytes in ([0xc0, 0x80, 0x61], [0xe0, 0x80, 0x80], [0xed, 0xa0, 0x80], [0xff, 0x61], [0xf4, 0x90, 0x80, 0x80])
        text = String(copy(bytes))
        @test length(pens(text)) == length(text) + 1 && pens(text)[end] == m(text) > 0
    end
    @test all(FrontPane._is_letter(c) == isletter(c) for c in Char(0):Char(0x3000))
    # One for every character, then the width.
    for text in ("Hello", "AVA", "a b", "a\tb\t", "x\r\ny", string("a\0b", Char(0x2028), 'c'))
        p = pens(text)
        @test length(p) == length(text) + 1
        @test p[1] == 0 && p[end] == m(text) && issorted(p)
    end
    # Without kerning, each is the width of the text before it.
    @test pens("ii i") == [m(first("ii i", i)) for i in 0:4]
    # A tab ends at its stop; what takes no room shares the next position.
    @test pens("a\tb")[3] == 4 * m(" ")
    p = pens("x\r\ny")
    @test p[2] < p[3] == p[4] < p[5]
    p = pens(string('e', Char(0x0301), 'e'))
    @test p[2] == p[3] == m("e")
    # Which characters are part of the one before: a mark on a letter, and
    # the line feed of a "\r\n".
    joined(text) = (out = Bool[true]; FrontPane.text_pens!(Float64[], out, font, text, key); out)
    @test joined("") == [] && joined("ab c") == [false, false, false, false]
    @test joined("e\u0301\u0302e") == [false, true, true, false]
    @test joined("x\r\ny\n") == [false, false, true, false, false]
    # A mark with no letter before it is on a dotted circle, which takes room.
    for text in ("\u0301e", "e\t\u0301e")
        p = pens(text)
        @test joined(text)[end - 1:end] == [false, false] && p[end] - p[end - 1] == m("e")
        @test p[end - 1] - p[end - 2] == m("\u25cc") > 0
    end
    @test joined("e \u0301e") == [false, false, true, false]      # after a space it is on the space
    @test joined("\u0301\u0302") == [false, true] && m("\u0301\u0302") == m("\u25cc")
    glyphs = UInt32[]
    FrontPane.layout_text((face, glyph, _...) -> push!(glyphs, glyph), font, "\u0301", key)
    @test glyphs == [FrontPane._glyph_index(font.faces[1].charmap, UInt32(c)) for c in "\u25cc\u0301"]
    # Kerning: a letter's position is after it, a control character's before it.
    p = pens("A\x01V")
    @test p[2] == m("A") > p[3] == m("AV") - m("V")
    # The same pens as the letters `layout_text` places: a letter's bitmap is
    # where its box is from the pen.
    origins = Int[]
    FrontPane.layout_text(font, "AVa b", key) do face, glyph, x, y, w, h
        push!(origins, x - FrontPane._glyph_box(font.faces[face], glyph, Int64(key))[1])
    end
    @test origins == pens("AVa b")[[1, 2, 3, 5]]
end
