const PAPER = RGBA{N0f8}(1, 1, 1, 1)
const INK = RGBA{N0f8}(0, 0, 0, 1)

# Draw one frame on a white headless window and return it as an image.
function render(draw; size = (300, 80), kwargs...)
    window = headless(; size, background = colorant"white", kwargs...)
    try
        begin_drawing!(window)
        draw(window)
        done_drawing!(window)
        return screenshot(window)
    finally
        close(window)
    end
end

@testset "fonts" begin
    font = default_font()
    @test isopen(font)
    @test sprint(show, font) == "Font(DejaVu Sans Book)"
    metrics = font_metrics(font, 16)
    @test metrics.ascent > metrics.descent > 0
    @test metrics.line_height >= metrics.ascent + metrics.descent
    @test font_metrics(font, 32).line_height > 1.8 * metrics.line_height
    @test font_metrics(font, 16) === metrics
    @test_throws ArgumentError font_metrics(font, 0)
    @test_throws ArgumentError font_metrics(font, NaN)
    @test Font(copy(OpenWindows.DEFAULT_FONT_DATA)) isa Font
    @test_throws ErrorException Font(UInt8[1, 2, 3, 4])
    @test_throws SystemError Font(joinpath(@__DIR__, "no such font.ttf"))
    close(font)
    close(font)                                   # closing twice is fine
    @test !isopen(font) && sprint(show, font) == "Font(closed)"
    @test_throws ArgumentError font_metrics(font, 20)

    # A window has a default font, which can be chosen and changed.
    mine = default_font()
    window = headless(size = (32, 32), font = mine)
    @test window.gui.font === mine
    other = default_font()
    window.gui.font = other
    @test window.gui.font === other
    close(window)
    @test isopen(mine)                            # the window does not own the font
end

@testset "measuring text" begin
    window = headless(size = (32, 32))
    font = window.gui.font
    line = font_metrics(font, 20).line_height
    @test measure_text(window, ""; size = 20) == (0, line)
    width, height = measure_text(window, "Hello"; size = 20)
    @test width > 0 && height == line
    # Advances add up, and are whole pixels, so the same letters are evenly spaced.
    @test measure_text(window, "HelloHello"; size = 20)[1] == 2 * width
    @test all(size -> isinteger(measure_text(window, "i"; size)[1]), 9:0.5:24)
    @test measure_text(window, "iiiiiii"; size = 13)[1] == 7 * measure_text(window, "i"; size = 13)[1]
    # They scale with the size, each rounded up by less than a pixel, or down
    # by less than a tenth of one.
    @test 2 * width - 5 <= measure_text(window, "Hello"; size = 40)[1] <= 2 * width + 1
    whole = OpenWindows._whole_pixels
    @test whole.((0, 64, 70, 71, 127, 128, -32, -57, -58, -64), 64) == (0, 1, 1, 2, 2, 2, 0, 0, -1, -1)
    # Kerning pulls some pairs together.
    a, v = measure_text(window, "A"; size = 40)[1], measure_text(window, "V"; size = 40)[1]
    @test measure_text(window, "AV"; size = 40)[1] < a + v
    @test measure_text(window, "HH"; size = 40)[1] ≈ 2 * measure_text(window, "H"; size = 40)[1]
    # Lines: the widest one counts, and every line has the same height.
    @test measure_text(window, "Hello\nHi"; size = 20) == (width, 2 * line)
    @test measure_text(window, "Hi\nHello\n"; size = 20) == (width, 3 * line)
    # Spaces take room without having a bitmap.
    @test measure_text(window, "a b"; size = 20)[1] > measure_text(window, "ab"; size = 20)[1]
    @test_throws ArgumentError measure_text(window, "x"; size = -3)
    # Another font can be measured without becoming the default.
    @test measure_text(window, "Hello"; size = 20, font = default_font()) == (width, height)
    close(window)
end

