using PrecompileTools: @compile_workload

# Exercises the whole frame and event path on the software renderer, so the
# first real frame of an application does not pay for compiling it.
function _precompile_workload()
    window = open_window(; headless = true, size = (64, 48))
    try
        empty!(poll_events!(window))
        feed_motion!(window, 10, 20)
        feed_scroll!(window, 0, 1)
        feed_text!(window, "a")
        set_cursor!(window, Cursors.text)
        start_text_input!(window, Rect(1, 2, 1, 12))
        stop_text_input!(window)
        feed_button!(window, Buttons.mouse_left, true)
        feed_button!(window, Buttons.mouse_left, false)
        feed_visible!(window, false)
        feed_visible!(window, true)
        feed_close!(window)
        feed_time!(window, 1_000_000)
        sleep_until(window, window.time)
        wait_events!(window, window.time)
        for event in poll_events!(window)
            event.tag === EventTags.button && Buttons.mouse_left in event.buttons
        end
        empty!(window.events)
        append_texture!(window, UInt8[0xff 0x80; 0x40 0x00])
        picture = fill(RGBA{N0f8}(1, 0, 0, 1), 4, 6)
        begin_drawing!(window)
        pressed(window, Buttons.key_space), pressed(window, Buttons.mouse_left)
        scrolled(window), dragged(window)
        draw_image!(window, picture, 2, 3)
        draw_image!(window, fill(RGBA{Float32}(0, 1, 0, 0.5f0), 2, 2), 10, 10; opacity = 0.5)
        done_drawing!(window)
        white = RGBA{Float32}(1, 1, 1, 1)
        triangle = (Vertex(0, 0, 0, 0, white), Vertex(64, 0, 2, 0, white), Vertex(0, 48, 0, 2, white))
        for _ in 1:2
            begin_drawing!(window)
            push_clip!(window, Rect(8, 8, 32, 32))
            draw_tri!(window, triangle)
            draw_tri!(window, collect(triangle))
            pop_clip!(window)
            done_drawing!(window)
            commands = begin_commands!(begin_drawing!(window))
            if commands !== nothing
                begin_pass!(commands)
                draw_gui!(commands)
                end_pass!(commands)
                begin_pass!(commands)
                submit_commands!(commands)
            end
            begin_drawing!(window)
            measure_text(window, "Hello"; size = 14)
            draw_text!(window, "Hello", 2, 2; size = 14)
            done_drawing!(window)
            feed_motion!(window, 30, 30)
            feed_button!(window, Buttons.mouse_left, true)
            feed_button!(window, Buttons.mouse_left, false)
            begin_drawing!(window)
            area = Rect(0, 0, 1, 1)
            Rect(0.0, 0.0, 1.0, 1.0), ID(1)
            background!(window, area)
            offset = scroll!(window, ID(1, 1), area, 4)
            rows = split_rows(inset(area, 0.02), 6; gap = 0.01)
            pixel_rect(window, relative_rect(window, Rect(1, 2, 3, 4)))
            name, control = cut_left(rows[1], 0.3; gap = 0.02)
            label!(window, name, "Label")
            button!(window, ID(1, 2), control, "Button")
            checkbox!(window, ID(1, 3), rows[2], "Check", true)
            slider!(window, ID(1, 4), rows[3], 1, 0:3)
            slider!(window, ID(1, 5), rows[4], 0.5, (0, 1))
            choice!(window, ID(1, 6), rows[5], :a, (:a, :b))
            text_field!(window, ID(1, 7), first(cut_top(rows[6], 0.1)), "text")
            over_gui(window), wants_mouse(window), wants_keyboard(window)
            done_drawing!(window)
        end
        # The widgets of the last frame, used as tests use them.
        use_button!(window, ID(1, 2))
        use_checkbox!(window, ID(1, 3), false)
        use_slider!(window, ID(1, 4), 2)
        use_slider!(window, ID(1, 5), 0.25)
        use_choice!(window, ID(1, 6), :b)
        use_text_field!(window, ID(1, 7), "used")
        use_scroll!(window, ID(1, 1), 0.1)
        area = Rect(0, 0, 1, 1)
        rows = split_rows(inset(area, 0.02), 6; gap = 0.01)
        control = last(cut_left(rows[1], 0.3; gap = 0.02))
        begin_drawing!(window)
        offset = scroll!(window, ID(1, 1), area, 4)
        button!(window, ID(1, 2), control, "Button")
        checkbox!(window, ID(1, 3), rows[2], "Check", true)
        slider!(window, ID(1, 4), rows[3], 1, 0:3)
        slider!(window, ID(1, 5), rows[4], 0.5, (0, 1))
        choice!(window, ID(1, 6), rows[5], :a, (:a, :b))
        text_field!(window, ID(1, 7), first(cut_top(rows[6], 0.1)), "text")
        done_drawing!(window)
        feed_click!(window, ID(1, 2))
        feed_key!(window, Buttons.key_a; holding = Buttons.key_left_control)
        feed_key!(window, Buttons.key_tab)
        lock_mouse!(window, true)
        feed_mouse_moved!(window, 2, 1)
        feed_focus!(window, false)
        feed_focus!(window, true)
        begin_drawing!(window)
        mouse_moved(window)
        done_drawing!(window)
        lock_mouse!(window, false)
        for _ in 1:2                    # a color picker, then with its popup open
            begin_drawing!(window)
            color_picker!(window, ID(2, 1), Rect(0, 0, 0.5, 0.25), RGB{Float32}(1, 0, 0))
            done_drawing!(window)
            feed_click!(window, ID(2, 1))
        end
        use_color_picker!(window, ID(2, 1), RGB{Float32}(0, 0, 1))
        begin_drawing!(window)
        color_picker!(window, ID(2, 1), Rect(0, 0, 0.5, 0.25), RGB{Float32}(1, 0, 0))
        done_drawing!(window)
        screenshot(window)
        texture = GPUTexture(window, picture)
        copyto!(texture, picture)
        target = GPUTexture(window, 8, 8)
        begin_drawing!(window)
        draw_image!(window, texture, Rect(0, 0, 8, 8))
        commands = begin_commands!(window)
        if commands !== nothing
            begin_pass!(commands, target)
            end_pass!(commands)
            begin_pass!(commands)
            draw_gui!(commands)
            submit_commands!(commands)
        end
        close(texture)
        close(target)
    finally
        close(window)
    end
    return
end

# The workload opens a headless window, and yet it covers what an on-screen
# window needs: the code is type-stable, so compiling `open_window` and
# `submit_commands!` also compiles the branches a headless window does not take
# (the platform thread, the window system backend, the swapchain). Check with
#     julia --trace-compile=stderr -e "using OpenWindows; ...open a window..."
# What that still showed is listed here.
precompile(_stop_platform, ())

@compile_workload begin
    try
        _precompile_workload()
    catch err
        # A machine without a working software renderer can still load the package.
        @debug "OpenWindows: precompile workload skipped" exception = err
    end
end
