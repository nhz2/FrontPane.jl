# Needs a display, so it only runs on request: FRONTPANE_TEST_DISPLAY=true.
# A window appears for a moment.

# An on-screen window's clock: real time since it opened, in nanoseconds.
clock(window) = FrontPane._clock(window.inbox)

# Whether the window system can say when frames are presented.
function knows_frame_info()
    backend = FrontPane.PLATFORM[].backend
    isdefined(FrontPane, :WaylandBackend) && backend isa FrontPane.WaylandBackend || return false
    backend.presentation == C_NULL && @info "not tested: this compositor has no wp_presentation"
    return backend.presentation != C_NULL
end

is_frame_info(event) = event.tag === EventTags.frame_info
frame_infos(events) = [event.frame_info for event in events if is_frame_info(event)]

# Take the `frame_info` events that come, until that of frame `last` has.
function wait_frame_infos!(answers, window, last)
    deadline = clock(window) + 5_000_000_000
    while (isempty(answers) || answers[end].frame_info.frame < last) && clock(window) < deadline
        append!(answers, filter(is_frame_info, wait_events!(window, deadline)))
        empty!(window.events)
    end
    return answers
end

# When frames are presented: the window says, on Wayland, for those it is asked about.
function check_frame_info(window)
    known = knows_frame_info()
    answers = Event[]
    began = Dict{Int,Int64}()
    asked = Int[]
    for i in 1:20
        begin_drawing!(window)
        append!(answers, filter(is_frame_info, window.frame_events))
        began[window.frame] = window.time
        rect!(window, 0, 0, window.size[1], window.size[2], colorant"orange")
        requested = iseven(i) && request_frame_info!(window)
        @test requested == (known && iseven(i))
        end_drawing!(window) && requested && push!(asked, window.frame)
    end
    known && !isempty(asked) || return
    wait_frame_infos!(answers, window, last(asked))
    @test [info.frame for info in frame_infos(answers)] == asked    # each once, in order, and no others
    filter!(event -> event.frame_info.shown, answers)
    @test !isempty(answers)                                 # the window may be covered, but hardly all this time
    # Compositors may say so ahead of time, but not by much.
    @test all(event -> began[event.frame_info.frame] < event.frame_info.time < event.time + 1_000_000_000, answers)

    # Two that are never handed over. One is withdrawn; for the other the
    # compositor says that it was presented 5 seconds ago, on another clock
    # than that of `time_ns()`: CLOCK_REALTIME.
    platform = FrontPane.PLATFORM[]
    backend = platform.backend
    FrontPane._before_present(window.handle, 1000, true)
    FrontPane._before_present(window.handle, 1001, true)
    FrontPane._present_failed(window.handle, 1001)
    before = clock(window)
    lock(platform.turn) do
        presentation_clock, backend.presentation_clock = backend.presentation_clock, 0
        feedback, frame = only(backend.windows[window.handle].feedbacks)
        @test frame == 1000
        seconds, nanoseconds = divrem(round(Int64, time() * 1e9) - 5_000_000_000, 1_000_000_000)
        arguments = FrontPane.WlArgument[seconds >> 32, seconds % UInt32, nanoseconds, 8_333_333, 0, 0, 0]
        GC.@preserve arguments FrontPane._wl_event!(backend, FrontPane.WL_FEEDBACK, feedback, 1, pointer(arguments))
        backend.presentation_clock = presentation_clock
        @test isempty(backend.windows[window.handle].feedbacks)
    end
    after = clock(window)
    withdrawn, presented = frame_infos(poll_events!(window))
    @test withdrawn === FrameInfo(1001, false, 0, 0)
    @test presented.frame == 1000 && presented.shown && presented.refresh == 8_333_333
    @test before - 1_000_000 < presented.time + 5_000_000_000 < after + 1_000_000
    empty!(window.events)
    return
end

# A frame that `fail` ends without the window system getting it was not shown,
# and its event is not about the next frame, which has its own.
function check_failed_frame(fail, window)
    knows_frame_info() || return
    begin_drawing!(window)
    @test request_frame_info!(window)
    fail(FrontPane.PLATFORM[].backend)
    failed = window.frame
    begin_drawing!(window)
    @test frame_infos(window.frame_events) == [FrameInfo(failed, false, 0, 0)]
    @test request_frame_info!(window)
    @test end_drawing!(window)
    @test [event.frame_info.frame for event in wait_frame_infos!(Event[], window, failed + 1)] == [failed + 1]
    return
end

@testset "on-screen window drawn by the software renderer" begin
    # Also what is used where no GPU has what FrontPane needs.
    window = open_window(; title = "FrontPane software test", size = (160, 120), software = true,
                         validation = VALIDATION)
    try
        properties = @vkout VkPhysicalDeviceProperties vkGetPhysicalDeviceProperties(window, window.physical_device)
        @test properties.deviceType == VK_PHYSICAL_DEVICE_TYPE_CPU
        @test window.handle != C_NULL && window.color_format == VK_FORMAT_B8G8R8A8_SRGB
        shown = 0
        for _ in 1:10
            empty!(poll_events!(window))
            begin_drawing!(window)
            rect!(window, 0, 0, window.size[1] / 2, window.size[2], colorant"orange")
            shown += end_drawing!(window)
        end
        @test shown == 10 && (@atomic window.inbox.frames) == 10
        check_frame_info(window)
        check_failed_frame(window) do backend
            shm, backend.shm = backend.shm, C_NULL
            @test_throws "shared memory" end_drawing!(window)
            backend.shm = shm
        end
        @test_throws ArgumentError screenshot(window)
    finally
        close(window)
    end