@testset "drawing text" begin
    black = colorant"black"
    width, height, metrics = let window = headless(size = (32, 32))
        result = (measure_text(window, "Hxg"; size = 24)..., font_metrics(window.gui.font, 24))
        close(window)
        result
    end
    image = render() do window
        @test draw_text!(window, "Hxg", 40, 20; size = 24, color = black) == (width, height)
    end
    ink = image .!= PAPER
    rows, columns = findall(vec(any(ink; dims = 2))), findall(vec(any(ink; dims = 1)))
    # The ink sits inside the box that was measured, and nearly fills it.
    @test 20 < first(rows) && last(rows) <= 20 + height
    @test 40 <= first(columns) && last(columns) <= 40 + ceil(width) + 1
    @test last(columns) - first(columns) > 0.8 * width
    @test count(==(INK), image) > 50                    # solid strokes reach full coverage
    @test last(rows) > 20 + metrics.ascent              # the "g" descends below the baseline

    # A string is the same pixels wherever it is drawn.
    moved = render(window -> draw_text!(window, "Hxg", 47, 31; size = 24, color = black))
    @test moved[12:80, 8:300] == image[1:69, 1:293]
    @test render(window -> draw_text!(window, "Hxg", 40.3, 20.2; size = 24, color = black)) == image

    # Color and partial coverage: red text on white never gains green or blue.
    red = render(window -> draw_text!(window, "Hxg", 40, 20; size = 24, color = colorant"red"))
    @test all(pixel -> pixel.r == 1 && pixel.g == pixel.b, red)
    @test (red .!= PAPER) == ink

    # A second line starts one line height lower.
    two = render(window -> draw_text!(window, "H\nH", 40, 5; size = 24, color = black))
    rows = findall(vec(any(two .!= PAPER; dims = 2)))
    first_line = rows[rows .< 5 + metrics.line_height]
    second_line = rows[rows .>= 5 + metrics.line_height]
    @test second_line == first_line .+ round(Int, metrics.line_height)

    # The font can be given per call or set on the window.
    with_keyword = render(window -> draw_text!(window, "Hxg", 40, 20; size = 24, color = black,
                                               font = default_font()))
    @test with_keyword == image
    @test render(window -> draw_text!(window, "Hxg", 40, 20; size = 24, color = black);
                 font = default_font()) == image

    # Plain shapes with texture coordinates (0, 0) can be drawn next to text.
    mixed = render() do window
        rect!(window, 200, 10, 40, 40, black)
        draw_text!(window, "Hxg", 40, 20; size = 24, color = black)
        rect!(window, 250, 10, 10, 10, colorant"red")
    end
    @test all(==(INK), mixed[11:50, 201:240]) && all(==(RGBA{N0f8}(1, 0, 0, 1)), mixed[11:20, 251:260])
    @test mixed[:, 1:190] == image[:, 1:190]

    # An empty string draws nothing, and text needs an open frame.
    @test all(==(PAPER), render(window -> draw_text!(window, "", 10, 10; size = 24)))
    window = headless(size = (50, 50))
    @test_throws ArgumentError draw_text!(window, "x", 0, 0; size = 12)
    close(window)
end

@testset "glyph atlas" begin
    black = colorant"black"
    window = headless(size = (300, 80), background = colorant"white")
    atlas = window.gui.atlas
    @test size(atlas.pixels) == (256, 1024) && all(==(0xff), atlas.pixels[1:3, 1:3])
    @test sprint(show, atlas) == "GlyphAtlas(1024×256, 0 glyphs)"
    function frame()
        begin_drawing!(window)
        draw_text!(window, "Sphinx of black quartz", 5, 5; size = 18, color = black)
        done_drawing!(window)
        return screenshot(window)
    end
    before = frame()
    version = atlas.version
    @test window.atlas_version == version
    @test frame() == before && atlas.version == version && !window.texture_dirty   # no new upload

    # Glyphs that are already there keep their place when the atlas grows.
    alphabet = String(['!':'~'; 'α':'ω'])
    for size in 20:4:72
        measure_text(window, alphabet; size)
    end
    @test size(atlas.pixels, 1) > 256 && atlas.version > version
    @test frame() == before && window.atlas_version == atlas.version
    @test all(==(0xff), atlas.pixels[1:3, 1:3])

    # Glyphs do not touch: every one has an empty texel around it.
    for cache in values(atlas.glyphs), glyph in values(cache)
        glyph.width == 0 && continue
        x, y = Int(glyph.u), Int(glyph.v)
        @test all(iszero, atlas.pixels[y + glyph.height + 1, x + 1:x + glyph.width])
        @test all(iszero, atlas.pixels[y + 1:y + glyph.height, x + glyph.width + 1])
    end

    # Each font has its own glyphs.
    count_before = sum(length, values(atlas.glyphs))
    measure_text(window, "abc"; size = 18, font = default_font())
    @test sum(length, values(atlas.glyphs)) == count_before + 3

    # An image added to the texture can be drawn in the same frame as text.
    block = append_texture!(window, fill(0xff, 4, 4))
    begin_drawing!(window)
    draw_text!(window, "Sphinx of black quartz", 5, 5; size = 18, color = black)
    rect!(window, 250, 40, 20, 20, black; u = block.x + 2, v = block.y + 2)
    done_drawing!(window)
    shot = screenshot(window)
    @test all(==(INK), shot[41:60, 251:270]) && shot[:, 1:240] == before[:, 1:240]
    close(window)
end
