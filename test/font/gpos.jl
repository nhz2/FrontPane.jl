# Kerning and marks from the 'GPOS' table. The expected numbers are
# HarfBuzz's for DejaVu Sans, in design units (2048 to the em).

using FrontPane: SfntTable, NO_MARKS, SCRIPT_DEFAULT, SCRIPT_LATIN, SCRIPT_GREEK

@testset "reading coverage and class tables" begin
    table(bytes) = SfntTable(bytes, 0, length(bytes), "test")
    words(xs...) = reduce(vcat, [[UInt8(x >> 8), UInt8(x & 0xff)] for x in xs])
    index(coverage, glyphs) = [FrontPane._coverage_index(coverage, UInt32(g)) for g in glyphs]
    class(classes, glyphs) = [FrontPane._glyph_class(classes, UInt32(g)) for g in glyphs]
    # A list of glyphs, joined into ranges where they follow each other.
    coverage = FrontPane._read_coverage(table(words(1, 4, 5, 6, 7, 10)), 0)
    @test index(coverage, (4, 5, 7, 10, 11)) == [-1, 0, 2, 3, -1]
    @test length(coverage.starts) == 2
    # Ranges, each with the index of its first glyph.
    coverage = FrontPane._read_coverage(table(words(2, 2, 3, 5, 0, 20, 21, 3)), 0)
    @test index(coverage, (2, 3, 5, 6, 20, 21, 22)) == [-1, 0, 2, -1, 3, 4, -1]
    # Classes from a first glyph on, or by ranges; any other glyph is in class 0.
    @test class(FrontPane._read_classes(table(words(1, 10, 3, 1, 1, 0)), 0), 9:13) == [0, 1, 1, 0, 0]
    @test class(FrontPane._read_classes(table(words(2, 2, 5, 6, 2, 7, 9, 3)), 0), 4:10) == [0, 2, 2, 3, 3, 3, 0]
    @test_throws ArgumentError FrontPane._read_coverage(table(words(3, 0)), 0)
    @test_throws ArgumentError FrontPane._read_coverage(table(words(1, 5, 1)), 0)    # cut short
end

@testset "kerning and marks from GPOS" begin
    face = DEJAVU_SANS.faces[1]
    g(c) = FrontPane._glyph_index(face.charmap, UInt32(c))
    @test face.units_per_em == 2048 && !isempty(face.lookups) && all(face.gpos_kerning)
    kern(a, b) = FrontPane._kerning(face, SCRIPT_LATIN, g(a), NO_MARKS, g(b))
    @test (kern('A', 'V'), kern('T', 'e'), kern('Y', 'o'), kern('L', 'T'), kern('A', 'v')) ==
          (-131, -348, -272, -282, -120)
    @test kern('H', 'H') == 0
    @test FrontPane._is_mark(face, g(Char(0x0301))) && !FrontPane._is_mark(face, g('e'))

    # Where each of `marks` goes on `letter`, one after the other: whether it
    # is attached, and where from the letter's origin. One that is not stays
    # at the pen.
    function marks_on(script, letter, marks...)
        recent, out = NO_MARKS, Tuple{Bool,Int,Int}[]
        for mark in marks
            attached, x, y = FrontPane._attach_mark(face, script, g(letter), recent, g(mark))
            attached || ((x, y) = (FrontPane._advance_units(face, g(letter)), 0))
            recent = FrontPane._push_mark(recent, g(mark), x, y)
            push!(out, (attached, x, y))
        end
        return out
    end
    @test marks_on(SCRIPT_GREEK, Char(0x03bb), Char(0x0307)) == [(true, 1154, 373)]       # a dot above lambda
    @test marks_on(SCRIPT_LATIN, 'x', Char(0x0300)) == [(true, 1122, 0)]
    # DejaVu attaches marks below c with cedilla by a mark-to-ligature lookup.
    @test marks_on(SCRIPT_LATIN, Char(0x00e7), Char(0x0316)) == [(true, 1190, -429)]
    # Its mark-to-base lookup comes after its mark-to-mark one, so it decides:
    # both marks go on the letter.
    @test marks_on(SCRIPT_LATIN, 'e', Char(0x030a), Char(0x0300)) == [(true, 1174, 0), (true, 1174, 0)]
    # Digits have no script, and DejaVu attaches no marks in the default one.
    @test marks_on(SCRIPT_DEFAULT, '0', Char(0x0300)) == [(false, 1303, 0)]
    # Letters choose the script.
    @test map(FrontPane._script, ('a', Char(0x00e7), Char(0x03bb), Char(0x0436), Char(0x4e2d), '1', ' ', Char(0x0301))) ==
          (2, 2, 3, 4, 1, 0, 0, 0)
