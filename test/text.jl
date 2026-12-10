const PAPER = RGBA{N0f8}(1, 1, 1, 1)
const INK = RGBA{N0f8}(0, 0, 0, 1)

# Draw one frame on a white headless window and return it as an image.
function render(draw; size = (300, 80), kwargs...)
    window = headless(; size, background = colorant"white", kwargs...)
    try
        begin_drawing!(window)
        draw(window)
        end_drawing!(window)
        return screenshot(window)
    finally
        close(window)
    end
end

@testset "a window's font" begin
    # A window has a default font, which can be chosen and changed.
    serif = Font(dejavu("DejaVuSerif"))
    window = headless(size = (32, 32))
    @test window.gui.font === JULIAMONO
    close(window)
    window = headless(size = (32, 32), font = serif)
    @test window.gui.font === serif
    window.gui.font = JULIAMONO
    @test window.gui.font === JULIAMONO
    close(window)
end

@testset "drawing text" begin
    black = colorant"black"
    width, height = measure_text(JULIAMONO, "Hxg"; size = 24)
    metrics = font_metrics(JULIAMONO, 24)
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

    # `measure_ink` is where the ink is, relative to where the text was drawn.
    box = measure_ink(JULIAMONO, "Hxg"; size = 24)
    @test box isa PixelRect && all(isinteger, (box.x, box.y, box.width, box.height))
    @test (first(columns) - 1, last(columns)) == (40 + box.x, 40 + box.x + box.width)
    @test (first(rows) - 1, last(rows)) == (20 + box.y, 20 + box.y + box.height)
    @test box.y + box.height > metrics.ascent && box.width < width + 2
    @test measure_ink(JULIAMONO, ""; size = 24) == measure_ink(JULIAMONO, "  \t"; size = 24) == PixelRect(0, 0, 0, 0)
    @test measure_ink(JULIAMONO, " x"; size = 24).x > measure_ink(JULIAMONO, "x"; size = 24).x   # after the space

    # A string is the same pixels wherever it is drawn.
    moved = render(window -> draw_text!(window, "Hxg", 47, 31; size = 24, color = black))
    @test moved[12:80, 8:300] == image[1:69, 1:293]
    @test render(window -> draw_text!(window, "Hxg", 40.3, 20.2; size = 24, color = black)) == image

    # A frame dropped after `begin_commands!` took the glyphs' upload with it;
    # the next frame uploads them again.
    @test render() do window
        draw_text!(window, "Hxg", 40, 20; size = 24, color = black)
        @test begin_commands!(window) !== nothing
        begin_drawing!(window)
        draw_text!(window, "Hxg", 40, 20; size = 24, color = black)
    end == image

    # Color and partial coverage: red text on white never gains green or blue.
    red = render(window -> draw_text!(window, "Hxg", 40, 20; size = 24, color = colorant"red"))
    @test all(pixel -> pixel.r == 1 && pixel.g == pixel.b, red)
    @test (red .!= PAPER) == ink

    # Text is drawn on one line: a line break is drawn as a space.
    spaced = render(window -> draw_text!(window, "H H", 40, 5; size = 24, color = black))
    @test render() do window
        @test draw_text!(window, "H\r\nH", 40, 5; size = 24, color = black) ==
              measure_text(JULIAMONO, "H\r\nH"; size = 24) ==
              (measure_text(JULIAMONO, "H H"; size = 24)[1], metrics.line_height)
    end == spaced

    # The font can be given per call or set on the window.
    serif = Font(dejavu("DejaVuSerif"))
    serif_image = render(window -> draw_text!(window, "Hxg", 40, 20; size = 24, color = black, font = serif))
    @test serif_image != image
    @test render(window -> draw_text!(window, "Hxg", 40, 20; size = 24, color = black);
                 font = serif) == serif_image
    @test render(window -> draw_text!(window, "Hxg", 40, 20; size = 24, color = black,
                                      font = Font(read(JULIAMONO_PATH)))) == image

    # A character from a later face is drawn as that face draws it.
    light = Font(dejavu("DejaVuSans-ExtraLight"))
    @test render(window -> draw_text!(window, string(Char(0x01aa)), 40, 20; size = 24, color = black,
                                      font = Font(light, DEJAVU_SANS))) ==
          render(window -> draw_text!(window, string(Char(0x01aa)), 40, 20; size = 24, color = black, font = DEJAVU_SANS))

    # A mark is drawn where the font attaches it: an acute above an E, clear
    # of it, rather than where it would go on a lowercase letter.
    ink_rows(image) = findall(vec(any(image .!= PAPER; dims = 2)))
    ink_columns(image) = findall(vec(any(image .!= PAPER; dims = 1)))
    letter = render(window -> draw_text!(window, "E", 40, 10; size = 40, color = black))
    accented = render(window -> draw_text!(window, string('E', Char(0x0301)), 40, 10; size = 40, color = black))
    top = first(ink_rows(letter))
    @test accented[top:end, :] == letter[top:end, :]           # the E itself is not moved
    accent = ink_rows(accented[1:top - 1, :])
    @test !isempty(accent) && last(accent) < top - 1             # above it, with a gap
    @test issubset(ink_columns(accented[1:top - 1, :]), ink_columns(letter))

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

