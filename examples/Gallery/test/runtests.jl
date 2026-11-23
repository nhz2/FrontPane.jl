# Tests for the gallery, run without a display: feed input as a user would
# make it, step, and look at the state or at `screenshot(window)`.

using Gallery
using Gallery: App, State, step!, layout
using OpenWindows
using Colors
using Test
using Base.ScopedValues: @with

# Every window the gallery opens, the second one too, is headless.
@with OpenWindows.HEADLESS => true @testset "Gallery" begin
    window = open_window(; size = (1000, 700))
    app = App(window)
    state = app.state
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

    @testset "time moves only when fed" begin
        time, angle = state.time, state.angle
        step!(app)
        @test (state.time, state.angle) == (time, angle)
        feed_time!(window, 500_000_000)                 # half a second passes
        step!(app)
        @test state.time ≈ time + 0.5 && state.angle ≈ angle + 0.3
    end

    @testset "the tabs change the page" begin
        # The tabs are one widget, so the click goes where a tab is drawn.
        state.page = :widgets
        step!(app)
        tabs = split_columns(pixel_rect(window, layout(window).tabs), length(Gallery.PAGES))
        for (index, page) in ((3, :input), (1, :widgets))
            feed_motion!(window, tabs[index].x + tabs[index].width / 2, tabs[index].y + tabs[index].height / 2)
            feed_button!(window, Buttons.mouse_left, true)
            feed_button!(window, Buttons.mouse_left, false)
            step!(app)
            @test state.page === page
        end
    end

    @testset "widgets" begin
        state.page = :widgets
        step!(app)
        clicks = state.clicks
        feed_click!(window, ID(1, 1)); step!(app)       # "Click me"
        @test state.clicks == clicks + 1
        feed_click!(window, ID(1, 2)); step!(app)       # the checkbox
        @test !state.checked
        feed_click!(window, ID(1, 100, 2)); step!(app)  # a row of the list
        @test state.row_clicked == 2
        # The list scrolls with the wheel while the mouse is over it.
        feed_scroll!(window, 0, -3)
        step!(app)
        @test window.gui.scrolls[ID(1, 100)] > 0
        # The style follows the slider's value.
        state.font_size = 18
        step!(app)
        @test window.gui.style.font_size == 18
        state.font_size = 14
        step!(app)
    end

    @testset "input is reported" begin
        state.page = :input
        step!(app)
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
        # Copy and Paste go through the clipboard.
        state.clipboard = "from the gallery"
        feed_click!(window, ID(3, 3)); step!(app)
        state.clipboard = ""
        feed_click!(window, ID(3, 4)); step!(app)
        @test state.clipboard == "from the gallery"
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
        # A second window opens with a button, draws alongside, and closes.
        feed_click!(window, ID(4, 5)); step!(app)
        other = app.other
        @test other isa Window && isopen(other)
        @test step!(app)
        feed_close!(other)
        step!(app)
        @test app.other === nothing && !isopen(other)
    end

    @testset "Escape" begin
        # Leaves a text field first, and quits after.
        state.page = :widgets
        step!(app)
        feed_click!(window, ID(1, 6)); step!(app)
        @test wants_keyboard(window)
        feed_key!(window, Buttons.key_escape); step!(app)
        @test !wants_keyboard(window) && !should_close(window)
        feed_key!(window, Buttons.key_escape); step!(app)
        @test should_close(window)
    end

    close(window)

    @testset "the program" begin
        # The whole thing, as `main` runs it, for a few frames.
        @test (@with OpenWindows.FRAME_LIMIT => 5 Gallery.main()) == 0
    end
end
