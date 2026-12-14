# Widgets are driven the way a user would: by mouse and keyboard events,
# followed by a frame that draws them. The test windows have scale 1.

# Draw one frame with `body`, and return its result.
function gui_frame(body, window)
    begin_drawing!(window)
    result = body()
    end_drawing!(window)
    return result
end

press!(window, x, y) = (feed_mouse_position!(window, x, y); feed_button!(window, Buttons.mouse_left, true))
release!(window) = feed_button!(window, Buttons.mouse_left, false)
click!(window, x, y) = (press!(window, x, y); release!(window))
function key!(window, button; repeat = 0)
    feed_button!(window, button, true)
    for _ in 1:repeat
        feed_button!(window, button, true; repeat = true)
    end
    feed_button!(window, button, false)
end

# Widgets are mostly given rectangles relative to the window. The tests think
# in pixels, which is easier to check against where the mouse is put.
placed(window, x, y, width, height) = relative_rect(window, PixelRect(x, y, width, height))
placed(window, x, y, size::Tuple) = placed(window, x, y, size...)

@testset "shapes" begin
    window = headless(size = (60, 40))
    begin_drawing!(window)
    @test draw_rect!(window, PixelRect(10, 10, 40, 20), colorant"white"; radius = 8) === nothing
    draw_rect!(window, PixelRect(2.4, 2.6, 4, 4), colorant"red")       # no radius, snapped to pixels
    end_drawing!(window)
    image = screenshot(window)
    black, white = RGBA{N0f8}(0, 0, 0, 1), RGBA{N0f8}(1, 1, 1, 1)
    @test all(==(white), image[19:22, 11:50])                     # full width through the middle
    @test all(==(white), image[11:30, 19:42])                     # full height between the corners
    @test image[11, 11] == black && image[30, 50] == black        # the corners are cut off
    @test image[13, 13] != black && image[13, 13] != white        # ... with a soft edge
    @test image[11:20, 11:30] == reverse(image[21:30, 11:30]; dims = 1)   # symmetric
    @test image[11:30, 11:30] == reverse(image[11:30, 31:50]; dims = 2)
    @test all(==(RGBA{N0f8}(1, 0, 0, 1)), image[4:7, 3:6]) && image[3, 3] == black
    # A radius larger than fits is limited to a half circle.
    begin_drawing!(window)
    draw_rect!(window, PixelRect(10, 10, 40, 20), colorant"white"; radius = 500)
    end_drawing!(window)
    image = screenshot(window)
    @test image[20, 11] != black && image[11, 11] == black && all(==(white), image[11:30, 21:40])
    close(window)
    @test_throws ArgumentError draw_rect!(window, PixelRect(0, 0, 1, 1), colorant"white")
end

@testset "rectangles" begin
    area = Rect(10, 20, 100, 60)
    @test inset(area, 5) == Rect(15, 25, 90, 50)
    @test inset(area, 10, 0) == Rect(20, 20, 80, 60)
    @test inset(area, -5) == Rect(5, 15, 110, 70)
    @test inset(area, 80) == Rect(90, 100, 0, 0)                  # never negative

    @test cut_top(area, 20) == (Rect(10, 20, 100, 20), Rect(10, 40, 100, 40))
    @test cut_top(area, 20; gap = 5) == (Rect(10, 20, 100, 20), Rect(10, 45, 100, 35))
    @test cut_bottom(area, 20; gap = 5) == (Rect(10, 60, 100, 20), Rect(10, 20, 100, 35))
    @test cut_left(area, 30; gap = 5) == (Rect(10, 20, 30, 60), Rect(45, 20, 65, 60))
    @test cut_right(area, 30; gap = 5) == (Rect(80, 20, 30, 60), Rect(10, 20, 65, 60))
    # Taking more than there is gives what there is, and leaves nothing.
    @test cut_top(area, 500; gap = 5) == (area, Rect(10, 80, 100, 0))
    @test cut_left(Rect(0, 0, 10, 10), 8; gap = 5) == (Rect(0, 0, 8, 10), Rect(10, 0, 0, 10))
    # A column of rows is cut from the top again and again.
    rest = area
    rows = Rect[]
    for _ in 1:3
        row, rest = cut_top(rest, 15; gap = 5)
        push!(rows, row)
    end
    @test [row.y for row in rows] == [20, 40, 60] && rest == Rect(10, 80, 100, 0)

    @test split_columns(area, 2) == [Rect(10, 20, 50, 60), Rect(60, 20, 50, 60)]
    @test split_columns(area, 3; gap = 5) == [Rect(10, 20, 30, 60), Rect(45, 20, 30, 60), Rect(80, 20, 30, 60)]
    @test split_rows(area, 2; gap = 10) == [Rect(10, 20, 100, 25), Rect(10, 55, 100, 25)]
    @test split_rows(area, 1) == [area] && isempty(split_columns(area, 0))

    # `Rows` does the same, and a row can have a height of its own.
    rows = Rows(area, 15; gap = 5)
    @test [row!(rows).y for _ in 1:2] == [20, 40] && row!(rows, 10) == Rect(10, 60, 100, 10)
    @test rows.area == Rect(10, 75, 100, 5) && row!(rows) == Rect(10, 75, 100, 5)
    @test_throws ArgumentError split_rows(area, -1)

    # The same works in pixels, and gives back the kind it was given. The two
    # kinds are never equal.
    pixels = PixelRect(10, 20, 100, 60)
    @test pixels != area
    @test inset(pixels, 5) == PixelRect(15, 25, 90, 50)
    @test cut_top(pixels, 20; gap = 5) == (PixelRect(10, 20, 100, 20), PixelRect(10, 45, 100, 35))
    @test all(piece -> piece isa PixelRect, (cut_bottom(pixels, 5)..., cut_left(pixels, 5)..., cut_right(pixels, 5)...))
    @test eltype(split_columns(pixels, 3)) === PixelRect && eltype(split_rows(area, 3)) === Rect
    rows = Rows(pixels, 15)
    @test rows isa Rows{PixelRect} && row!(rows) == PixelRect(10, 20, 100, 15)
    @test Rows(area, 15) isa Rows{Rect}
end

@testset "ID" begin
    @test ID(1) == ID(1, 0, 0, 0) && ID(1, 2) == ID(1, 2, 0, 0) && ID(1, 2, 3, 4) != ID(1, 2, 3, 5)
    @test isbitstype(ID) && sizeof(ID) == 32 && fieldtypes(ID) == (Int64, Int64, Int64, Int64)
    @test sprint(show, ID(7, -2)) == "ID(7, -2, 0, 0)"
    @test hash(ID(1, 2)) == hash(ID(1, 2)) && length(Set([ID(1), ID(1), ID(2)])) == 2

    window = headless(size = (200, 100))
    rect = placed(window, 10, 10, 80, 24)
    begin_drawing!(window)
    button!(window, ID(1), rect, "a")
    # Every widget needs an identity of its own within a frame ...
    @test_throws ArgumentError button!(window, ID(1), rect, "b")
    @test_throws ArgumentError slider!(window, ID(1), rect, 1, 0:3)[]
    @test_throws ArgumentError begin_scroll!(window, ID(1), rect, 0)
    button!(window, ID(1, 1), rect, "d")
    button!(window, ID(0), rect, "e")               # all zeros is an ID like any other
    end_drawing!(window)
    begin_drawing!(window)                      # the next frame starts afresh
    button!(window, ID(1), rect, "a")
    end_drawing!(window)
    close(window)
end

@testset "relative placement" begin
    black, paper = RGBA{N0f8}(0, 0, 0, 1), RGBA{N0f8}(1, 1, 1, 1)
    # The same rectangle, a fraction of the window, in windows of different sizes.
    spot = Rect(0.25, 0.5, 0.5, 0.25)
    for size in ((200, 100), (100, 200), (333, 77))
        window = headless(; size, background = colorant"white")
        window.gui.style.widget = window.gui.style.border = window.gui.style.halo = RGBA{Float32}(0, 0, 0, 1)
        window.gui.style.button_radius = 0
        draw() = gui_frame(() -> button!(window, ID(1), spot, ""), window)
        draw()
        pixels = pixel_rect(window, spot)
        width, height = size
        @test pixels == PixelRect(round(0.25 * width), round(0.5 * height),
                             round(0.75 * width) - round(0.25 * width),
                             round(0.75 * height) - round(0.5 * height))
        image = screenshot(window)
        columns = Int(pixels.x) + 1:Int(pixels.x + pixels.width)
        rows = Int(pixels.y) + 1:Int(pixels.y + pixels.height)
        @test all(==(black), image[rows, columns]) && count(==(black), image) == length(rows) * length(columns)
        # It reacts where it is drawn.
        click!(window, 0.5 * width, 0.6 * height)
        @test draw() === true
        click!(window, 0.5 * width, 0.4 * height)
        @test draw() === false
        # The two conversions undo each other, and each takes only the other kind.
        @test pixel_rect(window, relative_rect(window, PixelRect(7, 9, 30, 12))) == PixelRect(7, 9, 30, 12)
        @test_throws MethodError pixel_rect(window, pixels)
        @test_throws MethodError relative_rect(window, spot)
        close(window)
    end

    # Widgets take only rectangles relative to the window; the drawing
    # functions only pixels.
    window = headless(size = (200, 100))
    begin_drawing!(window)
    fixed = PixelRect(10, 10, 80, 20)
    @test_throws MethodError button!(window, ID(1), fixed, "Fixed")
    @test_throws MethodError label!(window, fixed, "Fixed")
    @test_throws MethodError background!(window, fixed)
    @test_throws MethodError drop_target!(window, ID(2), fixed; text = true)
    @test_throws MethodError begin_scroll!(window, ID(3), fixed, 0)
    @test_throws MethodError draw_rect!(window, Rect(0, 0, 1, 1), colorant"white")
    @test_throws MethodError push_clip!(window, Rect(0, 0, 1, 1))
    end_drawing!(window)
    close(window)

    # Neighbors share their edge whatever the window size: no gaps, no overlap.
    window = headless(size = (101, 37), background = colorant"white")
    left, right = split_columns(Rect(0, 0, 1, 1), 2)
    @test pixel_rect(window, left).x + pixel_rect(window, left).width == pixel_rect(window, right).x
    @test pixel_rect(window, right).x + pixel_rect(window, right).width == 101
    thirds = [pixel_rect(window, row) for row in split_rows(Rect(0, 0, 1, 1), 3)]
    @test all(thirds[i].y + thirds[i].height == thirds[i + 1].y for i in 1:2) && thirds[3].y + thirds[3].height == 37

    # Text keeps its size; `text_box` says how much room it needs, in the same
    # relative units, so a rectangle can be made to fit.
    tight = text_box(window, "Reset view")
    text_width, _ = measure_text(window.gui.font, "Reset view"; size = 14)
    line = font_metrics(window.gui.font, 14).line_height
    @test tight isa Rect && tight.x == tight.y == 0
    @test tight.width * 101 ≈ ceil(text_width) && tight.height * 37 ≈ ceil(line)
    padded = text_box(window, "Reset view"; padding = window.gui.style.padding)
    width, height = padded.width, padded.height
    @test width * 101 ≈ ceil(text_width) + 12 && height * 37 ≈ ceil(line) + 12
    @test text_box(window, "").height == tight.height == text_box(window, "a\nb").height
    @test text_box(window, "").width == 0
    black_text() = gui_frame(window) do
        label!(window, Rect(0.02, 0.02, tight.width, tight.height), "Reset view"; color = colorant"black")
    end
    black_text()
    image = screenshot(window)
    ink = findall(vec(any(image .!= paper; dims = 1)))
    @test first(ink) >= 2 && last(ink) <= 2 + ceil(text_width) + 1      # all of it shows
    bigger = headless(size = (808, 37))
    @test text_box(bigger, "Reset view"; padding = 6).width ≈ width / 8   # same pixels, smaller fraction
    @test ink_box(window, "Reset view") ==
          relative_rect(window, measure_ink(window.gui.font, "Reset view"; size = 14))
    close(bigger)
    # `font_px` is the size the widgets draw their text at, in pixels.
    @test font_px(window) == 14
    window.gui.style.font_size = 13
    window.scale = 1.25
    @test font_px(window) == 16                                          # 16.25, rounded
    window.gui.style.font_size = 0.1
    @test font_px(window) == 1
    window.gui.style.font_size, window.scale = 14, 1
    close(window)
end

@testset "label" begin
    window = headless(size = (120, 40), background = colorant"white")
    black, paper = colorant"black", RGBA{N0f8}(1, 1, 1, 1)
    rect = placed(window, 10, 10, 100, 20)
    columns(align) = (gui_frame(() -> label!(window, rect, "Hi"; color = black, align), window);
                      findall(vec(any(screenshot(window) .!= paper; dims = 1))))
    left, center, right = columns(:left), columns(:center), columns(:right)
    @test 11 <= first(left) <= 13 && last(right) >= 108 && last(right) <= 110
    @test abs((first(center) + last(center)) / 2 - 60.5) <= 1
    @test length(left) == length(center) == length(right)
    @test_throws ArgumentError gui_frame(() -> label!(window, rect, "Hi"; align = :middle), window)
    # Text is centered vertically, and cut off at the edges of its rectangle.
    gui_frame(() -> label!(window, rect, "Hg"; color = black), window)
    rows = findall(vec(any(screenshot(window) .!= paper; dims = 2)))
    @test abs((first(rows) + last(rows)) / 2 - 20.5) <= 2.5
    gui_frame(() -> label!(window, placed(window, 10, 10, 30, 8), "A very long label"; color = black), window)
    image = screenshot(window)
    @test any(image[11:18, 11:40] .!= paper)
    @test all(==(paper), image[:, 41:end]) && all(==(paper), image[19:end, :]) && all(==(paper), image[1:10, :])
    # A line break is drawn as a space, so the label stays on one line.
    gui_frame(() -> label!(window, rect, "H g"; color = black, align = :center), window)
    spaced = screenshot(window)
    gui_frame(() -> label!(window, rect, "H\ng"; color = black, align = :center), window)
    @test screenshot(window) == spaced
    close(window)
end

@testset "widgets with nothing to report return nothing" begin
    window = headless(size = (120, 40))
    rect = placed(window, 10, 10, 100, 20)
    begin_drawing!(window)
    @test background!(window, rect) === nothing
    @test block_mouse!(window, rect) === nothing
    @test label!(window, rect, "Hi") === nothing
    @test selectable_label!(window, ID(1), rect, "Hi") === nothing
    @test push_overlay!(window) === nothing
    @test pop_overlay!(window) === nothing
    end_drawing!(window)
    close(window)
end

@testset "button" begin
    window = headless(size = (240, 200))
    rect = placed(window, 20, 20, 100, 30)
    draw() = gui_frame(() -> button!(window, ID(1), rect, "Go"), window)
    @test draw() === false
    x, y = 70, 35

    click!(window, x, y)                       # press and release within one frame
    @test draw() === true
    @test draw() === false                     # only in the frame it happens

    press!(window, x, y)
    @test draw() === false                     # held, not yet clicked
    @test wants_mouse(window)
    release!(window)
    @test draw() === true

    press!(window, x, y)                       # dragged off before letting go: no click
    draw()
    feed_mouse_position!(window, x, 180)
    @test draw() === false && wants_mouse(window)   # still held, although the mouse is elsewhere
    release!(window)
    @test draw() === false && !wants_mouse(window)

    press!(window, x, 180)                     # pressed elsewhere and dragged on: no click
    draw()
    feed_mouse_position!(window, x, y)
    release!(window)
    @test draw() === false

    for (px, py, inside) in ((20, 20, true), (119, 49, true), (19, 35, false), (120, 35, false),
                             (70, 19, false), (70, 50, false))     # the edges of the rectangle
        click!(window, px, py)
        @test draw() === inside
    end

    feed_mouse_position!(window, x, y)         # the pointer says it can be clicked
    draw()
    @test window.cursor === Cursors.hand && wants_mouse(window)
    feed_mouse_position!(window, 230, 190)
    draw()
    @test window.cursor === Cursors.arrow && !wants_mouse(window)

    # The keyboard: Tab gives it focus, Enter or Space clicks it.
    key!(window, Buttons.key_tab)
    @test draw() === false && wants_keyboard(window)
    key!(window, Buttons.key_enter)
    @test draw() === true
    key!(window, Buttons.key_space)
    @test draw() === true
    key!(window, Buttons.key_enter; repeat = 3) # holding the key is one click
    @test draw() === true
    @test draw() === false
    click!(window, 230, 190)                   # a click on nothing drops the focus
    draw()
    @test !wants_keyboard(window)
    key!(window, Buttons.key_enter)
    @test draw() === false
    # Clicking the button does not leave the keyboard focus on it, so keys the
    # application uses as shortcuts do not click it again.
    click!(window, x, y)
    @test draw() === true && !wants_keyboard(window)
    key!(window, Buttons.key_space)
    key!(window, Buttons.key_enter)
    @test draw() === false

    # A button that is no longer drawn cannot stay pressed or focused.
    key!(window, Buttons.key_tab)
    press!(window, x, y)
    draw()
    @test wants_mouse(window) && wants_keyboard(window)
    feed_mouse_position!(window, 230, 190)
    gui_frame(() -> nothing, window)
    @test !wants_mouse(window) && !wants_keyboard(window)
    release!(window)

    # The identity is the ID, not the place: a button that moves while it is
    # held is still the one being held.
    moving = Ref(rect)
    move() = gui_frame(() -> button!(window, ID(1), moving[], "Go"), window)
    move()
    press!(window, x, y)
    move()
    moving[] = placed(window, 120, 100, 100, 30)
    feed_mouse_position!(window, 170, 115)
    move()
    release!(window)
    @test move() === true
    close(window)
end

@testset "checkbox" begin
    window = headless(size = (240, 200))
    rect = placed(window, 20, 20, 150, 26)
    state = Ref(false)
    draw() = gui_frame(() -> (state[] = checkbox!(window, ID(1), rect, "Enabled", state[])[]), window)
    @test draw() === false
    click!(window, 150, 33)                    # anywhere in the rectangle
    @test draw() === true
    @test draw() === true                      # stays
    click!(window, 25, 33)                     # on the box itself
    @test draw() === false
    key!(window, Buttons.key_tab)
    draw()
    key!(window, Buttons.key_space)
    @test draw() === true
    # Any size of rectangle is fine, down to nothing.
    for size in ((7.5, 7.5), (300, 3), (0, 0))
        @test gui_frame(() -> checkbox!(window, ID(2), placed(window, 20, 60, size...), "x", true)[], window)
    end
    close(window)
end

@testset "a checkbox under the mouse looks so, checked or not" begin
    window = headless(size = (240, 100))
    style = window.gui.style
    checked = Ref(false)
    # The fill, and the line inside the halo (see `_draw_box!`), which is two
    # pixels wide under the mouse.
    function box_colors()
        gui_frame(() -> checkbox!(window, ID(1), placed(window, 20, 20, 150, 26), "Check", checked[]), window)
        image = screenshot(window)
        return image[28, 24], image[30, 22]
    end
    feed_mouse_position!(window, 200, 80)       # away from it
    @test all(close_to.(box_colors(), (style.widget, style.border)))
    checked[] = true
    @test all(close_to.(box_colors(), (style.accent, style.border)))
    feed_mouse_position!(window, 150, 33)       # over its label
    @test all(close_to.(box_colors(), (style.accent_hover, style.border_hover)))
    checked[] = false
    @test all(close_to.(box_colors(), (style.hover, style.border_hover)))
    close(window)
end

@testset "under the mouse, the outline of a slider, color picker or button lights up" begin
    window = headless(size = (240, 100))
    style = window.gui.style
    place = placed(window, 20, 20, 150, 26)
    # A slider's fill stays as it is, and a color picker's is its color, from
    # its outline in; a button's lightens.
    red = RGBA{N0f8}(1, 0, 0, 1)
    for (draw, fill_x, fill, hover_fill) in ((() -> slider!(window, ID(1), place, 0, 0:10), 160, style.widget, style.widget),
                                             (() -> color_picker!(window, ID(2), place, red), 24, red, red),
                                             (() -> button!(window, ID(3), place, ""), 160, style.widget, style.hover))
        # The fill, and the line inside the halo, halfway down the left edge.
        box_colors() = (gui_frame(draw, window); image = screenshot(window); (image[34, fill_x], image[34, 22]))
        feed_mouse_position!(window, 200, 80)       # away from it
        @test all(close_to.(box_colors(), (fill, style.border)))
        feed_mouse_position!(window, 100, 33)
        @test all(close_to.(box_colors(), (hover_fill, style.border_hover)))
    end
    close(window)
