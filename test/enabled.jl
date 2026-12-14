# Widgets given `enabled = false`: drawn, faded, and in the way of the mouse,
# but not usable. Uses the helpers of `widgets.jl` and `text_area.jl`.

@testset "a widget that is not enabled" begin
    window = headless(size = (240, 200))
    rect = placed(window, 20, 20, 100, 30)
    enabled = Ref(false)
    under = Ref(true)
    under_clicks = Ref(0)
    application_pressed = Ref(false)
    function draw()
        gui_frame(window) do
            application_pressed[] = pressed(window, Buttons.mouse_left)
            # Under it, drawn first: it never sees the mouse where the other is.
            under[] && button!(window, ID(2), rect, "Under") && (under_clicks[] += 1)
            button!(window, ID(1), rect, "Go"; enabled = enabled[])
        end
    end
    @test draw() === false
    x, y = 70, 35

    # It does not react to the mouse, and nor does what is under it, the
    # application included: the mouse is the interface's.
    click!(window, x, y)
    @test draw() === false && under_clicks[] == 0 && !application_pressed[]
    press!(window, x, y)
    @test draw() === false && wants_mouse(window) && over_gui(window)
    release!(window)
    @test draw() === false && under_clicks[] == 0
    # It is hovered, for a tooltip, but the pointer does not say it can be clicked.
    @test hovered(window, ID(1)) && window.cursor === Cursors.arrow
    # Pressed on it, and dragged off: no click either, and nothing held.
    press!(window, x, y)
    draw()
    feed_mouse_position!(window, 230, 190)
    @test draw() === false && !wants_mouse(window)
    release!(window)
    draw()

    # Its label is in `dim_text`: no pixel of it is as bright as with `text`.
    feed_mouse_position!(window, 230, 190)
    under[] = false
    draw()
    brightest() = maximum(pixel -> red(pixel), screenshot(window)[21:49, 21:119])
    disabled = brightest()
    enabled[] = true
    draw()
    @test disabled < brightest()
    under[] = true

    # Enabled again, it is clicked as usual.
    click!(window, x, y)
    @test draw() === true && under_clicks[] == 0

    # Tab passes it by, and the keys that click it do not.
    enabled[] = false
    draw()
    key!(window, Buttons.key_tab)
    draw()
    @test window.gui.focus == ID(2)
    key!(window, Buttons.key_tab)
    draw()
    @test window.gui.focus == ID(2)                 # the only one there is to go to
    # With the focus, disabled: it loses it, and the keys are not its.
    enabled[] = true
    draw()
    key!(window, Buttons.key_tab)
    draw()
    @test window.gui.focus == ID(1)
    enabled[] = false
    key!(window, Buttons.key_enter)
    @test draw() === false && !wants_keyboard(window)

    # A test cannot use it, as a user could not.
    use_button!(window, ID(1))
    @test_throws "not enabled" draw()
    draw()                                          # the next frame starts afresh
    # Clicked as a user would, it does nothing.
    feed_click!(window, ID(1))
    @test draw() === false
    close(window)
end

@testset "how a widget that is not enabled looks" begin
    window = headless(size = (240, 120))
    style = window.gui.style
    enabled = Ref(true)
    draw() = gui_frame(window) do
        checkbox!(window, ID(1), placed(window, 20, 20, 150, 26), "Check", true; enabled = enabled[])
        slider!(window, ID(2), placed(window, 20, 60, 100, 26), 1.0, (0, 1); enabled = enabled[])
        color_picker!(window, ID(3), placed(window, 130, 60, 100, 26), colorant"red"; enabled = enabled[])
    end
    draw()
    image = screenshot(window)
    @test close_to(image[27, 23], style.accent) && close_to(image[73, 40], style.accent)
    @test close_to(image[65, 136], RGB(1, 0, 0))
    # What is in the accent color when enabled is in `disabled` instead, and
    # a color picker's color is halfway to `widget`.
    enabled[] = false
    draw()
    image = screenshot(window)
    @test close_to(image[27, 23], style.disabled) && close_to(image[73, 40], style.disabled)
    gray = style.widget
    @test close_to(image[65, 136], RGB((1 + Float32(gray.r)) / 2, Float32(gray.g) / 2, Float32(gray.b) / 2))
    close(window)
end

