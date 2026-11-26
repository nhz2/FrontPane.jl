# Laying out and measuring text, from the font alone.

# Characters beyond ASCII that several tests use.
const ESH = "\u01aa"     # LATIN LETTER REVERSED ESH LOOP; DejaVu Sans has it, ExtraLight does not
const HAN = "\u4e2d"     # the CJK ideograph "middle", which no DejaVu face has

# The face of each character `_layout` places for `text`.
faces_of(font, text; multiline = true) =
    (out = Int[]; OpenWindows._layout((face, glyph, pen, line) -> push!(out, face),
                                      font, text, Int32(64 * 20), multiline); out)

@testset "measuring text" begin
    font = default_font()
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
    whole = OpenWindows._whole_pixels
    @test whole.((0, 64, 70, 71, 127, 128, -32, -57, -58, -64), 64) == (0, 1, 1, 2, 2, 2, 0, 0, -1, -1)
    # Kerning pulls some pairs together.
    a, v = measure_text(font, "A"; size = 40)[1], measure_text(font, "V"; size = 40)[1]
    @test measure_text(font, "AV"; size = 40)[1] < a + v
    @test measure_text(font, "HH"; size = 40)[1] == 2 * measure_text(font, "H"; size = 40)[1]
    # Lines: the widest one counts, and every line has the same height.
    @test measure_text(font, "Hello\nHi"; size = 20) == (width, 2 * line)
    @test measure_text(font, "Hi\nHello\n"; size = 20) == (width, 3 * line)
    # Spaces take room without having a bitmap.
    @test measure_text(font, "a b"; size = 20)[1] > measure_text(font, "ab"; size = 20)[1]
    @test_throws ArgumentError measure_text(font, "x"; size = -3)
    # Another face measures differently.
    @test measure_text(Font(dejavu("DejaVuSansMono")), "Hello"; size = 20)[1] != width
end

@testset "missing characters" begin
    font = default_font()
    missing_box = measure_text(font, HAN; size = 20)[1]
    @test missing_box > 0
    # Characters no face has, and bytes that are not UTF-8, are the first
    # face's missing glyph.
    @test measure_text(font, String(UInt8[0xff]); size = 20)[1] == missing_box
    glyphs = UInt32[]
    OpenWindows._layout((face, glyph, pen, line) -> push!(glyphs, glyph), font,
                        "a$(HAN)" * String(UInt8[0xff]), Int32(64 * 20), true)
    @test glyphs[1] != 0 && glyphs[2:3] == [0, 0]
    @test faces_of(Font(Font(dejavu("DejaVuSans-ExtraLight")), font), HAN) == [1]
end

@testset "line breaks, tabs and control characters" begin
    font = default_font()
    m(text) = measure_text(font, text; size = 20)
    two_lines = m("ab\ncd")
    @test two_lines[2] == 2 * m("ab")[2]
    # Every kind of line break, and "\r\n" as one.
    for line_break in ("\r\n", "\r", "\v", "\f", "\u85", "\u2028", "\u2029")
        @test m("ab" * line_break * "cd") == two_lines
    end
    @test m("a\r\rb")[2] == m("a\n\r\nb")[2] == m("a\n\nb")[2]     # two breaks: three lines
    @test m("a\r\n")[2] == m("a\n")[2]
    # `place` is called once for every character, with face 0 for those that
    # draw nothing, and the line each is on.
    calls = Tuple{Int,Int}[]
    OpenWindows._layout((face, glyph, pen, line) -> push!(calls, (face, line)), font,
                        "a\r\nb\tc\0d\u2028", Int32(64 * 20), true)
    @test calls == [(1, 0), (0, 0), (0, 1), (1, 1), (0, 1), (1, 1), (0, 1), (1, 1), (0, 1)]

    # Tabs go to the next stop, four spaces apart from the start of the line.
    stop = 4 * m(" ")[1]
    @test m("\t")[1] == m("a\t")[1] == stop
    @test m("\t\t")[1] == m("a\tb\t")[1] == 2 * stop
    long = "abcdefghijklmnop"
    @test m(long * "\t")[1] == (fld(m(long)[1], stop) + 1) * stop
    @test m(long * "\n\t")[1] == m(long)[1]                     # a new line starts from 0
    @test m("\tx")[1] == stop + m("x")[1]

    # Other control characters take no room and do not get in the way of kerning.
    @test m("a\0b\e\x7f")[1] == m("ab")[1]
    @test m("A\x01V")[1] == m("AV")[1] < m("A")[1] + m("V")[1]
    # A byte that is not UTF-8 is a box even where it looks like a control character.
    @test m(String(UInt8[0xc2]))[1] == m(HAN)[1] > 0