end

@testset "slider" begin
    window = headless(size = (240, 200))
    rect = placed(window, 20, 20, 100, 26)
    value = Ref{Any}(5)
    range = Ref{Any}(0:10)
    draw() = gui_frame(() -> (value[] = slider!(window, ID(1), rect, value[], range[])[]), window)
    @test draw() === 5
    y = 33
    at(fraction) = 20 + fraction * 100

    press!(window, at(0.5), y)
    @test draw() === 5 && window.cursor === Cursors.resize_horizontal
    feed_mouse_position!(window, at(0.82), y)      # dragging: the nearest element of the range
    @test draw() === 8
    feed_mouse_position!(window, at(3.0), y + 80)  # beyond the end, and off the slider: still held
    @test draw() === 10
    feed_mouse_position!(window, at(-1.0), y)
    @test draw() === 0
    release!(window)
    @test draw() === 0
    feed_mouse_position!(window, at(0.5), y)       # moving without the button does nothing
    @test draw() === 0

    # Keys step through the range while it has focus, which Tab gives it, and repeat.
    key!(window, Buttons.key_right)
    @test draw() === 0 && !wants_keyboard(window)     # dragging did not focus it
    key!(window, Buttons.key_tab)
    draw()
    key!(window, Buttons.key_right)
    @test draw() === 1
    key!(window, Buttons.key_right; repeat = 4)
    @test draw() === 6
    key!(window, Buttons.key_left; repeat = 1)
    @test draw() === 4
    key!(window, Buttons.key_right; repeat = 30)
    @test draw() === 10

    # A range with a step always gives one of its elements, of its type.
    range[], value[] = 0:0.25:2, 1.0
    press!(window, at(0.3), y)
    @test draw() === 0.5
    release!(window)
    draw()

    # An interval gives any number in between, as a floating-point number.
    range[], value[] = (0, 4), 1
    @test draw() === 1.0
    press!(window, at(0.25), y)
    @test draw() ≈ 1.0 atol = 0.05
    feed_mouse_position!(window, at(1.0), y)
    @test draw() === 4.0
    release!(window)
    draw()
    key!(window, Buttons.key_left)
    @test draw() ≈ 3.96

    # Huge ranges are fine, as are ranges that count down or are of one element.
    range[], value[] = 0:10_000_000, 0
    press!(window, at(0.5), y)
    @test abs(draw() - 5_000_000) < 100_000
    release!(window)
    draw()
    range[], value[] = 10:-1:0, 10
    press!(window, at(0.99), y)
    @test draw() === 0
    release!(window)
    range[], value[] = 3:3, 3
    press!(window, at(0.7), y)
    @test draw() === 3
    release!(window)
    draw()

    # The mouse leaving the window in the middle of a drag keeps the value.
    range[], value[] = 0:10, 2
    press!(window, at(0.6), y)
    @test draw() === 6
    feed_mouse_position!(window, NaN, NaN)
    @test draw() === 6
    release!(window)
    @test draw() === 6

    # A value outside the range is shown at the nearest end and left alone.
    range[], value[] = 0:10, 99
    click!(window, 230, 190)
    @test draw() === 99

    # The value is shown with `format`.
    text = Ref("")
    gui_frame(window) do
        slider!(window, ID(2), rect, 0.5, (0, 1); format = v -> (text[] = "$(round(Int, 100v))%"))[]
    end
    @test text[] == "50%"
    close(window)
end

@testset "choice" begin
    window = headless(size = (240, 200))
    rect = placed(window, 20, 20, 120, 26)
    options = (:orbit, :pan, :zoom)
    value = Ref{Any}(:orbit)
    draw() = gui_frame(() -> (value[] = choice!(window, ID(1), rect, value[], options)[]), window)
    @test draw() === :orbit                    # also with the mouse nowhere
    y = 33
    segment(i) = 20 + (i - 0.5) * 40
    click!(window, segment(3), y)
    @test draw() === :zoom
    click!(window, segment(2), y)
    @test draw() === :pan && window.cursor === Cursors.hand
    press!(window, segment(1), y)              # pressed on one, released on another: that one
    @test draw() === :pan
    feed_mouse_position!(window, segment(3), y)
    release!(window)
    @test draw() === :zoom
    press!(window, segment(1), y)              # released off the control: nothing
    draw()
    feed_mouse_position!(window, segment(1), 180)
    release!(window)
    @test draw() === :zoom
    key!(window, Buttons.key_left)              # clicking did not give it the keyboard
    @test draw() === :zoom
    key!(window, Buttons.key_tab)
    draw()
    key!(window, Buttons.key_left; repeat = 1)
    @test draw() === :orbit
    key!(window, Buttons.key_left)              # stops at the ends
    @test draw() === :orbit
    key!(window, Buttons.key_right; repeat = 5)
    @test draw() === :zoom

    # A value that is not one of the options is left alone until the user picks.
    value[] = :elsewhere
    click!(window, 230, 190)
    @test draw() === :elsewhere
    click!(window, segment(2), y)
    @test draw() === :pan
    # Vectors and other element types work, and `format` labels the options.
    seen = String[]
    @test gui_frame(window) do
        choice!(window, ID(2), rect, 2, [1, 2, 4]; format = n -> (push!(seen, "$(n)x"); "$(n)x"))[]
    end === 2
    @test seen == ["1x", "2x", "4x"]
    @test gui_frame(() -> choice!(window, ID(3), rect, 1, ())[], window) === 1
    close(window)
end

@testset "a color picker's checkerboard stays put as its outline widens" begin
    window = headless(size = (240, 100))
    draw() = (gui_frame(() -> color_picker!(window, ID(1), placed(window, 20, 20, 150, 26), RGBA(0, 0, 1, 0.4)),
                        window);
              screenshot(window)[26:41, 24:167])        # inside the widest outline, away from the corners
    feed_mouse_position!(window, 200, 80)
    away = draw()
    feed_mouse_position!(window, 100, 33)
    @test draw() == away
    close(window)
end

@testset "the chosen option of a choice is pressed in" begin
    window = headless(size = (240, 100))
    style = window.gui.style
    # Three 40-pixel buttons share a frame and one-pixel seams.
    function draw(value)
        gui_frame(() -> choice!(window, ID(1), placed(window, 20, 20, 120, 26), value, ("a", "b", "c")), window)
        return screenshot(window)
    end
    pixel(image, x, y) = image[y + 1, x + 1]
    first = draw("a")
    @test pixel(first, 22, 33).b < pixel(first, 24, 33).b < pixel(first, 26, 33).b
    @test pixel(first, 59, 33) == pixel(first, 22, 33)
    @test close_to(pixel(first, 26, 33), style.accent)
    @test close_to(pixel(first, 28, 23), style.halo)
    @test close_to(pixel(first, 60, 33), style.halo)
    @test close_to(pixel(first, 61, 33), style.widget)
    # The face extends to the bottom of the frame without a highlight.
    @test pixel(first, 28, 22).b < pixel(first, 28, 24).b < pixel(first, 28, 27).b
    @test close_to(pixel(first, 28, 42), style.accent)
    @test close_to(pixel(first, 28, 43), style.accent)
    middle = draw("b")
    @test close_to(pixel(middle, 59, 33), style.widget)
    @test pixel(middle, 61, 33) == pixel(first, 22, 33)
    @test pixel(middle, 99, 33) == pixel(first, 22, 33)
    @test close_to(pixel(middle, 68, 33), style.accent)
    feed_mouse_position!(window, 40, 33)
    last = draw("c")
    @test close_to(pixel(last, 22, 22), style.hover)
    @test close_to(pixel(last, 59, 43), style.hover)
    @test close_to(pixel(last, 60, 33), style.halo)
    @test pixel(last, 137, 33) == pixel(first, 22, 33)
    key!(window, Buttons.key_tab)
    focused = draw("c")
    @test window.gui.focus == ID(1)
    @test close_to(pixel(focused, 22, 33), style.focus)
    @test close_to(pixel(focused, 23, 33), style.hover)
    @test pixel(focused, 136, 33) == pixel(first, 22, 33)
    close(window)
end

@testset "text field" begin
    window = headless(size = (240, 200))
    window.gui.double_click_time = 0           # no double clicks here
    rect = placed(window, 20, 20, 110, 26)
    text = Ref("abc")
    draw() = gui_frame(() -> (text[] = text_field!(window, ID(1), rect, text[])[]), window)
    @test draw() == "abc" && !wants_keyboard(window) && window.text_input === nothing
    x, y = 120, 33                             # far to the right of the text

    feed_text!(window, "ignored")              # no focus: typing goes nowhere
    @test draw() == "abc"
    feed_mouse_position!(window, x, y)
    draw()
    @test window.cursor === Cursors.text

    click!(window, x, y)                       # focus, caret after the last character
    @test draw() == "abc" && wants_keyboard(window)
    caret = window.text_input
    @test caret isa PixelRect && 20 < caret.x < x && 20 <= caret.y < 46
    feed_text!(window, "d")
    feed_text!(window, "é日")                   # more than one character, not ASCII
    @test draw() == "abcdé日"
    @test window.text_input.x > caret.x        # the caret moved with the text

    key!(window, Buttons.key_backspace)
    @test draw() == "abcdé"

    # What an input method is composing is shown at the caret, which moves
    # with it, and is not part of the text until it is entered.
    caret = window.text_input
    feed_composition!(window, "にほ")
    @test draw() == "abcdé" && window.gui.composing == "にほ"
    @test window.text_input.x > caret.x
    feed_composition!(window, "")
    feed_text!(window, "日")
    @test draw() == "abcdé日" && window.gui.composing == ""
    feed_composition!(window, "x")              # dropped with the focus, and it replaces a selection
    key!(window, Buttons.key_escape)
    @test draw() == "abcdé日" && window.gui.composing == ""
    click!(window, x, y)
    draw()
    feed_button!(window, Buttons.key_left_shift, true)
    key!(window, Buttons.key_left)
    feed_button!(window, Buttons.key_left_shift, false)
    feed_composition!(window, "か")
    @test draw() == "abcdé"
    feed_composition!(window, "")
    @test draw() == "abcdé"
    key!(window, Buttons.key_backspace; repeat = 2)
    @test draw() == "ab"
    key!(window, Buttons.key_left)
    feed_text!(window, "X")
    @test draw() == "aXb"
    key!(window, Buttons.key_home)
    feed_text!(window, "<")
    key!(window, Buttons.key_end)
    feed_text!(window, ">")
    @test draw() == "<aXb>"                    # keys and text are applied in the order they came
    key!(window, Buttons.key_home)
    key!(window, Buttons.key_delete; repeat = 1)
    @test draw() == "Xb>"
    key!(window, Buttons.key_left; repeat = 5)  # the caret stops at the ends
    key!(window, Buttons.key_backspace)
    key!(window, Buttons.key_right; repeat = 9)
    key!(window, Buttons.key_delete)
    @test draw() == "Xb>"

    # Clicking in the text puts the caret at the nearest character boundary.
    text[] = "iiiiiiiiii"
    key!(window, Buttons.key_end)
    draw()
    width = measure_text(window.gui.font, text[]; size = 14)[1]
    start = window.text_input.x - width       # the caret is at the end
    click!(window, start + 0.52 * width, y)
    feed_text!(window, "|")
    @test draw() == "iiiii|iiiii"

    # Enter ends the editing and keeps the text; so does a click elsewhere.
    key!(window, Buttons.key_enter)
    @test draw() == "iiiii|iiiii" && !wants_keyboard(window)
    @test window.text_input === nothing
    feed_text!(window, "ignored")
    @test draw() == "iiiii|iiiii"
    click!(window, x, y)
    draw()
    @test wants_keyboard(window)
    click!(window, 230, 190)
    feed_text!(window, "typed right after clicking away")
    @test draw() == "iiiii|iiiii"              # the focus is gone in that same frame
    @test !wants_keyboard(window) && window.text_input === nothing
    click!(window, x, y)
    draw()
    key!(window, Buttons.key_escape)
    draw()
    @test !wants_keyboard(window)

    # Text longer than the field scrolls so that the caret stays inside it.
    text[] = "a long line of text that does not fit in the field"
    click!(window, x, y)
    draw()
    key!(window, Buttons.key_end)
    draw()
    @test 20 < window.text_input.x <= 130
    key!(window, Buttons.key_home)
    draw()
    @test 20 < window.text_input.x < 40

    # Tab moves between fields, each with its own text.
    other = Ref("")
    both() = gui_frame(window) do
        text[] = text_field!(window, ID(1), rect, text[])[]
        other[] = text_field!(window, ID(2), placed(window, 20, 60, 110, 26), other[])[]
    end
    text[] = ""
    click!(window, x, y)
    both()
    feed_text!(window, "one")
    both()
    key!(window, Buttons.key_tab)
    both()
    feed_text!(window, "two")
    both()
    @test (text[], other[]) == ("one", "two")
    feed_button!(window, Buttons.key_left_shift, true)
    key!(window, Buttons.key_tab)
    both()
    feed_button!(window, Buttons.key_left_shift, false)
    feed_text!(window, "!")
    both()
    @test (text[], other[]) == ("!", "two")    # arriving by Tab selects everything
    close(window)
end

@testset "text field: clusters" begin
    # A letter with two combining marks on it is one place to the caret.
    window = headless(size = (240, 200))
    window.gui.double_click_time = 0
    rect = placed(window, 20, 20, 200, 26)
    text = Ref("aé̂b")
    draw() = gui_frame(() -> (text[] = text_field!(window, ID(1), rect, text[])[]), window)
    gui = window.gui
    selected() = String(collect(text[])[min(gui.anchor, gui.caret) + 1:max(gui.anchor, gui.caret)])
    function chord!(modifier, button)
        feed_button!(window, modifier, true)
        key!(window, button)
        feed_button!(window, modifier, false)
    end
    draw()
    click!(window, 210, 33)
    draw()
    key!(window, Buttons.key_home)
    key!(window, Buttons.key_right)
    draw()
    @test gui.caret == 1
    left = window.text_input.x                  # the left of the letter
    chord!(Buttons.key_left_shift, Buttons.key_right)
    draw()
    @test gui.caret == 4 && selected() == "é̂"
    right = window.text_input.x                 # ... and its right
    @test right > left
    key!(window, Buttons.key_right)              # to the end of the selection
    key!(window, Buttons.key_left)
    draw()
    @test gui.caret == 1 && gui.anchor == 1

    # The mouse: a click on the right half of the letter is after its marks,
    # and dragging over the letter selects them with it.
    click!(window, right - 1, 33)
    draw()
    @test gui.caret == 4 && gui.anchor == 4
    press!(window, left + 1, 33)
    draw()
    feed_mouse_position!(window, right - 1, 33)
    draw()
    release!(window)
    draw()
    @test selected() == "é̂"
    # A double click: the marks are of the word.
    window.gui.double_click_time = 400_000_000
    feed_time!(window, 1_000_000_000)
    click!(window, right - 1, 33)
    click!(window, right - 1, 33)
    draw()
    @test selected() == "aé̂b"
    window.gui.double_click_time = 0

    # Delete takes the letter with its marks; Backspace one mark at a time.
    key!(window, Buttons.key_home)
    key!(window, Buttons.key_right)
    key!(window, Buttons.key_delete)
    @test draw() == "ab"
    text[] = "aé̂b"
    key!(window, Buttons.key_right)
    draw()
    @test gui.caret == 4
    key!(window, Buttons.key_backspace)
    @test draw() == "aéb" && gui.caret == 3
    key!(window, Buttons.key_backspace)
    @test draw() == "aeb" && gui.caret == 2

    # A "\r\n" is one place too. What the layout draws one after the other
    # is not: the two characters of a flag.
    text[] = "a\r\n🇫🇷"
    key!(window, Buttons.key_home)
    key!(window, Buttons.key_right; repeat = 1)
    draw()
    @test gui.caret == 3
    key!(window, Buttons.key_right)
    draw()
    @test gui.caret == 4
    key!(window, Buttons.key_left; repeat = 1)
    draw()
    @test gui.caret == 1
    close(window)
end

