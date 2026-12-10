# Color glyphs that are PNG images ('CBLC' and 'CBDT'), and reading PNG.

include("png_cases.jl")

@testset "reading PNG images" begin
    for (name, png, expected) in PNG_CASES
        @test FrontPane._decode_png(png, 0, length(png)) == (expected, 7, 5)
        # It can be anywhere in the file.
        @test FrontPane._decode_png([zeros(UInt8, 3); png; 0x00], 3, length(png)) == (expected, 7, 5)
    end
    png = PNG_CASES[1][2]
    @test FrontPane._decode_png(png, 0, length(png) - 1) !== nothing            # without its end
    # Damaged ones are not read, and nothing is read outside them.
    @test FrontPane._decode_png(png, 0, 20) === nothing                         # cut short
    @test FrontPane._decode_png(png, 1, length(png) - 1) === nothing            # not a PNG image
    @test FrontPane._decode_png(png, 0, length(png) + 1) === nothing            # past the end of the file
    @test FrontPane._decode_png(png, -1, 8) === nothing
    idat = findfirst(codeunits("IDAT"), png)[1]
    damaged = copy(png); damaged[idat + 6] ⊻= 0xff                              # compressed data
    @test FrontPane._decode_png(damaged, 0, length(damaged)) === nothing
    huge = copy(png); huge[17:20] .= (0x00, 0x00, 0x10, 0x00)                    # 4096 pixels wide
    @test FrontPane._decode_png(huge, 0, length(huge)) === nothing
    narrow = copy(png); narrow[20] = 0x06                                       # 6 pixels wide, as data for 7
    @test FrontPane._decode_png(narrow, 0, length(narrow)) === nothing
    for (at, value) in ((25, 0x07), (26, 0x05), (27, 0x01), (28, 0x01), (29, 0x02))   # bad header fields
        bad = copy(png); bad[at] = value
        @test FrontPane._decode_png(bad, 0, length(bad)) === nothing
    end
end

const NOTO_SUBSET = Font(cbdt_path("NotoColorEmoji.subset.ttf"))

@testset "a face's color bitmaps" begin
    face = NOTO_SUBSET.faces[1]
    @test [(s.ppem_x, s.ppem_y) for s in face.bitmaps] == [(109, 109)]
    @test sort!(collect(keys(face.bitmaps[1].glyphs))) == 1:5
    @test findall(face.color_glyphs) == 2:6
    # Boxes are the images', in design units, made bigger to whole ones:
    # 136 by 128 pixels of 109 to the em, 101 of them above the baseline.
    @test face.boxes[2] == (0, fld(-27 * 2048, 109), cld(136 * 2048, 109), cld(101 * 2048, 109))
    @test FrontPane._is_color(face, FrontPane._glyph_of(face, UInt32('8')))
    # Of two sizes, the box is the one around both; each glyph is drawn from
    # the smallest that is not smaller than the text, else the largest.
    face = Font(cbdt_path("NotoColorEmoji.subset.multiple_size_tables.ttf")).faces[1]
    @test [(s.ppem_x, s.ppem_y) for s in face.bitmaps] == [(210, 210), (109, 109)]
    @test face.boxes[2] == (0, fld(-27 * 2048, 109), cld(136 * 2048, 109), cld(101 * 2048, 109))
    for (size, ppem) in ((10, 109), (108.5, 109), (109, 109), (109.25, 210), (210, 210), (500, 210))
        strike, _ = FrontPane._bitmap_of(face.bitmaps, UInt32(1), Int64(FrontPane.font_size_key(size)))
        @test strike.ppem_y == ppem
    end
    @test FrontPane._bitmap_of(face.bitmaps, UInt32(6), Int64(FrontPane.font_size_key(20))) === nothing
    # Metrics in the index, not with the image; glyphs without one are their
    # outlines.
    for (file, glyphs) in (("cbdt-format19-index2.ttf", "ab"), ("cbdt-format19-index5.ttf", "ac"))
        face = Font(cbdt_path(file)).faces[1]
        @test [(s.ppem_x, s.ppem_y) for s in face.bitmaps] == [(10, 10)]
        for c in "abc"
            glyph = FrontPane._glyph_of(face, UInt32(c))
            @test FrontPane._is_color(face, glyph) == (c in glyphs)
            c in glyphs && @test face.boxes[glyph + 1] == (-100, -100, 100, 200)
        end
    end
    # A face whose tables are damaged has no bitmaps.
    data = read(cbdt_path("NotoColorEmoji.subset.ttf"))
    cblc = findfirst(codeunits("CBLC"), data)[1]
    offset = Int(ntoh(reinterpret(UInt32, data[cblc + 8:cblc + 11])[1]))
    damaged = copy(data)
    damaged[offset + 9:offset + 12] .= 0xff                  # a size whose index is past the end
    face = Font(damaged).faces[1]
    @test isempty(face.bitmaps) && isempty(face.color_glyphs)
    # One whose index of some of the images is damaged has the rest.
    array = offset + Int(ntoh(reinterpret(UInt32, data[offset + 9:offset + 12])[1]))
    @test ntoh(reinterpret(UInt32, data[offset + 17:offset + 20])[1]) == 2    # it has two
    damaged = copy(data)
    damaged[array + 13:array + 16] .= 0xff                   # the second, past the end
    face = Font(damaged).faces[1]
    @test 0 < length(face.bitmaps[1].glyphs) < 5
    @test count(face.color_glyphs) == length(face.bitmaps[1].glyphs)
end