end

@testset "measuring text on one line" begin
    font = default_font()
    m(text) = measure_text(font, text; size = 20)
    one(text) = measure_text_line(font, text; size = 20)
    line = font_metrics(font, 20).line_height
    # Line breaks are spaces, "\r\n" one of them, and the height is one line.
    for line_break in ("\n", "\r\n", "\r", "\v", "\f", "\u85", "\u2028", "\u2029")
        @test one("ab" * line_break * "cd") == (m("ab cd")[1], line)
    end
    @test one("a\r\n\nb") == one("a  b")
    @test one("") == (0, line) && one("\n") == (m(" ")[1], line)
    # Otherwise the same as `measure_text`: tabs, control characters, kerning.
    for text in ("Hello", "a\tb", "A\0V", "AV")
        @test one(text) == m(text)
    end
    # Every character is still placed once; a line break is a space in the
    # face of the text before it.
    @test faces_of(font, "a\r\nb"; multiline = false) == [1, 1, 0, 1]
    fallback = Font(Font(dejavu("DejaVuSans-ExtraLight")), font)
    @test faces_of(fallback, "$(ESH)\na"; multiline = false) == [2, 2, 1]
    @test faces_of(fallback, "$(ESH)\na") == [2, 0, 1]
end

@testset "fallback" begin
    light, sans = Font(dejavu("DejaVuSans-ExtraLight")), default_font()
    font = Font(light, sans)
    # ExtraLight lacks `ESH`, which DejaVu Sans has.
    @test faces_of(font, "a$(ESH)a") == [1, 2, 1]
    @test faces_of(Font(sans, light), "a$(ESH)a") == [1, 1, 1]
    # Neutral characters stay in the face of the text before them if it has
    # them; letters go back to the first face that has them.
    @test faces_of(font, "$(ESH) a") == [2, 2, 1]
    @test faces_of(font, "$(ESH), 0.a") == [2, 2, 2, 2, 2, 1]
    @test faces_of(font, "$(ESH)\u00b2\u00bd\u2192\u20aca") == [2, 2, 2, 2, 2, 1]        # numbers and symbols
    # Private-use characters follow the order of the faces: both have U+F400.
    @test faces_of(font, "$(ESH)\uf400") == [2, 1]
    @test faces_of(font, "$(ESH)\Uf0000") == [2, 1]               # neither has it: a box
    @test OpenWindows._neutral('\U10fffd') == OpenWindows._neutral('\ue000') == false
    @test faces_of(font, " $(ESH)") == [1, 2]                    # nothing before: the first face
    @test faces_of(font, "a $(ESH)") == [1, 1, 2]
    # Combining marks stay with the letter they are on, if its face has them.
    @test faces_of(font, "$(ESH)\u0301a\u0301") == [2, 2, 1, 1]
    # ... and come from another face if it does not (ExtraLight lacks U+0318).
    @test faces_of(font, "a\u0318") == [1, 2]
    # The face carries over to the next line (the newline itself draws nothing).
    @test faces_of(font, "$(ESH)\n a") == [2, 0, 2, 1]
    # Each face's glyphs are measured in that face.
    @test measure_text(font, ESH; size = 20) == measure_text(sans, ESH; size = 20)
    @test measure_text(font, "Hello"; size = 20) == measure_text(light, "Hello"; size = 20)
    @test measure_text(font, "Hello $(ESH)"; size = 20)[1] ==
          measure_text(light, "Hello "; size = 20)[1] + measure_text(sans, ESH; size = 20)[1]
end
