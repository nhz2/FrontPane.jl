# Color glyphs ('COLR' version 0), with Mozilla's Twemoji.

using FrontPane: GlyphBitmaps, render_glyphs!

const TWEMOJI = Font(twemoji_path())
emoji_glyph(c) = FrontPane._glyph_of(TWEMOJI.faces[1], UInt32(c))

# Everything `layout_text` passes to `place` for `text`, glyph after glyph.
function placed_glyphs(font, text, key)
    out = Tuple{Int,UInt32,Bool,Int,Int,Int,Int}[]
    FrontPane.layout_text((p...) -> push!(out, p), font, text, key)
    return out
end

# The bytes of the font file `data`, with every layer of glyph `base` in
# palette color `color`.
function recolor_layers(data::Vector{UInt8}, base::Integer, color::Integer)
    u16(at) = Int(data[at + 1]) << 8 | Int(data[at + 2])           # `at` counts from 0
    u32(at) = u16(at) << 16 | u16(at + 2)
    colr = only(u32(12 + 16i + 8) for i in 0:u16(4) - 1 if data[12 + 16i + 1:12 + 16i + 4] == codeunits("COLR"))
    bases, layers = colr + u32(colr + 4), colr + u32(colr + 8)
    out = copy(data)
    for b in 0:u16(colr + 2) - 1
        record = bases + 6b
        u16(record) == base || continue
        for l in u16(record + 2):u16(record + 2) + u16(record + 4) - 1
            out[layers + 4l + 3], out[layers + 4l + 4] = color >> 8, color & 0xff
        end
    end
    out == data && error("glyph $base has no layers")
    return out
end

@testset "a face's color glyphs" begin
    face = TWEMOJI.faces[1]
    @test count(face.color_glyphs) == 3689 && length(face.color_glyphs) == face.glyph_count
    @test isempty(JULIAMONO.faces[1].color_glyphs) && isempty(DEJAVU_SANS.faces[1].color_glyphs)
    for c in ('😀', '❤', '©', '👍')
        @test FrontPane._is_color(face, emoji_glyph(c))
    end
    # The blank digits for keycaps, and the variation selector, are plain glyphs.
    for c in ('0', '#', '\ufe0f')
        @test !FrontPane._is_color(face, emoji_glyph(c))
    end
    # The emoji of this font have no outlines of their own: their boxes are
    # those around their layers.
    smile = emoji_glyph('😀')
    @test FrontPane._outline_boxes(face.outlines)[smile + 1] == (0, 0, 0, 0)
    @test face.boxes[smile + 1] != (0, 0, 0, 0)
end

@testset "glyphs with a layer in the color of the text are not in color" begin
    data = read(twemoji_path())
    heart, smile = emoji_glyph('❤'), emoji_glyph('😀')
    key = FrontPane.font_size_key(32)
    for color in (0xffff, 5000)         # the text's color, and one the palette does not have
        font = Font(recolor_layers(data, heart, color))
        face = font.faces[1]
        @test !FrontPane._is_color(face, heart) && FrontPane._is_color(face, smile)
        # The heart is its own outline, which in this font is nothing.
        @test face.boxes[heart + 1] == (0, 0, 0, 0)
        @test [p[2] for p in placed_glyphs(font, "❤😀", key)] == [smile]
    end
end