end

@testset "laying out marks" begin
    font = DEJAVU_SANS
    face = font.faces[1]
    g(c) = FrontPane._glyph_index(face.charmap, UInt32(c))
    # Each glyph's face, number, and origin from the start of the text on the
    # baseline: the corner of its bitmap, less where the corner is from the
    # origin.
    function placed(font, text; size = 64)
        local glyphs = Tuple{Int,UInt32,Int,Int}[]
        key = FrontPane.font_size_key(size)
        width = FrontPane.layout_text(font, text, key) do f, glyph, _, x, y, w, h
            left, top = FrontPane._glyph_box(font.faces[f], glyph, Int64(key))
            push!(glyphs, (f, glyph, x - left, y - top))
        end
        return width, glyphs
    end
    # At 64 pixels a design unit is 1/32 pixel. The mark takes no room, and is
    # drawn where it attaches, to the nearest pixel from the letter.
    width, out = placed(font, string(Char(0x03bb), Char(0x0307)))
    advance = FrontPane._advance(face, g(Char(0x03bb)), Int64(64 * 64))
    @test width == advance
    @test out == [(1, g(Char(0x03bb)), 0, 0), (1, g(Char(0x0307)), round(Int, 1154 / 32), round(Int, 373 / 32))]
    # The same pixels from the letter wherever the letter is.
    _, after = placed(font, string("AV", Char(0x03bb), Char(0x0307)))
    @test after[4][3] - after[3][3] == out[2][3] && after[4][4] == out[2][4]
    # A mark from another face than its letter's is drawn at the pen.
    width, out = placed(Font(Font(dejavu("DejaVuSans-ExtraLight")), font), string('a', Char(0x0318)))
    @test [o[1] for o in out] == [1, 2] && out[2][3:4] == (width, 0)
    # A mark that has a width of its own, and does not attach to what is
    # before it, is drawn in that width back from the pen: on the character
    # before it, not on the one after.
    mono = FrontPane.JULIAMONO
    width, out = placed(mono, "\"\u0302a")
    @test FrontPane._advance_units(mono.faces[1], out[2][2]) > 0
    @test out[2][3:4] == (0, 0) && out[3][3] == width ÷ 2
    # Marks do not count toward the width.
    @test measure_text(font, string('e', Char(0x0301), 'e', Char(0x0300), Char(0x0323)); size = 20) == measure_text(font, "ee"; size = 20)
end

@testset "a damaged GPOS table" begin
    # The table directory says the 'GPOS' table is 10 bytes long, so reading
    # its lists runs past its end.
    bytes = read(dejavu("DejaVuSans"))
    records = 13 .+ 16 .* (0:(Int(bytes[5]) << 8 | bytes[6]) - 1)
    record = records[findfirst(i -> bytes[i:i + 3] == codeunits("GPOS"), records)]
    bytes[record + 12:record + 15] .= (0x00, 0x00, 0x00, 0x0a)
    font = Font(bytes)
    @test isempty(font.faces[1].lookups) && !any(font.faces[1].gpos_kerning)
    # The font still works, with the kerning of its 'kern' table.
    m(text) = measure_text(font, text; size = 40)[1]
    @test m("AV") < m("A") + m("V")
end