@testset "selection and clipboard" begin
    window = headless(size = (240, 200))
    style = window.gui.style
    window.gui.double_click_time = 0
    rect = placed(window, 20, 20, 200, 26)
    text = Ref("hello brave world")
    draw() = gui_frame(() -> (text[] = text_field!(window, ID(1), rect, text[])[]), window)
    x, y = 210, 33
    command, words = COMMAND, WORDS
    # Press `button` while `modifier` is held.
    function chord!(modifier, button; repeat = 0)
        feed_button!(window, modifier, true)
        key!(window, button; repeat)
        feed_button!(window, modifier, false)
    end
    selected() = (gui = window.gui; String(collect(text[])[min(gui.anchor, gui.caret) + 1:max(gui.anchor, gui.caret)]))
    draw()
    click!(window, x, y)
    draw()
    key!(window, Buttons.key_end)
    draw()
    @test selected() == ""

    # Shift with the arrow keys selects; typing replaces the selection.
    chord!(Buttons.key_left_shift, Buttons.key_left; repeat = 4)
    draw()
    @test selected() == "world"
    feed_text!(window, "new")
    @test draw() == "hello brave new" && selected() == ""
    chord!(Buttons.key_left_shift, Buttons.key_home)
    draw()
    @test selected() == "hello brave new"
    key!(window, Buttons.key_right)              # without Shift the selection collapses to that end
    feed_text!(window, "!")
    @test draw() == "hello brave new!"
    chord!(Buttons.key_left_shift, Buttons.key_left; repeat = 3)
    key!(window, Buttons.key_left)               # ... or to the other end
    feed_text!(window, "_")
    @test draw() == "hello brave _new!"
    chord!(Buttons.key_left_shift, Buttons.key_left; repeat = 1)
    key!(window, Buttons.key_backspace)          # deleting removes the selection, once
    @test draw() == "hello bravenew!"
    chord!(Buttons.key_left_shift, Buttons.key_right; repeat = 2)
    key!(window, Buttons.key_delete)
    @test draw() == "hello brave!"

    # Whole words, with the word modifier.
    text[] = "alpha beta_2  gamma"
    key!(window, Buttons.key_end)
    chord!(words, Buttons.key_left)
    feed_text!(window, "|")
    @test draw() == "alpha beta_2  |gamma"
    chord!(words, Buttons.key_left; repeat = 1)  # to the start of "beta_2", then of "alpha"
    feed_text!(window, "|")
    @test draw() == "|alpha beta_2  |gamma"
    chord!(words, Buttons.key_right)
    chord!(words, Buttons.key_right)
    feed_text!(window, "|")
    @test draw() == "|alpha beta_2|  |gamma"
    chord!(words, Buttons.key_backspace)         # the bar is not part of a word: it and the word go
    @test draw() == "|alpha   |gamma"
    key!(window, Buttons.key_home)
    key!(window, Buttons.key_right)
    chord!(words, Buttons.key_delete)
    @test draw() == "|   |gamma"

    # The clipboard. Headless windows share one of their own.
    set_clipboard!(window, "")
    @test get_clipboard(window) == ""
    text[] = "copy this text"
    chord!(command, Buttons.key_a)
    draw()
    @test selected() == "copy this text"
    chord!(command, Buttons.key_c)
    @test draw() == "copy this text" && get_clipboard(window) == "copy this text"
    key!(window, Buttons.key_end)
    chord!(command, Buttons.key_v)
    @test draw() == "copy this textcopy this text"
    chord!(Buttons.key_left_shift, Buttons.key_left; repeat = 3)
    chord!(command, Buttons.key_x)
    @test draw() == "copy this textcopy this " && get_clipboard(window) == "text"
    chord!(command, Buttons.key_a)
    chord!(command, Buttons.key_v)                # pasting replaces the selection
    @test draw() == "text"
    chord!(command, Buttons.key_c)                # nothing selected: the clipboard is left alone
    draw()
    @test get_clipboard(window) == "text"
    set_clipboard!(window, "two\nlines\tand\0more\e")
    @test get_clipboard(window) == "two\nlines\tandmore\e"
    chord!(command, Buttons.key_a)
    chord!(command, Buttons.key_v)
    # Line breaks and tabs are kept (and drawn on one line); other control characters go.
    @test draw() == "two\nlines\tandmore"
    @test length(window.gui.positions) == length("two\nlines\tandmore") + 1
    @test issorted(window.gui.positions)
    feed_button!(window, command, true)          # a character reported along with the shortcut is not typed
    feed_text!(window, "v")
    feed_button!(window, command, false)
    @test draw() == "two\nlines\tandmore"
    chord!(command, Buttons.key_a)
    chord!(command, Buttons.key_c)                # and copied as they are
    draw()
    @test get_clipboard(window) == "two\nlines\tandmore"
    set_clipboard!(window, "two\nlines\tand\0more\e")
    other = headless(size = (32, 32))
    @test get_clipboard(other) == "two\nlines\tandmore\e"   # shared between headless windows
    # Files on the clipboard: absolute paths, and as text for those who only take text.
    @test isempty(get_clipboard_paths(window))
    copied = [abspath("a file.txt"), abspath("dir")]
    @test set_clipboard_paths!(window, ["a file.txt", SubString("dir/", 1, 3)]) === nothing
    @test get_clipboard_paths(other) == copied && get_clipboard(other) == join(copied, '\n')
    push!(get_clipboard_paths(window), "mine")              # a copy: not the clipboard's own
    @test get_clipboard_paths(window) == copied
    set_clipboard!(window, "text again")                    # text replaces the files
    @test isempty(get_clipboard_paths(window)) && get_clipboard(window) == "text again"
    set_clipboard_paths!(window, copied)
    set_clipboard_paths!(window, String[])                  # no files: an empty clipboard
    @test isempty(get_clipboard_paths(window)) && get_clipboard(window) == ""
    @test_throws ArgumentError set_clipboard_paths!(window, ["nul\0here"])
    if Sys.isunix()
        set_clipboard_paths!(window, ["/not\xffutf8"])      # a path need not be text
        @test get_clipboard_paths(window) == ["/not\xffutf8"] && get_clipboard(window) == ""
    end
    close(other)

    # The mouse: a drag selects, Shift with a click extends.
    text[] = "iiiiiiiiii"
    key!(window, Buttons.key_end)
    draw()
    width = measure_text(window.gui.font, text[]; size = 14)[1]
    start = window.text_input.x - width
    at(n) = start + (n + 0.02) * width / 10    # just right of the boundary after n characters
    press!(window, at(2), y)
    draw()
    feed_mouse_position!(window, at(6), y)
    draw()
    @test (window.gui.anchor, window.gui.caret) == (2, 6)
    feed_mouse_position!(window, at(1), y + 60)  # the drag goes on outside the field
    draw()
    @test (window.gui.anchor, window.gui.caret) == (2, 1)
    release!(window)
    draw()
    feed_mouse_position!(window, at(8), y)       # moving without the button changes nothing
    draw()
    @test (window.gui.anchor, window.gui.caret) == (2, 1)
    feed_button!(window, Buttons.key_left_shift, true)
    click!(window, at(7), y)
    feed_button!(window, Buttons.key_left_shift, false)
    draw()
    @test (window.gui.anchor, window.gui.caret) == (2, 7)
    feed_text!(window, "-")
    @test draw() == "ii-iii"

    # Two clicks in quick succession select a word, three everything.
    window.gui.double_click_time = FrontPane.DOUBLE_CLICK_TIME     # the default, 400 ms; the clock stands still
    text[] = "one two three"
    width = measure_text(window.gui.font, text[]; size = 14)[1]
    key!(window, Buttons.key_end)
    draw()
    start = window.text_input.x - width
    middle = start + measure_text(window.gui.font, "one tw"; size = 14)[1]
    click!(window, 230, 190)                     # leave, so that the next click counts as the first
    draw()
    click!(window, middle, y)
    draw()
    @test selected() == ""
    click!(window, middle, y)
    draw()
    @test selected() == "two"
    click!(window, middle, y)
    draw()
    @test selected() == "one two three"
    click!(window, middle, y)                    # and on
    draw()
    @test selected() == "one two three"
    feed_time!(window, window.gui.double_click_time)       # a click this long after the last is a new one
    click!(window, middle, y)
    draw()
    @test selected() == ""
    feed_time!(window, window.gui.double_click_time - 1)   # and one just short of that adds to it
    click!(window, middle, y)
    draw()
    @test selected() == "two"
    # So does one as far away as the double-click distance, and no farther.
    window.gui.double_click_distance = 3
    feed_time!(window, window.gui.double_click_time)
    click!(window, middle, y)
    draw()
    click!(window, middle + 3, y - 3)
    draw()
    @test selected() == "two"
    feed_time!(window, window.gui.double_click_time)
    click!(window, middle, y)
    draw()
    click!(window, middle + 4, y)
    draw()
    @test selected() == ""

    # Selected text is drawn on a highlight.
    chord!(command, Buttons.key_a)
    draw()
    image = screenshot(window)
    @test count(pixel -> pixel.b > pixel.r + 0.2 && pixel.b > 0.4, image[26:40, 28:80]) > 200
    close(window)
    @test_throws ArgumentError get_clipboard(window)
    @test_throws ArgumentError set_clipboard!(window, "x")
    @test_throws ArgumentError get_clipboard_paths(window)
    @test_throws ArgumentError set_clipboard_paths!(window, ["/x"])
end

@testset "selectable label" begin
    window = headless(size = (240, 120))
    window.gui.double_click_time = 0
    rect = placed(window, 20, 20, 200, 26)
    text = "hello brave world"
    align = :left
    draw() = gui_frame(() -> selectable_label!(window, ID(1), rect, text; align), window)
    x, y = 215, 33                               # right of the text
    command = COMMAND
    function chord!(modifier, button; repeat = 0)
        feed_button!(window, modifier, true)
        key!(window, button; repeat)
        feed_button!(window, modifier, false)
    end
    selected() = (gui = window.gui; String(collect(text)[min(gui.anchor, gui.caret) + 1:max(gui.anchor, gui.caret)]))
    @test draw() === nothing && !wants_keyboard(window)
    feed_mouse_position!(window, x, y)
    draw()
    @test window.cursor === Cursors.text

    # A click gives it the keyboard, but no text input: there is nothing to type into.
    click!(window, x, y)
    draw()
    @test wants_keyboard(window) && window.text_input === nothing
    @test (window.gui.anchor, window.gui.caret) == (17, 17)

    # Shift with the arrow keys selects, and the selection can be copied.
    set_clipboard!(window, "")
    chord!(Buttons.key_left_shift, Buttons.key_left; repeat = 4)
    draw()
    @test selected() == "world"
    chord!(command, Buttons.key_c)
    draw()
    @test get_clipboard(window) == "world"
    chord!(Buttons.key_left_shift, Buttons.key_home)
    draw()
    @test selected() == "hello brave world"
    key!(window, Buttons.key_left)                # without Shift the selection collapses
    chord!(WORDS, Buttons.key_right)              # and the word modifier moves by words
    draw()
    @test (window.gui.anchor, window.gui.caret) == (5, 5)

    # Nothing changes it: typing, deleting, cutting and pasting do nothing.
    chord!(command, Buttons.key_a)
    feed_text!(window, "typed")
    key!(window, Buttons.key_backspace)
    key!(window, Buttons.key_delete)
    chord!(command, Buttons.key_v)
    draw()
    @test selected() == "hello brave world" && window.text_input === nothing
    set_clipboard!(window, "kept")
    chord!(command, Buttons.key_x)                # nor does cut copy
    draw()
    @test get_clipboard(window) == "kept"

    # While it has the keyboard, the keys are not the application's.
    feed_key!(window, Buttons.key_c; holding = command)
    @test gui_frame(window) do
        selectable_label!(window, ID(1), rect, text)
        pressed(window, Buttons.key_c)
    end == false

    # Escape leaves it, as does a click elsewhere.
    key!(window, Buttons.key_escape)
    draw()
    @test !wants_keyboard(window)
    click!(window, x, y)
    draw()
    @test wants_keyboard(window)
    click!(window, 230, 110)
    draw()
    @test !wants_keyboard(window)

    # A double click selects a word, and Tab arrives with everything selected.
    window.gui.double_click_time = FrontPane.DOUBLE_CLICK_TIME
    middle = 20 + measure_text(window.gui.font, "hello br"; size = 14)[1]
    click!(window, middle, y)
    draw()
    click!(window, middle, y)
    draw()
    @test selected() == "brave"
    click!(window, 230, 110)
    draw()
    key!(window, Buttons.key_tab)
    draw()
    @test wants_keyboard(window) && selected() == "hello brave world"

    # Selected text is drawn on a highlight.
    image = screenshot(window)
    @test count(pixel -> pixel.b > pixel.r + 0.2 && pixel.b > 0.4, image[26:40, 22:120]) > 200

    # Text longer than the label scrolls to keep the caret in view.
    text = "a long line of text that is much wider than the label it is in"
    draw()
    key!(window, Buttons.key_end)
    draw()
    @test window.gui.text_offset > 0
    key!(window, Buttons.key_home)
    draw()
    @test window.gui.text_offset == 0
    key!(window, Buttons.key_escape)

    # Aligned text: clicks land on the characters where they are drawn, and
    # the text stays where it is when the label takes focus.
    text = "abc"
    width = measure_text(window.gui.font, text; size = 14)[1]
    for (align_, left) in ((:right, 220 - width), (:center, 20 + (200 - width) / 2))
        align = align_
        click!(window, 230, 110)
        draw()
        before = screenshot(window)
        click!(window, left + measure_text(window.gui.font, "a"; size = 14)[1] + 0.3, y)
        draw()
        @test wants_keyboard(window) && (window.gui.anchor, window.gui.caret) == (1, 1)
        after = screenshot(window)
        changed = findall(before .!= after)
        @test !isempty(changed)                   # the caret, and nothing else
        @test all(index -> abs(index[2] - (left + measure_text(window.gui.font, "a"; size = 14)[1])) <= 2, changed)
    end

    # Enter leaves it too; Ctrl+C with nothing selected leaves the clipboard alone.
    align = :left
    click!(window, x, y)
    draw()
    set_clipboard!(window, "kept")
    chord!(command, Buttons.key_c)
    draw()
    @test wants_keyboard(window) && get_clipboard(window) == "kept"
    key!(window, Buttons.key_enter)
    draw()
    @test !wants_keyboard(window)

    # Text that the application changes under the selection: the caret stays in it.
    text = "a status line"
    key!(window, Buttons.key_tab)
    draw()
    @test selected() == "a status line"
    text = "ok"
    draw()
    @test selected() == "ok"
    chord!(command, Buttons.key_c)
    draw()
    @test get_clipboard(window) == "ok"
    key!(window, Buttons.key_escape)
    draw()

    # From a text field to the label with Tab and back: text input only in the field.
    field_text = "edit"
    both() = gui_frame(window) do
        field_text = text_field!(window, ID(2), placed(window, 20, 60, 200, 26), field_text)[]
        selectable_label!(window, ID(1), rect, text)
    end
    both()
    click!(window, 100, 73)
    both()
    @test window.text_input !== nothing
    key!(window, Buttons.key_tab)
    feed_text!(window, "typed")
    both()
    @test wants_keyboard(window) && window.text_input === nothing && field_text == "edit"
    @test selected() == "ok"
    key!(window, Buttons.key_tab)
    feed_text!(window, "!")
    both()
    @test window.text_input !== nothing && field_text == "!"
    key!(window, Buttons.key_escape)
    both()

    # The color is that of the text and of the caret.
    text = "WWWW"
    gui_frame(() -> selectable_label!(window, ID(1), rect, text; color = colorant"red"), window)
    @test count(pixel -> pixel.r > 0.8 && pixel.g < 0.2, screenshot(window)[21:46, 21:220]) > 30

    # Another widget's `use_*!` given its ID is an error, as for every widget.
    use_text_field!(window, ID(1), "x")
    @test_throws "use_text_field!" draw()

    # The keywords are checked, and it needs a frame.
    begin_drawing!(window)
    @test_throws ArgumentError selectable_label!(window, ID(2), rect, "x"; align = :middle)
    end_drawing!(window)
    @test_throws ArgumentError selectable_label!(window, ID(2), rect, "x")
    close(window)
end

@testset "what the mouse is over" begin
    window = headless(size = (300, 240))
    # Of two overlapping widgets, the one drawn later is on top and gets the click.
    hits = Symbol[]
    overlapping() = gui_frame(window) do
        button!(window, ID(1), placed(window, 20, 20, 100, 40), "Below") && push!(hits, :below)
        button!(window, ID(2), placed(window, 80, 30, 100, 40), "Above") && push!(hits, :above)
    end
    overlapping()
    click!(window, 100, 40)                             # where they overlap
    overlapping()
    @test hits == [:above]
    click!(window, 40, 25)                              # the part of the lower one that shows
    overlapping()
    @test hits == [:above, :below]

    # A rectangle given to `block_mouse!` covers the widgets drawn before it,
    # and belongs to the interface although nothing in it reacts.
    empty!(hits)
    covered() = gui_frame(window) do
        button!(window, ID(1), placed(window, 20, 20, 100, 40), "Below") && push!(hits, :below)
        @test block_mouse!(window, placed(window, 80, 10, 150, 100)) === nothing
        button!(window, ID(2), placed(window, 160, 30, 60, 30), "On top") && push!(hits, :on_top)
    end
    covered()
    click!(window, 100, 40)                             # on the lower button, under the cover
    covered()
    click!(window, 190, 45)                             # a widget drawn after the cover works
    covered()
    click!(window, 40, 40)                              # and so does the uncovered part below
    covered()
    @test hits == [:on_top, :below]

    # Whether a point is on the interface, for events the application handles itself.
    @test over_gui(window, (40, 40)) && over_gui(window, (225, 105)) && over_gui(window, (190, 45))
    @test !over_gui(window, (250, 200)) && !over_gui(window, (10, 10))
    @test over_gui(window)                              # where the mouse is now
    feed_mouse_position!(window, 200, 100)              # on the cover, not on a widget
    covered()
    @test wants_mouse(window) && window.cursor === Cursors.arrow
    feed_mouse_position!(window, NaN, NaN)
    covered()
    @test !over_gui(window) && !wants_mouse(window)
    gui_frame(() -> nothing, window)                    # nothing drawn: nothing is interface
    @test !over_gui(window, (40, 40))

    # While one widget is held, others do not light up or take the click.
    pair() = gui_frame(window) do
        (button!(window, ID(1), placed(window, 20, 20, 100, 30), "First"),
         button!(window, ID(2), placed(window, 20, 60, 100, 30), "Second"))
    end
    pair()
    press!(window, 70, 35)
    pair()
    feed_mouse_position!(window, 70, 75)
    pair()
    @test window.cursor === Cursors.arrow                # the second one is not hovered
    release!(window)
    @test pair() == (false, false)

    # Widgets are clipped like everything else: the hidden part does not react.
    clipped() = gui_frame(window) do
        push_clip!(window, PixelRect(0, 0, 60, 240))
        clicked = button!(window, ID(1), placed(window, 20, 20, 100, 30), "Half hidden")
        pop_clip!(window)
        clicked
    end
    clipped()
    click!(window, 90, 35)
    @test clipped() === false && !over_gui(window, (90, 35))
    click!(window, 40, 35)
    @test clipped() === true

    # Which widget the mouse is over, for the application: known before the
    # widget is drawn as well as after, and between frames.
    seen = Tuple{Bool,Bool}[]
    tips() = gui_frame(window) do
        before = hovered(window, ID(1))
        button!(window, ID(1), placed(window, 20, 20, 100, 40), "Below")
        push!(seen, (before, hovered(window, ID(1))))
        button!(window, ID(2), placed(window, 80, 30, 100, 40), "Above")
    end
    gui_frame(() -> nothing, window)
    feed_mouse_position!(window, 40, 25)
    tips()
    @test seen[end] == (false, false)                   # not drawn in the last frame
    @test hovered(window, ID(1)) && !hovered(window, ID(2))     # as of the frame just drawn
    tips()
    @test seen[end] == (true, true)
    feed_mouse_position!(window, 100, 40)               # where they overlap: the top one
    tips()
    @test seen[end] == (false, false) && hovered(window, ID(2))
    @test !hovered(window, FrontPane.NO_ID)
    feed_mouse_position!(window, 200, 100)              # on a cover, which is no widget
    covered()
    @test !hovered(window, FrontPane.NO_ID) && !hovered(window, ID(1)) && !hovered(window, ID(2))
    feed_mouse_position!(window, 100, 40)               # under the cover
    covered()
    @test !hovered(window, ID(1)) && !hovered(window, ID(2))
    feed_mouse_position!(window, NaN, NaN)              # outside the window
    tips()
    @test !hovered(window, ID(1)) && !hovered(window, ID(2))
    # While one widget is held, no other is hovered.
    feed_mouse_position!(window, 40, 25)
    tips()
    press!(window, 40, 25)
    tips()
    @test hovered(window, ID(1))
    feed_mouse_position!(window, 100, 40)
    tips()
    @test !hovered(window, ID(1)) && !hovered(window, ID(2))
    release!(window)
    tips()
    @test hovered(window, ID(2))
    gui_frame(() -> nothing, window)                    # no longer drawn
    @test !hovered(window, ID(2))
    tips()
    lock_mouse!(window, true)                           # a locked mouse is not over anything
    tips()
    @test !hovered(window, ID(2)) && seen[end] == (false, false)
    lock_mouse!(window, false)
    close(window)
end

# The user does one thing at a time with the left button, slower than the
# frames, so a frame holds at most the end of one thing and the start of the
# next: a release of what was held, then a press. When a slow frame holds
# more, the last press wins, but a widget held from before still gets its
# release. All of it happens where the mouse is at the end of the frame.
@testset "the left button in a frame" begin
    window = headless(size = (240, 200))
    a, b = placed(window, 20, 20, 100, 30), placed(window, 20, 60, 100, 30)
    clicks = Bool[]
    function two()
        gui_frame(window) do
            empty!(clicks)
            push!(clicks, button!(window, ID(1), a, "A"), button!(window, ID(2), b, "B"))
        end
        return clicks
    end
    two()

    # The mouse is where the frame's input left it: all of it happened there.
    press!(window, 70, 180)                     # pressed off both, moved onto A, let go
    feed_mouse_position!(window, 70, 35)
    release!(window)
    @test two() == [true, false]
    click!(window, 70, 35)                      # clicked on A, moved off
    feed_mouse_position!(window, 70, 180)
    @test two() == [false, false]

    # Of two clicks in a frame, the last is the thing.
    click!(window, 70, 35)
    click!(window, 70, 75)
    @test two() == [false, true]
    click!(window, 70, 75)                      # and a press after a click takes over
    press!(window, 70, 35)
    @test two() == [false, false] && window.gui.active == ID(1)
    release!(window)
    @test two() == [true, false]

    # A widget held from an earlier frame is let go by the first release,
    # wherever the frame goes after. That is a click, unless a later one in
    # the frame takes its place: a frame has one click at most.
    press!(window, 70, 35)
    two()
    release!(window)
    click!(window, 70, 75)
    @test two() == [false, true] && window.gui.active == FrontPane.NO_ID
    press!(window, 70, 35)
    two()
    release!(window)
    click!(window, 70, 180)                     # a click on nothing is the last one too
    @test two() == [false, false]
    press!(window, 70, 35)                      # let go and pressed again: clicked, and held
    two()
    release!(window)
    press!(window, 70, 35)
    @test two() == [true, false] && window.gui.active == ID(1)
    release!(window)
    @test two() == [true, false] && window.gui.active == FrontPane.NO_ID

    # A drag follows the mouse in the frame it is let go too.
    value = 0.0
    slide() = gui_frame(() -> (value = slider!(window, ID(3), b, value, (0, 1))[]), window)
    slide()
    press!(window, 20, 75)
    slide()
    feed_mouse_position!(window, 70, 75)
    release!(window)
    @test slide() == 0.5
    click!(window, 95, 75)                      # a click is a press and its release
    @test slide() == 0.75

    # Tab goes by whether Shift was down when it was pressed.
    tabs() = gui_frame(window) do
        button!(window, ID(1), a, "A"); button!(window, ID(2), b, "B")
        return window.gui.focus
    end
    tabs()
    key!(window, Buttons.key_tab)
    @test tabs() == ID(1)
    feed_button!(window, Buttons.key_left_shift, true)
    feed_button!(window, Buttons.key_tab, true)
    feed_button!(window, Buttons.key_left_shift, false)
    feed_button!(window, Buttons.key_tab, false)
    @test tabs() == ID(2)                       # backward from the first, around to the last
    feed_key!(window, Buttons.key_tab; holding = Buttons.key_left_shift)
    @test tabs() == ID(1)

    # A double click within one frame selects a word.
    text = "one two"
    field() = gui_frame(() -> (text = text_field!(window, ID(4), a, text)[]), window)
    field()
    window.gui.double_click_time = FrontPane.DOUBLE_CLICK_TIME
    middle = 20 + window.gui.style.padding + measure_text(window.gui.font, "one tw"; size = 14)[1]
    click!(window, middle, 35)
    click!(window, middle, 35)
    field()
    @test (window.gui.anchor, window.gui.caret) == (4, 7)
    close(window)