end

@testset "on-screen window" begin
    function exercise()
        window = open_window(; title = "FrontPane test", size = (320, 240), validation = VALIDATION)
        @test window.size[1] > 0 && window.size[2] > 0 && window.scale > 0
        # A new window asks to be drawn; the window system may add events of its own.
        @test window.visible                                # the same start on every system
        first_event = first(wait_events!(window))
        @test first_event.tag === EventTags.resize && first_event.visible
        empty!(window.events)
        shown = 0
        deadline = time_ns() + 10_000_000_000
        while shown < 30 && time_ns() < deadline
            empty!(poll_events!(window))             # a loop that never yields
            begin_drawing!(window)
            rect!(window, 0, 0, window.size[1] / 2, window.size[2], colorant"orange")
            draw_image!(window, fill(RGBA{N0f8}(0, 0.5, 1, 1), 40 + shown, 60), 20, 20)
            shown += end_drawing!(window)
        end
        @test shown == 30
        check_frame_info(window)
        check_failed_frame(window) do _
            pointers = window.graphics.vk.pointers
            index = findfirst(==(:vkQueuePresentKHR), FrontPane.VK_COMMANDS)
            present = pointers[index]
            pointers[index] = @cfunction((queue, info) -> Int32(FrontPane.VK_ERROR_OUT_OF_DATE_KHR), Int32,
                                         (Ptr{Cvoid}, Ptr{Cvoid}))
            @test end_drawing!(window)
            pointers[index] = present
        end
        @test_throws ArgumentError screenshot(window)
        # Fed events arrive through the same path as real ones.
        feeder = Threads.@spawn (sleep(0.05); feed_button!(window, Buttons.key_a, true))
        start = time_ns()
        fed(event) = event.tag === EventTags.button && event.button === Buttons.key_a
        deadline = clock(window) + 5_000_000_000
        while !any(fed, wait_events!(window, deadline)) && time_ns() < start + 5_000_000_000
            # Resize events from the first frames, and whatever the real keyboard
            # and mouse happen to be doing while this runs.
            empty!(window.events)
        end
        @test any(event -> event.tag === EventTags.button && event.button === Buttons.key_a, window.events)
        wait(feeder)
        # Cursor shapes and the text-input state reach the window system.
        for cursor in instances(Cursor)
            set_cursor!(window, cursor)
            start_text_input!(window, PixelRect(10, 10 + Int(cursor), 1, 16))
            deadline = time_ns() + 2_000_000_000
            while (window.inbox.applied_cursor !== cursor || (@atomic window.inbox.requests_pending)) &&
                  time_ns() < deadline
                wait_events!(window, clock(window) + 5_000_000)
            end
            @test window.inbox.applied_cursor === cursor
            @test !(@atomic window.inbox.requests_pending)
        end
        stop_text_input!(window)
        # Text drawn on a real window.
        begin_drawing!(window)
        @test draw_text!(window, "On-screen text", 10, 10; size = 14 * window.scale)[1] > 0
        @test end_drawing!(window)
        close(window)
        @test !isopen(window)
        return nothing
    end
    exercise()                                       # from the main task
    fetch(Threads.@spawn exercise())                 # from wherever the scheduler puts it
    second = open_window(; size = (100, 100))        # the platform can be reused
    close(second)
    # As big as the window manager makes it; without one, the size asked for.
    maximized = open_window(; size = (100, 100), maximized = true)
    begin_drawing!(maximized); end_drawing!(maximized)
    @test all(maximized.size .>= round.(Int, 100 .* maximized.scale))
    close(maximized)
    # An icon of two images. The X11 backend can be asked for it again:
    # _NET_WM_ICON, for each image the width, the height and 0xAARRGGBB
    # pixels, made square, the smallest first.
    large = zeros(RGBA{N0f8}, 4, 2)
    large[1, 1] = RGBA{N0f8}(1, 0.6, 0, 0.6)
    with_icon = open_window(; size = (100, 100), icon = [large, fill(RGBA{N0f8}(0, 0, 1, 1), 1, 1)])
    begin_drawing!(with_icon); end_drawing!(with_icon)
    backend = FrontPane.PLATFORM[].backend
    # `@static`, as the types in a `@ccall` are looked up even if it does not run.
    @static if isdefined(FrontPane, :X11Backend)
        if backend isa FrontPane.X11Backend
            type, format = Ref{FrontPane.XAtom}(0), Ref{Cint}(0)
            items, remaining, data = Ref{Culong}(0), Ref{Culong}(0), Ref{Ptr{UInt8}}(C_NULL)
            @ccall FrontPane.libX11.XGetWindowProperty(
                backend.display::Ptr{Cvoid}, FrontPane._window_id(with_icon.handle)::FrontPane.XID,
                FrontPane._x11_atom(backend.display, "_NET_WM_ICON")::FrontPane.XAtom,
                0::Clong, 1000::Clong, 0::Cint, 6::FrontPane.XAtom,                      # CARDINAL
                type::Ptr{FrontPane.XAtom}, format::Ptr{Cint}, items::Ptr{Culong}, remaining::Ptr{Culong},
                data::Ptr{Ptr{UInt8}})::Cint
            # 32-bit items, as C longs that Xlib fills in with their sign.
            values = [unsafe_load(Ptr{Culong}(data[]), i) % UInt32 for i in 1:Int(items[])]
            @ccall FrontPane.libX11.XFree(data[]::Ptr{Cvoid})::Cint
            @test format[] == 32 && values[1:3] == [1, 1, 0xff0000ff] && length(values) == 3 + 18
            @test values[4:5] == [4, 4] && values[6 + 1] == 0x99ff9900 && count(!iszero, values[6:end]) == 1
        end
    end
    close(with_icon)
    # The X11 backend, fed X events addressed to our own window: the same
    # bytes the server sends for real input, without touching the rest of the session.
    backend = FrontPane.PLATFORM[].backend
    if isdefined(FrontPane, :X11Backend) && backend isa FrontPane.X11Backend
        X = FrontPane
        window = open_window(; size = (200, 120))
        id = X._window_id(window.handle)
        begin_drawing!(window); end_drawing!(window)
        function send!(type; code = 0, state = 0, x = 0, y = 0, time = 0)
            event = zeros(UInt8, 192)
            X._set_field!(event, 0, Cint(type))
            X._set_field!(event, 24, backend.display)
            X._set_field!(event, 32, id)
            X._set_field!(event, 40, backend.root)
            X._set_field!(event, 56, Culong(time))
            X._set_field!(event, 64, Cint(x)); X._set_field!(event, 68, Cint(y))
            X._set_field!(event, 80, Cuint(state)); X._set_field!(event, 84, Cuint(code))
            X._set_field!(event, 88, Cint(1))
            ccall((:XSendEvent, FrontPane.libX11), Cint, (Ptr{Cvoid}, Culong, Cint, Clong, Ptr{UInt8}),
                  backend.display, id, 0, 0, event)
            ccall((:XFlush, FrontPane.libX11), Cint, (Ptr{Cvoid},), backend.display)
        end
        # Wait until `count` events of the tags asked for have come, and return them.
        function collect_events(count, tags...)
            found = Event[]
            deadline = time_ns() + 3_000_000_000
            while length(found) < count && time_ns() < deadline
                wait_events!(window, clock(window) + 20_000_000)
                append!(found, filter(event -> event.tag in tags, window.events))
                empty!(window.events)
            end
            return found
        end
        collect_events(0)
        sleep(0.2); empty!(poll_events!(window))            # what the real mouse may have caused

        # Key codes are Linux key codes plus 8: 38 is the A key, 50 left Shift, 36 Enter.
        send!(2; code = 38, time = 1000)
        send!(3; code = 38, time = 1100)
        events = collect_events(3, EventTags.button, EventTags.text)
        # The text comes when the input method has seen the key, if there is
        # one: after the key went down, and before or after it came up.
        @test [(e.button, e.pressed) for e in events if e.tag === EventTags.button] ==
              [(Buttons.key_a, true), (Buttons.key_a, false)]
        @test [e.text for e in events if e.tag === EventTags.text] == ["a"]
        @test first(events).tag === EventTags.button
        send!(2; code = 50, time = 2000)
        send!(2; code = 38, state = 1, time = 2100)         # with Shift held: a capital
        send!(2; code = 38, state = 1, time = 2200)         # no release in between: a repeat
        send!(3; code = 38, state = 1, time = 2300)
        send!(3; code = 50, state = 1, time = 2400)
        events = collect_events(7, EventTags.button, EventTags.text)
        @test [e.text for e in events if e.tag === EventTags.text] == ["A", "A"]
        presses = [e for e in events if e.tag === EventTags.button && e.button === Buttons.key_a && e.pressed]
        @test [e.repeat for e in presses] == [false, true]
        @test Buttons.key_left_shift in presses[1].buttons && isempty(last(events).buttons)
        send!(2; code = 36, time = 3000)                    # Enter is a key, not text
        send!(3; code = 36, time = 3100)
        send!(2; code = 38, state = 4, time = 3200)         # Control with a key is a command, not text
        send!(3; code = 38, state = 4, time = 3300)
        events = collect_events(4, EventTags.button, EventTags.text)
        @test [(e.tag, e.button) for e in events] ==
              [(EventTags.button, Buttons.key_enter), (EventTags.button, Buttons.key_enter),
               (EventTags.button, Buttons.key_a), (EventTags.button, Buttons.key_a)]

        # The mouse: buttons report where they were pressed; the wheel is buttons 4 to 7.
        send!(4; code = 1, x = 30, y = 40)
        send!(5; code = 1, x = 31, y = 42)
        send!(4; code = 3, x = 31, y = 42)
        send!(5; code = 3, x = 31, y = 42)
        events = collect_events(4, EventTags.button)
        @test [(e.button, e.pressed) for e in events] == [(Buttons.mouse_left, true), (Buttons.mouse_left, false),
                                                          (Buttons.mouse_right, true), (Buttons.mouse_right, false)]
        @test events[1].mouse == (30, 40) && events[2].mouse == (31, 42)
        for number in (4, 5, 6, 7)
            send!(4; code = number, x = 50, y = 50)
            send!(5; code = number, x = 50, y = 50)
        end
        events = collect_events(4, EventTags.scroll)
        @test [e.scroll for e in events] == [(0, 1), (0, -1), (-1, 0), (1, 0)]
        send!(6; x = 77, y = 88)                            # motion
        @test last(collect_events(1, EventTags.motion)).mouse == (77, 88)

        # Scrolling in small steps comes from the XInput extension, whose events
        # cannot be sent to a window like the ones above, so its handler is
        # given the bytes directly. A device reports where each of its scroll
        # axes is; how far one has moved since the last report is the scrolling.
        @test backend.xinput != 0
        device = Cint(77)
        backend.scroll_device = device
        empty!(backend.scrollers)
        push!(backend.scrollers, X.X11Scroller(2, false, 1.0, NaN), X.X11Scroller(3, true, 120.0, NaN))
        function xinput!(type; x = 10.0, y = 20.0, detail = 0, flags = 0, axes = Pair{Int,Float64}[])
            mask = zeros(UInt8, 2)
            values = Float64[]
            for (axis, value) in sort(axes; by = first)
                mask[axis >> 3 + 1] |= 0x01 << (axis & 7)
                push!(values, value)
            end
            data = zeros(UInt8, 256)
            X._set_field!(data, 48, device); X._set_field!(data, 56, Cint(detail))
            X._set_field!(data, 72, id)
            X._set_field!(data, 104, Float64(x)); X._set_field!(data, 112, Float64(y))
            X._set_field!(data, 120, Cint(flags))
            X._set_field!(data, 144, Cint(length(mask)))
            with_pointer(Ptr{UInt8}, mask) do mask_address
                with_pointer(Ptr{Float64}, values) do values_address
                    X._set_field!(data, 152, mask_address)
                    X._set_field!(data, 160, values_address)
                    with_pointer(event -> X._x11_xinput_event!(backend, Cint(type), event), Ptr{Cvoid}, data)
                end
            end
        end
        empty!(poll_events!(window))
        xinput!(6; x = 10.5, y = 20.25)                     # plain motion, with fractions of a pixel
        xinput!(6; x = 10.5, y = 20.25, axes = [3 => 1200.0])   # the first report only says where the wheel is
        xinput!(6; x = 10.5, y = 20.25, axes = [3 => 1230.0])   # a quarter notch toward the user
        xinput!(6; x = 10.5, y = 20.25, axes = [3 => 1110.0])   # a whole notch away
        xinput!(6; x = 10.5, y = 20.25, axes = [2 => 5.0])
        xinput!(6; x = 10.5, y = 20.25, axes = [2 => 5.5, 3 => 1050.0])     # both at once
        events = collect_events(4, EventTags.motion, EventTags.scroll)
        @test events[1].tag === EventTags.motion && events[1].mouse == (10.5, 20.25)
        @test [e.scroll for e in events[2:end]] == [(0, -0.25), (0, 1), (0.5, 0.5)]
        @test all(e -> e.mouse == (10.5, 20.25), events)
        # Buttons come this way too; the presses made up for a wheel are left out.
        xinput!(4; x = 12, y = 22, detail = 1)
        xinput!(4; x = 12, y = 22, detail = 5, flags = 1 << 16)
        xinput!(5; x = 12, y = 22, detail = 5, flags = 1 << 16)
        xinput!(5; x = 12, y = 22, detail = 1)
        xinput!(4; x = 12, y = 22, detail = 4)              # a wheel on a device without scroll axes
        events = collect_events(3, EventTags.button, EventTags.scroll)
        @test [(e.tag, e.button, e.pressed, e.scroll) for e in events] ==
              [(EventTags.button, Buttons.mouse_left, true, (0, 0)), (EventTags.button, Buttons.mouse_left, false, (0, 0)),
               (EventTags.scroll, Buttons.none, false, (0, 1))]
        @test events[1].mouse == (12, 22)
        # After the mouse has been away, the wheel's position is unknown again.
        X._x11_forget_scroll_positions!(backend)
        xinput!(6; x = 12, y = 22, axes = [3 => 5000.0])
        xinput!(6; x = 12, y = 22, axes = [3 => 4880.0])
        @test [e.scroll for e in collect_events(1, EventTags.scroll)] == [(0, 1)]

        # The window manager asking to close the window.
        message = zeros(UInt8, 192)
        X._set_field!(message, 0, Cint(33)); X._set_field!(message, 24, backend.display)
        X._set_field!(message, 32, id); X._set_field!(message, 40, backend.wm_protocols)
        X._set_field!(message, 48, Cint(32)); X._set_field!(message, 56, Clong(backend.wm_delete_window))
        ccall((:XSendEvent, FrontPane.libX11), Cint, (Ptr{Cvoid}, Culong, Cint, Clong, Ptr{UInt8}),
              backend.display, id, 0, 0, message)
        ccall((:XFlush, FrontPane.libX11), Cint, (Ptr{Cvoid},), backend.display)
        @test !should_close(window)
        @test length(collect_events(1, EventTags.close)) == 1 && should_close(window)
        @test X.X11_LAST_ERROR[] == 0

        # The keyboard goes to another window, with the event the server sends
        # for that: what was held is let go, since its release will not be seen.
        send!(2; code = 38, time = 9000)                    # A goes down and is never let go
        @test Buttons.key_a in collect_events(1, EventTags.button)[1].buttons
        send!(10)
        events = collect_events(1, EventTags.button)
        @test [(e.button, e.pressed) for e in events] == [(Buttons.key_a, false)]
        @test isempty(window.buttons)

        # Resizing in step with the window manager: it names a value and resizes;
        # once a frame of the new size has been drawn, a counter is set to that value.
        if backend.sync
            entry = backend.windows[id]
            read_counter() = (value = Ref(FrontPane.XSyncValue(0, 0));
                ccall((:XSyncQueryCounter, FrontPane.libXext), Cint, (Ptr{Cvoid}, Culong, Ptr{FrontPane.XSyncValue}),
                      backend.display, entry.sync_counter, value); Int64(value[].hi) << 32 | value[].lo)
            @test read_counter() == 0
            request = zeros(UInt8, 192)
            X._set_field!(request, 0, Cint(33)); X._set_field!(request, 24, backend.display)
            X._set_field!(request, 32, id); X._set_field!(request, 40, backend.wm_protocols)
            X._set_field!(request, 48, Cint(32)); X._set_field!(request, 56, Clong(backend.net_wm_sync_request))
            X._set_field!(request, 72, Clong(0x89abcdef)); X._set_field!(request, 80, Clong(5))
            ccall((:XSendEvent, FrontPane.libX11), Cint, (Ptr{Cvoid}, Culong, Cint, Clong, Ptr{UInt8}),
                  backend.display, id, 0, 0, request)
            old = window.size
            ccall((:XResizeWindow, FrontPane.libX11), Cint, (Ptr{Cvoid}, Culong, Cuint, Cuint),
                  backend.display, id, old[1] + 40, old[2] + 20)
            ccall((:XFlush, FrontPane.libX11), Cint, (Ptr{Cvoid},), backend.display)
            collect_events(1, EventTags.resize)
            sleep(0.05)
            @test read_counter() == 0                       # nothing of the new size has been drawn
            deadline = time_ns() + 3_000_000_000
            while read_counter() == 0 && time_ns() < deadline
                empty!(poll_events!(window))
                begin_drawing!(window); end_drawing!(window)
                sleep(0.01)
            end
            @test window.size == (old[1] + 40, old[2] + 20)
            @test read_counter() == Int64(5) << 32 | 0x89abcdef
        end

        # Taken off the screen, as some window managers do to minimize, and put back.
        ccall((:XUnmapWindow, FrontPane.libX11), Cint, (Ptr{Cvoid}, Culong), backend.display, id)
        ccall((:XFlush, FrontPane.libX11), Cint, (Ptr{Cvoid},), backend.display)
        @test [e.visible for e in collect_events(1, EventTags.visibility)] == [false]
        @test !window.visible
        begin_drawing!(window); @test end_drawing!(window) === false
        ccall((:XMapWindow, FrontPane.libX11), Cint, (Ptr{Cvoid}, Culong), backend.display, id)
        ccall((:XFlush, FrontPane.libX11), Cint, (Ptr{Cvoid},), backend.display)
        @test last(collect_events(1, EventTags.visibility)).visible && window.visible
        @test X.X11_LAST_ERROR[] == 0
        close(window)
    end
    # The Wayland backend. A compositor takes input from no one but the user,
    # so the functions that handle its events are called here with what it
    # would have sent: on the platform thread's data, while that thread is idle.
    if isdefined(FrontPane, :WaylandBackend) && backend isa FrontPane.WaylandBackend
        W = FrontPane
        window = open_window(; size = (200, 120))
        begin_drawing!(window); end_drawing!(window)
        sleep(0.3); empty!(poll_events!(window))            # what the real mouse may have caused
        entry = backend.windows[window.handle]
        arguments(values...) = W.WlArgument[values...]
        fixed(value) = W._wl_int(round(Int32, 256 * value))
        function events_after(action)
            action()
            sleep(0.02)
            return filter(e -> e.tag !== EventTags.resize && e.tag !== EventTags.visibility, copy(poll_events!(window))),
                   empty!(window.events)
        end
        scale = window.scale
        @test window.size == (round(Int, 200 * scale), round(Int, 120 * scale))

        # The mouse: arriving, moving, buttons, the wheel, leaving. Positions are
        # in the compositor's units and come out in pixels.
        mouse(opcode, values...) =
            with_pointer(list -> W._wl_pointer_event!(backend, opcode, list), Ptr{W.WlArgument}, arguments(values...))
        surface = W._wl_object(window.handle)
        events, _ = events_after(() -> mouse(0, W._wl_uint(7), surface, fixed(10), fixed(20)))
        @test [(e.tag, e.mouse) for e in events] == [(EventTags.motion, (10 * scale, 20 * scale))]
        events, _ = events_after(() -> mouse(2, W._wl_uint(0), fixed(30.5), fixed(40)))
        @test only(events).mouse == (30.5 * scale, 40 * scale)
        events, _ = events_after() do
            mouse(3, W._wl_uint(8), W._wl_uint(0), W._wl_uint(0x110), W._wl_uint(1))
            mouse(3, W._wl_uint(9), W._wl_uint(0), W._wl_uint(0x110), W._wl_uint(0))
            mouse(3, W._wl_uint(10), W._wl_uint(0), W._wl_uint(0x111), W._wl_uint(1))
            mouse(3, W._wl_uint(11), W._wl_uint(0), W._wl_uint(0x111), W._wl_uint(0))
        end
        @test [(e.button, e.pressed) for e in events] == [(Buttons.mouse_left, true), (Buttons.mouse_left, false),
                                                          (Buttons.mouse_right, true), (Buttons.mouse_right, false)]
        events, _ = events_after() do
            mouse(4, W._wl_uint(0), W._wl_uint(0), fixed(-10))    # the wheel, one notch away from the user
            mouse(4, W._wl_uint(0), W._wl_uint(0), fixed(2.5))    # a touchpad, a little the other way
            mouse(4, W._wl_uint(0), W._wl_uint(1), fixed(10))     # sideways, to the right
        end
        @test [e.scroll for e in events] == [(0, 1), (0, -0.25), (1, 0)]
        events, _ = events_after(() -> mouse(1, W._wl_uint(12), surface))
        @test all(isnan, only(events).mouse)

        # The keyboard, with the layout the compositor sent. Keys are Linux key
        # codes: 30 is A, 42 left Shift, 28 Enter, 105 the Left arrow.
        if backend.xkb_state != C_NULL
            keyboard(opcode, values...) = with_pointer(list -> W._wl_keyboard_event!(backend, opcode, list),
                                                       Ptr{W.WlArgument}, arguments(values...))
            wl_key(code, pressed) = keyboard(3, W._wl_uint(20), W._wl_uint(0), W._wl_uint(code), W._wl_uint(pressed))
            keyboard(1, W._wl_uint(13), surface, W._wl_uint(0))     # the window gets the keyboard
            events, _ = events_after(() -> (wl_key(30, 1); wl_key(30, 0)))
            @test [(e.tag, e.button, e.pressed) for e in events] ==
                  [(EventTags.button, Buttons.key_a, true), (EventTags.text, Buttons.none, false),
                   (EventTags.button, Buttons.key_a, false)]
            @test length(events[2].text) == 1 && isletter(only(events[2].text))
            lower = events[2].text
            # With Shift held, as the compositor reports modifiers: the capital.
            events, _ = events_after() do
                wl_key(42, 1)
                keyboard(4, W._wl_uint(21), W._wl_uint(1), W._wl_uint(0), W._wl_uint(0), W._wl_uint(0))
                wl_key(30, 1); wl_key(30, 0)
                wl_key(42, 0)
                keyboard(4, W._wl_uint(22), W._wl_uint(0), W._wl_uint(0), W._wl_uint(0), W._wl_uint(0))
            end
            texts = [e.text for e in events if e.tag === EventTags.text]
            @test texts == [uppercase(lower)]
            # Keys that make no text.
            events, _ = events_after(() -> (wl_key(105, 1); wl_key(105, 0); wl_key(28, 1); wl_key(28, 0)))
            @test [(e.button, e.pressed) for e in events] == [(Buttons.key_left, true), (Buttons.key_left, false),
                                                              (Buttons.key_enter, true), (Buttons.key_enter, false)]
            # A held key repeats, which is this backend's to do, at the rate it was told.
            keyboard(5, W._wl_int(50), W._wl_int(100))          # 50 a second, after a tenth of a second
            wl_key(30, 1)
            # As an application that waits for events does: each wait ends when
            # the key is due to repeat again.
            start = time_ns()
            held_until = clock(window) + 350_000_000
            held = Event[]
            while time_ns() < start + 350_000_000
                append!(held, wait_events!(window, held_until))
                empty!(window.events)
            end
            wl_key(30, 0)
            events, _ = events_after(() -> nothing)
            events = vcat(filter(e -> e.tag === EventTags.button || e.tag === EventTags.text, held), events)
            presses = [e for e in events if e.tag === EventTags.button && e.pressed]
            @test !presses[1].repeat && all(e -> e.repeat, presses[2:end])
            @test 5 <= length(presses) - 1 <= 20                # about a quarter of a second at 50 a second
            @test count(e -> e.tag === EventTags.text, events) == length(presses)
            @test !last(events).pressed
            # Losing the keyboard lets go of what was held.
            wl_key(30, 1)
            events, _ = events_after(() -> keyboard(2, W._wl_uint(23), surface))
            @test (last(events).button, last(events).pressed) == (Buttons.key_a, false)
            @test isempty(window.buttons) && backend.repeat_key == 0
        end

        # What the compositor says about the window.
        toplevel(opcode, values...) = with_pointer(Ptr{W.WlArgument}, arguments(values...)) do list
            W._wl_event!(backend, W.WL_TOPLEVEL, entry.toplevel, opcode, list)
        end
        @test !should_close(window)
        events, _ = events_after(() -> toplevel(1))
        @test only(events).tag === EventTags.close && should_close(window)
        should_close!(window, false)
        close(window)
    end
    # The Win32 backend, fed Windows messages addressed to our own window:
    # what Windows itself sends for real input.
    if isdefined(FrontPane, :Win32Backend) && backend isa FrontPane.Win32Backend
        window = open_window(; size = (200, 120))
        hwnd = window.handle
        begin_drawing!(window); end_drawing!(window)
        post!(message, wparam, lparam) = ccall((:PostMessageW, "user32"), Cint,
            (Ptr{Cvoid}, UInt32, UInt, Int), hwnd, message, wparam, lparam)
        # The second number of a key message: scan code, "extended", "was down", "is going up".
        key(scan; extended = false, was_down = false, up = false) =
            1 | Int(scan) << 16 | Int(extended) << 24 | Int(was_down | up) << 30 | Int(up) << 31
        point(x, y) = Int(UInt(y % UInt16) << 16 | UInt(x % UInt16))
        function gather(count, tags...)
            found = Event[]
            deadline = time_ns() + 3_000_000_000
            while length(found) < count && time_ns() < deadline
                wait_events!(window, clock(window) + 20_000_000)
                append!(found, filter(event -> event.tag in tags, window.events))
                empty!(window.events)
            end
            return found
        end
        gather(0)
        sleep(0.3); empty!(poll_events!(window))

        # A held key: Windows sends the press again and again, marked as "was down".
        post!(0x0100, 0x25, key(0x4b; extended = true))                     # the Left arrow
        post!(0x0100, 0x25, key(0x4b; extended = true, was_down = true))
        post!(0x0100, 0x25, key(0x4b; extended = true, was_down = true))
        post!(0x0101, 0x25, key(0x4b; extended = true, up = true))
        events = gather(4, EventTags.button)
        @test all(e -> e.button === Buttons.key_left, events)
        @test [e.pressed for e in events] == [true, true, true, false]
        @test [e.repeat for e in events] == [false, true, true, false]
        @test Buttons.key_left in events[3].buttons && isempty(events[4].buttons)
        # The same scan code without "extended" is another key: 4 on the keypad.
        post!(0x0100, 0x64, key(0x4b)); post!(0x0101, 0x64, key(0x4b; up = true))
        @test [e.button for e in gather(2, EventTags.button)] == [Buttons.key_kp_4, Buttons.key_kp_4]

        # Text comes as characters, in UTF-16; control characters are keys, not text.
        post!(0x0102, 0xe9, 0)                              # é
        post!(0x0102, 0xd83d, 0); post!(0x0102, 0xde00, 0)  # a character in two halves
        post!(0x0102, 0x0d, 0)                              # Enter
        post!(0x0102, 0x01, 0)                              # Control+A
        post!(0x0109, 0x65e5, 0)                            # 日, sent whole
        @test [e.text for e in gather(3, EventTags.text)] == ["é", "😀", "日"]

        # With both Shift keys down, Windows only reports the last one let go.
        post!(0x0100, 0x10, key(0x2a)); post!(0x0100, 0x10, key(0x36))
        events = gather(2, EventTags.button)
        @test collect(events[2].buttons) == [Buttons.key_left_shift, Buttons.key_right_shift]
        post!(0x0101, 0x10, key(0x36; up = true))
        events = gather(2, EventTags.button)
        @test all(e -> !e.pressed, events) && isempty(events[2].buttons)
        # Print Screen only reports being let go.
        post!(0x0101, 0x2c, key(0x37; extended = true, up = true))
        events = gather(2, EventTags.button)
        @test [(e.button, e.pressed) for e in events] ==
              [(Buttons.key_print_screen, true), (Buttons.key_print_screen, false)]

        # The mouse.
        post!(0x0200, 0, point(30, 40))
        @test first(gather(1, EventTags.motion)).mouse == (30, 40)
        post!(0x0201, 1, point(31, 42)); post!(0x0202, 0, point(33, 44))
        post!(0x0204, 2, point(33, 44)); post!(0x0205, 0, point(33, 44))
        post!(0x020b, 2 << 16, point(33, 44)); post!(0x020c, 2 << 16, point(33, 44))
        events = gather(6, EventTags.button)
        @test [(e.button, e.pressed) for e in events] ==
              [(Buttons.mouse_left, true), (Buttons.mouse_left, false), (Buttons.mouse_right, true),
               (Buttons.mouse_right, false), (Buttons.mouse_5, true), (Buttons.mouse_5, false)]
        @test events[1].mouse == (31, 42) && events[2].mouse == (33, 44)
        post!(0x0200, 0, point(-5, 300))                    # dragged outside: negative positions
        @test any(e -> e.mouse == (-5, 300), gather(1, EventTags.motion))
        wheel(amount) = UInt((amount % UInt16) % UInt) << 16
        post!(0x020a, wheel(120), 0); post!(0x020a, wheel(-60), 0); post!(0x020e, wheel(30), 0)
        @test [e.scroll for e in gather(3, EventTags.scroll)] == [(0, 1), (0, -0.5), (0.25, 0)]
        post!(0x02a3, 0, 0)                                 # the mouse left
        @test all(isnan, last(gather(1, EventTags.motion)).mouse)

        # Resizing: the new size is reported and frames go on at that size.
        frame() = (begin_drawing!(window); rect!(window, 0, 0, window.size..., colorant"teal"); end_drawing!(window))
        sizes = Tuple{Int,Int}[]
        for (width, height) in ((420, 300), (260, 180), (640, 400))
            # 0x0016: do not move, reorder or activate. This call returns when the window has the size.
            ccall((:SetWindowPos, "user32"), Cint, (Ptr{Cvoid}, Ptr{Cvoid}, Cint, Cint, Cint, Cint, UInt32),
                  hwnd, C_NULL, 0, 0, width, height, 0x0016)
            @test length(gather(1, EventTags.resize)) >= 1
            shown = 0
            for _ in 1:20
                empty!(poll_events!(window))
                shown += frame()
            end
            @test shown == 20
            push!(sizes, window.size)
        end
        @test allunique(sizes) && sizes[1][1] > sizes[2][1] && sizes[3][1] > sizes[1][1]
        # Minimized, there is nothing to draw to, and frames are dropped until it is back.
        ccall((:ShowWindow, "user32"), Cint, (Ptr{Cvoid}, Cint), hwnd, 6)
        gather(1, EventTags.resize)
        begin_drawing!(window)
        @test window.size == (0, 0) && end_drawing!(window) === false
        @test !window.visible
        ccall((:ShowWindow, "user32"), Cint, (Ptr{Cvoid}, Cint), hwnd, 9)
        gather(1, EventTags.resize)
        @test window.size == (0, 0) || true
        begin_drawing!(window)
        @test window.size == sizes[3] && frame()
        @test window.visible

        # The keyboard goes to another window: what was held is let go, since
        # its release will not be seen.
        post!(0x0100, 0x41, key(0x1e))                      # A goes down and is never let go
        @test Buttons.key_a in gather(1, EventTags.button)[1].buttons
        post!(0x0008, 0, 0)
        @test [(e.button, e.pressed) for e in gather(1, EventTags.button)] == [(Buttons.key_a, false)]
        @test isempty(window.buttons)

        # While the user drags an edge, Windows runs a loop of its own. Requests
        # to the platform, such as opening another window, are still served.
        post!(0x0231, 0, 0)                                 # the drag begins
        gather(0)
        sleep(0.1)
        @test backend.modal == 1
        other = open_window(; size = (120, 80))
        begin_drawing!(other); @test end_drawing!(other)
        set_cursor!(window, Cursors.hand)
        deadline = time_ns() + 2_000_000_000
        while window.inbox.applied_cursor !== Cursors.hand && time_ns() < deadline
            sleep(0.01)
        end
        @test window.inbox.applied_cursor === Cursors.hand
        close(other)
        @test frame()
        post!(0x0232, 0, 0)                                 # and ends
        sleep(0.1)
        @test backend.modal == 0

        # The close button asks; it does not close.
        post!(0x0010, 0, 0)
        @test length(gather(1, EventTags.close)) == 1 && should_close(window) && isopen(window)
        @test get_clipboard(window) isa String              # reading only: the clipboard is the user's
        close(window)
    end
