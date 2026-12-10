# Rendering glyphs with FreeType.

using FrontPane: GlyphBitmaps, render_glyphs!

glyphs_of(font, text) = UInt32[FrontPane._glyph_index(font.faces[1].charmap, UInt32(c)) for c in text]

@testset "rendering glyphs" begin
    font = JULIAMONO
    face = font.faces[1]
    glyphs = glyphs_of(font, "Hxg ")
    out = render_glyphs!(GlyphBitmaps(), face, Int32(24 * 64), glyphs)
    @test length(out.offsets) == length(out.widths) == length(out.heights) == 4
    @test all(>(0), out.widths[1:3]) && all(>(0), out.heights[1:3])
    @test out.widths[4] == out.heights[4] == 0                  # a space has nothing to draw
    @test length(out.pixels) == sum(out.widths .* out.heights)
    @test out.offsets[1] == 1 && out.offsets[2] == 1 + out.widths[1] * out.heights[1]
    # The H stands on the baseline, the g goes below it, the x is shorter.
    tops = Int[]
    FrontPane.layout_text((f, glyph, _, x, y, w, h) -> push!(tops, y), font, "Hxg", Int32(24 * 64))
    @test tops[1] > tops[2] > 0
    @test tops[3] < out.heights[3]
    # Solid strokes reach full coverage. A plain glyph is white, with its
    # coverage as alpha.
    @test any(p -> p.alpha == 1, out.pixels[1:out.widths[1] * out.heights[1]])
    @test all(p -> p == FrontPane._coverage_texel(reinterpret(p.alpha)), out.pixels)
    @test FrontPane._coverage_texel(0x80) == RGBA{N0f8}(reinterpret.(N0f8, (0xbc, 0xbc, 0xbc, 0x80))...)

    # A batch is the same as one glyph at a time, and `out` is reused.
    for i in 1:3
        one = render_glyphs!(GlyphBitmaps(), face, Int32(24 * 64), glyphs[i:i])
        range = out.offsets[i]:out.offsets[i] + out.widths[i] * out.heights[i] - 1
        @test one.pixels == out.pixels[range]
        @test (one.widths[1], one.heights[1]) == (out.widths[i], out.heights[i])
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

@testset "layout gives the bitmaps' boxes" begin
    text = string("Hxg ÅÉij,;@(Ǆ)", 'e', Char(0x0301), Char(0x03bb), Char(0x0307), Char(0x4e2d))
    for path in (JULIAMONO_PATH, dejavu.(("DejaVuSans", "DejaVuSerif-Italic", "DejaVuSansMono-Bold", "DejaVuSans-ExtraLight"))...)
        font = Font(path)
        face = font.faces[1]
        for size in (6, 9.5, 11, 12.5, 16, 23.75, 48, 200)
            key = FrontPane.font_size_key(size)
            placed = Tuple{UInt32,Int,Int}[]
            FrontPane.layout_text(font, text, key) do f, glyph, _, x, y, w, h
                push!(placed, (glyph, w, h))
            end
            out = render_glyphs!(GlyphBitmaps(), face, key, first.(placed))
            for (i, (glyph, w, h)) in enumerate(placed)
                @test (out.widths[i], out.heights[i]) == (w, h)
            end
        end
    end
    # Glyphs with nothing to draw have empty boxes, without FreeType.
    font = DEJAVU_SANS
    placed = UInt32[]
    FrontPane.layout_text((f, glyph, _...) -> push!(placed, glyph), font,
                            " \ta" * string(Char(0x2003)), Int32(20 * 64))
    @test placed == glyphs_of(font, "a")             # ... and are not placed
    spaces = glyphs_of(font, "  ")
    @test render_glyphs!(GlyphBitmaps(), font.faces[1], Int32(20 * 64), spaces).widths == [0, 0]
end

@testset "rendering a face of a collection" begin
    sans, serif = read(dejavu("DejaVuSans")), read(dejavu("DejaVuSerif"))
    second = Font(font_collection(sans, serif); index = 1)
    alone = Font(serif)
    glyphs = glyphs_of(alone, "Rag")
    a = render_glyphs!(GlyphBitmaps(), second.faces[1], Int32(30 * 64), glyphs)
    b = render_glyphs!(GlyphBitmaps(), alone.faces[1], Int32(30 * 64), glyphs)
    @test a.pixels == b.pixels && a.widths == b.widths && a.heights == b.heights
end
