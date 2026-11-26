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

@testset "a window's font" begin
    # A window has a default font, which can be chosen and changed.
    serif = Font(dejavu("DejaVuSerif"))
    window = headless(size = (32, 32))
    @test window.gui.font === default_font()
    close(window)
    window = headless(size = (32, 32), font = serif)
    @test window.gui.font === serif
    window.gui.font = default_font()
    @test window.gui.font === default_font()
    close(window)
end

@testset "drawing text" begin
    black = colorant"black"
    width, height = measure_text(default_font(), "Hxg"; size = 24)
    metrics = font_metrics(default_font(), 24)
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
    # On one line, the line break is a space instead.
    spaced = render(window -> draw_text!(window, "H H", 40, 5; size = 24, color = black))
    @test render() do window
        @test draw_text_line!(window, "H\r\nH", 40, 5; size = 24, color = black) ==
              measure_text_line(default_font(), "H\r\nH"; size = 24) ==
              (measure_text(default_font(), "H H"; size = 24)[1], metrics.line_height)
    end == spaced

    # The font can be given per call or set on the window.
    serif = Font(dejavu("DejaVuSerif"))
    serif_image = render(window -> draw_text!(window, "Hxg", 40, 20; size = 24, color = black, font = serif))
    @test serif_image != image
    @test render(window -> draw_text!(window, "Hxg", 40, 20; size = 24, color = black);
                 font = serif) == serif_image
    @test render(window -> draw_text!(window, "Hxg", 40, 20; size = 24, color = black,
                                      font = Font(read(dejavu("DejaVuSans"))))) == image

    # A character from a later face is drawn as that face draws it.
    light = Font(dejavu("DejaVuSans-ExtraLight"))
    @test render(window -> draw_text!(window, "\u01aa", 40, 20; size = 24, color = black,
                                      font = Font(light, default_font()))) ==
          render(window -> draw_text!(window, "\u01aa", 40, 20; size = 24, color = black))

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
    begin_drawing!(window)
    for size in 20:4:72
        draw_text!(window, alphabet, 0, 0; size)
    end
    done_drawing!(window)
    @test size(atlas.pixels, 1) > 256 && atlas.version > version
    @test frame() == before && window.atlas_version == atlas.version
    @test all(==(0xff), atlas.pixels[1:3, 1:3])

    # Glyphs do not touch: every one has an empty texel around it.
    for glyph in values(atlas.glyphs)
        glyph.width == 0 && continue
        x, y = Int(glyph.u), Int(glyph.v)
        @test all(iszero, atlas.pixels[y + glyph.height + 1, x + 1:x + glyph.width])
        @test all(iszero, atlas.pixels[y + 1:y + glyph.height, x + glyph.width + 1])
    end

    # Glyphs are kept by face, so a font made again from the same file shares
    # them, and another face has its own.
    function draw_abc(font)
        begin_drawing!(window)
        draw_text!(window, "abc", 0, 0; size = 18, font)
        done_drawing!(window)
        return length(atlas.glyphs)
    end
    count_before = length(atlas.glyphs)
    @test draw_abc(Font(dejavu("DejaVuSans"))) == count_before
    @test draw_abc(Font(dejavu("DejaVuSerif"))) == count_before + 3
    @test draw_abc(Font(Font(dejavu("DejaVuSerif")), default_font())) == count_before + 3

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

@testset "clearing the atlas" begin
    black = colorant"black"
    window = headless(size = (300, 80), background = colorant"white")
    atlas = window.gui.atlas
    function frame(size = 18)
        begin_drawing!(window)
        draw_text!(window, "Sphinx of black quartz", 5, 5; size, color = black)
        draw_rect!(window, Rect(250, 40, 30, 30), black; radius = 6)
        done_drawing!(window)
        return screenshot(window)
    end
    before = frame()
    begin_drawing!(window)
    for size in 20:4:72
        draw_text!(window, String(['!':'~'; '\u03b1':'\u03c9']), 0, 0; size)
    end
    done_drawing!(window)
    @test size(atlas.pixels, 1) > 256
    version = atlas.version
    clear_atlas!(window)
    @test size(atlas.pixels) == (256, 1024) && isempty(atlas.glyphs) && isempty(atlas.discs)
    @test all(==(0xff), atlas.pixels[1:3, 1:3]) && count(!iszero, atlas.pixels) == 9
    @test atlas.version > version
    # Everything is drawn again as it was.
    @test frame() == before
    @test !isempty(atlas.glyphs) && window.atlas_version == atlas.version
    # Not in the middle of a frame.
    begin_drawing!(window)
    @test_throws ArgumentError clear_atlas!(window)
    done_drawing!(window)
    close(window)
    @test_throws Exception clear_atlas!(window)
end