end

# The keyboard: moving the focus, with Tab, a click or a drop, ends one thing
# and starts the next. A frame's keys go to one place: where the last key was
# typed, and only those typed there since the focus last moved. The rest are
# dropped.
@testset "the keyboard in a frame" begin
    window = headless(size = (240, 200))
    texts = ["a", "b", "c"]
    went = Bool[]
    function fields(; button = false)
        gui_frame(window) do
            for i in 1:3
                texts[i] = text_field!(window, ID(i), placed(window, 20, 20 + 40(i - 1), 100, 26), texts[i])[]
            end
            empty!(went)
            if button
                push!(went, button!(window, ID(4), placed(window, 140, 20, 80, 26), "Go"))
                push!(went, button!(window, ID(5), placed(window, 140, 60, 80, 26), "Stop"))
            end
            return window.gui.focus
        end
    end
    fields()
    click!(window, 70, 33)                      # the first field, the caret after its "a"
    fields()

    # Typing, Tab, typing: the keys after Tab go to the next field, which Tab
    # selected all of; those before it are dropped.
    feed_text!(window, "x")
    key!(window, Buttons.key_tab)
    feed_text!(window, "y")
    @test fields() == ID(2) && texts == ["a", "y", "c"]
    # A key and then Tab: the key goes where it was typed.
    feed_text!(window, "z")
    key!(window, Buttons.key_tab)
    @test fields() == ID(3) && texts == ["a", "yz", "c"]
    # The same with a click.
    feed_text!(window, "w")
    click!(window, 70, 33)
    feed_text!(window, "v")
    @test fields() == ID(1) && texts == ["av", "yz", "c"]
    # However many moves: the last keys, where they were typed.
    feed_text!(window, "1")
    key!(window, Buttons.key_tab)
    feed_text!(window, "2")
    key!(window, Buttons.key_tab)
    feed_text!(window, "3")
    @test fields() == ID(3) && texts == ["av", "yz", "3"]
    # Text dropped on a field gives it the focus, and what is typed after.
    feed_text!(window, "p")
    feed_drop!(window, "q", ID(1))
    feed_text!(window, "r")
    @test fields() == ID(1) && texts == ["avqr", "yz", "3"]
    # Shift, Ctrl, Alt and Super are not keys: Shift pressed for the next
    # field's first capital does not take the keys from where they were typed.
    feed_text!(window, "s")
    key!(window, Buttons.key_tab)
    feed_button!(window, Buttons.key_left_shift, true)
    @test fields() == ID(2) && texts == ["avqrs", "yz", "3"]
    feed_button!(window, Buttons.key_left_shift, false)

    # The application is one place too: it gets the keys typed while no
    # widget had the focus, if those are the last.
    function keys()
        gui_frame(window) do
            text_field!(window, ID(1), placed(window, 20, 20, 100, 26), "")
            return pressed(window, Buttons.key_q), pressed(window, Buttons.key_w)
        end
    end
    click!(window, 200, 180)                    # on nothing: no focus
    keys()
    key!(window, Buttons.key_q)
    key!(window, Buttons.key_tab)               # to the field
    @test keys() == (true, false)
    click!(window, 200, 180)
    keys()
    key!(window, Buttons.key_q)
    key!(window, Buttons.key_tab)
    key!(window, Buttons.key_w)                 # typed into the field
    @test keys() == (false, false)
    key!(window, Buttons.key_q)
    click!(window, 200, 180)                    # away from it
    key!(window, Buttons.key_w)
    @test keys() == (false, true)

    # A button reached with Tab is clicked by Space before Tab moves on.
    click!(window, 200, 180)
    fields(button = true)
    for _ in 1:4
        key!(window, Buttons.key_tab)
    end
    @test fields(button = true) == ID(4)
    key!(window, Buttons.key_space)
    key!(window, Buttons.key_tab)
    @test fields(button = true) == ID(5) && went == [true, false]
    close(window)
end

# More of the keyboard in a frame: what a line of text does after the focus
# has moved on from it, Escape and Enter as moves of the focus, and text that
# comes with a shortcut.
@testset "the keyboard in a frame: more" begin
    window = headless(size = (240, 200))
    texts = ["one", "two", "six"]
    function fields()
        gui_frame(window) do
            for i in 1:3
                texts[i] = text_field!(window, ID(i), placed(window, 20, 20 + 40(i - 1), 100, 26), texts[i])[]
            end
            return window.gui.focus
        end
    end
    function first_field()                      # the caret at the end of the first field's "one"
        texts .= ["one", "two", "six"]
        feed_time!(window, 1_000_000_000)       # long enough after the last click not to add to it
        click!(window, 119, 33)
        fields(); fields()
    end
    fields()

    # A drop moves the focus, and Tab after it moves it on.
    first_field()
    feed_drop!(window, "D", ID(2))
    key!(window, Buttons.key_tab)
    @test fields() == ID(3) && texts == ["one", "twoD", "six"]
    # A click, typing, then Tab: the typing goes where the click put the caret.
    first_field()
    click!(window, 20 + 6 + measure_text(window.gui.font, "t"; size = 14)[1], 73)
    feed_text!(window, "X")
    key!(window, Buttons.key_tab)
    @test fields() == ID(3) && texts == ["one", "tXwo", "six"]
    # Text that comes with a shortcut is not typed, nor does it take the keys
    # from where they were typed.
    first_field()
    feed_text!(window, "ab")
    key!(window, Buttons.key_tab)
    feed_button!(window, COMMAND, true)
    feed_button!(window, Buttons.key_s, true)
    feed_text!(window, "s")                     # as some systems also report
    feed_button!(window, Buttons.key_s, false)
    feed_button!(window, COMMAND, false)
    @test fields() == ID(2) && texts == ["oneab", "two", "six"]
    if !Sys.isapple()
        # Ctrl with Alt is AltGr, as Windows reports it: that types.
        first_field()
        feed_button!(window, Buttons.key_left_control, true)
        feed_button!(window, Buttons.key_right_alt, true)
        feed_button!(window, Buttons.key_q, true)
        feed_text!(window, "@")
        feed_button!(window, Buttons.key_q, false)
        feed_button!(window, Buttons.key_right_alt, false)
        feed_button!(window, Buttons.key_left_control, false)
        @test fields() == ID(1) && texts == ["one@", "two", "six"]
        # Nor are AltGr's letters the field's shortcuts: AltGr+A types `ą` on
        # a Polish keyboard rather than selecting all, and AltGr+X `ź` rather
        # than cutting.
        function altgr!(key, typed)
            foreach(b -> feed_button!(window, b, true), (Buttons.key_left_control, Buttons.key_right_alt, key))
            feed_text!(window, typed)
            foreach(b -> feed_button!(window, b, false), (key, Buttons.key_right_alt, Buttons.key_left_control))
        end
        first_field()
        altgr!(Buttons.key_a, "ą")
        @test fields() == ID(1) && texts[1] == "oneą"
        set_clipboard!(window, "before")
        feed_key!(window, Buttons.key_home; holding = Buttons.key_left_shift)
        altgr!(Buttons.key_x, "ź")
        @test fields() == ID(1) && texts[1] == "ź" && get_clipboard(window) == "before"
    end
    # Typing, then a press on a field drawn earlier: its drag selects.
    first_field()
    feed_time!(window, 1_000_000_000)
    click!(window, 119, 113)                    # the last field, the caret after its "six"
    fields()
    feed_text!(window, "x")
    press!(window, 21, 33)
    fields()
    feed_mouse_position!(window, 119, 33)
    fields()
    release!(window)
    @test fields() == ID(1) && texts == ["one", "two", "sixx"] && (window.gui.anchor, window.gui.caret) == (0, 3)

    # Escape leaves a widget, and Enter a text field, in the order they came:
    # what follows is the application's.
    value, clicked = 5, false
    function others(ask = () -> nothing)
        gui_frame(window) do
            texts[1] = text_field!(window, ID(1), placed(window, 20, 20, 100, 26), texts[1])[]
            clicked = button!(window, ID(4), placed(window, 140, 20, 80, 26), "Go")
            value = slider!(window, ID(5), placed(window, 140, 60, 80, 26), value, 0:10)[]
            return ask()
        end
    end
    others(); click!(window, 200, 180); others()
    key!(window, Buttons.key_tab); key!(window, Buttons.key_tab); others()
    @test window.gui.focus == ID(4)
    key!(window, Buttons.key_escape)
    key!(window, Buttons.key_enter)
    @test !others(() -> pressed(window, Buttons.key_escape)) && !clicked && window.gui.focus == FrontPane.NO_ID
    key!(window, Buttons.key_tab); key!(window, Buttons.key_tab); key!(window, Buttons.key_tab); others()
    @test window.gui.focus == ID(5)
    key!(window, Buttons.key_escape)
    key!(window, Buttons.key_right)
    @test others(() -> pressed(window, Buttons.key_right)) && value == 5
    texts[1] = "hello"
    click!(window, 70, 33); others()
    key!(window, Buttons.key_escape)
    key!(window, Buttons.key_x)
    feed_text!(window, "x")
    @test others(() -> pressed(window, Buttons.key_x)) && texts[1] == "hello"
    click!(window, 70, 33); others()
    key!(window, Buttons.key_enter)
    key!(window, Buttons.key_y)
    feed_text!(window, "y")
    @test others(() -> pressed(window, Buttons.key_y)) && texts[1] == "hello" && window.gui.focus == FrontPane.NO_ID
    close(window)
end

# More of the mouse in a frame: who has it while the scene is dragged, or a
# widget held, and edits that end and start in one frame.
@testset "the mouse in a frame: more" begin
    window = headless(size = (400, 300))
    value = 5
    results = Dict{Symbol,Any}()
    function frame(ask = () -> nothing)
        gui_frame(window) do
            results[:button] = button!(window, ID(1), placed(window, 20, 20, 100, 30), "B")
            results[:slider] = slider!(window, ID(2), placed(window, 20, 60, 100, 30), value, 0:10)
            value = results[:slider][]
            return ask()
        end
    end
    frame()
    # Dragging the scene over a widget does not light it up.
    press!(window, 300, 250)
    frame()
    feed_mouse_position!(window, 70, 35)
    @test frame(() -> (dragged(window), hovered(window, ID(1)))) == ((-230, -215), false)
    @test !wants_mouse(window) && window.cursor === Cursors.arrow
    release!(window)
    frame()
    @test hovered(window, ID(1))
    # Dragging it with another button leaves the widgets as they are: it is
    # the left one that they are used with.
    feed_mouse_position!(window, 300, 250)
    feed_button!(window, Buttons.mouse_right, true)
    frame()
    feed_mouse_position!(window, 70, 35)
    @test frame(() -> (dragged(window, Buttons.mouse_right), hovered(window, ID(1)))) == ((-230, -215), true)
    @test wants_mouse(window)
    click!(window, 70, 35)
    feed_mouse_position!(window, 75, 35)
    @test frame(() -> dragged(window, Buttons.mouse_right)) == (5, 0) && results[:button]
    feed_button!(window, Buttons.mouse_right, false)
    frame()
    # While a widget is held, the other buttons and the wheel are not the
    # application's, wherever the mouse is.
    press!(window, 70, 75)
    frame()
    feed_mouse_position!(window, 300, 250)
    feed_button!(window, Buttons.mouse_right, true)
    feed_button!(window, Buttons.mouse_right, false)
    feed_scroll!(window, 0, 2)
    @test frame(() -> (pressed(window, Buttons.mouse_right), scrolled(window))) == (false, (0, 0))
    # Nor does one of them drag the scene from a press made then.
    feed_button!(window, Buttons.mouse_right, true)
    feed_mouse_position!(window, 310, 250)
    @test frame(() -> dragged(window, Buttons.mouse_right)) == (0, 0)
    release!(window)
    feed_mouse_position!(window, 320, 250)
    @test frame(() -> dragged(window, Buttons.mouse_right)) == (0, 0)
    feed_button!(window, Buttons.mouse_right, false)
    frame()
    # A slider let go and taken again in one frame: the edit let go is done,
    # and another has begun.
    press!(window, 40, 75)
    frame()
    feed_mouse_position!(window, 60, 75)
    release!(window)
    press!(window, 100, 75)
    frame()
    @test results[:slider] == WidgetResult(8, true, true)
    release!(window)
    frame()
    @test results[:slider] == WidgetResult(8, false, false)
    close(window)
end

# A color picker's popup within a frame: the focus stays with it while it is
# open, what its parts were given before it closes still counts, and it has
# the whole mouse.
@testset "color picker in a frame" begin
    (; _PICKER_SV, _PICKER_HUE, _PICKER_HEX, NO_ID) = FrontPane
    window = headless(size = (520, 520))
    color, outside = RGBA{N0f8}(1, 0, 0, 1), "z"
    function frame(ask = () -> nothing)
        gui_frame(window) do
            color = color_picker!(window, ID(1), placed(window, 20, 20, 100, 30), color)[]
            button!(window, ID(2), placed(window, 250, 20, 100, 30), "B")
            outside = text_field!(window, ID(3), placed(window, 250, 70, 100, 30), outside)[]
            return ask()
        end
    end
    part(id) = Dict(region.id => region.rect for region in window.gui.mouse_taking_regions)[id]
    frame()

    # Opened with Enter and Tab in the same frame: the focus comes back to the
    # swatch, and keys do not reach what is outside the popup.
    key!(window, Buttons.key_tab); frame()
    key!(window, Buttons.key_enter)
    key!(window, Buttons.key_tab); frame()
    frame()
    @test window.gui.popup == ID(1) && window.gui.focus == ID(1)
    feed_text!(window, "Q"); frame()
    @test outside == "z"
    # Escape closes it, giving the focus back to the swatch; a click outside
    # closes it, and leaves the focus where the click put it: nowhere.
    key!(window, Buttons.key_escape); frame()
    @test window.gui.popup == NO_ID && window.gui.focus == ID(1)
    key!(window, Buttons.key_space); frame(); frame()
    click!(window, 450, 450); frame()
    @test window.gui.popup == NO_ID && window.gui.focus == NO_ID

    # The wheel is not the application's while it is open.
    feed_click!(window, ID(1)); frame(); frame()
    feed_mouse_position!(window, 500, 500)
    feed_scroll!(window, 0, 1)
    @test frame(() -> scrolled(window)) == (0, 0)

    # A click on the square after typing in the hex field, in one frame: the
    # click comes last.
    feed_click!(window, _PICKER_HEX); frame()
    feed_key!(window, Buttons.key_a; holding = COMMAND)
    feed_text!(window, "#00f"); frame()
    @test color == RGBA{N0f8}(0, 0, 1, 1)
    square = part(_PICKER_SV)
    feed_key!(window, Buttons.key_a; holding = COMMAND)
    feed_text!(window, "#ff0000")               # a whole code: red, were it last
    click!(window, square.x + 1, square.y + square.height - 1); frame()     # no saturation, no value: black
    @test all(<(0.02), (color.r, color.g, color.b))

    # What the parts were given before it closes still counts: the end of a
    # drag before Escape, and the hex code typed before a click outside.
    ring = part(_PICKER_HUE)
    press!(window, ring.x + ring.width - 5, ring.y + ring.height / 2); frame()
    feed_click!(window, _PICKER_HEX); frame()
    feed_key!(window, Buttons.key_a; holding = COMMAND)
    feed_text!(window, "#f00"); frame()
    @test color == RGBA{N0f8}(1, 0, 0, 1)
    press!(window, ring.x + ring.width - 5, ring.y + ring.height / 2); frame()   # red, on the right
    feed_mouse_position!(window, ring.x + ring.width / 2, ring.y + 4)          # then the top: 90°
    release!(window)
    key!(window, Buttons.key_escape); frame()
    @test window.gui.popup == NO_ID
    @test FrontPane._to_hsv(color, (0.0f0, 0.0f0, 0.0f0))[1] ≈ 90 atol = 3
    feed_click!(window, ID(1)); frame(); frame()
    feed_click!(window, _PICKER_HEX); frame()
    feed_key!(window, Buttons.key_a; holding = COMMAND)
    feed_text!(window, "#00ff00")
    click!(window, 500, 500); frame()
    @test window.gui.popup == NO_ID && color == RGBA{N0f8}(0, 1, 0, 1)
    close(window)
end

# A widget that takes Tab, as an editor that indents with it would, keeps Tab
# and Shift+Tab while it has the focus; Ctrl+Tab and Ctrl+Shift+Tab leave it.
@testset "a widget that takes Tab" begin
    window = headless(size = (240, 200))
    tabs = 0
    frame() = gui_frame(window) do
        text_field!(window, ID(1), placed(window, 20, 20, 100, 26), "")
        FrontPane._interact!(window, ID(2), pixel_rect(window, placed(window, 20, 60, 100, 26)); takes_tab = true)
        tabs = FrontPane._key_presses_for(window, ID(2), Buttons.key_tab)
        button!(window, ID(3), placed(window, 20, 100, 100, 26), "Go")
        return window.gui.focus
    end
    frame()
    key!(window, Buttons.key_tab)
    @test frame() == ID(1)
    key!(window, Buttons.key_tab)               # into it, and the next Tab is its own
    key!(window, Buttons.key_tab)
    @test frame() == ID(2) && tabs == 1 && wants_keyboard(window)
    feed_key!(window, Buttons.key_tab; holding = Buttons.key_left_shift)
    @test frame() == ID(2) && tabs == 1
    feed_key!(window, Buttons.key_tab; holding = Buttons.key_left_control)
    @test frame() == ID(3) && tabs == 0
    ctrl_shift = (Buttons.key_left_control, Buttons.key_left_shift)
    feed_key!(window, Buttons.key_tab; holding = ctrl_shift)
    @test frame() == ID(2)
    feed_key!(window, Buttons.key_tab; holding = ctrl_shift)
    @test frame() == ID(1)
    close(window)
end

