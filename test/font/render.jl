# Rendering glyphs with FreeType.

using OpenWindows: GlyphBitmaps, render_glyphs!

glyphs_of(font, text) = UInt32[OpenWindows._glyph_index(font.faces[1].charmap, UInt32(c)) for c in text]

@testset "rendering glyphs" begin
    font = default_font()
    face = font.faces[1]
    glyphs = glyphs_of(font, "Hxg ")
    out = render_glyphs!(GlyphBitmaps(), face, Int32(24 * 64), glyphs)
    @test length(out.offsets) == length(out.widths) == length(out.tops) == 4
    @test all(>(0), out.widths[1:3]) && all(>(0), out.heights[1:3])
    @test out.widths[4] == out.heights[4] == 0                  # a space has nothing to draw
    @test length(out.pixels) == sum(out.widths .* out.heights)
    @test out.offsets[1] == 1 && out.offsets[2] == 1 + out.widths[1] * out.heights[1]
    # The H stands on the baseline, the g goes below it, the x is shorter.
    @test out.tops[1] > out.tops[2] > 0
    @test out.tops[3] < out.heights[3]
    # Solid strokes reach full coverage.
    @test any(==(0xff), out.pixels[1:out.widths[1] * out.heights[1]])

    # A batch is the same as one glyph at a time, and `out` is reused.
    for i in 1:3
        one = render_glyphs!(GlyphBitmaps(), face, Int32(24 * 64), glyphs[i:i])
        range = out.offsets[i]:out.offsets[i] + out.widths[i] * out.heights[i] - 1
        @test one.pixels == out.pixels[range]
        @test (one.widths[1], one.heights[1], one.lefts[1], one.tops[1]) ==
              (out.widths[i], out.heights[i], out.lefts[i], out.tops[i])
    end
    # Bigger at a bigger size.
    big = render_glyphs!(GlyphBitmaps(), face, Int32(48 * 64), glyphs[1:1])
    @test 1.8 * out.heights[1] <= big.heights[1] <= 2.2 * out.heights[1]

    again = copy(out.pixels)
    @test render_glyphs!(out, face, Int32(24 * 64), glyphs).pixels == again
    @test isempty(render_glyphs!(out, face, Int32(24 * 64), UInt32[]).widths)

    # The missing glyph is a box; glyphs the face does not have are refused.
    @test render_glyphs!(GlyphBitmaps(), face, Int32(24 * 64), UInt32[0]).widths[1] > 0
    @test_throws ArgumentError render_glyphs!(out, face, Int32(24 * 64), UInt32[face.glyph_count])
end

@testset "rendering a face of a collection" begin
    sans, serif = read(dejavu("DejaVuSans")), read(dejavu("DejaVuSerif"))
    second = Font(font_collection(sans, serif); index = 1)
    alone = Font(serif)
    glyphs = glyphs_of(alone, "Rag")
    a = render_glyphs!(GlyphBitmaps(), second.faces[1], Int32(30 * 64), glyphs)
    b = render_glyphs!(GlyphBitmaps(), alone.faces[1], Int32(30 * 64), glyphs)
    @test a.pixels == b.pixels && a.widths == b.widths && a.tops == b.tops
end