@testset "laying out color glyphs" begin
    font = Font(JULIAMONO, TWEMOJI)
    key = FrontPane.font_size_key(32)
    placed = placed_glyphs(font, "a😀❤b", key)
    # The heart is neutral, and stays in the face of the text, which an emoji
    # does not change, unless it is asked for as an emoji.
    @test [(p[1], p[3]) for p in placed] == [(1, false), (2, true), (1, false), (1, false)]
    placed = placed_glyphs(font, "a😀❤\ufe0fb", key)
    @test [(p[1], p[3]) for p in placed] == [(1, false), (2, true), (2, true), (1, false)]
    # A color glyph's box is the box around its layers', scaled.
    face = TWEMOJI.faces[1]
    x0, y0, x1, y1 = face.boxes[emoji_glyph('😀') + 1]
    s(v) = FrontPane._scale_units(v, Int64(key), face)
    tight = (fld(s(x0), 64), cld(s(y1), 64), cld(s(x1), 64) - fld(s(x0), 64), cld(s(y1), 64) - fld(s(y0), 64))
    @test FrontPane._glyph_box(face, emoji_glyph('😀'), Int64(key)) == tight
    @test measure_ink(TWEMOJI, "😀"; size = 32) ==
          PixelRect(tight[1], Int(font_metrics(TWEMOJI, 32).ascent) - tight[2], tight[3], tight[4])

    # Pictographs are in the order of the faces, whatever the text around
    # them; other symbols stay in the face of the text.
    smile = FrontPane._glyph_of(DEJAVU_SANS.faces[1], UInt32('\U1f600'))
    @test smile != 0
    @test [p[1:3] for p in placed_glyphs(Font(TWEMOJI, DEJAVU_SANS), "a\U1f600", key)][2] ==
          (1, emoji_glyph('\U1f600'), true)
    @test [p[1:3] for p in placed_glyphs(Font(DEJAVU_SANS, TWEMOJI), "a\U1f600", key)][2] == (1, smile, false)
    @test [p[1] for p in placed_glyphs(Font(TWEMOJI, DEJAVU_SANS), "a©", key)] == [2, 2]

    # The digits after an emoji are not the emoji font's blank ones, for
    # keycaps, but those of a face that draws them.
    @test [p[1] for p in placed_glyphs(font, "😀10#", key)] == [2, 1, 1, 1]
    @test [p[1] for p in placed_glyphs(Font(TWEMOJI, JULIAMONO), "10😀", key)] == [2, 2, 1]
    @test measure_text(font, "😀10"; size = 32)[1] ==
          measure_text(TWEMOJI, "😀"; size = 32)[1] + measure_text(JULIAMONO, "10"; size = 32)[1]
    # A character that no face draws is still the first face's that has it,
    # or, neutral, the current face's, so that a zero-width joiner between
    # emoji stays in their face.
    @test FrontPane._choose_glyph(Font(TWEMOJI, JULIAMONO), 0, '\ufe0f') == (1, emoji_glyph('\ufe0f'))
    @test FrontPane._choose_glyph(font, 2, '\u200d') == (2, emoji_glyph('\u200d'))
end

const PLAIN = FrontPane.LayoutOptions(color = false)

@testset "laying out without color glyphs" begin
    key = FrontPane.font_size_key(32)
    copyright = FrontPane._glyph_of(JULIAMONO.faces[1], UInt32('©'))
    # A character whose glyph is in color is taken from the next face that
    # has a plain one ...
    font = Font(TWEMOJI, JULIAMONO)
    @test [p[1:3] for p in placed_glyphs(font, "©", key)] == [(1, emoji_glyph('©'), true)]
    placed = Tuple{Int,UInt32,Bool}[]
    FrontPane.layout_text((p...) -> push!(placed, p[1:3]), font, "©", key, PLAIN)
    @test placed == [(2, copyright, false)]
    # ... and is the missing glyph box when no face has one. JuliaMono has a
    # plain heart, but no grinning face.
    font = Font(JULIAMONO, TWEMOJI)
    placed = Tuple{Int,UInt32,Bool}[]
    FrontPane.layout_text((p...) -> push!(placed, p[1:3]), font, "a😀©❤", key, PLAIN)
    juliamono(c) = FrontPane._glyph_of(JULIAMONO.faces[1], UInt32(c))
    @test placed == [(1, juliamono('a'), false), (1, 0, false), (1, copyright, false), (1, juliamono('❤'), false)]
    # The pens agree with the layout.
    pens = FrontPane.text_pens!(Float64[], font, "a😀b", key, PLAIN)
    @test pens[end] == FrontPane.layout_text(Returns(nothing), font, "a😀b", key, PLAIN)
    @test pens[end] != FrontPane.layout_text(Returns(nothing), font, "a😀b", key)
    @test FrontPane.text_pens!(Float64[], Bool[], font, "a😀b", key, PLAIN) == pens
    # Every emoji of the font, without color, is placed plain.
    every = String(filter(c -> FrontPane._is_color(TWEMOJI.faces[1], emoji_glyph(c)), Char(0x20):Char(0x1ffff)))
    colors = Bool[]
    FrontPane.layout_text((p...) -> push!(colors, p[3]), Font(TWEMOJI, DEJAVU_SANS), every, key, PLAIN)
    @test !isempty(colors) && !any(colors)
end