@testset "scroll area" begin
    window = headless(size = (200, 200), background = colorant"white")
    style = window.gui.style
    area = placed(window, 20, 20, 100, 60)
    # Offsets are fractions of the window's height; the window is 200 pixels
    # high, and the checks below are in pixels. Rows are 20 pixels high, with
    # no gap, so ten of them are 200 pixels: 140 more than fit.
    offset, clicked, outside = 0.0, Int[], (0.0, 0.0)
    function list(count = 10)
        gui_frame(window) do
            offset = scroll!(window, ID(1), area, offset; height = 20 / 200, gap = 0) do rows
                for i in 1:count
                    button!(window, ID(2, i), row!(rows), "Item $i") && push!(clicked, i)
                end
            end
            outside = scrolled(window)
        end
        return round(offset * 200)
    end
    @test list() == 0
    line = font_metrics(window.gui.font, 14).line_height
    feed_mouse_position!(window, 60, 50)                # over a button in the area
    feed_scroll!(window, 0, -1)                         # one notch down: three lines
    @test list() == round(3 * line) && outside == (0, 0)
    feed_scroll!(window, 0, -0.5)                       # a touchpad sends fractions
    @test round(3 * line) < list() < round(6 * line)
    feed_scroll!(window, 0, -1000)                      # it stops at the end of the content
    @test list() == 140
    @test list() == 140                                 # and stays where it was put
    feed_scroll!(window, 0, 1000)
    @test list() == 0
    feed_mouse_position!(window, 160, 150)              # the wheel elsewhere is the application's
    feed_scroll!(window, 0, -1)
    @test list() == 0 && outside == (0, -1)

    # The offset is the application's: anything it sets is brought within the content.
    offset = Inf
    @test list() == 140
    offset = -1.0
    @test list() == 0
    use_scroll!(window, ID(1), 0.25)
    @test list() == 50
    use_scroll!(window, ID(1); by = 0.1)                # from where it is, down
    @test list() == 70
    use_scroll!(window, ID(1); by = -0.05)              # and up
    @test list() == 60
    use_scroll!(window, ID(1); by = 1)                  # no further than the content goes
    @test list() == 140
    use_scroll!(window, ID(1); by = -0.1)
    @test list() == 120
    @test list(2) == 0                                  # shorter content: back within it

    # Content that fits still has its bar, and still takes the wheel.
    feed_mouse_position!(window, 60, 30)
    feed_scroll!(window, 0, -3)
    @test list(2) == 0 && outside == (0, 0)
    image = screenshot(window)
    @test close_to(image[51, 111], style.field)         # the bar, at the right edge
    @test close_to(image[51, 116], style.widget)        # the thumb fills it
    @test all(==(RGBA{N0f8}(1, 1, 1, 1)), image[51, 1:19])

    # The thumb: 20 pixels long (60 of 200 is less than its shortest), with
    # 40 pixels to travel for 140 of offset. It lights up under the mouse,
    # and in the accent color while it is dragged.
    list(); list()
    thumb() = screenshot(window)[31 + round(Int, 40 * offset * 200 / 140), 116]
    @test close_to(thumb(), style.widget)
    feed_mouse_position!(window, 115, 30)
    list(); list()
    @test close_to(thumb(), style.hover)
    press!(window, 115, 30)                             # 10 pixels down the thumb
    @test list() == 0
    feed_mouse_position!(window, 115, 50)               # half way
    @test list() == 70 && close_to(thumb(), style.accent)
    feed_mouse_position!(window, 30, 190)               # anywhere, until released
    @test list() == 140
    feed_mouse_position!(window, 115, 50)
    release!(window)
    @test list() == 70
    list()
    @test close_to(thumb(), style.hover)
    @test isempty(clicked)                              # the rows did not see any of that

    # A click on the bar above or below the thumb moves a page.
    offset = 0.0
    list()
    click!(window, 115, 70)
    @test list() == 60
    click!(window, 115, 22)
    @test list() == 0

    # Rows outside the area are clipped away, and cannot be clicked.
    list()
    click!(window, 60, 150)                             # where item 7 is, below the area
    list()
    click!(window, 60, 30)
    list()
    @test clicked == [1]
    offset = Inf
    list(); list()
    click!(window, 60, 70)
    list()
    @test clicked == [1, 10]

    # Tab to a widget out of view scrolls just enough to show it, from the next frame.
    offset = 0.0
    list()
    key!(window, Buttons.key_tab; repeat = 4)           # to item 5, at 100 to 120
    @test list() == 40 && window.gui.focus == ID(2, 5)
    @test list() == 40                                  # it stays in view
    key!(window, Buttons.key_tab)
    @test list() == 60
    feed_button!(window, Buttons.key_left_shift, true)
    key!(window, Buttons.key_tab; repeat = 3)           # back to item 2
    @test list() == 20
    feed_button!(window, Buttons.key_left_shift, false)
    feed_scroll!(window, 0, -1000)                      # the wheel can still take it out of view
    @test list() == 140 && window.gui.focus == ID(2, 2)
    key!(window, Buttons.key_escape)
    list()

    # Areas nest; the wheel goes to the innermost under the mouse.
    outer, inner = 0.0, 0.0
    nested() = gui_frame(window) do
        outer = scroll!(window, ID(1), area, outer; height = 20 / 200, gap = 0) do rows
            inner = scroll!(window, ID(3), row!(rows, 40 / 200), inner; height = 20 / 200, gap = 0) do rows
                foreach(i -> label!(window, row!(rows), "Inner $i"), 1:5)
            end
            foreach(i -> label!(window, row!(rows), "Outer $i"), 1:5)
        end
        round.((outer, inner) .* 200)
    end
    nested()
    feed_mouse_position!(window, 40, 30)
    feed_scroll!(window, 0, -1000)
    @test nested() == (0, 60)
    feed_mouse_position!(window, 40, 70)
    feed_scroll!(window, 0, -1000)
    @test nested() == (80, 60)

    # An overlay pushed in an area is not in it: the wheel there is not the area's.
    gui_frame(window) do
        scroll!(window, ID(1), area, 0) do rows
            push_overlay!(window)
            block_mouse!(window, placed(window, 130, 130, 50, 50))
            pop_overlay!(window)
        end
    end
    feed_mouse_position!(window, 150, 150)
    feed_scroll!(window, 0, 1)
    @test gui_frame(() -> scrolled(window), window) == (0, 1)

    # Begin and end go in pairs, with what is pushed between them popped.
    begin_drawing!(window)
    begin_scroll!(window, ID(1), area, 0)
    push_clip!(window, PixelRect(0, 0, 10, 10))
    @test_throws "push_clip!" end_scroll!(window)
    begin_drawing!(window)
    begin_scroll!(window, ID(1), area, 0)
    @test_throws "begin_scroll!" end_drawing!(window)
    begin_drawing!(window)
    end_drawing!(window)
    close(window)
end

@testset "style and stale state" begin
    window = headless(size = (300, 240), background = colorant"white")
    @test window.gui.style isa Style
    window.gui.style.widget = RGBA{Float32}(1, 0, 0, 1)
    window.gui.style.button_radius = 0
    gui_frame(() -> button!(window, ID(1), placed(window, 20, 20, 100, 30), ""), window)
    # Its box is filled, inside a line of `halo` and one of `border`.
    image, style = screenshot(window), window.gui.style
    @test all(==(RGBA{N0f8}(1, 0, 0, 1)), image[23:48, 23:118])
    @test all(==(style.halo), vcat(image[21, 21:120], image[50, 21:120], image[21:50, 21], image[21:50, 120]))
    @test all(==(style.border), vcat(image[22, 22:119], image[49, 22:119], image[22:49, 22], image[22:49, 119]))
    window.gui.style = Style(font_size = 20)
    @test window.gui.style.font_size == 20
    # Colors are kept as a vertex keeps its color: 8-bit sRGB, clamped.
    window.gui.style.accent = RGB(1.5, 0.5, NaN)
    @test window.gui.style.accent === RGBA{N0f8}(1, 0.502, 0, 1)
    window.gui.style.text = colorant"orange"
    @test window.gui.style.text === RGBA{N0f8}(1, 0.647, 0, 1)

    # When widgets stop being drawn, nothing stays pressed, focused or in text input.
    text = Ref("")
    field() = gui_frame(() -> (text[] = text_field!(window, ID(1), placed(window, 20, 20, 150, 30), text[])[]), window)
    field()
    click!(window, 100, 35)
    field()
    @test wants_keyboard(window) && window.text_input !== nothing
    gui_frame(() -> nothing, window)
    @test !wants_keyboard(window) && !wants_mouse(window) && window.text_input === nothing

    # A frame without widgets leaves the cursor and text input alone.
    set_cursor!(window, Cursors.crosshair)
    start_text_input!(window, PixelRect(1, 2, 3, 4))
    gui_frame(() -> nothing, window)
    @test window.cursor === Cursors.crosshair && window.text_input == PixelRect(1, 2, 3, 4)

    # Asked for during a frame, a pointer shape holds wherever no widget has a say.
    mixed() = gui_frame(window) do
        set_cursor!(window, Cursors.text)
        button!(window, ID(1), placed(window, 20, 20, 100, 30), "x")
    end
    feed_mouse_position!(window, 200, 200)
    mixed(); mixed()
    @test window.cursor === Cursors.text
    feed_mouse_position!(window, 70, 35)
    mixed()
    @test window.cursor === Cursors.hand
    feed_mouse_position!(window, 200, 200)
    mixed()
    @test window.cursor === Cursors.text
    gui_frame(() -> button!(window, ID(1), placed(window, 20, 20, 100, 30), "x"), window)
    @test window.cursor === Cursors.arrow                # no longer asked for
    gui_frame(() -> set_cursor!(window, Cursors.crosshair), window)   # also without widgets
    @test window.cursor === Cursors.crosshair
    set_cursor!(window, Cursors.arrow)

    # Widgets need a frame.
    @test_throws ArgumentError button!(window, ID(1), placed(window, 0, 0, 10, 10), "x")
    @test_throws ArgumentError label!(window, placed(window, 0, 0, 10, 10), "x")
    @test_throws ArgumentError block_mouse!(window, placed(window, 0, 0, 10, 10))
    @test_throws ArgumentError begin_scroll!(window, ID(1), placed(window, 0, 0, 10, 10), 0)
    @test_throws ArgumentError end_scroll!(window)
    close(window)
end

@testset "input for the application" begin
    window = headless(size = (200, 100))
    panel = placed(window, 0, 0, 100, 100)           # the left half is the interface
    field = placed(window, 10, 10, 80, 20)
    text = "x"
    # A frame with the interface, and the application asking after it.
    function frame(ask)
        begin_drawing!(window)
        background!(window, panel)
        text = text_field!(window, ID(1), field, text)[]
        answer = ask()
        end_drawing!(window)
        return answer
    end
    keys() = (pressed(window, Buttons.key_space), pressed(window, Buttons.key_escape))
    frame(() -> nothing)

    # A frame takes the queue in: `window.frame_events` holds the frame's
    # events, and `window.events` is left empty.
    key!(window, Buttons.key_space)
    @test frame(keys) == (true, false)
    @test length(window.frame_events) == 2 && isempty(window.events)
    @test frame(keys) == (false, false) && isempty(window.frame_events)
    # What is polled in between frames is the next frame's.
    feed_button!(window, Buttons.key_escape, true)
    @test length(poll_events!(window)) == 1
    @test frame(keys) == (false, true)
    @test length(window.frame_events) == 1 && isempty(window.events)
    # The frame's input is `window.frame_events`: what is removed from the
    # queue before the frame is not in it.
    key!(window, Buttons.key_space)
    empty!(poll_events!(window))
    @test frame(keys) == (false, false) && isempty(window.frame_events)
    # A key that repeats was pressed once, when it went down.
    feed_button!(window, Buttons.key_escape, true; repeat = true)
    feed_button!(window, Buttons.key_escape, false)
    @test frame(keys) == (false, false)

    # The mouse is the application's where it is not on the interface.
    click!(window, 150, 50)
    @test frame(() -> pressed(window, Buttons.mouse_left))
    feed_scroll!(window, 0, 2)
    feed_scroll!(window, 1, -0.5)
    @test frame(() -> scrolled(window)) == (1, 1.5)
    @test frame(() -> scrolled(window)) == (0, 0)
    # The wheel is the application's over the interface too: no widget uses it.
    click!(window, 50, 80)
    feed_scroll!(window, 0, 1)
    @test frame(() -> (pressed(window, Buttons.mouse_left), scrolled(window))) == (false, (0, 1))

    # Keys are the text field's while it is typed into, starting with the
    # frame in which it is clicked.
    click!(window, 50, 20)
    key!(window, Buttons.key_space)
    @test frame(keys) == (false, false) && wants_keyboard(window)
    key!(window, Buttons.key_space)
    @test frame(keys) == (false, false)
    # Escape leaves the field: that one is the field's too.
    key!(window, Buttons.key_escape)
    @test frame(keys) == (false, false) && !wants_keyboard(window)
    key!(window, Buttons.key_escape)
    @test frame(keys) == (false, true)

    # Dragging, from a press that is not on the interface to its release.
    press!(window, 150, 50)
    feed_mouse_position!(window, 160, 45)
    feed_mouse_position!(window, 170, 47)
    @test frame(() -> dragged(window)) == (20, -3)
    @test frame(() -> dragged(window)) == (0, 0)             # it did not move
    feed_mouse_position!(window, 30, 47)                     # over the interface, still the scene's
    @test frame(() -> dragged(window)) == (-140, 0)
    release!(window)
    feed_mouse_position!(window, 150, 50)
    @test frame(() -> dragged(window)) == (0, 0)
    # A press on the interface drags nothing.
    press!(window, 50, 80)
    frame(() -> nothing)
    feed_mouse_position!(window, 150, 80)
    @test frame(() -> dragged(window)) == (0, 0)
    release!(window)
    # Nor when the mouse leaves the interface in the frame of the press.
    press!(window, 50, 80)
    feed_mouse_position!(window, 150, 80)
    @test frame(() -> dragged(window)) == (0, 0)
    release!(window)
    # Leaving the window and coming back is not a jump.
    press!(window, 150, 50)
    feed_mouse_position!(window, NaN, NaN)
    feed_mouse_position!(window, 140, 50)
    @test frame(() -> dragged(window)) == (0, 0)
    release!(window)
    # The other mouse buttons drag too, each from its own press to its release.
    right, middle = Buttons.mouse_right, Buttons.mouse_middle
    drags() = (dragged(window), dragged(window, right), dragged(window, middle))
    feed_mouse_position!(window, 150, 50)
    feed_button!(window, right, true)
    feed_mouse_position!(window, 155, 52)
    @test frame(drags) == ((0, 0), (5, 2), (0, 0))
    press!(window, 160, 52)                                  # the left one as well: both drag
    feed_mouse_position!(window, 160, 60)
    @test frame(drags) == ((0, 8), (5, 8), (0, 0))
    feed_button!(window, right, false)
    feed_mouse_position!(window, 30, 60)                     # over the interface
    @test frame(drags) == ((-130, 0), (0, 0), (0, 0))
    release!(window)
    # A press of one on the interface drags nothing, wherever the mouse goes then.
    feed_mouse_position!(window, 50, 80)
    feed_button!(window, middle, true)
    frame(() -> nothing)
    feed_mouse_position!(window, 150, 80)
    @test frame(drags) == ((0, 0), (0, 0), (0, 0))
    feed_button!(window, middle, false)
    @test frame(() -> dragged(window, Buttons.mouse_left)) == (0, 0)
    # Only mouse buttons drag.
    frame(() -> @test_throws ArgumentError dragged(window, Buttons.key_a))
    frame(() -> @test_throws ArgumentError dragged(window, Buttons.none))

    # The mouse at the start of a frame is where the last frame's events left it.
    feed_mouse_position!(window, 10, 10)
    frame(() -> nothing)
    feed_mouse_position!(window, 20, 30)
    @test frame(() -> window.frame_start_mouse) == (10, 10)
    @test frame(() -> window.frame_start_mouse) == (20, 30)       # a frame with no events
    @test frame(() -> window.frame_start_mouse) == (20, 30)

    # A scroll area is part of the interface, and the wheel over it is its own.
    frame() do
        scroll!(window, ID(2), placed(window, 120, 0, 80, 50), 0) do rows
            button!(window, ID(3), row!(rows), "In")
        end
    end
    @test over_gui(window, (150, 20)) && !over_gui(window, (150, 80))
    feed_mouse_position!(window, 150, 10)                   # over the button in it
    feed_scroll!(window, 0, 1)
    @test frame(() -> scrolled(window)) == (0, 0)

    # They answer for a frame, so only during one.
    @test_throws ArgumentError pressed(window, Buttons.key_space)
    @test_throws ArgumentError scrolled(window)
    @test_throws ArgumentError dragged(window)
    close(window)
end

# Shortcuts: a key with exactly the modifiers held when it went down.
@testset "shortcuts" begin
    window = headless(size = (240, 200))
    text = "ab"
    function frame(ask = () -> nothing)
        gui_frame(window) do
            text = text_field!(window, ID(1), placed(window, 20, 20, 100, 26), text)[]
            ask()
        end
    end
    s(; modifiers...) = () -> shortcut_pressed(window, Buttons.key_s; modifiers...)
    frame()
    feed_key!(window, Buttons.key_s; holding = COMMAND)         # Ctrl, or Cmd on macOS
    @test frame(() -> (s(command = true)(), s()(), s(command = true, shift = true)(),
                       pressed(window, Buttons.key_s))) == (true, false, false, true)
    feed_key!(window, Buttons.key_s; holding = (COMMAND, Buttons.key_left_shift))
    @test frame(() -> (s(command = true)(), s(command = true, shift = true)())) == (false, true)
    # As held when the key went down, although let go of before it in the frame.
    feed_button!(window, COMMAND, true)
    feed_button!(window, Buttons.key_s, true)
    feed_button!(window, COMMAND, false)
    feed_button!(window, Buttons.key_s, false)
    @test frame(s(command = true))
    @test !frame(s(command = true))                             # only in that frame
    feed_key!(window, Buttons.key_s)
    @test frame(s())

    # While a text field is typed into, a shortcut is still the application's,
    # unless text fields use it.
    click!(window, 70, 33)
    frame()
    feed_text!(window, "c")
    feed_key!(window, Buttons.key_s; holding = COMMAND)
    @test frame(s(command = true)) && text == "abc"
    feed_key!(window, Buttons.key_a; holding = COMMAND)         # select all, then typed over
    feed_text!(window, "x")
    @test !frame(() -> shortcut_pressed(window, Buttons.key_a; command = true)) && text == "x"
    feed_key!(window, Buttons.key_s)                            # a plain key is the field's
    @test !frame(s())
    if !Sys.isapple()
        # Ctrl and Alt together are AltGr, which types characters: the field's.
        feed_key!(window, Buttons.key_q; holding = (Buttons.key_left_control, Buttons.key_right_alt))
        @test !frame(() -> shortcut_pressed(window, Buttons.key_q; command = true, alt = true))
    end

    begin_drawing!(window)
    @test_throws ArgumentError shortcut_pressed(window, Buttons.key_left_shift)
    @test_throws ArgumentError shortcut_pressed(window, Buttons.mouse_left)
    @test_throws ArgumentError Sys.isapple() ? shortcut_pressed(window, Buttons.key_s; command = true, super = true) :
                                               shortcut_pressed(window, Buttons.key_s; command = true, control = true)
    end_drawing!(window)
    close(window)
end

@testset "feeding input by ID" begin
    window = headless(size = (200, 100))
    name = "abc"
    function frame()
        begin_drawing!(window)
        clicked = button!(window, ID(1), placed(window, 10, 10, 80, 20), "Go")
        name = text_field!(window, ID(2), placed(window, 10, 40, 80, 20), name)[]
        # Half of this one is out of the window.
        corner = button!(window, ID(3), placed(window, 180, 70, 40, 20), "Corner")
        end_drawing!(window)
        return clicked, corner
    end
    @test_throws "could be seen in the last frame" feed_click!(window, ID(1))   # nothing drawn yet
    @test frame() == (false, false)

    # A click goes to the middle of where the widget could be seen.
    feed_click!(window, ID(1))
    @test frame() == (true, false) && window.mouse == (50, 20)
    feed_click!(window, ID(3))
    @test frame() == (false, true) && window.mouse == (190, 80)
    @test_throws "ID(4, 0, 0, 0)" feed_click!(window, ID(4))

    # Keys, with others held down around them.
    feed_click!(window, ID(2))
    frame()
    feed_key!(window, Buttons.key_a; holding = COMMAND)    # select everything
    feed_text!(window, "xyz")
    frame()
    @test name == "xyz"
    feed_key!(window, Buttons.key_left; holding = (Buttons.key_left_shift, WORDS))
    feed_key!(window, Buttons.key_backspace)
    frame()
    @test name == "" && isempty(window.buttons)
    feed_key!(window, Buttons.key_escape)
    frame()
    @test !wants_keyboard(window)
    close(window)
end

