using PrecompileTools: @compile_workload

# Exercises the whole frame and event path on the software renderer, so the
# first real frame of an application does not pay for compiling it. Only what
# every application uses is here: the widgets and layout helpers are left out,
# and an application compiles the ones it calls on first use.
function _precompile_workload()
    window = open_window(; headless = true, software = true, size = (64, 48))
    try
        empty!(poll_events!(window))
        feed_mouse_position!(window, 10, 20)
        feed_scroll!(window, 0, 1)
        feed_text!(window, "a")
        feed_drop!(window, ["/a"], 1, 2)
        set_cursor!(window, Cursors.text)
        start_text_input!(window, PixelRect(1, 2, 1, 12))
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
        end_drawing!(window)
        white = RGBA{Float32}(1, 1, 1, 1)
        triangle = (Vertex(0, 0, 0, 0, white), Vertex(64, 0, 2, 0, white), Vertex(0, 48, 0, 2, white))
        for _ in 1:2
            begin_drawing!(window)
            push_clip!(window, PixelRect(8, 8, 32, 32))
            draw_tri!(window, triangle)
            draw_tri!(window, collect(triangle))
            pop_clip!(window)
            end_drawing!(window)
            begin_drawing!(window)
            commands = begin_commands!(window)
            if commands !== nothing
                begin_pass!(commands)
                draw_gui!(commands)
                end_pass!(commands)
                begin_pass!(commands)
                submit_commands!(commands)
            end
            begin_drawing!(window)
            measure_text(window.gui.font, "Hello"; size = 14)
            draw_text!(window, "Hello", 2, 2; size = 14)
            draw_rect!(window, PixelRect(1, 1, 8, 8), white)
            over_gui(window), wants_mouse(window), wants_keyboard(window), hovered(window, ID(1))
            end_drawing!(window)
        end
        feed_key!(window, Buttons.key_a; holding = Buttons.key_left_control)
        feed_key!(window, Buttons.key_tab)
        lock_mouse!(window, true)
        feed_locked_motion!(window, 2, 1)
        feed_focus!(window, false)
        feed_focus!(window, true)
        begin_drawing!(window)
        locked_motion(window)
        end_drawing!(window)
        lock_mouse!(window, false)
        screenshot(window)
        texture = GPUTexture(window, picture)
        write_texture!(texture, picture)
        target = RenderTexture(window, 8, 8)
        begin_drawing!(window)
        draw_texture!(window, texture, PixelRect(0, 0, 8, 8))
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
#     julia --trace-compile=stderr -e "using FrontPane; ...open a window..."
# What that still showed is listed here.
precompile(_stop_platform, ())
# The system's file dialog is asked of the portal by a task, which no headless
# window starts: an application that opens a file dialog in its own workload
# compiles the widget, but could not compile this.
@static if X11_OR_WAYLAND
    precompile(_portal_dialog_task, (PortalDialog, String))
end

@compile_workload begin
    try
        _precompile_workload()
    catch err
        # A machine without a working software renderer can still load the package.
        @debug "FrontPane: precompile workload skipped" exception = err
    end
end