@testset "emoji sequences" begin
    key = FrontPane.font_size_key(32)
    face = TWEMOJI.faces[1]
    # Each is one glyph, in color, a ligature of the face, at the pen of its
    # first character; the rest of the characters take no room, and are part
    # of the first.
    flag, family, keycap, thumb = "\U1f1ef\U1f1f5", "\U1f468\u200d\U1f469\u200d\U1f467\u200d\U1f466",
                                  "#\ufe0f\u20e3", "\U1f44d\U1f3fd"
    glyphs = Dict{String,UInt32}()
    for sequence in (flag, family, keycap, thumb, "\U1f3f3\ufe0f\u200d\U1f308")
        for font in (TWEMOJI, Font(JULIAMONO, TWEMOJI))
            placed = placed_glyphs(font, "a" * sequence * "b", key)
            @test length(placed) == 3
            number, glyph, color = placed[2]
            @test font.faces[number] === face && color
            @test glyph != emoji_glyph(sequence[1])
            @test any(l -> l.glyph == glyph, face.ligatures[FrontPane._glyph_of(face, UInt32(sequence[1]))])
            glyphs[sequence] = glyph
            pens, joined = Float64[], Bool[]
            FrontPane.text_pens!(pens, joined, font, "a" * sequence * "b", key)
            n = length(sequence)
            @test joined == [false; false; fill(true, n - 1); false]
            @test pens[2] == placed[2][4] - FrontPane._glyph_box(face, glyph, Int64(key))[1]
            @test all(==(pens[3]), pens[3:n + 2]) && pens[3] > pens[2]
            @test pens[end] == FrontPane.layout_text(Returns(nothing), font, "a" * sequence * "b", key)
        end
    end
    @test allunique(values(glyphs))
    # As in HarfBuzz, a variation selector that the text has and the font's
    # sequence does not is passed over, but text cannot leave out one that
    # the font's sequence has.
    @test [p[2] for p in placed_glyphs(TWEMOJI, "\U1f3f3\u200d\U1f308", key)] ==
          [emoji_glyph('\U1f3f3'), emoji_glyph('\U1f308')]
    @test [p[2] for p in placed_glyphs(TWEMOJI, "\U1f1ef\ufe0f\U1f1f5", key)] == [glyphs[flag]]
    # The longest sequence the face has, and then what is left.
    @test [p[2] for p in placed_glyphs(TWEMOJI, family * "\U1f44d\U1f3fd", key)] == [glyphs[family], glyphs[thumb]]
    partial = placed_glyphs(TWEMOJI, "\U1f468\u200d\U1f469\u200d", key)
    @test length(partial) == 2 && all(p -> p[3], partial)
    @test [p[2] for p in placed_glyphs(TWEMOJI, "\U1f468\u200d\U1f469", key)] != [glyphs[family]]
    # As in HarfBuzz, a zero-width joiner in the text is passed over too,
    # but not a tag or a zero-width non-joiner; nor a run of them.
    @test [p[2] for p in placed_glyphs(TWEMOJI, "\U1f1ef\U200d\U1f1f5", key)] == [glyphs[flag]]
    @test [p[2] for p in placed_glyphs(TWEMOJI, "\U1f44d\U200d\U1f3fd", key)] == [glyphs[thumb]]
    @test length(placed_glyphs(TWEMOJI, "\U1f1ef\U200c\U1f1f5", key)) == 2
    @test length(placed_glyphs(TWEMOJI, "\U1f1ef\U000e0020\U1f1f5", key)) == 2
    @test [p[2] for p in placed_glyphs(TWEMOJI, "\U1f1ef\Ufe0f\U200b\U1f1f5", key)] == [glyphs[flag]]
    # A flag of tags, with something passed over before them.
    scotland = "\U1f3f4\U000e0067\U000e0062\U000e0073\U000e0063\U000e0074\U000e007f"
    placed = placed_glyphs(TWEMOJI, scotland, key)
    @test length(placed) == 1 && placed[1][2] != emoji_glyph('\U1f3f4')
    for between in ("\Ufe0f", "\U200b")
        @test [p[2] for p in placed_glyphs(TWEMOJI, first(scotland, 1) * between * chop(scotland; head = 1, tail = 0), key)] ==
              [placed[1][2]]
    end
    # One that ends the text early, or has something else in it, is not one.
    @test length(placed_glyphs(TWEMOJI, "\U1f1ef", key)) == 1
    @test length(placed_glyphs(TWEMOJI, "\U0001f1efa\U1f1f5", key)) == 3
    @test length(placed_glyphs(Font(TWEMOJI, JULIAMONO), "\U1f1ef\xff\U1f1f5", key)) == 3
    # Asked for as text, or without color, it is a character at a time.
    @test [p[1:3] for p in placed_glyphs(Font(JULIAMONO, TWEMOJI), "#\ufe0e\u20e3", key)][1] ==
          (1, FrontPane._glyph_of(JULIAMONO.faces[1], UInt32('#')), false)
    placed = Tuple{Int,UInt32,Bool}[]
    FrontPane.layout_text((p...) -> push!(placed, p[1:3]), Font(TWEMOJI, JULIAMONO), flag * family, key, PLAIN)
    @test length(placed) >= 2 && !any(p -> p[3], placed)
    pens, joined = Float64[], Bool[]
    FrontPane.text_pens!(pens, joined, Font(TWEMOJI, JULIAMONO), flag, key, PLAIN)
    @test joined == [false, false]
    # A face whose 'GSUB' is damaged has none.
    data = read(twemoji_path())
    record = 12 + 16 * findfirst(i -> data[13 + 16i:16 + 16i] == codeunits("GSUB"), 0:100) - 16
    gsub = Int(ntoh(reinterpret(UInt32, data[record + 9:record + 12])[1]))
    data[gsub + 9:gsub + 10] .= 0xff        # its lookups, past its end
    damaged = Font(data).faces[1]
    @test isempty(damaged.ligatures) && count(damaged.color_glyphs) == count(face.color_glyphs)