@testset "drop targets" begin
    window = headless(size = (200, 100))
    FILES, TEXT, BOTH, FIELD, OVER = ID(1), ID(2), ID(3), ID(4), ID(5)
    name = "ab"
    cover = overlay = false
    files_at = (0, 0)
    function frame()
        begin_drawing!(window)
        if overlay      # an overlay drawn first is still over the rest
            push_overlay!(window)
            drop_target!(window, OVER, placed(window, 100, 0, 100, 100); paths = true)
            pop_overlay!(window)
        end
        files = drop_target!(window, FILES, placed(window, files_at..., 100, 100); paths = true)
        text = drop_target!(window, TEXT, placed(window, 100, 0, 100, 50); text = true)
        # Covers a corner of FILES, and a button is drawn over all of it.
        both = drop_target!(window, BOTH, placed(window, 50, 50, 100, 50); text = true, paths = true)
        button!(window, ID(9), placed(window, 50, 50, 100, 50), "Over")
        name = text_field!(window, FIELD, placed(window, 0, 60, 40, 20), name)[]    # in FILES
        cover && drop_target!(window, ID(6), placed(window, 0, 0, 200, 100))
        end_drawing!(window)
        return (; files, text, both)
    end
    untouched(target) = !target.hovering && isempty(target.drops)
    paths_of(target) = [drop.paths for drop in target.drops]
    texts_of(target) = [drop.text for drop in target.drops]
    @test all(untouched, frame())
    # Not widgets: a drop target can have a widget's ID, but not another's.
    begin_drawing!(window)
    button!(window, ID(7), Rect(0, 0, 1, 1), "")
    drop_target!(window, ID(7), Rect(0, 0, 1, 1))
    @test_throws "two drop targets" drop_target!(window, ID(7), Rect(0, 0, 1, 1))
    end_drawing!(window)
    frame()

    # While something is dragged over the window, the target under it that
    # would take it says so. The mouse is not where the drag is.
    feed_mouse_position!(window, 150, 90)
    frame()
    feed_drag!(window, 20, 20; paths = true)
    result = frame()
    @test result.files.hovering && !result.text.hovering && !result.both.hovering
    @test window.mouse == (150, 90)
    feed_drag_end!(window)
    @test !frame().files.hovering
    feed_drag!(window, 20, 20; text = true)          # FILES does not take text
    @test !frame().files.hovering
    feed_drag!(window, 120, 20; paths = true)        # TEXT takes files, as text
    @test frame().text.hovering
    feed_drag!(window, 100, 75; paths = true)        # the button does not keep it from BOTH
    @test frame().both.hovering
    feed_drag_end!(window)
    @test !frame().both.hovering
    frame()

    # Drops: what each takes, in the frame after, and only then.
    feed_drop!(window, ["/a b", "/c"], 20, 20)
    result = frame()
    @test paths_of(result.files) == [["/a b", "/c"]] && result.files.drops[1].tag === EventTags.drop_paths
    @test result.files.drops[1].position == (20, 20) && !result.files.hovering
    # Shown as a vector of strings shows itself.
    @test sprint(show, result.files.drops[1]) == "Event(drop_paths, [\"/a b\", \"/c\"], $(result.files.drops[1].target))"
    @test window.mouse == (150, 90)
    @test untouched(frame().files)
    feed_drop!(window, ["/a b", "/c"], 120, 20)
    @test texts_of(frame().text) == ["/a b\n/c"]
    feed_drop!(window, "", 120, 20)                  # empty text is something
    @test texts_of(frame().text) == [""]
    feed_drop!(window, "hi", 20, 20)                 # FILES does not take text: nothing
    @test untouched(frame().files)
    feed_drop!(window, String[], 20, 20)             # no files: nothing
    @test untouched(frame().files)
    feed_drop!(window, ["/x"], 75, 75)               # where they overlap, the one given last
    result = frame()
    @test paths_of(result.both) == [["/x"]] && untouched(result.files)
    feed_drop!(window, "t", 20, 70)                  # the field in FILES takes text; FILES under it gets none
    @test untouched(frame().files) && length(name) == 3 && occursin("t", name)
    name = "ab"

    # Every drop since the last frame comes in the next, each to its target.
    feed_drop!(window, ["/1"], 20, 20)
    feed_drop!(window, ["/2"], 20, 20)
    feed_drop!(window, ["/3"], 20, 20)
    feed_drop!(window, "t", 120, 20)
    result = frame()
    @test paths_of(result.files) == [["/1"], ["/2"], ["/3"]] && texts_of(result.text) == ["t"]
    @test all(untouched, frame())

    # Dropping on a target by its ID: at its middle, as a click is. A target
    # on top there gets it: BOTH covers the middle of FILES.
    feed_drop!(window, ["/by id"], BOTH)
    result = frame()
    @test paths_of(result.both) == [["/by id"]] && result.both.drops[1].position == (100, 75)
    feed_drop!(window, ["/by id"], FILES)
    result = frame()
    @test paths_of(result.both) == [["/by id"]] && untouched(result.files)
    feed_drop!(window, "hi", BOTH)
    @test texts_of(frame().both) == ["hi"]
    feed_drop!(window, "t", FIELD)
    frame()
    @test length(name) == 3 && occursin("t", name)
    name = "ab"
    feed_drag!(window, TEXT; paths = true)
    @test frame().text.hovering
    feed_drop!(window, ["/d"], TEXT)                 # where the drag was: no second drag event
    @test texts_of(frame().text) == ["/d"]
    @test count(event -> event.tag === EventTags.drag, window.frame_events) == 0
    @test_throws "no drop target with ID(8, 0, 0, 0)" feed_drop!(window, ["/x"], ID(8))
    @test_throws "no drop target with ID(9, 0, 0, 0)" feed_drag!(window, ID(9); paths = true)
    frame()

    # The target is found when the drag gets somewhere, and not again while it
    # stays there. A drop there goes to that target, wherever it is by then.
    feed_drag!(window, 20, 20; paths = true)
    @test frame().files.hovering
    files_at = (0, 300)                              # out of the window
    @test frame().files.hovering
    feed_drag!(window, 20, 20; paths = true)         # asked again, as Windows and macOS do
    @test frame().files.hovering
    feed_drop!(window, ["/kept"], 20, 20)
    result = frame()
    @test paths_of(result.files) == [["/kept"]] && !result.files.hovering
    feed_drag!(window, 20, 20; paths = true)         # another drag finds it gone
    @test !frame().files.hovering
    feed_drag!(window, 21, 20; paths = true)
    files_at = (0, 0)
    @test !frame().files.hovering                    # not until it moves
    feed_drag!(window, 22, 20; paths = true)
    @test frame().files.hovering
    feed_drag_end!(window)
    # Motion of the mouse says a drag is over, should nothing else.
    feed_drag!(window, 20, 20; paths = true)
    @test frame().files.hovering
    feed_mouse_position!(window, 5, 5)
    @test !frame().files.hovering
    feed_drag_end!(window)

    # While the mouse is locked, nothing is dropped.
    begin_drawing!(window); lock_mouse!(window, true); end_drawing!(window)
    frame()
    feed_drag!(window, 30, 30; paths = true)
    @test !frame().files.hovering
    feed_drop!(window, ["/x"], 20, 20)
    @test untouched(frame().files)
    begin_drawing!(window); lock_mouse!(window, false); end_drawing!(window)
    frame()
    feed_drop!(window, ["/y"], 20, 20)
    @test paths_of(frame().files) == [["/y"]]

    # A drag that offers files and text of its own, as some file managers do
    # (their URIs): a target that takes text gets the paths; with no files, the text.
    offer(x, y, files) = FrontPane._drop!(window.inbox, x, y, true, true,
        () -> files === nothing ? nothing : FrontPane._dropped_files(files), () -> "file:///f")
    offer(120, 20, ["/f"])
    @test texts_of(frame().text) == ["/f"]
    offer(120, 20, nothing)
    @test texts_of(frame().text) == ["file:///f"]

    # A text field takes dropped text where it was dropped, and the focus.
    feed_drop!(window, "XY", 1, 70)
    frame()
    @test name == "XYab" && wants_keyboard(window)
    feed_drop!(window, ["/p"], 20, 70)
    frame()
    @test length(name) == 6 && occursin("/p", name)
    feed_drop!(window, "1", 1, 70)                   # two in a frame both go in
    feed_drop!(window, "2", 1, 70)
    frame()
    @test length(name) == 8 && occursin("1", name) && occursin("2", name)

    # A target in an overlay is over those given after it, and takes text from them.
    overlay = true
    frame()
    feed_drag!(window, 120, 20; text = true)
    @test !frame().text.hovering
    feed_drag_end!(window)
    feed_drop!(window, ["/o"], 120, 20)
    @test untouched(frame().text)
    @test any(event -> event.tag === EventTags.drop_paths && event.target == OVER, window.frame_events)
    overlay = false
    frame()

    # A target given last covers the others, also if it takes nothing.
    cover = true
    frame()
    feed_drag!(window, 20, 20; paths = true)
    @test !frame().files.hovering
    feed_drop!(window, ["/x"], 20, 20)
    @test untouched(frame().files)
    files_at = (0, 300)                              # out of the window
    frame()
    @test_throws "no drop target with ID(1, 0, 0, 0) could be seen" feed_drop!(window, ["/x"], FILES)
    close(window)
end

@testset "locking the mouse" begin
    window = headless(size = (200, 100))
    panel = placed(window, 0, 0, 100, 100)              # the left half is the interface
    clicked = false
    function frame(ask = () -> nothing)
        begin_drawing!(window)
        background!(window, panel)
        clicked = button!(window, ID(1), placed(window, 10, 10, 80, 20), "Go")
        answer = ask()
        end_drawing!(window)
        return answer
    end
    moved() = frame(() -> locked_motion(window))
    motions() = filter(event -> event.tag === EventTags.motion, window.frame_events)
    feed_mouse_position!(window, 50, 20)                # over the button
    frame()
    @test !window.mouse_locked && window.focused
    feed_locked_motion!(window, 5, 5)                   # amounts only come while locked
    @test moved() == (0, 0) && isempty(motions())

    # Locked in a frame: from the next frame on, motion is amounts, and the
    # mouse stays where it was.
    frame(() -> lock_mouse!(window, true))
    @test window.mouse_locked
    feed_locked_motion!(window, 3, -2)
    feed_mouse_position!(window, 70, 70)                # positions are not reported
    feed_locked_motion!(window, 4, 1)
    @test moved() == (7, -1) && window.mouse == (50, 20)
    @test length(motions()) == 2 && all(event -> event.locked, motions())
    @test sprint(show, motions()[1]) == "Event(motion, moved 3.0, -2.0)"
    # The mouse buttons and the wheel are the application's, even over the interface.
    click!(window, 50, 20)
    @test frame(() -> pressed(window, Buttons.mouse_left)) && !clicked
    feed_scroll!(window, 0, 1)
    @test frame(() -> scrolled(window)) == (0, 1)
    @test frame(() -> dragged(window)) == (0, 0)
    # Nor do keys go to the interface: Tab does not move into it, so keys stay the application's.
    feed_key!(window, Buttons.key_tab)
    @test frame(() -> pressed(window, Buttons.key_tab)) && !wants_keyboard(window)
    feed_key!(window, Buttons.key_space)
    @test frame(() -> pressed(window, Buttons.key_space)) && !clicked

    # Let go in a frame: motion is positions again, from where it was locked.
    frame(() -> lock_mouse!(window, false))
    @test window.mouse == (50, 20)
    feed_locked_motion!(window, 9, 9)
    feed_mouse_position!(window, 52, 22)
    @test moved() == (0, 0) && window.mouse == (52, 22)
    click!(window, 52, 22)
    frame()
    @test clicked

    # What was fed before a change took effect is left out: positions from
    # before the lock, and amounts from before the release.
    feed_mouse_position!(window, 60, 30)
    lock_mouse!(window, true)
    @test moved() == (0, 0) && isempty(motions()) && window.mouse == (52, 22)
    feed_locked_motion!(window, 1, 1)
    lock_mouse!(window, false)
    @test moved() == (0, 0) && isempty(motions())

    # Another window takes the keyboard: the mouse is let go until it comes
    # back, and the click that brings it back is not reported.
    lock_mouse!(window, true)
    frame()
    feed_focus!(window, false)
    @test !frame(() -> window.focused) && window.mouse_locked
    @test sprint(show, window.frame_events[1]) == "Event(focus, unfocused)"
    feed_locked_motion!(window, 9, 9)                   # not locked while away
    feed_mouse_position!(window, 150, 50)               # nor is the pointer the application's
    feed_button!(window, Buttons.mouse_left, true)
    feed_focus!(window, true)
    feed_button!(window, Buttons.mouse_left, false)
    feed_locked_motion!(window, 2, 0)
    @test frame(() -> (pressed(window, Buttons.mouse_left), locked_motion(window))) == (false, (2, 0))
    @test [event.tag for event in window.frame_events] == [EventTags.focus, EventTags.motion]
    @test window.focused && isempty(window.buttons)
    lock_mouse!(window, false)
    frame()

    # Locked while the mouse is not over the window, it stays in the middle.
    feed_mouse_position!(window, NaN, NaN)
    frame()
    lock_mouse!(window, true)
    feed_locked_motion!(window, 1, 0)
    frame()
    @test window.mouse == (100, 50)
    close(window)
    @test_throws ArgumentError lock_mouse!(window, false)
end

@testset "locking the mouse ends a drag" begin
    window = headless(size = (200, 100))
    rect = placed(window, 20, 20, 100, 26)
    level = 5
    frame(ask = () -> nothing) = gui_frame(window) do
        level = slider!(window, ID(1), rect, level, 0:10)[]
        ask()
    end
    frame()
    press!(window, 70, 33)
    feed_mouse_position!(window, 102, 33)
    frame()
    @test level == 8 && window.gui.active == ID(1) && window.cursor === Cursors.resize_horizontal

    # Locked mid-drag, with the button still down: in the first locked frame
    # the slider is no longer held, and keeps the value it was dragged to.
    frame(() -> lock_mouse!(window, true))
    feed_locked_motion!(window, -30, 0)
    frame(() -> @test window.gui.active == FrontPane.NO_ID)
    @test level == 8 && window.cursor === Cursors.arrow
    # Let go of the lock with the button still down: the drag does not come back.
    lock_mouse!(window, false)
    feed_mouse_position!(window, 30, 33)
    frame()
    @test level == 8 && window.gui.active == FrontPane.NO_ID
    release!(window)
    frame()
    @test level == 8
    close(window)
end

@testset "widget results" begin
    result = WidgetResult(3, true, false)
    @test result[] === 3 && result.value === 3 && result.edit_done && !result.in_edit

    window = headless(size = (300, 400))
    SLIDER, CHECK, FIELD, PICKER, CHOICE = ID(1), ID(3), ID(4), ID(5), ID(6)
    level, ticked, name, mode = 5, false, "ab", :a
    color = RGBA{N0f8}(1, 0, 0, 1)
    show_field = true
    results = Dict{ID,WidgetResult}()
    function frame()
        empty!(results)
        begin_drawing!(window)
        level = (results[SLIDER] = slider!(window, SLIDER, placed(window, 20, 20, 100, 26), level, 0:10))[]
        ticked = (results[CHECK] = checkbox!(window, CHECK, placed(window, 20, 90, 100, 20), "Tick", ticked))[]
        if show_field
            name = (results[FIELD] = text_field!(window, FIELD, placed(window, 150, 20, 120, 26), name))[]
        end
        color = (results[PICKER] = color_picker!(window, PICKER, placed(window, 150, 60, 60, 24), color))[]
        mode = (results[CHOICE] = choice!(window, CHOICE, placed(window, 20, 120, 120, 24), mode, (:a, :b, :c)))[]
        end_drawing!(window)
    end
    done(id) = (frame(); results[id].edit_done)
    editing(id) = results[id].in_edit
    frame()
    @test results[SLIDER] == WidgetResult(5, false, false)

    # A slider's drag is in an edit while it is held, and done when it is let
    # go, with its last value, once.
    press!(window, 70, 33)
    @test !done(SLIDER) && editing(SLIDER) && level == 5
    feed_mouse_position!(window, 102, 33)
    @test !done(SLIDER) && editing(SLIDER) && level == 8
    release!(window)
    @test done(SLIDER) && !editing(SLIDER) && level == 8
    @test !done(SLIDER)
    # Held and let go without moving it changes nothing, so is not done.
    press!(window, 102, 33)
    frame()
    release!(window)
    @test !done(SLIDER) && level == 8
    # A step of an arrow key, and a `use_*!`, are edits done at once.
    key!(window, Buttons.key_tab)
    @test !done(SLIDER)
    key!(window, Buttons.key_right)
    @test done(SLIDER) && !editing(SLIDER) && level == 9
    key!(window, Buttons.key_escape)
    @test !done(SLIDER)
    use_slider!(window, SLIDER, 3)
    @test done(SLIDER) && level == 3
    use_slider!(window, SLIDER, 3)                  # what it already is
    @test !done(SLIDER) && level == 3
    # Locking the mouse ends a drag, in the first locked frame.
    press!(window, 70, 33)
    frame()
    feed_mouse_position!(window, 102, 33)
    frame()
    lock_mouse!(window, true)
    @test done(SLIDER) && level == 8
    lock_mouse!(window, false)
    release!(window)
    @test !done(SLIDER)

    # A checkbox and a choice: a click that changes them, not one that does not.
    click!(window, 25, 100)
    @test done(CHECK) && !editing(CHECK) && ticked
    click!(window, 80, 132)
    @test done(CHOICE) && !editing(CHOICE) && mode == :b
    click!(window, 80, 132)                         # the option it already is
    @test !done(CHOICE) && mode == :b

    # A text field is in an edit while it has focus, done when it is left
    # after typing.
    click!(window, 260, 33)
    @test !done(FIELD) && editing(FIELD)
    feed_text!(window, "c")
    @test !done(FIELD) && editing(FIELD) && name == "abc"
    key!(window, Buttons.key_enter)
    @test done(FIELD) && !editing(FIELD) && name == "abc"
    @test !done(FIELD)
    click!(window, 260, 33)                         # left without typing
    frame()
    key!(window, Buttons.key_enter)
    @test !done(FIELD) && name == "abc"
    click!(window, 260, 33)
    frame()
    feed_text!(window, "d")
    frame()
    key!(window, Buttons.key_tab)
    @test done(FIELD) && name == "abcd"
    key!(window, Buttons.key_escape)                # Tab went on to the color picker
    frame()
    # One that stops being drawn in an edit loses it: drawn again, its edit
    # is neither going on nor done.
    click!(window, 260, 33)
    frame()
    feed_text!(window, "e")
    frame()
    show_field = false
    frame()
    show_field = true
    @test !done(FIELD) && !editing(FIELD) && name == "abcde"

    # A color picker is in an edit while its popup is open, done when it
    # closes after a color was chosen in it; chosen without it, at once.
    click!(window, 180, 72)
    @test !done(PICKER) && editing(PICKER)
    use_color_picker!(window, PICKER, colorant"teal")
    @test !done(PICKER) && editing(PICKER) && color == RGBA(colorant"teal")
    key!(window, Buttons.key_escape)
    @test done(PICKER) && !editing(PICKER)
    @test !done(PICKER)
    use_color_picker!(window, PICKER, colorant"red")
    @test done(PICKER) && color == RGBA{N0f8}(1, 0, 0, 1)
    close(window)
end

@testset "Escape leaves a widget reached with Tab" begin
    window = headless(size = (200, 100))
    level = 1
    function frame(ask = () -> nothing)
        begin_drawing!(window)
        button!(window, ID(1), placed(window, 10, 10, 80, 20), "Go")
        level = slider!(window, ID(2), placed(window, 10, 40, 80, 20), level, 0:3)[]
        answer = ask()
        end_drawing!(window)
        return answer
    end
    frame()
    for tabs in 1:2                     # to the button, then to the slider
        foreach(_ -> feed_key!(window, Buttons.key_tab), 1:tabs)
        frame()
        @test wants_keyboard(window)
        feed_key!(window, Buttons.key_escape)
        # The Escape is the widget's, not the application's.
        @test !frame(() -> pressed(window, Buttons.key_escape)) && !wants_keyboard(window)
    end
    # Its keys are the application's again.
    feed_key!(window, Buttons.key_right)
    @test frame(() -> pressed(window, Buttons.key_right)) && level == 1
    close(window)
end

