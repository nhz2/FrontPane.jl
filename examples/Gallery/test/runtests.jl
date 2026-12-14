# Tests for the gallery, run without a display: use the widgets as a user
# would, or feed input, step, and look at the state or at `screenshot(window)`.

using Gallery
using Gallery: App, State, step!
using FrontPane
using Colors
using Test
using Logging: Warn, global_logger
using Base.ScopedValues: @with

# What is logged as a warning or an error is kept, to check at the end that
# nothing was: the Vulkan validation layer logs a wrong call as an error.
logs = Test.TestLogger(min_level = Warn)
global_logger(logs)

# Every window the gallery opens, the second one too, is headless, and runs
# under the validation layer.
@with FrontPane.HEADLESS => true FrontPane.SOFTWARE => true FrontPane.VALIDATION => true @testset "Gallery" begin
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

    @testset "the icon" begin
        @test size.(Gallery.ICON) == [(16, 16), (32, 32), (256, 256)]
        for image in Gallery.ICON                                   # transparent around the disc
            side = size(image, 1)
            @test image[1, 1].alpha == 0 && image[side ÷ 2, side ÷ 2].alpha == 1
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
        # The color picker.
        use_color_picker!(window, ID(1, 10), colorant"teal"); step!(app)
        @test state.color == RGBA(colorant"teal")
        use_color_picker!(window, ID(1, 13), RGBA(1, 0, 0, 0.5)); step!(app)
        @test state.opaque == RGBA(colorant"red")      # it keeps its alpha
        # Reset is enabled once something on the left changed, and puts it all back.
        @test Gallery.widgets_changed(state)
        use_button!(window, ID(1, 12)); step!(app)
        @test !Gallery.widgets_changed(state) && state.level == Gallery.START.level
        use_button!(window, ID(1, 12))
        @test_throws "not enabled" step!(app)          # with nothing to reset, it cannot be clicked
        step!(app)
        # Unticked, the checkbox grays out the widgets on the left, which a user cannot use then.
        use_checkbox!(window, ID(1, 11), false); step!(app)
        feed_click!(window, ID(1, 1)); step!(app)
        @test state.clicks == 0
        use_slider!(window, ID(1, 3), 9)
        @test_throws "not enabled" step!(app)
        step!(app)
        @test state.level == Gallery.START.level
        # The widgets on the left are drawn before the checkbox: enabled again from the frame after.
        use_checkbox!(window, ID(1, 11), true); step!(app); step!(app)
        feed_click!(window, ID(1, 1)); step!(app)
        @test state.clicks == 1
    end

    @testset "text" begin
        show!(:text)
        edited, shown = state.edited, state.shown
        text() = String(copy(edited.bytes))
        @test startswith(text(), "# Text of many lines") && length(shown.bytes) > 10_000_000
        # Typed into, as a user would: click it, select everything, type.
        feed_click!(window, ID(7, 2)); step!(app)
        @test wants_keyboard(window)
        command = Sys.isapple() ? Buttons.key_left_super : Buttons.key_left_control
        feed_key!(window, Buttons.key_a; holding = command)
        feed_text!(window, "if x")
        feed_key!(window, Buttons.key_enter)
        feed_key!(window, Buttons.key_tab)              # it indents
        feed_text!(window, "y")
        step!(app)
        @test text() == "if x\n    y" && state.text_changes == 1 && state.text_edits == 0
        feed_key!(window, Buttons.key_z; holding = command); step!(app)
        @test text() == "if x\n    "
        feed_key!(window, Buttons.key_escape); step!(app)     # leaving it finishes the edit
        @test state.text_edits == 1 && !wants_keyboard(window) && !should_close(window)
        use_text_area!(window, ID(7, 2), "All new"); step!(app)
        @test text() == "All new" && state.text_edits == 2
        # Not editable, it is text to select and copy, and typing does nothing.
        use_checkbox!(window, ID(7, 7), false); step!(app)
        feed_click!(window, ID(7, 2)); step!(app)
        feed_key!(window, Buttons.key_a; holding = command)
        feed_key!(window, Buttons.key_c; holding = command)
        feed_text!(window, "typed"); step!(app)
        @test text() == "All new" && get_clipboard(window) == "All new" && state.text_edits == 2
        feed_key!(window, Buttons.key_escape); step!(app)
        use_checkbox!(window, ID(7, 7), true); step!(app)
        # The long text is only read; a line added to it is followed while its end is in view.
        bytes = length(shown.bytes)
        use_button!(window, ID(7, 3)); step!(app)
        @test length(shown.bytes) == bytes + ncodeunits("Added line 1\n") && !shown.at_end
        feed_click!(window, ID(7, 4)); step!(app)
        feed_key!(window, Buttons.key_end; holding = command); step!(app)
        @test shown.at_end
        use_button!(window, ID(7, 3)); step!(app)
        @test shown.at_end && endswith(String(shown.bytes[end - 12:end]), "Added line 2\n")
        feed_text!(window, "typed"); step!(app)
        @test length(shown.bytes) == bytes + 2 * ncodeunits("Added line 1\n")
        feed_key!(window, Buttons.key_escape); step!(app)
        use_checkbox!(window, ID(7, 1), false); step!(app)
        @test !state.line_numbers && step!(app)
        # Without wrapping, a line is a row, and the rows are scrolled sideways.
        use_checkbox!(window, ID(7, 6), false); step!(app); step!(app)
        @test !state.wrap && shown.total_rows == shown.lines
        feed_click!(window, ID(7, 4)); step!(app)
        feed_key!(window, Buttons.key_home; holding = command); step!(app)
        feed_key!(window, Buttons.key_down); feed_key!(window, Buttons.key_down); feed_key!(window, Buttons.key_end)
        step!(app)
        @test shown.scroll_x > 0
        feed_key!(window, Buttons.key_escape); step!(app)
        use_checkbox!(window, ID(7, 6), true); step!(app)
        @test state.wrap && shown.scroll_x == 0
        rows = length(shown.shown)
        use_slider!(window, ID(7, 5), 2.0); step!(app); step!(app)
        @test window.gui.style.line_spacing == 2.0 && length(shown.shown) < 0.75 * rows
        use_slider!(window, ID(7, 5), 1.2); step!(app)
        # Scrolled past its ends, until one row of it is left in view.
        use_checkbox!(window, ID(7, 8), true); step!(app)
        feed_click!(window, ID(7, 4)); step!(app)
        feed_scroll!(window, 0, 1.0e6); step!(app)
        @test state.overscroll && shown.top_piece == 1 && shown.top_row < -2 && length(shown.shown) == 1
        feed_key!(window, Buttons.key_escape); step!(app)
        use_checkbox!(window, ID(7, 8), false); step!(app)
        @test shown.top_piece == 1 && shown.top_row == 0
        # The note is as high as its text: all of it is in view.
        about = state.about
        @test about.at_end && about.top_row == 0 && length(about.shown) == about.total_rows > 0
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
        # Files dropped where files are taken arrive as paths, and are listed.
        feed_drop!(window, [@__FILE__, "/no/such/file"], files); step!(app)
        @test state.drop_kind === :paths && state.drop_paths == [@__FILE__, "/no/such/file"]
        @test state.drop_on == "Files only" && state.drops >= 1
        @test occursin("file,", Gallery.describe_path(@__FILE__)) &&
              endswith(Gallery.describe_path("/no/such/file"), "(does not exist)")
        # Where only text is taken, files come as their paths, one per line.
        feed_drop!(window, ["/a", "/b"], text); step!(app)
        @test state.drop_kind === :text && state.drop_text == "/a\n/b"
        dropped = state.drops
        feed_drop!(window, "words", files); step!(app)       # not taken
        @test state.drops == dropped
        # The place on top gets what is dropped on it.
        feed_drop!(window, "words", on_top); step!(app)
        @test state.drop_on == "Text, on top" && state.drop_text == "words"
        feed_drop!(window, ["/c"], both); step!(app)
        @test state.drop_on == "Files or text" && state.drop_paths == ["/c"]
        # The text field takes text.
        use_text_field!(window, Gallery.DROP_FIELD, ""); step!(app)
        feed_drop!(window, "dropped", Gallery.DROP_FIELD); step!(app)
        @test state.drop_field == "dropped"
        feed_key!(window, Buttons.key_escape); step!(app)
        # A drag says where it is, and the log says what took it.
        feed_drag!(window, both; paths = true); step!(app)
        @test occursin("Files or text", state.drag_status)
        feed_drag_end!(window); step!(app)
        @test state.drag_status == "" && last(state.drag_log) == "drag over"
        # Copy and paste the files through the clipboard, which holds them as
        # absolute paths: on Windows, \x\y.
        feed_drop!(window, ["/x/y", "/z"], files); step!(app)
        use_button!(window, ID(5, 10)); step!(app)      # Copy files
        @test get_clipboard_paths(window) == abspath.(["/x/y", "/z"])
        use_button!(window, ID(5, 12)); step!(app)      # Clear
        @test isempty(state.drop_paths)
        use_button!(window, ID(5, 11)); step!(app)      # Paste files
        @test state.drop_kind === :clipboard && state.drop_paths == abspath.(["/x/y", "/z"])
    end

    @testset "choosing files" begin
        show!(:files)
        picker, shortcut = Gallery.FILE_PICKER, Gallery.SHORTCUT_DIALOG
        ask!() = (feed_click!(window, picker); step!(app))      # the frame it opens in
        open_one() = window.gui.file_picker                     # the file dialog that is open
        # The button opens a file dialog, which stays open until it is answered.
        ask!()
        @test open_one() == picker && step!(app) && open_one() == picker
        use_file_picker!(window, picker, @__FILE__); step!(app)
        @test open_one() == FrontPane.NO_ID && state.picked == [@__FILE__]
        # Several, when several are asked for.
        use_choice!(window, ID(6, 1), :files); step!(app)
        ask!()
        use_file_picker!(window, picker, [@__FILE__, "/no/such/file"]); step!(app)
        @test open_one() == FrontPane.NO_ID && state.picked == [@__FILE__, "/no/such/file"]
        # What is dropped on the button is chosen, if it is what is asked
        # for, with no dialog; if not, the dialog opens and says why.
        project = joinpath(dirname(@__DIR__), "Project.toml")
        use_choice!(window, ID(6, 1), :file); step!(app)
        feed_drop!(window, [project], picker); step!(app)
        @test open_one() == FrontPane.NO_ID && state.picked == [project]
        feed_drop!(window, [@__DIR__], picker); step!(app)
        @test open_one() == picker && step!(app)
        @test occursin("is a folder", window.gui.file_picker_message)
        feed_drop!(window, [@__FILE__], picker); step!(app)     # on its panel now
        @test open_one() == FrontPane.NO_ID && state.picked == [@__FILE__]
        # So is what is dropped on the panel.
        use_choice!(window, ID(6, 1), :folder); step!(app)
        ask!()
        feed_drop!(window, [@__FILE__], picker); step!(app)
        @test open_one() == picker                              # a file is not a folder
        feed_drop!(window, [@__DIR__], picker); step!(app)
        @test open_one() == FrontPane.NO_ID && state.picked == [@__DIR__]
        # Escape cancels it, and does not quit the gallery.
        ask!()
        feed_key!(window, Buttons.key_escape); step!(app)
        @test open_one() == FrontPane.NO_ID && !should_close(window)
        @test state.picked == [@__DIR__]                # what was chosen before stays
        # The system's file dialog answers too; closing it cancels.
        use_choice!(window, ID(6, 1), :save); use_text_field!(window, ID(6, 4), "saved.txt"); step!(app)
        ask!()
        feed_file_dialog!(window, nothing); step!(app)
        @test open_one() == FrontPane.NO_ID && state.picked == [@__DIR__]
        ask!()
        feed_file_dialog!(window, "/tmp/saved.txt"); step!(app)
        @test open_one() == FrontPane.NO_ID && state.picked == [abspath("/tmp/saved.txt")]
        # Ctrl+O (Cmd+O on macOS) asks for one file to open, with no button,
        # whatever the button asks for.
        command = Sys.isapple() ? Buttons.key_left_super : Buttons.key_left_control
        feed_key!(window, Buttons.key_o; holding = command); step!(app)
        @test state.opening && open_one() == shortcut
        options = window.gui.file_dialog.options
        @test !options.save && !options.folders && !options.multiple && options.title == "Open a file"
        feed_key!(window, Buttons.key_o; holding = command); step!(app)     # the dialog has the keyboard
        @test state.opening && open_one() == shortcut
        use_file_dialog!(window, shortcut, @__FILE__); step!(app)
        @test !state.opening && open_one() == FrontPane.NO_ID && state.picked == [@__FILE__]
        feed_key!(window, Buttons.key_o; holding = command); step!(app)
        feed_key!(window, Buttons.key_escape); step!(app)
        @test !state.opening && state.picked == [@__FILE__] && !should_close(window)
        use_choice!(window, ID(6, 1), :file); step!(app)
        # Leaving the page closes it: it is open only while its button is drawn.
        ask!()
        @test open_one() == picker
        show!(:window)
        @test open_one() == FrontPane.NO_ID
        show!(:files)
        @test open_one() == FrontPane.NO_ID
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

    @testset "nothing was logged as a warning or an error" begin
        @test isempty(logs.logs)
    end
end