end

@testset "variation selectors" begin
    key = FrontPane.font_size_key(32)
    juliamono(c) = FrontPane._glyph_of(JULIAMONO.faces[1], UInt32(c))
    heart = emoji_glyph('❤')
    first_glyphs(font, text, options = FrontPane.LayoutOptions()) =
        (placed = Tuple{Int,UInt32,Bool}[];
         FrontPane.layout_text((p...) -> push!(placed, p[1:3]), font, text, key, options); placed)
    # U+FE0F asks for an emoji, U+FE0E for text, whatever the order of the faces.
    for font in (Font(JULIAMONO, TWEMOJI), Font(TWEMOJI, JULIAMONO))
        @test first_glyphs(font, "❤\ufe0f") == [(font.faces[1] === TWEMOJI.faces[1] ? 1 : 2, heart, true)]
        @test first_glyphs(font, "❤\ufe0e") == [(font.faces[1] === JULIAMONO.faces[1] ? 1 : 2, juliamono('❤'), false)]
    end
    # Without one, faces are in their order.
    @test first_glyphs(Font(JULIAMONO, TWEMOJI), "❤") == [(1, juliamono('❤'), false)]
    @test first_glyphs(Font(TWEMOJI, JULIAMONO), "❤") == [(1, heart, true)]
    # Text is asked for, but no face has it plain: it is in color. An emoji
    # is asked for without color glyphs: it is plain.
    @test first_glyphs(TWEMOJI, "\U1f600\ufe0e") == [(1, emoji_glyph('\U1f600'), true)]
    @test first_glyphs(Font(JULIAMONO, TWEMOJI), "❤\ufe0f", PLAIN) == [(1, juliamono('❤'), false)]
    # They draw nothing, take no room, and are part of the character before
    # them, if there is one; in any face, even one without them.
    for selector in ("\ufe0e", "\ufe0f", "\ufe00", "\U000e0100", "\U000e01ef")
        @test first_glyphs(JULIAMONO, "a$(selector)b") == first_glyphs(JULIAMONO, "ab")
        pens, joined = Float64[], Bool[]
        FrontPane.text_pens!(pens, joined, JULIAMONO, "$(selector)a$(selector)b", key)
        @test joined == [false, false, true, false]
        @test pens == [0, 0, pens[4], pens[4], FrontPane.layout_text(Returns(nothing), JULIAMONO, "ab", key)]
    end
    # Kerning is as if it were not there.
    @test FrontPane.layout_text(Returns(nothing), DEJAVU_SANS, "AV", key) ==
          FrontPane.layout_text(Returns(nothing), DEJAVU_SANS, "A\ufe0eV", key)
end