@testset "color picker" begin
    (; _PICKER_SV, _PICKER_HUE, _PICKER_HEX, _PICKER_ORIGINAL, _PICKER_ALPHA, _parse_hex, _hex, NO_ID) = FrontPane
    window = headless(size = (320, 360))
    color = RGBA{N0f8}(1, 0, 0, 1)
    clicks = 0
    draw_picker = true
    function frame(ask = () -> nothing)
        begin_drawing!(window)
        answer = ask()
        draw_picker && (color = color_picker!(window, ID(1), placed(window, 10, 10, 100, 24), color)[])
        # Drawn after the picker, where its popup opens.
        button!(window, ID(2), placed(window, 10, 40, 300, 270), "Under") && (clicks += 1)
        end_drawing!(window)
        return answer
    end
    part(id) = Dict(region.id => region.rect for region in window.gui.mouse_taking_regions)[id]
    picked_hsv() = (window.gui.popup_state::FrontPane.PickerPopup).hsv
    drag!(x, y) = (press!(window, x, y); frame(); release!(window); frame())
    frame()
    @test close_to(screenshot(window)[22, 16], RGB(1, 0, 0))       # the swatch shows the color

    # A click opens the popup, over the button drawn after it.
    feed_click!(window, ID(1)); frame()
    @test window.gui.popup == ID(1) && wants_keyboard(window) && wants_mouse(window)
    frame()
    square, wheel = part(_PICKER_SV), part(_PICKER_HUE)
    # The middle of the ring at an angle, counterclockwise from the right.
    function on_ring(degrees)
        cx, cy, middle = wheel.x + wheel.width / 2, wheel.y + wheel.height / 2, wheel.width / 2 - 11
        return cx + middle * cosd(degrees), cy - middle * sind(degrees)
    end
    image = screenshot(window)
    pixel(x, y) = image[round(Int, y) + 1, round(Int, x) + 1]
    pixel((x, y)) = pixel(x, y)
    @test close_to(pixel(square.x + 6, square.y + 6), RGB(1, 1, 1); tolerance = 0.12)
    @test close_to(pixel(square.x + square.width - 6, square.y + 6), RGB(1, 0, 0); tolerance = 0.12)
    @test close_to(pixel(square.x + 6, square.y + square.height - 6), RGB(0, 0, 0); tolerance = 0.06)
    @test close_to(pixel(on_ring(120)), RGB(0, 1, 0); tolerance = 0.06)
    @test close_to(pixel(on_ring(240)), RGB(0, 0, 1); tolerance = 0.06)

    # The square sets saturation and value, the ring the hue; the button
    # underneath sees none of it.
    # It returns 8-bit colors.
    drag!(square.x + square.width / 2, square.y + square.height / 4)
    @test color isa RGBA{N0f8} && close_to(color, RGB(0.75, 0.375, 0.375))
    drag!(on_ring(120)...)
    @test close_to(color, RGB(0.375, 0.75, 0.375))
    @test clicks == 0 && window.gui.popup == ID(1)
    # A gray keeps the hue it had.
    drag!(square.x, square.y + square.height / 4)
    @test close_to(color, RGB(0.75, 0.75, 0.75))
    drag!(square.x + square.width - 1, square.y)
    @test color.g == 1 && color.r < 0.01 && color.b < 0.01

    # The bar sets alpha, and only alpha: transparent on the left, opaque on
    # the right.
    bar = part(_PICKER_ALPHA)
    green_now = color
    drag!(bar.x + bar.width / 4, bar.y + bar.height / 2)
    @test close_to(color, RGBA(green_now.r, green_now.g, green_now.b, 0.25))
    press!(window, bar.x + 5, bar.y + bar.height / 2); frame()     # held, and dragged past the end
    feed_mouse_position!(window, bar.x - 20, bar.y + bar.height / 2); frame()
    release!(window); frame()
    @test color == RGBA{N0f8}(green_now.r, green_now.g, green_now.b, 0)
    # Dragged on the square, it keeps its alpha.
    drag!(bar.x + bar.width / 2, bar.y + bar.height / 2)
    drag!(square.x + square.width - 1, square.y)
    @test close_to(color, RGBA(0, 1, 0, 0.5))

    # The original color takes it back.
    feed_click!(window, _PICKER_ORIGINAL); frame()
    @test color == RGBA{N0f8}(1, 0, 0, 1)

    # A hex code can be typed; the color follows once it is whole.
    feed_click!(window, _PICKER_HEX); frame()
    feed_key!(window, Buttons.key_a; holding = COMMAND)
    feed_text!(window, "#00"); frame()
    @test color == RGBA{N0f8}(1, 0, 0, 1)
    feed_text!(window, "f"); frame()
    @test color == RGBA{N0f8}(0, 0, 1, 1)
    # With alpha too; a code without it is opaque.
    feed_text!(window, "8"); frame()
    @test color == RGBA{N0f8}(0, 0, 1, 0x88 / 255)
    feed_key!(window, Buttons.key_a; holding = COMMAND)
    feed_text!(window, "#0000ff80"); frame()
    @test color == RGBA{N0f8}(0, 0, 1, 0x80 / 255)
    feed_key!(window, Buttons.key_a; holding = COMMAND)
    feed_text!(window, "#00f"); frame()
    @test color == RGBA{N0f8}(0, 0, 1, 1)
    # What is typed just before Tab moves on, in the same frame, counts too.
    feed_key!(window, Buttons.key_a; holding = COMMAND)
    feed_text!(window, "#0f0")
    feed_key!(window, Buttons.key_tab); frame()
    @test color == RGBA{N0f8}(0, 1, 0, 1) && window.gui.focus == _PICKER_HUE
    # The field starts from the color when it gets the focus.
    feed_click!(window, _PICKER_HEX); frame()
    @test (window.gui.popup_state::FrontPane.PickerPopup).text == _hex(color, true)
    # Escape in the field only leaves it, with Tab after it in the same frame too.
    feed_key!(window, Buttons.key_escape)
    feed_key!(window, Buttons.key_tab); frame()
    @test window.gui.popup == ID(1) && window.gui.focus == _PICKER_HUE
    feed_click!(window, _PICKER_HEX)           # back in the field, and blue again
    feed_key!(window, Buttons.key_a; holding = COMMAND)
    feed_text!(window, "#00f"); frame()
    @test color == RGBA{N0f8}(0, 0, 1, 1) && window.gui.focus == _PICKER_HEX
    # Escape leaves the field and then closes the popup, without reaching the application.
    feed_key!(window, Buttons.key_escape)
    @test !frame(() -> pressed(window, Buttons.key_escape)) && window.gui.popup == ID(1)
    feed_key!(window, Buttons.key_escape)
    @test !frame(() -> pressed(window, Buttons.key_escape)) && window.gui.popup == NO_ID
    frame()
    @test !wants_keyboard(window)

    # A click outside closes the popup, and is not a click on what is there.
    feed_click!(window, ID(1)); frame(); frame()
    click!(window, 300, 300); frame()
    @test window.gui.popup == NO_ID && clicks == 0
    click!(window, 300, 300); frame()
    @test clicks == 1
    # Keys after a click that opens the popup are the application's in that
    # frame, wherever it asks; the popup has the keyboard from the next.
    feed_click!(window, ID(1))
    feed_key!(window, Buttons.key_q)
    begin_drawing!(window)
    before = pressed(window, Buttons.key_q)
    color = color_picker!(window, ID(1), placed(window, 10, 10, 100, 24), color)[]
    after = pressed(window, Buttons.key_q)
    end_drawing!(window)
    @test before && after && window.gui.popup == ID(1)
    feed_key!(window, Buttons.key_q)
    @test !frame(() -> pressed(window, Buttons.key_q))
    feed_key!(window, Buttons.key_escape); frame()
    @test window.gui.popup == NO_ID

    # From the keyboard: Enter opens, Tab goes through the popup only, the
    # arrows move the marks (ten times as far with Shift), and Escape gives the
    # focus back to the swatch.
    feed_key!(window, Buttons.key_tab); frame()
    @test window.gui.focus == ID(1)
    feed_key!(window, Buttons.key_enter); frame()
    @test window.gui.popup == ID(1)
    order = map(1:6) do _
        feed_key!(window, Buttons.key_tab); frame()
        window.gui.focus
    end
    @test order == [_PICKER_HUE, _PICKER_SV, _PICKER_ALPHA, _PICKER_ORIGINAL, _PICKER_HEX, _PICKER_HUE]
    feed_key!(window, Buttons.key_up; holding = Buttons.key_left_shift); frame()
    @test picked_hsv()[1] ≈ 250                   # counterclockwise, from blue
    foreach(_ -> feed_key!(window, Buttons.key_right; holding = Buttons.key_left_shift), 1:12); frame()
    @test picked_hsv()[1] ≈ 10                    # round past red
    feed_key!(window, Buttons.key_tab)
    feed_key!(window, Buttons.key_down); frame()
    @test picked_hsv()[2:3] == (1, 0.99f0)
    feed_key!(window, Buttons.key_tab)
    feed_key!(window, Buttons.key_left; holding = Buttons.key_left_shift)
    feed_key!(window, Buttons.key_left); frame()
    @test (window.gui.popup_state::FrontPane.PickerPopup).alpha ≈ 0.89f0 && close_to(color, RGBA(0.99, 0.165, 0, 0.89))
    feed_key!(window, Buttons.key_escape); frame()
    @test window.gui.popup == NO_ID && window.gui.focus == ID(1)

    # The popup closes when its picker is no longer drawn.
    feed_key!(window, Buttons.key_enter); frame()
    @test window.gui.popup == ID(1)
    draw_picker = false
    frame()
    @test window.gui.popup == NO_ID && !wants_keyboard(window)

    # Any color is taken, and returned as 8 bits, sRGB, straight alpha.
    begin_drawing!(window)
    @test color_picker!(window, ID(1), placed(window, 10, 10, 100, 24), RGBA(1, 0, 0, 0.5))[] ===
          RGBA{N0f8}(1, 0, 0, 0.502)
    @test color_picker!(window, ID(2), placed(window, 10, 40, 100, 24), Gray(1.5))[] === RGBA{N0f8}(1, 1, 1, 1)
    end_drawing!(window)
    close(window)

    @test _parse_hex("#3399CC", true) == _parse_hex("3399cc", false) == RGBA{N0f8}(0.2, 0.6, 0.8, 1)
    @test _parse_hex(" #39c ", false) == RGBA{N0f8}(0.2, 0.6, 0.8, 1)
    @test _parse_hex("#3399CC66", true) == _parse_hex("#39c6", true) == RGBA{N0f8}(0.2, 0.6, 0.8, 0.4)
    @test _parse_hex("#39", true) === _parse_hex("#3399CG", true) === _parse_hex("#3399CC66", false) ===
          _parse_hex("#39c6", false) === nothing
    @test _hex(RGBA{N0f8}(0.2, 0.6, 0.8, 1), true) == _hex(RGBA{N0f8}(0.2, 0.6, 0.8, 0.4), false) == "#3399CC"
    @test _hex(RGBA{N0f8}(0.2, 0.6, 0.8, 0.4), true) == "#3399CC66"
end

# Without alpha, a picker keeps the alpha it is given, and has no bar for it.
@testset "color picker without alpha" begin
    (; _PICKER_HUE, _PICKER_SV, _PICKER_ORIGINAL, _PICKER_HEX, _PICKER_ALPHA) = FrontPane
    window = headless(size = (320, 360))
    color = RGBA{N0f8}(1, 0, 0, 0.5)
    frame() = gui_frame(window) do
        color = color_picker!(window, ID(1), placed(window, 10, 10, 100, 24), color; alpha = false)[]
    end
    frame()
    feed_key!(window, Buttons.key_tab); frame()
    feed_key!(window, Buttons.key_enter); frame()
    @test window.gui.popup == ID(1)
    @test !any(region -> region.id == _PICKER_ALPHA, window.gui.mouse_taking_regions)
    order = map(1:4) do _
        feed_key!(window, Buttons.key_tab); frame()
        window.gui.focus
    end
    @test order == [_PICKER_HUE, _PICKER_SV, _PICKER_ORIGINAL, _PICKER_HEX]
    # A code with alpha is not whole; one without keeps the alpha.
    feed_key!(window, Buttons.key_a; holding = COMMAND)
    feed_text!(window, "#00f8"); frame()
    @test color == RGBA{N0f8}(1, 0, 0, 0.5)
    feed_key!(window, Buttons.key_backspace); frame()
    @test color == RGBA{N0f8}(0, 0, 1, 0.5)
    feed_key!(window, Buttons.key_escape); frame()
    feed_key!(window, Buttons.key_escape); frame()
    @test window.gui.popup == FrontPane.NO_ID
    use_color_picker!(window, ID(1), RGBA(0, 1, 0, 1)); frame()
    @test color == RGBA{N0f8}(0, 1, 0, 0.5)
    close(window)
end

@testset "overlays" begin
    window = headless(size = (80, 40))
    band!(x0, x1, color; y0 = 0, y1 = 20) = draw_rect!(window, PixelRect(x0, y0, x1 - x0, y1 - y0), color)
    red, green, blue, yellow, magenta = colorant"red", colorant"lime", colorant"blue", colorant"yellow", colorant"magenta"

    # The tree, drawn depth first: the frame, then A with its own drawing
    # (also what comes after A1 is popped), then A1, then A's later sibling B.
    begin_drawing!(window)
    push_overlay!(window)                   # A
    band!(0, 40, green)
    push_overlay!(window)                   # A1, A's child
    band!(20, 60, blue)
    pop_overlay!(window)
    band!(25, 35, magenta)                  # A's, so under A1
    pop_overlay!(window)
    push_overlay!(window)                   # B, after A
    band!(50, 80, yellow)
    pop_overlay!(window)
    band!(0, 80, red; y1 = 40)              # the frame's, drawn last but under all
    end_drawing!(window)
    image = screenshot(window)
    at(x, y = 10) = image[y + 1, x + 1]
    @test close_to(at(10), green) && close_to(at(30), blue) && close_to(at(45), blue)
    @test close_to(at(55), yellow) && close_to(at(70), yellow) && close_to(at(30, 30), red)

    # An overlay starts with no clip, and the clips come back after it.
    begin_drawing!(window)
    push_clip!(window, PixelRect(0, 0, 10, 40))
    push_overlay!(window)
    band!(0, 80, green)
    @test_throws ArgumentError pop_clip!(window)        # the frame's clip is not the overlay's
    push_clip!(window, PixelRect(0, 0, 5, 5))
    @test_throws ArgumentError pop_overlay!(window)     # its own clip is still pushed
    pop_clip!(window)
    pop_overlay!(window)
    band!(0, 80, red; y0 = 20, y1 = 40)
    pop_clip!(window)
    end_drawing!(window)
    image = screenshot(window)
    @test close_to(at(70), green) && close_to(at(5, 30), red) && close_to(at(70, 30), RGB(0, 0, 0))

    # Images move with their overlay, and those of the frame stay where they are.
    begin_drawing!(window)
    draw_image!(window, fill(RGB(0, 0, 1), 4, 4), 2, 2)
    push_overlay!(window)
    draw_image!(window, fill(RGB(0, 1, 0), 4, 4), 20, 2)
    pop_overlay!(window)
    band!(0, 80, red)
    draw_image!(window, fill(RGB(1, 1, 0), 4, 4), 40, 2)
    end_drawing!(window)
    image = screenshot(window)
    @test close_to(at(3, 3), red) && close_to(at(21, 3), green) && close_to(at(41, 3), yellow)

    # Widgets in an overlay are on top for the mouse as well.
    clicked = Int[]
    function frame()
        begin_drawing!(window)
        push_overlay!(window)
        button!(window, ID(1), placed(window, 0, 0, 40, 40), "Over") && push!(clicked, 1)
        pop_overlay!(window)
        button!(window, ID(2), placed(window, 0, 0, 80, 40), "Under") && push!(clicked, 2)
        end_drawing!(window)
    end
    frame()
    feed_mouse_position!(window, 20, 20); frame()
    @test hovered(window, ID(1))
    click!(window, 20, 20); frame()
    click!(window, 60, 20); frame(); frame()
    @test clicked == [1, 2]

    # Overlays must be popped, and only those pushed.
    begin_drawing!(window)
    @test_throws ArgumentError pop_overlay!(window)
    push_overlay!(window)
    @test_throws ArgumentError end_drawing!(window)
    begin_drawing!(window)                  # the next frame starts afresh
    end_drawing!(window)
    close(window)
end

@testset "using widgets" begin
    window = headless(size = (300, 300))
    clicks, checked, level, amount, mode = 0, false, 1, 0.5, :a
    text, color, offset = "text", RGBA{N0f8}(1, 0, 0, 0.5), 0.0
    drawn = true
    function frame()
        begin_drawing!(window)
        if drawn
            row(i) = placed(window, 10, 10 + 30 * (i - 1), 200, 24)
            button!(window, ID(1), row(1), "Go") && (clicks += 1)
            checked = checkbox!(window, ID(2), row(2), "Check", checked)[]
            # Widgets that show no text saying what they are for take a name.
            level = slider!(window, ID(3), row(3), level, 0:3; name = "Level")[]
            amount = slider!(window, ID(4), row(4), amount, (0, 1); name = "Amount")[]
            mode = choice!(window, ID(5), row(5), mode, (:a, :b); name = "Mode")[]
            text = text_field!(window, ID(6), row(6), text; name = "Text")[]
            color = color_picker!(window, ID(7), row(7), color; name = "Color")[]
            offset = scroll!(window, ID(8), placed(window, 220, 10, 70, 90), offset; name = "List") do rows
                for i in 1:20
                    label!(window, row!(rows), "Item $i")
                end
            end
        end
        end_drawing!(window)
    end
    # Only a widget seen in the last frame can be used.
    @test_throws ArgumentError use_button!(window, ID(1))
    frame()
    @test_throws ArgumentError use_button!(window, ID(9))

    # Each widget returns what it was given, in the next frame, once.
    use_button!(window, ID(1)); frame()
    @test clicks == 1
    frame()
    @test clicks == 1
    use_checkbox!(window, ID(2), true); frame()
    @test checked
    frame()
    @test checked
    use_slider!(window, ID(3), 2.4); use_slider!(window, ID(4), 1.7); frame()
    @test level === 2 && amount === 1.0             # as near as the user could choose
    use_choice!(window, ID(5), :b); frame()
    @test mode === :b
    use_choice!(window, ID(5), "a"); frame()        # an option may be given by its `string`
    @test mode === :a
    use_text_field!(window, ID(6), "Hello"); frame()
    @test text == "Hello"
    use_color_picker!(window, ID(7), RGBA(0, 0, 1, 1)); frame()
    @test color === RGBA{N0f8}(0, 0, 1, 1)
    @test window.gui.popup != ID(7)                 # and no popup
    use_scroll!(window, ID(8), 0.5); frame()
    @test offset == 0.5
    use_scroll!(window, ID(8), 5); frame()
    bottom = offset
    @test 0.5 < bottom < 5                          # no further than the content goes
    use_scroll!(window, ID(8), Inf); frame()
    @test offset == bottom

    # A value meant for another kind of widget, or an option there is not, is an error.
    use_slider!(window, ID(1), 1)
    @test_throws "use_slider!" frame()
    use_choice!(window, ID(5), :c)
    @test_throws "not an option" frame()
    frame()                                         # the next frame starts afresh

    # What a widget that is not drawn in the next frame was given is lost.
    use_checkbox!(window, ID(2), false)
    drawn = false; frame()
    drawn = true; frame()
    @test checked
    close(window)
end