@testset "text with color glyphs" begin
    # Color glyphs are drawn in their own colors, in their room: the letters
    # after one are where they would be after it.
    black = colorant"black"
    font = Font(JULIAMONO, TWEMOJI)
    emoji = Int(measure_text(TWEMOJI, "😀"; size = 24)[1])
    a = Int(measure_text(JULIAMONO, "a"; size = 24)[1])
    text(color) = render() do window
        @test draw_text!(window, "a😀b", 20, 20; size = 24, color, font)[1] ==
              measure_text(font, "a😀b"; size = 24)[1]
    end
    with_emoji = text(black)
    letters = render() do window
        draw_text!(window, "a", 20, 20; size = 24, color = black)
        draw_text!(window, "b", 20 + a + emoji, 20; size = 24, color = black)
    end
    room = 21 + a:20 + a + emoji                     # the emoji's columns
    others = setdiff(axes(letters, 2), room)
    @test with_emoji[:, others] == letters[:, others]
    @test all(==(PAPER), letters[:, room]) && count(!=(PAPER), with_emoji[:, room]) > 100
    # Twemoji's grinning face is yellow, #FFCC4D, in the middle of its upper half.
    ascent = FrontPane.font_metrics(font, 24).ascent
    middle = with_emoji[round(Int, 20 + ascent - 0.6 * 24), round(Int, 20 + a + emoji / 2)]
    @test close_to(middle, RGB(1, 0.8, 0.302))
    # The text's color does not tint it; its opacity is the emoji's.
    @test text(colorant"red")[:, room] == with_emoji[:, room]
    faded = text(RGBA(0, 0, 0, 0.5))[round(Int, 20 + ascent - 0.6 * 24), round(Int, 20 + a + emoji / 2)]
    @test close_to(faded, RGB(1, 0.907, 0.759))      # halfway to white, in linear light
end