@testset "invisible characters" begin
    key = FrontPane.font_size_key(32)
    font = Font(JULIAMONO, TWEMOJI)
    width(text) = FrontPane.layout_text(Returns(nothing), font, text, key)
    # Twemoji has no phoenix: its bird and fire are drawn, and the joiner
    # between them takes no room, though JuliaMono has it.
    phoenix = "\U1f426\u200d\U1f525"
    @test [p[2] for p in placed_glyphs(font, phoenix, key)] == [emoji_glyph('\U1f426'), emoji_glyph('\U1f525')]
    @test width("a" * phoenix * "b") == width("a\U1f426\U0001f525b")
    pens, joined = Float64[], Bool[]
    FrontPane.text_pens!(pens, joined, font, "a" * phoenix, key)
    @test joined == [false, false, true, false]
    @test pens[3] == pens[4]
    for invisible in ("\u00ad", "\u200b", "\u200c", "\u200d", "\u2060", "\u2066", "\ufeff", "\U000e0067",
                      "\U000e007f", "\U000e01ef")
        @test placed_glyphs(font, "a$(invisible)b", key) == placed_glyphs(font, "ab", key)
        @test placed_glyphs(DEJAVU_SANS, "a$(invisible)b", key) == placed_glyphs(DEJAVU_SANS, "ab", key)
    end
    # The tags of a flag that no face has draw nothing.
    @test length(placed_glyphs(font, "\U1f3f4\U000e0078\U000e0078\U000e007f", key)) == 1
    # Kerning is as if they were not there.
    @test FrontPane.layout_text(Returns(nothing), DEJAVU_SANS, "A\u200bV", key) ==
          FrontPane.layout_text(Returns(nothing), DEJAVU_SANS, "AV", key)
    # Hangul fillers take room, as in HarfBuzz.
    @test FrontPane.layout_text(Returns(nothing), DEJAVU_SANS, "1\U3164" * "2", key) >
          FrontPane.layout_text(Returns(nothing), DEJAVU_SANS, "12", key)
end