@testset "file dialog" begin
    window = headless(size = (400, 300))
    gui = window.gui
    PICKER, OTHER, UNDER = ID(1), ID(2), ID(3)
    FIELD, ACCEPT, CANCEL = FrontPane._FILE_PICKER_FIELD, FrontPane._FILE_PICKER_ACCEPT, FrontPane._FILE_PICKER_CANCEL
    dir = realpath(mktempdir())
    file, other, sub = joinpath(dir, "a.txt"), joinpath(dir, "b c.txt"), joinpath(dir, "sub")
    write(file, "a"); write(other, "b"); mkdir(sub)
    clicks = 0
    # A button under everything, then the picker `id`, if any, with `options`.
    function frame(id = PICKER; ask = () -> nothing, options...)
        gui_frame(window) do
            button!(window, UNDER, placed(window, 0, 0, 400, 300), "Under") && (clicks += 1)
            answer = ask()
            picked = id === nothing ? nothing : open_file_dialog!(window, id; options...)
            return answer === nothing ? picked : answer
        end
    end
    waiting() = @lock window.inbox.lock window.inbox.file_dialog != 0
    closed() = gui.file_picker == FrontPane.NO_ID && gui.file_dialog === nothing && !waiting() &&
               gui.popup == FrontPane.NO_ID
    type!(text) = (feed_text!(window, text); frame())
    enter!(id = PICKER; options...) = (feed_key!(window, Buttons.key_enter); frame(id; options...))
    answered(picked, paths) = picked.chosen && !picked.canceled && !picked.open && picked.paths == paths
    gave_up(picked) = picked.canceled && !picked.chosen && !picked.open && isempty(picked.paths)
    still(picked) = picked.open && !picked.chosen && !picked.canceled && isempty(picked.paths)

    @testset "open, type, close" begin
        frame(nothing)
        @test closed() && !wants_keyboard(window)
        # It opens when it is first called: the field has the keyboard, and
        # the window waits for the dialog's answer.
        @test still(frame())
        @test gui.file_picker == PICKER && gui.focus == FIELD && waiting()
        feed_mouse_position!(window, 5, 5); frame()     # even outside its panel, the mouse is on it
        @test wants_keyboard(window) && wants_mouse(window)
        # A path and Enter, in one frame or in several.
        feed_text!(window, file)
        @test still(frame()) && gui.file_picker_text == file
        @test answered(enter!(), [file])
        @test closed() && !wants_keyboard(window)
        # It left nothing in the frame it closed in: the next click is the button's.
        click!(window, 200, 150)
        frame(nothing)
        @test clicks == 1
        @test still(frame())
        feed_text!(window, other)
        @test answered(enter!(), [other])
        @test frame(nothing) === nothing && clicks == 1

        # While it is open, what is under it gets neither the mouse nor the keys.
        @test still(frame())
        click!(window, 5, 5)                    # outside the panel: nothing, and it stays open
        @test still(frame()) && clicks == 1
        click!(window, 200, 100)                # on the panel
        @test still(frame()) && clicks == 1 && gui.focus == FrontPane.NO_ID
        feed_key!(window, Buttons.key_a)
        @test !frame(ask = () -> pressed(window, Buttons.key_a))
        # Escape cancels, wherever the keyboard is.
        feed_key!(window, Buttons.key_escape)
        @test gave_up(frame()) && closed()
        frame()
        @test gui.focus == FIELD
        feed_key!(window, Buttons.key_escape)   # in the field: one press
        @test gave_up(frame()) && closed()
        frame()
        feed_key!(window, Buttons.key_tab)
        @test still(frame()) && gui.focus == ACCEPT
        feed_key!(window, Buttons.key_escape)
        @test gave_up(frame()) && closed()
        # What was typed is gone with it.
        frame(); type!("abc")
        feed_key!(window, Buttons.key_escape); frame()
        @test still(frame()) && gui.file_picker_text == ""
        frame(nothing)
    end

    @testset "buttons and Tab" begin
        frame(); type!(file)
        feed_click!(window, ACCEPT)
        @test answered(frame(), [file])
        frame()
        feed_click!(window, CANCEL)
        @test gave_up(frame())
        # Tab goes from the field to the buttons, and stays in the picker.
        frame(); type!(file)
        feed_key!(window, Buttons.key_tab); frame()
        @test gui.focus == ACCEPT
        feed_key!(window, Buttons.key_tab); frame()
        @test gui.focus == CANCEL
        feed_key!(window, Buttons.key_tab); frame()
        @test gui.focus == FIELD
        feed_key!(window, Buttons.key_tab; holding = Buttons.key_left_shift); frame()
        @test gui.focus == CANCEL
        feed_key!(window, Buttons.key_space)
        @test gave_up(frame())
        frame(); type!(file)
        feed_key!(window, Buttons.key_tab); frame()
        feed_key!(window, Buttons.key_kp_enter)
        @test answered(frame(), [file])
        # Keypad Enter in the field too.
        frame(); feed_text!(window, file); feed_key!(window, Buttons.key_kp_enter)
        @test answered(frame(), [file])
    end

    @testset "what is not asked for is not taken" begin
        frame()
        @test still(enter!()) && occursin("Type the path", gui.file_picker_message)
        @test gui.focus == FIELD                        # ready for another try
        type!(joinpath(dir, "nothing"))
        @test gui.file_picker_message == ""             # typing takes what it said away
        @test still(enter!()) && occursin("There is no file", gui.file_picker_message)
        @test gui.file_picker_text == joinpath(dir, "nothing") && gui.caret == gui.anchor == length(gui.file_picker_text)
        feed_key!(window, Buttons.key_a; holding = COMMAND); type!(sub)
        @test still(enter!()) && occursin("is a folder", gui.file_picker_message)
        # One file, unless it is for several.
        feed_drop!(window, [file, other], PICKER)
        @test still(frame()) && occursin("One file", gui.file_picker_message)
        feed_drop!(window, [file], PICKER)
        @test answered(frame(), [file])
        frame(multiple = true)
        feed_drop!(window, [file, other], PICKER)
        @test answered(frame(), [file, other])
        frame(multiple = true)
        feed_drop!(window, [file, sub], PICKER)
        @test still(frame()) && occursin("is a folder", gui.file_picker_message)
        frame(nothing)
        # A path too long to be one, or with what no path has in it.
        frame(); type!("x"^5000)
        @test still(enter!())
        frame(nothing)
    end

    @testset "dropped and typed text" begin
        frame()
        feed_drop!(window, "  \"$other\"\n", PICKER)                  # quoted, as a shell would take it
        @test answered(frame(), [other])
        frame(multiple = true)
        feed_drop!(window, "$file\r\n\r\n'$other'\r\n", PICKER)       # one path per line
        @test answered(frame(), [file, other])
        frame()
        # As a URL: file:///tmp/b%20c.txt, or file:///C:/Users/b%20c.txt on Windows.
        url_path = Sys.iswindows() ? "/" * replace(other, '\\' => '/') : other
        feed_drop!(window, "file://" * replace(url_path, " " => "%20"), PICKER)
        @test answered(frame(), [other])
        frame()
        feed_drop!(window, "https://example.com/a.txt", PICKER)
        @test still(frame()) && !isempty(gui.file_picker_message)
        feed_drop!(window, "not a path at all", PICKER)
        @test still(frame()) && occursin("There is no file", gui.file_picker_message)
        frame(nothing)
        # A path that is not absolute is taken from `folder`, which the field starts with.
        frame(folder = dir)
        @test gui.file_picker_text == joinpath(dir, "")
        feed_key!(window, Buttons.key_a; holding = COMMAND); type!("a.txt")
        @test answered(enter!(), [file])
        frame(folder = dir); type!("sub/../b c.txt")
        @test answered(enter!(), [other])
        @test FrontPane._path_in_text("~", "") == homedir()
        @test FrontPane._path_in_text(" ~/x.txt ", dir) == joinpath(homedir(), "x.txt")
        @test FrontPane._path_in_text("x.txt", "") == abspath("x.txt")
        @test FrontPane._path_in_text("  ", dir) == "" && FrontPane._path_in_text("\"\"", dir) == ""
        @test FrontPane._paths_in_text("a\nb\r\n\n", dir) == [joinpath(dir, "a"), joinpath(dir, "b")]
        # Only the area the picker is given takes drops; the rest of the window takes none.
        frame()
        feed_drop!(window, [file], 5, 5)
        @test still(frame()) && !any(event -> event.tag === EventTags.drop_paths, window.frame_events)
        feed_drag!(window, PICKER; paths = true)
        @test still(frame()) && gui.drop_hovered == PICKER
        feed_drag_end!(window)
        frame(); frame(nothing)
    end

    @testset "folders" begin
        frame(folders = true)
        feed_drop!(window, [file], PICKER)
        @test still(frame()) && occursin("not a folder", gui.file_picker_message)
        type!(joinpath(dir, "nothing"))
        @test still(enter!()) && occursin("There is no folder", gui.file_picker_message)
        feed_drop!(window, [sub, dir], PICKER)
        @test still(frame()) && occursin("One folder", gui.file_picker_message)
        feed_drop!(window, [sub], PICKER)
        @test answered(frame(), [sub])
        frame(folders = true); type!(joinpath(sub, ""))                 # with a separator at its end
        @test answered(enter!(), [sub])
        frame(folders = true, multiple = true)
        feed_drop!(window, [sub, dir], PICKER)
        @test answered(frame(), [sub, dir])
    end

    @testset "saving" begin
        @test_throws ArgumentError frame(save = true, folders = true)
        @test_throws ArgumentError frame(save = true, multiple = true)
        frame(nothing)
        new = joinpath(dir, "new.txt")
        # It starts with the folder and the name, and typing replaces the name.
        frame(save = true, folder = dir, name = "new.txt")
        @test gui.file_picker_text == new && gui.caret == length(new) && gui.anchor == length(new) - 7
        @test answered(enter!(), [new])
        frame(save = true, folder = dir, name = "new.txt"); type!("other.txt")
        @test answered(enter!(), [joinpath(dir, "other.txt")])
        # A file that exists is asked about once; the same again is the answer.
        frame(save = true); type!(file)
        @test still(enter!()) && occursin("exists already", gui.file_picker_message) && gui.focus == FIELD
        @test answered(enter!(), [file])
        frame(save = true); type!(file)
        @test still(enter!())
        feed_key!(window, Buttons.key_a; holding = COMMAND); type!(other)   # another file is another question
        @test still(enter!()) && occursin("b c.txt exists already", gui.file_picker_message)
        feed_click!(window, ACCEPT)
        @test answered(frame(), [other])
        # A folder is where to save, not what: the name is still to come.
        frame(save = true, name = "new.txt")
        feed_drop!(window, [sub], PICKER)
        @test still(frame()) && gui.file_picker_text == joinpath(sub, "new.txt") && gui.focus == FIELD
        @test answered(enter!(), [joinpath(sub, "new.txt")])
        frame(save = true)
        feed_drop!(window, [sub], PICKER)
        @test still(frame()) && gui.file_picker_text == joinpath(sub, "")
        @test still(enter!())                                               # still only a folder
        @test answered(type!("x.txt") === nothing ? nothing : enter!(), [joinpath(sub, "x.txt")])
        frame(save = true); type!(joinpath(dir, "nothing", "x.txt"))
        @test still(enter!()) && occursin("There is no folder", gui.file_picker_message)
        feed_drop!(window, [file, other], PICKER)
        @test still(frame()) && occursin("One file", gui.file_picker_message)
        frame(nothing)
    end

    @testset "the dialog's answer" begin
        @test_throws ArgumentError feed_file_dialog!(window, file)      # no picker waits for one
        frame()
        feed_file_dialog!(window, file)
        @test !waiting()
        @test_throws ArgumentError feed_file_dialog!(window, file)      # it is answered once
        # The answer is an event, which wakes what waits for one.
        events = wait_events!(window)
        @test length(events) == 1 && events[1].tag === EventTags.file_dialog && events[1].target == PICKER &&
              events[1].paths == [file]
        @test sprint(show, events[1]) == "Event(file_dialog, $([file]), $PICKER)"
        picked = frame()
        @test answered(picked, [file]) && closed()
        push!(picked.paths, "x")                # the paths are the caller's
        @test window.frame_events[1].paths == [file]
        frame(multiple = true)
        feed_file_dialog!(window, [file, "relative.txt"])
        @test answered(frame(), [file, abspath("relative.txt")])
        # Closing the dialog cancels.
        frame(); feed_file_dialog!(window, nothing)
        @test sprint(show, only(wait_events!(window))) == "Event(file_dialog, String[], $PICKER)"
        @test gave_up(frame()) && closed()
        frame(); feed_file_dialog!(window, String[])
        @test gave_up(frame())
        # What is typed in the same frame comes first.
        frame(); type!(other)
        feed_file_dialog!(window, file)
        @test answered(enter!(), [other])
        frame(nothing)

        # An answer that comes as the picker closes is not the next one's.
        frame()
        use_file_dialog!(window, PICKER, nothing)
        @test gave_up(frame(ask = () -> (feed_file_dialog!(window, file); nothing)))
        @test still(frame())
        @test any(event -> event.tag === EventTags.file_dialog, window.frame_events)
        @test still(frame())
        feed_file_dialog!(window, other)
        @test answered(frame(), [other])
    end

    @testset "open only while it is called" begin
        frame(); type!("abc")
        dialog = gui.file_dialog
        frame(nothing)
        @test closed()
        @test_throws ArgumentError feed_file_dialog!(window, file)
        # Called again, it is a new one.
        @test still(frame()) && gui.file_picker_text == "" && gui.file_dialog !== dialog &&
              gui.file_dialog.serial > dialog.serial
        @test gui.focus == FIELD
        # Its options are those it opened with.
        @test still(frame(save = true)) && !gui.file_dialog.options.save
        # Another picker takes its place, with a dialog of its own.
        dialog = gui.file_dialog
        @test still(frame(OTHER, folders = true))
        @test gui.file_picker == OTHER && gui.file_dialog.options.folders && gui.file_dialog !== dialog
        feed_file_dialog!(window, sub)
        @test answered(frame(OTHER), [sub])
        # Two in one frame are an error, but one after another has closed is not.
        frame()
        @test_throws "both open in the same frame" gui_frame(window) do
            open_file_dialog!(window, PICKER)
            open_file_dialog!(window, OTHER)
        end
        frame()
        use_file_dialog!(window, PICKER, file)
        first, second = gui_frame(window) do
            open_file_dialog!(window, PICKER), open_file_dialog!(window, OTHER)
        end
        @test answered(first, [file]) && still(second) && gui.file_picker == OTHER && gui.focus == FIELD
        feed_text!(window, other)
        @test answered(enter!(OTHER), [other]) && closed()
        @test_throws ArgumentError gui_frame(window) do
            open_file_dialog!(window, PICKER)
            open_file_dialog!(window, PICKER)
        end
        frame(nothing)
    end

    @testset "using it" begin
        @test_throws ArgumentError use_file_dialog!(window, PICKER, file)   # it is not open
        frame()
        use_file_dialog!(window, PICKER, file)
        @test answered(frame(), [file]) && closed()
        frame()
        use_file_dialog!(window, PICKER, ["anything", "at all"])            # as given, whatever is asked for
        @test answered(frame(), ["anything", "at all"])
        frame()
        use_file_dialog!(window, PICKER, nothing)
        @test gave_up(frame()) && closed()
        frame()
        use_button!(window, PICKER)
        @test_throws "use_button!" frame()
        frame(nothing)
        frame()
        use_file_dialog!(window, UNDER, file)
        @test_throws "use_file_dialog!" frame()
        frame(nothing)
    end

    @testset "a locked mouse" begin
        frame()
        frame(ask = () -> (lock_mouse!(window, true); nothing))
        @test window.mouse_locked
        # It stays open, but takes no input: the keys are the application's.
        feed_key!(window, Buttons.key_escape)
        picked = nothing
        @test gui_frame(window) do
            picked = open_file_dialog!(window, PICKER)
            pressed(window, Buttons.key_escape)
        end
        @test still(picked) && gui.file_picker == PICKER && waiting()
        feed_file_dialog!(window, file)                                     # but the dialog is its own window
        @test answered(frame(), [file])
        frame()
        frame(ask = () -> (lock_mouse!(window, false); nothing))
        frame()
        @test !window.mouse_locked && still(frame())
        feed_key!(window, Buttons.key_escape)
        @test gave_up(frame())
    end

    @testset "closing the window" begin
        other_window = headless(size = (200, 100))
        gui_frame(() -> open_file_dialog!(other_window, PICKER), other_window)
        inbox = other_window.inbox
        @test other_window.gui.file_dialog !== nothing
        close(other_window)
        @test other_window.gui.file_dialog === nothing && (@lock inbox.lock inbox.file_dialog) == 0
        @test_throws ArgumentError feed_file_dialog!(other_window, file)
    end

    @testset "kinds of file" begin
        filters = ["Images" => ["*.png", "*.jpg"], "Text" => ["*.txt"]]
        frame(filters = filters)
        @test gui.file_dialog.options.filters == filters && gui.file_dialog.options.filters !== filters
        frame(nothing)
        @test FrontPane._filter_extensions(filters) == ["png", "jpg", "txt"]
        @test FrontPane._filter_extensions(["All" => ["*"], "Text" => ["*.txt"]]) == String[]
        @test FrontPane._filter_extensions(["Odd" => ["*.tar.gz"]]) == String[]
        @test FrontPane._filter_extensions(Pair{String,Vector{String}}[]) == String[]
    end
    close(window)
end

@testset "file picker" begin
    window = headless(size = (400, 300))
    gui = window.gui
    PICKER = ID(1)
    FIELD = FrontPane._FILE_PICKER_FIELD
    dir = realpath(mktempdir())
    file, other = joinpath(dir, "a.txt"), joinpath(dir, "b.txt")
    write(file, "a"); write(other, "b")
    # The button, unless not `drawn`, given the paths it last returned.
    paths = String[]
    function frame(; drawn = true, options...)
        drawn || return gui_frame(() -> nothing, window)
        picked = gui_frame(window) do
            file_picker!(window, PICKER, placed(window, 20, 20, 120, 30), "Open…", paths; options...)
        end
        paths = picked[]
        return picked
    end
    waiting() = @lock window.inbox.lock window.inbox.file_dialog != 0
    closed() = gui.file_picker == FrontPane.NO_ID && gui.file_dialog === nothing && !waiting() &&
               gui.popup == FrontPane.NO_ID
    chose(picked, chosen) = picked.edit_done && !picked.in_edit && picked[] == chosen && closed()
    asking(picked) = picked.in_edit && !picked.edit_done && gui.file_picker == PICKER && waiting()

    @testset "click, choose, cancel" begin
        picked = frame()
        @test !picked.in_edit && !picked.edit_done && picked[] === paths && closed()
        feed_click!(window, PICKER)
        @test asking(frame()) && gui.focus == FIELD
        @test asking(frame())                                 # until it is answered
        feed_text!(window, file); frame()
        feed_key!(window, Buttons.key_enter)
        @test chose(frame(), [file])
        @test !frame().edit_done
        # Choosing the same again is done again, as a command would be.
        feed_click!(window, PICKER); frame()
        feed_file_dialog!(window, file)
        @test chose(frame(), [file])
        # Canceling leaves the paths as they were.
        feed_click!(window, PICKER); frame()
        feed_key!(window, Buttons.key_escape)
        picked = frame()
        @test !picked.edit_done && !picked.in_edit && picked[] == [file] && closed()
        @test gui.focus == FrontPane.NO_ID                  # opened with the mouse
        # Not drawing the button closes it.
        feed_click!(window, PICKER); frame()
        frame(drawn = false)
        @test closed()
        picked = frame()
        @test !picked.edit_done && !picked.in_edit && picked[] == [file]
    end

    @testset "the keyboard" begin
        feed_key!(window, Buttons.key_tab); frame()
        @test gui.focus == PICKER
        feed_key!(window, Buttons.key_enter)
        @test asking(frame()) && gui.focus == FIELD
        # Opened from the keyboard, it gives the focus back.
        feed_key!(window, Buttons.key_escape); frame()
        @test closed() && gui.focus == PICKER
        frame()
        @test gui.focus == PICKER
        feed_key!(window, Buttons.key_space); frame()
        feed_text!(window, other); frame()
        feed_key!(window, Buttons.key_enter)
        @test chose(frame(), [other]) && gui.focus == PICKER
        feed_key!(window, Buttons.key_escape); frame()
    end

    @testset "dropped on the button" begin
        # What is asked for is chosen, with no dialog.
        feed_drop!(window, [file], PICKER)
        @test chose(frame(), [file])
        feed_drop!(window, [file, other], PICKER)
        @test chose(frame(; multiple = true), [file, other])
        feed_drop!(window, [dir], PICKER)
        @test chose(frame(; folders = true), [dir])
        # What is not opens the dialog, whose panel says why.
        feed_drop!(window, [dir], PICKER)
        @test asking(frame()) && paths == [dir]
        frame()
        @test occursin("is a folder", gui.file_picker_message) && gui.focus == FIELD
        feed_drop!(window, [other], PICKER)                 # on the panel now
        @test chose(frame(), [other])
        feed_drop!(window, [file, other], PICKER)
        @test asking(frame()); frame()
        @test occursin("One file", gui.file_picker_message)
        feed_key!(window, Buttons.key_escape); frame()
        # A button for saving takes nothing: a file dropped on it would be
        # one to replace. Its panel does take a drop.
        frame(; save = true)
        @test_throws "no drop target" feed_drop!(window, [file], PICKER)
        feed_click!(window, PICKER)
        @test asking(frame(; save = true))
        feed_drop!(window, [dir], PICKER)
        frame(; save = true)
        @test occursin("add a file name", gui.file_picker_message)
        feed_key!(window, Buttons.key_escape); frame(; save = true)
        @test_throws "no drop target" feed_drop!(window, [file], PICKER)   # nor once it closes
        frame()
    end

    @testset "using it" begin
        use_file_picker!(window, PICKER, other)             # its dialog need not be open
        @test chose(frame(), [other])
        use_file_picker!(window, PICKER, nothing)           # nothing to cancel
        picked = frame()
        @test !picked.edit_done && picked[] == [other] && closed()
        feed_click!(window, PICKER); frame()
        use_file_picker!(window, PICKER, ["anything", "at all"])
        @test chose(frame(), ["anything", "at all"])
        feed_click!(window, PICKER); frame()
        use_file_picker!(window, PICKER, nothing)
        picked = frame()
        @test !picked.edit_done && !picked.in_edit && picked[] == ["anything", "at all"] && closed()
        use_file_dialog!(window, PICKER, file)
        @test_throws "use_file_dialog!" frame()
        frame()
        @test_throws ArgumentError frame(; save = true, multiple = true)
    end
    close(window)
end