@testset "widgets disabled while in use" begin
    window = headless(size = (300, 300))
    enabled = Ref(true)
    level, text, color = 5, "", RGBA{N0f8}(1, 0, 0, 1)
    results = Any[]
    function frame()
        gui_frame(window) do
            result = slider!(window, ID(1), placed(window, 20, 20, 100, 26), level, 0:10; enabled = enabled[])
            level = result[]
            field = text_field!(window, ID(2), placed(window, 20, 60, 150, 26), text; enabled = enabled[])
            text = field[]
            picker = color_picker!(window, ID(3), placed(window, 20, 100, 100, 24), color; enabled = enabled[])
            color = picker[]
            empty!(results)
            push!(results, result, field, picker)
        end
    end
    frame()

    # A slider held and dragged, then disabled: let go, keeping its value,
    # and the edit is done.
    press!(window, 70, 33)
    frame()
    feed_mouse_position!(window, 100, 33)
    frame()
    @test level == 8 && results[1].in_edit
    enabled[] = false
    feed_mouse_position!(window, 250, 280)          # off everything: no longer held, so not the interface's
    frame()
    @test level == 8 && results[1].edit_done && !results[1].in_edit && !wants_mouse(window)
    release!(window)
    frame()
    @test level == 8 && !results[1].edit_done

    # A text field being typed into, then disabled: what is typed does not
    # go in, and the edit is done. It keeps the focus, as text to select and copy.
    enabled[] = true
    frame()
    click!(window, 50, 73)
    frame()
    feed_text!(window, "!")
    frame()
    @test text == "!" && results[2].in_edit
    enabled[] = false
    feed_text!(window, "?")
    frame()
    @test text == "!" && results[2].edit_done && !results[2].in_edit && wants_keyboard(window)
    command = Sys.isapple() ? Buttons.key_left_super : Buttons.key_left_control
    feed_key!(window, Buttons.key_a; holding = command)
    feed_key!(window, Buttons.key_c; holding = command)
    feed_key!(window, Buttons.key_v; holding = command)
    feed_key!(window, Buttons.key_backspace)
    frame()
    @test text == "!" && get_clipboard(window) == "!" && !results[2].in_edit && !results[2].edit_done
    feed_key!(window, Buttons.key_escape)
    frame()

    # A color picker with its popup open, then disabled: the popup closes.
    enabled[] = true
    frame()
    click!(window, 70, 112)
    frame()
    @test window.gui.popup == ID(3)
    enabled[] = false
    frame()
    @test window.gui.popup != ID(3) && !results[3].in_edit
    click!(window, 70, 112)
    frame()
    @test window.gui.popup != ID(3)
    # Every one of them throws when a test uses it.
    use_color_picker!(window, ID(3), RGB(0, 0, 1))
    @test_throws "not enabled" frame()
    use_text_field!(window, ID(2), "new")
    @test_throws "not enabled" frame()
    frame()
    @test text == "!" && color == RGBA{N0f8}(1, 0, 0, 1)
    close(window)
end

@testset "a text area that is not enabled is text to select" begin
    window = headless(size = (320, 240))
    window.gui.double_click_time = 0
    area = TextArea(join(("line $i" for i in 1:200), "\n"))
    rect = PixelRect(20, 20, 280, 200)
    enabled = Ref(true)
    draw() = gui_frame(() -> text_area!(window, ID(1), relative_rect(window, rect), area; enabled = enabled[]),
                       window)
    draw()
    parts = FrontPane._text_area_parts(window, rect, area, false; down = true, across = false)
    inside = (parts.view.x + 20, parts.view.y + 20)
    command = Sys.isapple() ? Buttons.key_left_super : Buttons.key_left_control
    # Being edited, then disabled: the edit is done.
    click!(window, inside...)
    draw()
    feed_key!(window, Buttons.key_home)
    feed_text!(window, "typed")
    @test draw()[] && draw().in_edit
    enabled[] = false
    result = draw()
    @test result.edit_done && !result.in_edit
    # It scrolls, and takes the focus from a click, to select and copy.
    feed_mouse_position!(window, inside...)
    feed_scroll!(window, 0, -2)
    draw()
    @test top_of(area) == 6
    click!(window, inside...)
    draw()
    @test wants_keyboard(window)
    feed_key!(window, Buttons.key_a; holding = command)
    feed_key!(window, Buttons.key_c; holding = command)
    draw()
    @test startswith(get_clipboard(window), "typedline 1\nline 2")
    # But what is typed, pasted or undone does not change it, nor is it an edit.
    feed_text!(window, "more")
    feed_key!(window, Buttons.key_v; holding = command)
    feed_key!(window, Buttons.key_z; holding = command)
    result = draw()
    @test !result[] && !result.in_edit && !result.edit_done && startswith(String(copy(area.bytes)), "typedline 1\n")
    use_text_area!(window, ID(1), "new")
    @test_throws "not enabled" draw()
    close(window)
end

@testset "a file picker that is not enabled" begin
    window = headless(size = (400, 300))
    paths = String[]
    enabled = Ref(false)
    draw() = gui_frame(() -> (paths = file_picker!(window, ID(1), placed(window, 20, 20, 120, 26), "Open",
                                                    paths; enabled = enabled[])[]), window)
    draw()
    click!(window, 50, 33)
    draw()
    @test window.gui.file_picker == FrontPane.NO_ID && isempty(paths)
    use_file_picker!(window, ID(1), "/tmp/a.txt")
    @test_throws "not enabled" draw()
    # Open, then disabled: the dialog closes, and nothing is chosen.
    enabled[] = true
    draw()
    click!(window, 50, 33)
    draw()
    @test window.gui.file_picker == ID(1)
    enabled[] = false
    draw()
    @test window.gui.file_picker == FrontPane.NO_ID && isempty(paths) && !wants_keyboard(window)
    close(window)
end