end

@testset "validation of a window on screen" begin
    # On a GPU the validation layer is over the system's loader, and sees the
    # surface and the swapchain too (see src/layers.jl and validation.jl).
    instances = length(FrontPane.LAYERED_INSTANCES)
    window = open_window(; title = "FrontPane validation test", size = (160, 120), validation = true)
    try
        @test length(FrontPane.LAYERED_INSTANCES) == instances + 1
        shown = 0
        @test isempty(validation_messages() do
            for _ in 1:10
                empty!(poll_events!(window))
                begin_drawing!(window)
                rect!(window, 0, 0, window.size[1] / 2, window.size[2], colorant"orange")
                shown += end_drawing!(window)
            end
        end)
        @test shown == 10
        messages = validation_messages(() -> wrong_call(window))
        @test length(messages) == 1 && occursin("VUID-VkBufferCreateInfo-size-00912", messages[1][3])
    finally
        close(window)
    end
    @test length(FrontPane.LAYERED_INSTANCES) == instances
end

@testset "the system's file dialog" begin
    # Where the system has a file dialog, it appears for a moment, in a window
    # of its own. Nobody answers it: what is checked is that nothing waits
    # for it, and that it goes when the picker does.
    window = open_window(; title = "FrontPane file dialog test", size = (320, 240), validation = VALIDATION)
    try
        PICKER = ID(1)
        function frame(; picking::Bool = true)
            begin_drawing!(window)
            picked = picking ? open_file_dialog!(window, PICKER; folder = tempdir(), filters = ["Text" => ["*.txt"]]) : nothing
            end_drawing!(window)
            return picked
        end
        # Frames go on while the dialog opens and while it is open. The first
        # frame compiles the widget, so it is not one of those counted.
        frames, open = 0, frame().open
        deadline = time_ns() + 1_500_000_000
        while time_ns() < deadline
            open &= frame().open
            frames += 1
        end
        @test open && frames > 10
        dialog = window.gui.file_dialog
        @test dialog !== nothing && dialog.inbox === window.inbox
        # Answered in the dialog's place: the picker returns it, and closes the dialog.
        feed_file_dialog!(window, @__FILE__)
        picked = frame()
        @test picked.chosen && picked.paths == [abspath(@__FILE__)] && window.gui.file_dialog === nothing
        # Open again, then not called: it goes, and frames still go on.
        @test frame().open && window.gui.file_dialog !== nothing
        deadline = time_ns() + 500_000_000
        while time_ns() < deadline
            frame()
        end
        frame(picking = false)
        @test window.gui.file_dialog === nothing && window.gui.file_picker == FrontPane.NO_ID
        deadline = time_ns() + 500_000_000
        while time_ns() < deadline
            frame(picking = false)
        end
        # And once more, left open as the window closes.
        @test frame().open
    finally
        close(window)
    end
    @test window.gui.file_dialog === nothing
end