@testset "rendering color bitmaps" begin
    for file in first.(CBDT_FONTS)
        font = Font(cbdt_path(file))
        face = font.faces[1]
        glyphs = UInt32.(findall(face.color_glyphs) .- 1)
        for size in (7, 13.5, 32, 109, 150)
            key = FrontPane.font_size_key(size)
            out = FrontPane.render_glyphs!(FrontPane.GlyphBitmaps(), face, key, glyphs)
            for (i, glyph) in enumerate(glyphs)
                _, _, width, height = FrontPane._glyph_box(face, glyph, Int64(key))
                @test (out.widths[i], out.heights[i]) == (width, height)
                pixels = out.pixels[out.offsets[i]:out.offsets[i] + width * height - 1]
                @test all(is_premultiplied, pixels)
                @test any(!iszero, pixels)
            end
        end
    end
    # At the size the images were made for, each pixel is one of the image:
    # the box has a row more above, which rounding the top of it up makes,
    # and a row and column more on the other sides.
    face = NOTO_SUBSET.faces[1]
    glyph = FrontPane._glyph_of(face, UInt32('8'))
    key = FrontPane.font_size_key(109)
    out = FrontPane.render_glyphs!(FrontPane.GlyphBitmaps(), face, key, [glyph])
    @test (out.widths[1], out.heights[1]) == (137, 130)
    pixel(x, y) = out.pixels[out.offsets[1] + 137 * (y + 1) + x]               # of the image
    @test pixel(68, 64) == RGBA{N0f8}(reinterpret.(N0f8, (0xfa, 0xfa, 0xfa, 0xff))...)   # as Pillow reads it
    @test pixel(57, 24) == texel_of_straight(64, 64, 64, 30)                    # (64, 64, 64, 30) to Pillow
    @test pixel(0, 0) == zero(RGBA{N0f8})
    b = face.bitmaps[1].glyphs[glyph]
    image, = FrontPane._decode_png(face.data, b.png, b.png_length)
    @test image[4(136 * 24 + 57) .+ (1:4)] == [64, 64, 64, 30]
    @test all(y -> out.pixels[out.offsets[1] .+ (137 * (y + 1)) .+ (0:135)] ==
                   [texel_of_straight(image[4(136y + x) .+ (1:4)]...) for x in 0:135], 0:127)
    # The same images, with another kind of index, are the same.
    other = Font(cbdt_path("NotoColorEmoji.subset.index_format3.ttf")).faces[1]
    @test FrontPane.render_glyphs!(FrontPane.GlyphBitmaps(), other, key, UInt32[1, 2, 3, 4, 5]).pixels ==
          FrontPane.render_glyphs!(FrontPane.GlyphBitmaps(), face, key, UInt32[1, 2, 3, 4, 5]).pixels
    # Scaled down to half, a pixel is the average of the four it covers, in
    # linear light with alpha multiplied in.
    half_key = FrontPane.font_size_key(54.5)
    half = FrontPane.render_glyphs!(FrontPane.GlyphBitmaps(), face, half_key, [glyph])
    left, top, width, height = FrontPane._glyph_box(face, glyph, Int64(half_key))
    linear(texel) = (FrontPane.SRGB_DECODED[reinterpret(texel.r) + 1], FrontPane.SRGB_DECODED[reinterpret(texel.g) + 1],
                     FrontPane.SRGB_DECODED[reinterpret(texel.b) + 1], Float32(texel.alpha))
    for (x, y) in ((20, 20), (40, 30), (30, 50), (5, 12), (60, 60))    # from the box's top left
        column, row = 2(left + x), round(Int, 2(101 / 2 - top + y))      # of the image
        four = [linear(texel_of_straight(image[4(136r + c) .+ (1:4)]...)) for r in row:row + 1, c in column:column + 1]
        expected = FrontPane._texel((sum(p[k] for p in four) / 4 for k in 1:4)...)
        got = half.pixels[half.offsets[1] + width * y + x]
        @test all(abs(Int(reinterpret(getfield(got, f))) - Int(reinterpret(getfield(expected, f)))) <= 1
                  for f in (:r, :g, :b, :alpha))
    end
    # An image that cannot be read draws nothing.
    data = read(cbdt_path("NotoColorEmoji.subset.ttf"))
    idat = b.png + findfirst(codeunits("IDAT"), data[b.png + 1:b.png + b.png_length])[1]
    data[idat + 5] ⊻= 0xff                  # the check of the header of its compressed data
    damaged = Font(data).faces[1]
    out = FrontPane.render_glyphs!(FrontPane.GlyphBitmaps(), damaged, key, [glyph])
    @test out.widths[1] == 137 && all(iszero, out.pixels)
end

@testset "laying out color bitmaps" begin
    font = Font(DEJAVU_SANS, NOTO_SUBSET)
    key = FrontPane.font_size_key(20)
    placed = Tuple[]
    FrontPane.layout_text((p...) -> push!(placed, p), font, "®", key)
    @test placed[1][1:3] == (1, FrontPane._glyph_of(DEJAVU_SANS.faces[1], UInt32('®')), false)
    placed = Tuple[]
    FrontPane.layout_text((p...) -> push!(placed, p), font, "®\ufe0f8\ufe0f", key)
    @test [p[1:3] for p in placed] == [(2, 0x3, true), (2, 0x1, true)]
    @test FrontPane.layout_text(Returns(nothing), Font(NOTO_SUBSET), "8", key) ==
          FrontPane._advance(NOTO_SUBSET.faces[1], UInt32(1), Int64(key))
end