@testset "rendering color glyphs" begin
    face = TWEMOJI.faces[1]
    # Every emoji of the font, at small, odd and larger sizes, renders into the
    # box layout gives it, premultiplied, with something drawn.
    glyphs = UInt32.(findall(face.color_glyphs) .- 1)
    for size in (7, 13.5, 32)
        key = FrontPane.font_size_key(size)
        out = render_glyphs!(GlyphBitmaps(), face, key, glyphs)
        boxes = [FrontPane._glyph_box(face, g, Int64(key)) for g in glyphs]
        @test out.widths == [b[3] for b in boxes] && out.heights == [b[4] for b in boxes]
        @test length(out.pixels) == sum(out.widths .* out.heights)
        @test out.offsets[1] == 1 && out.offsets[2] == 1 + out.widths[1] * out.heights[1]
        @test all(is_premultiplied, out.pixels)
        alphas(i) = alpha.(out.pixels[out.offsets[i]:out.offsets[i] + out.widths[i] * out.heights[i] - 1])
        @test all(i -> any(!iszero, alphas(i)), eachindex(glyphs))
    end

    # At 32 pixels, 512 units to the em scale by exactly 4, FreeType's way
    # and this one's, so each glyph has nearly FreeType's coverage where
    # FreeType puts it. FreeType blends the layers' colors in sRGB, not in linear
    # light, so only where an opaque layer covers what is below it whole are
    # the colors the same.
    key = FrontPane.font_size_key(32)
    out = render_glyphs!(GlyphBitmaps(), face, key, glyphs)
    differ = with_freetype_face(face) do handle
        FT.FT_Set_Char_Size(handle, 0, 32 * 64, 72, 72)
        count(enumerate(glyphs)) do (i, glyph)
            left, top, w, h = FrontPane._glyph_box(face, glyph, Int64(key))
            FT.FT_Load_Glyph(handle, glyph, Int32(FT.FT_LOAD_COLOR | FT.FT_LOAD_NO_HINTING)) == 0 || return true
            slot = unsafe_load(handle).glyph
            FT.FT_Render_Glyph(slot, FT.FT_RENDER_MODE_NORMAL) == 0 || return true
            loaded = unsafe_load(slot)
            bitmap = loaded.bitmap
            bitmap.pixel_mode == 7 || return true                  # BGRA
            expected = zeros(UInt8, 4, w, h)
            dx, dy = loaded.bitmap_left - left, top - loaded.bitmap_top
            for r in 1:Int(bitmap.rows), c in 1:Int(bitmap.width)
                bgra = [unsafe_load(bitmap.buffer, (r - 1) * bitmap.pitch + 4(c - 1) + k) for k in 1:4]
                if 1 <= c + dx <= w && 1 <= r + dy <= h
                    expected[:, c + dx, r + dy] = bgra[[3, 2, 1, 4]]
                elseif any(!iszero, bgra)
                    return true                                     # ink outside the box
                end
            end
            got = reshape(out.pixels[out.offsets[i] .+ (0:w * h - 1)], w, h)
            # FreeType rounds down at each layer, and its coverage of each
            # layer is within two levels of this one's (see outlines.jl),
            # which add up where the edges of layers meet.
            all(abs(Int(reinterpret(got[x, y].alpha)) - Int(expected[4, x, y])) <= 8 for x in 1:w, y in 1:h) ||
                return true
            all(layer -> layer.color[4] == 0xff, face.color_layers[glyph]) || return false
            # Opaque, among opaque pixels of the same color: inside a layer.
            for x in 2:w - 1, y in 2:h - 1
                expected[4, x, y] == 0xff && all(expected[:, x + dx, y + dy] == expected[:, x, y]
                                                 for dx in -1:1, dy in -1:1) || continue
                # Within FreeType's rounding down: a layer over itself loses a step.
                all(abs.(Int.(reinterpret.((got[x, y].r, got[x, y].g, got[x, y].b))) .- Int.(Tuple(expected[1:3, x, y]))) .<= 1) ||
                    return true
            end
            return false
        end
    end
    @test differ == 0

    # Twemoji's heart is one layer, of its red, #DD2E44, in the middle.
    heart = render_glyphs!(GlyphBitmaps(), face, key, [emoji_glyph('❤')])
    w, h = heart.widths[1], heart.heights[1]
    @test reshape(heart.pixels, w, h)[w ÷ 2 + 1, h ÷ 2 + 1] == RGBA{N0f8}(reinterpret.(N0f8, (0xdd, 0x2e, 0x44, 0xff))...)

    # Where one layer half covers another, they are mixed in linear light: in
    # an eye of the grinning face, brown #664500 on yellow #FFCC4D.
    grin = render_glyphs!(GlyphBitmaps(), face, key, [emoji_glyph('😀')])
    w, h = grin.widths[1], grin.heights[1]
    yellow, brown = RGB{N0f8}(reinterpret.(N0f8, (0xff, 0xcc, 0x4d))...), RGB{N0f8}(reinterpret.(N0f8, (0x66, 0x45, 0x00))...)
    linear(c) = FrontPane.SRGB_DECODED[reinterpret(c) + 1]
    mixed = 0
    for p in reshape(grin.pixels, w, h)[:, round(Int, 0.2h):round(Int, 0.5h)]      # the eyes, not the mouth
        p.alpha == 1 && p != RGBA(yellow) && p != RGBA(brown) || continue
        # Mixed: as far from yellow to brown in each channel, in linear light.
        t = (linear(p.g) - linear(yellow.g)) / (linear(brown.g) - linear(yellow.g))
        0.1 < t < 0.9 || continue
        mixed += 1
        @test abs(linear(p.r) - (linear(yellow.r) + t * (linear(brown.r) - linear(yellow.r)))) < 0.01
        @test abs(linear(p.b) - (linear(yellow.b) + t * (linear(brown.b) - linear(yellow.b)))) < 0.01
    end
    @test mixed > 10

    # A batch is the same as one glyph at a time, plain glyphs and color ones
    # together, and `out` is reused.
    some = [emoji_glyph(c) for c in "😀❤©"]
    plain = FrontPane._glyph_of(face, UInt32('#'))
    @test !FrontPane._is_color(face, plain)
    push!(some, plain)
    out = render_glyphs!(GlyphBitmaps(), face, key, some)
    for i in eachindex(some)
        one = render_glyphs!(GlyphBitmaps(), face, key, some[i:i])
        @test one.pixels == out.pixels[out.offsets[i]:out.offsets[i] + out.widths[i] * out.heights[i] - 1]
    end
    again = copy(out.pixels)
    @test render_glyphs!(out, face, key, some).pixels == again
    @test isempty(render_glyphs!(out, face, key, UInt32[]).widths)

    # Glyphs the face does not have are refused.
    @test_throws ArgumentError render_glyphs!(GlyphBitmaps(), face, key, [UInt32(face.glyph_count)])
end