@testset "glyph atlas" begin
    black = colorant"black"
    window = headless(size = (300, 80), background = colorant"white")
    atlas = window.gui.atlas
    white = FrontPane.OPAQUE_WHITE
    @test size(atlas.pixels) == (1024, 256) && all(==(white), atlas.pixels[1:3, 1:3])
    uploaded() = atlas.dirty_top >= atlas.dirty_bottom && !window.atlas_lost
    @test sprint(show, atlas) == "GlyphAtlas(1024×256, 0 glyphs)"
    function frame()
        begin_drawing!(window)
        draw_text!(window, "Sphinx of black quartz", 5, 5; size = 18, color = black)
        end_drawing!(window)
        return screenshot(window)
    end
    before = frame()
    version = atlas.version
    @test uploaded()
    @test frame() == before && atlas.version == version && uploaded()   # nothing new to upload

    # Glyphs that are already there keep their place when the atlas grows.
    # A glyph that cannot be seen is not rendered: outside the window, or outside the clip.
    count = length(atlas.glyphs)
    begin_drawing!(window)
    @test draw_text!(window, "WXYZ", 400, 5; size = 18) == draw_text!(window, "WXYZ", 5, 5; size = 18)
    draw_text!(window, "jkl", 5, -100; size = 18)
    push_clip!(window, PixelRect(100, 0, 50, 80))
    draw_text!(window, "JKL", 5, 5; size = 18)
    pop_clip!(window)
    end_drawing!(window)
    @test length(atlas.glyphs) == count + 4
    version = atlas.version

    # A glyph is rendered when it is drawn where it can be seen: each by itself, in the corner.
    alphabet = ['!':'~'; 'α':'ω']
    begin_drawing!(window)
    for size in 20:4:72, character in alphabet
        draw_text!(window, string(character), 0, 0; size)
    end
    end_drawing!(window)
    @test size(atlas.pixels, 2) > 256 && atlas.version > version
    @test frame() == before && uploaded()
    @test all(==(white), atlas.pixels[1:3, 1:3])

    # Only the rows that change are uploaded.
    rows = FrontPane._used_rows(atlas)
    begin_drawing!(window)
    draw_text!(window, "Ω", 0, 0; size = 31)
    @test atlas.dirty_bottom - atlas.dirty_top <= 40 && atlas.dirty_bottom <= rows + 40
    end_drawing!(window)
    @test uploaded() && frame() == before

    # Glyphs do not touch: every one has an empty texel around it.
    for glyph in values(atlas.glyphs)
        glyph.width == 0 && continue
        x, y = Int(glyph.u), Int(glyph.v)
        @test all(iszero, atlas.pixels[x + 1:x + glyph.width, y + glyph.height + 1])
        @test all(iszero, atlas.pixels[x + glyph.width + 1, y + 1:y + glyph.height])
    end

    # Glyphs are kept by face, so a font made again from the same file shares
    # them, and another face has its own.
    function draw_abc(font)
        begin_drawing!(window)
        draw_text!(window, "abc", 0, 0; size = 18, font)
        end_drawing!(window)
        return length(atlas.glyphs)
    end
    count_before = length(atlas.glyphs)
    @test draw_abc(Font(JULIAMONO_PATH)) == count_before
    @test draw_abc(Font(dejavu("DejaVuSerif"))) == count_before + 3
    @test draw_abc(Font(Font(dejavu("DejaVuSerif")), JULIAMONO)) == count_before + 3

    # An image added to the texture can be drawn in the same frame as text.
    block = add_to_atlas!(window, fill(white, 4, 4))
    begin_drawing!(window)
    draw_text!(window, "Sphinx of black quartz", 5, 5; size = 18, color = black)
    rect!(window, 250, 40, 20, 20, black; u = block.x + 2, v = block.y + 2)
    end_drawing!(window)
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
        draw_rect!(window, PixelRect(250, 40, 30, 30), black; radius = 6)
        end_drawing!(window)
        return screenshot(window)
    end
    before = frame()
    begin_drawing!(window)
    for size in 20:4:72, character in ['!':'~'; Char(0x03b1):Char(0x03c9)]
        draw_text!(window, string(character), 0, 0; size)
    end
    end_drawing!(window)
    @test size(atlas.pixels, 2) > 256
    version = atlas.version
    clear_atlas!(window)
    @test size(atlas.pixels) == (1024, 256) && isempty(atlas.glyphs) && isempty(atlas.discs)
    @test all(==(FrontPane.OPAQUE_WHITE), atlas.pixels[1:3, 1:3]) && count(!iszero, atlas.pixels) == 9
    @test atlas.version > version
    # Everything is drawn again as it was.
    @test frame() == before
    @test !isempty(atlas.glyphs) && atlas.dirty_top >= atlas.dirty_bottom
    # Not in the middle of a frame.
    begin_drawing!(window)
    @test_throws ArgumentError clear_atlas!(window)
    end_drawing!(window)
    close(window)
    @test_throws Exception clear_atlas!(window)
end
