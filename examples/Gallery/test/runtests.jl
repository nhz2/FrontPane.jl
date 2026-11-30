# Tests for the gallery, run without a display: use the widgets as a user
# would, or feed input, step, and look at the state or at `screenshot(window)`.

using Gallery
using Gallery: App, State, step!
using FrontPane
using Colors
using Test
using Base.ScopedValues: @with

# Every window the gallery opens, the second one too, is headless.
@with FrontPane.HEADLESS => true FrontPane.SOFTWARE => true @testset "Gallery" begin
    window = open_window(; size = (1000, 700))
    app = App(window)
    state = app.state
    @test step!(app)
    # The tabs at the top: a choice of the page.
    show!(page) = (use_choice!(window, ID(0, 1), page); step!(app))

    @testset "every page draws" begin
        for page in Gallery.PAGES
            show!(page)
            @test state.page === page && step!(app)
            image = screenshot(window)
            @test size(image) == (700, 1000)
            @test length(unique(image)) > 20            # not a blank frame
        end
    end

    @testset "the cube in a panel" begin
        show!(:drawing)
        image = screenshot(window)
        # Drawn to a texture and shown in the right column, below the stripes.
        cube = count(pixel -> red(pixel) > 0.3 && red(pixel) > 2green(pixel), image[400:end, 500:end])
        @test cube > 10_000
        # And behind the page too, where it shows through the panel: the
        # middle of the window is not the panel's own color.
        @test image[200, 495] != image[650, 40]
    end

    @testset "time moves only when fed" begin
        time, angle = state.time, state.angle
        step!(app)
        @test (state.time, state.angle) == (time, angle)
        feed_time!(window, 500_000_000)                 # half a second passes
        step!(app)
        @test state.time ≈ time + 0.5 && state.angle ≈ angle + 0.3
    end

    @testset "widgets" begin
        show!(:widgets)
        clicks = state.clicks
        use_button!(window, ID(1, 1)); step!(app)       # "Click me"
        @test state.clicks == clicks + 1
        use_checkbox!(window, ID(1, 2), false); step!(app)
        @test !state.checked
        use_slider!(window, ID(1, 3), 7); use_slider!(window, ID(1, 4), 0.25)
        use_choice!(window, ID(1, 5), Gallery.FRUITS[2]); use_text_field!(window, ID(1, 6), "Ada")
        step!(app)
        @test (state.level, state.amount, state.fruit, state.name) == (7, 0.25, Gallery.FRUITS[2], "Ada")
        use_button!(window, ID(1, 100, 2)); step!(app)  # a row of the list
        @test state.row_clicked == 2
        # The list scrolls with the wheel while the mouse is over it, until
        # its first row is out of sight.
        feed_click!(window, ID(1, 100, 2)); step!(app)  # the mouse on the list
        feed_scroll!(window, 0, -3)
        step!(app)
        @test state.list_offset > 0
        @test_throws ArgumentError use_button!(window, ID(1, 100, 1))
        use_scroll!(window, ID(1, 100), 0); step!(app)  # and back to the top
        @test state.list_offset == 0
        use_button!(window, ID(1, 100, 1)); step!(app)
        @test state.row_clicked == 1
        # The style follows the slider's value.
        use_slider!(window, ID(1, 8), 18); step!(app)
        @test window.gui.style.font_size == 18
        use_slider!(window, ID(1, 8), 14); step!(app)
        # The read-only text can be copied.
        command = Sys.isapple() ? Buttons.key_left_super : Buttons.key_left_control
        set_clipboard!(window, "")
        feed_click!(window, ID(1, 9)); step!(app)
        feed_key!(window, Buttons.key_a; holding = command)
        feed_key!(window, Buttons.key_c; holding = command); step!(app)
        @test get_clipboard(window) == "Select and copy me, but no editing"
        feed_key!(window, Buttons.key_escape); step!(app)
        @test !wants_keyboard(window)
    end

    @testset "input is reported" begin
        show!(:input)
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
        use_text_field!(window, ID(3, 2), "from the gallery"); step!(app)
        use_button!(window, ID(3, 3)); step!(app)       # Copy
        use_text_field!(window, ID(3, 2), ""); step!(app)
        use_button!(window, ID(3, 4)); step!(app)       # Paste
        @test state.clipboard == "from the gallery"
    end

    @testset "drag and drop" begin
        show!(:drop)
        files, text, both, on_top = (zone[1] for zone in Gallery.DROP_ZONES)
        # A place in the drop target `id` of the last frame, in pixels: its
        # middle, or near its lower left corner, which nothing covers.
        function place(id; corner = false)
            target = only(filter(target -> target.id == id, window.inbox.drop_targets))
            x, y, width, height = target.rect
            return corner ? (x + 2, y + height - 2) : (x + width / 2, y + height / 2)
        end
        # Files dropped where files are taken arrive as paths, and are listed.
        feed_drop!(window, [@__FILE__, "/no/such/file"], place(files)...); step!(app)
        @test state.drop_kind === :paths && state.drop_paths == [@__FILE__, "/no/such/file"]
        @test state.drop_on == "Files only" && state.drops >= 1
        @test occursin("file,", Gallery.describe_path(@__FILE__)) &&
              endswith(Gallery.describe_path("/no/such/file"), "(does not exist)")
        # Where only text is taken, files come as their paths, one per line.
        feed_drop!(window, ["/a", "/b"], place(text)...); step!(app)
        @test state.drop_kind === :text && state.drop_text == "/a\n/b"
        dropped = state.drops
        feed_drop!(window, "words", place(files)...); step!(app)       # not taken
        @test state.drops == dropped
        # The place on top gets what is dropped where it is.
        feed_drop!(window, "words", place(on_top)...); step!(app)
        @test state.drop_on == "Text, on top" && state.drop_text == "words"
        feed_drop!(window, ["/c"], place(both; corner = true)...); step!(app)
        @test state.drop_on == "Files or text" && state.drop_paths == ["/c"]
        # The text field takes text.
        use_text_field!(window, Gallery.DROP_FIELD, ""); step!(app)
        feed_drop!(window, "dropped", place(Gallery.DROP_FIELD)...); step!(app)
        @test state.drop_field == "dropped"
        feed_key!(window, Buttons.key_escape); step!(app)
        # A drag says where it is, and the log says what took it.
        feed_drag!(window, place(both; corner = true)...; paths = true); step!(app)
        @test occursin("Files or text", state.drag_status)
        feed_drag_end!(window); step!(app)
        @test state.drag_status == "" && last(state.drag_log) == "drag over"
        # Copy and paste the files through the clipboard.
        feed_drop!(window, ["/x/y", "/z"], place(files)...); step!(app)
        use_button!(window, ID(5, 10)); step!(app)      # Copy files
        @test get_clipboard_paths(window) == ["/x/y", "/z"]
        use_button!(window, ID(5, 12)); step!(app)      # Clear
        @test isempty(state.drop_paths)
        use_button!(window, ID(5, 11)); step!(app)      # Paste files
        @test state.drop_kind === :clipboard && state.drop_paths == ["/x/y", "/z"]
    end

    @testset "the window" begin
        show!(:window)
        use_slider!(window, ID(4, 1), 0.2); use_slider!(window, ID(4, 2), 0.4); use_slider!(window, ID(4, 3), 0.6)
        use_checkbox!(window, ID(4, 4), false)          # no 3D scene behind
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
        use_button!(window, ID(4, 5)); step!(app)
        other = app.other
        @test other isa Window && isopen(other)
        @test step!(app)
        feed_close!(other)
        step!(app)
        @test app.other === nothing && !isopen(other)
    end

    @testset "Escape" begin
        # Leaves a text field first, and quits after.
        show!(:widgets)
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
        @test (@with FrontPane.FRAME_LIMIT => 5 Gallery.main()) == 0
    end
end
