using Gallery
using Gallery: App, State, step!, layout
using OpenWindows
using Colors
using Test
using Base.ScopedValues: @with

# The middle of a widget's rectangle, which is in fractions of the window, in pixels.
function middle(window, rect)
    pixels = pixel_rect(window, rect)
    return pixels.x + pixels.width / 2, pixels.y + pixels.height / 2
end

function click!(app, x, y)
    feed_motion!(app.window, x, y)
    step!(app)
    feed_button!(app.window, Buttons.mouse_left, true)
    step!(app)
    feed_button!(app.window, Buttons.mouse_left, false)
    step!(app)
end

# Every window the gallery opens, the second one too, is headless.
@with OpenWindows.HEADLESS => true @testset "Gallery" begin
    app = App()
    window, state = app.window, app.state
    @test step!(app)

    @testset "every page draws" begin
        for page in Gallery.PAGES
            state.page = page
            @test step!(app) && step!(app)
            image = screenshot(window)
            @test size(image) == (700, 1000)
            @test length(unique(image)) > 20            # not a blank frame
        end
    end

    @testset "the tabs change the page" begin
        state.page = :widgets
        step!(app)
        tabs = split_columns(layout(window).tabs, length(Gallery.PAGES))
        click!(app, middle(window, tabs[3])...)
        @test state.page === :input
        click!(app, middle(window, tabs[1])...)
        @test state.page === :widgets
    end

    @testset "widgets" begin
        state.page = :widgets
        step!(app)
        # The button is on the second row of the left column.
        at = layout(window)
        row = Gallery.row_height(window)
        button_x = pixel_rect(window, at.left).x + 20
        button_y = pixel_rect(window, Rect(0, at.left.y + row + 0.012 + row / 2, 0, 0)).y
        clicks = state.clicks
        click!(app, button_x, button_y)
        @test state.clicks == clicks + 1
        # The list scrolls with the wheel while the mouse is over it.
        feed_motion!(window, middle(window, at.right)...)
        step!(app)
        feed_scroll!(window, 0, -3)
        step!(app)
        @test window.gui.scrolls[ID(1, 100)] > 0
        # The style follows the slider's value.
        state.font_size = 18
        step!(app)
        @test window.gui.style.font_size == 18
        state.font_size = 14
    end

    @testset "input is reported" begin
        state.page = :input
        empty!(state.log)
        scrolled = state.scrolled[2]
        feed_text!(window, "ok")
        feed_scroll!(window, 0, 2)
        feed_button!(window, Buttons.key_f1, true)
        step!(app)
        @test state.log == ["Event(text, \"ok\")", "Event(scroll, 0.0, 2.0)", "Event(button, key_f1 pressed)"]
        @test endswith(state.typed, "ok") && state.scrolled[2] == scrolled + 2
        @test Buttons.key_f1 in window.buttons
        feed_button!(window, Buttons.key_f1, false)
        step!(app)
    end

    @testset "the window" begin
        state.page = :window
        state.red, state.green, state.blue = 0.2, 0.4, 0.6
        state.show_scene = false
        step!(app)
        @test window.background == RGBA{Float32}(0.2, 0.4, 0.6, 1)
        corner = screenshot(window)[1, 1]                      # outside the panel: background
        @test isapprox(Float64(corner.r), 0.2; atol = 0.01) && isapprox(Float64(corner.b), 0.6; atol = 0.01)
        # A window that cannot be seen is not drawn, and the gallery counts that.
        dropped = state.dropped
        feed_visible!(window, false)
        @test step!(app) === false && state.dropped == dropped + 1
        feed_visible!(window, true)
        @test step!(app)
        # A second window opens, draws alongside and closes.
        app.other = open_window(; size = (360, 200))
        @test step!(app) && isopen(app.other)
        feed_close!(app.other)
        step!(app)
        @test app.other === nothing
        # Escape quits when no text field is taking keys.
        feed_button!(window, Buttons.key_escape, true)
        step!(app)
        @test should_close(window)
    end
    close(app)
    @test !isopen(window)

    @testset "the program" begin
        @test (@with OpenWindows.FRAME_LIMIT => 5 Gallery.main(String[])) == 0
    end
end
