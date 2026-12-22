@testset "Button and ButtonSet" begin
    @test Buttons.key_a isa Button && Buttons.none isa Button
    @test Int(Buttons.none) == 0 && collect(Int.(instances(Button))) == 0:length(instances(Button))-1
    @test repr(Buttons.key_left_shift) == "Buttons.key_left_shift"
    @test :mouse_left in propertynames(Buttons)
    set = ButtonSet()
    @test isempty(set) && length(set) == 0 && collect(set) == Button[]
    set = ButtonSet([Buttons.mouse_left, Buttons.key_a, Buttons.key_menu, Buttons.none])
    @test length(set) == 3
    @test Buttons.key_a in set && Buttons.mouse_left in set && Buttons.key_menu in set
    @test !(Buttons.key_b in set) && !(Buttons.none in set)
    @test collect(set) == [Buttons.key_a, Buttons.key_menu, Buttons.mouse_left]
    @test eltype(set) === Button
    @test_throws ArgumentError :key_a in set       # not silently `false`
    @test_throws ArgumentError 1 in set
    @test_throws TypeError ButtonSet([:key_a])
    everything = ButtonSet(instances(Button))
    @test length(everything) == length(instances(Button)) - 1
    @test all(button -> button in everything, instances(Button)[2:end])
    @test isbitstype(Button) && isbitstype(ButtonSet) && sizeof(Button) == 1
    @test instances(EventTag) === (EventTags.button, EventTags.resize, EventTags.close, EventTags.motion,
                                   EventTags.scroll, EventTags.text, EventTags.visibility, EventTags.focus,
                                   EventTags.composition, EventTags.drag, EventTags.drag_end,
                                   EventTags.drop_text, EventTags.drop_paths, EventTags.file_dialog,
                                   EventTags.frame_info)
    @test sizeof(ButtonSet) == 32                    # a bit for every UInt8 value
    @test sprint(show, ButtonSet([Buttons.key_a])) == "ButtonSet([Buttons.key_a])"
    # Every key has a window-system code, and no two share one.
    @test allunique(last.(FrontPane._KEY_CODES))
end

@testset "events" begin
    window = headless(size = (32, 32))
    @test isopen(window)
    @test isempty(window.buttons) && all(isnan, window.mouse)
    @test isempty(window.events)
    @test window.visible                            # how every window starts
    @test poll_events!(window) === window.events
    # A new window asks to be drawn, and that is all it starts with.
    @test length(window.events) == 1 && window.events[1].tag === EventTags.resize
    @test window.events[1].visible
    @test isempty(window.events[1].buttons)
    empty!(window.events)

    feed_button!(window, Buttons.key_left_shift, true)
    feed_button!(window, Buttons.mouse_left, true)
    feed_button!(window, Buttons.key_left_shift, false)
    @test isempty(window.events)              # nothing appears until we poll
    events = poll_events!(window)
    @test [event.tag for event in events] == [EventTags.button, EventTags.button, EventTags.button]
    @test [event.button for event in events] == [Buttons.key_left_shift, Buttons.mouse_left, Buttons.key_left_shift]
    @test [event.pressed for event in events] == [true, true, false]
    @test collect(events[1].buttons) == [Buttons.key_left_shift]
    @test collect(events[2].buttons) == [Buttons.key_left_shift, Buttons.mouse_left]
    @test collect(events[3].buttons) == [Buttons.mouse_left]
    @test all(event -> event.time == 0, events)    # a headless window's clock stands still
    @test_throws MethodError feed_button!(window, :key_a, true)
    @test_throws ArgumentError feed_button!(window, Buttons.none, true)

    # Polling appends, and never removes.
    @test should_close(window) === false
    feed_close!(window)
    @test should_close(window) === true       # at once, before the event is polled
    poll_events!(window)
    @test should_close!(window, false) === nothing   # the application may decline
    @test should_close(window) === false
    feed_close!(window)
    @test should_close(window) && fetch(Threads.@spawn should_close(window))
    @test poll_events!(window)[end].tag === EventTags.close
    pop!(window.events)
    @test length(window.events) == 4
    @test window.events[4].tag === EventTags.close && window.events[4].button === Buttons.none
    @test collect(window.events[4].buttons) == [Buttons.mouse_left]

    # The mouse: every event says where it is, and it starts out nowhere.
    @test all(event -> all(isnan, event.mouse), window.events)
    empty!(window.events)
    feed_mouse_position!(window, 12.5, 7)
    feed_button!(window, Buttons.mouse_right, true)
    feed_mouse_position!(window, -3, 40)              # dragged outside the window
    feed_button!(window, Buttons.mouse_right, false)
    feed_mouse_position!(window, NaN, NaN)            # left the window
    feed_close!(window)
    events = poll_events!(window)
    @test [event.tag for event in events] == [EventTags.motion, EventTags.button, EventTags.motion,
                                              EventTags.button, EventTags.motion, EventTags.close]
    @test [event.mouse for event in events[1:4]] ==
          [(12.5, 7.0), (12.5, 7.0), (-3.0, 40.0), (-3.0, 40.0)]
    @test Buttons.mouse_right in events[3].buttons && events[3].button === Buttons.none
    # The window keeps the state as of the newest polled event. The left mouse
    # button has been held since the start of this test.
    held(buttons...) = collect(window.buttons) == [buttons...]
    @test held(Buttons.mouse_left) && all(isnan, window.mouse)
    feed_mouse_position!(window, 5, 6)
    feed_button!(window, Buttons.key_w, true)
    @test held(Buttons.mouse_left) && all(isnan, window.mouse)   # unchanged until polled
    poll_events!(window)
    @test held(Buttons.key_w, Buttons.mouse_left) && window.mouse === (5.0, 6.0)
    resize!(window.events, 6)                                    # removing events changes nothing
    poll_events!(window)                                         # ... nor does an empty poll
    @test held(Buttons.key_w, Buttons.mouse_left) && window.mouse === (5.0, 6.0)
    feed_button!(window, Buttons.key_w, false)
    feed_mouse_position!(window, NaN, NaN)
    wait_events!(window)
    @test held(Buttons.mouse_left) && all(isnan, window.mouse)
    resize!(window.events, 6)
    @test all(event -> all(isnan, event.mouse), events[5:6])
    @test !(0 <= events[5].mouse[1] < 32)                    # a hit test fails by itself
    @test sprint(show, events[1]) == "Event(motion, 12.5, 7.0)"
    should_close!(window, false)

    # Scrolling is an amount carried by its own event only; the mouse
    # position and buttons ride along as on any event.
    empty!(window.events)
    feed_mouse_position!(window, 9, 8)
    feed_scroll!(window, 0, 1)
    feed_scroll!(window, -0.25, 0.5)
    feed_mouse_position!(window, NaN, NaN)
    events = poll_events!(window)
    @test [event.tag for event in events] ==
          [EventTags.motion, EventTags.scroll, EventTags.scroll, EventTags.motion]
    @test [event.scroll for event in events] ==
          [(0.0, 0.0), (0.0, 1.0), (-0.25, 0.5), (0.0, 0.0)]
    @test events[2].mouse === (9.0, 8.0)
    @test Buttons.mouse_left in events[2].buttons && events[2].button === Buttons.none
    @test sum(event.scroll[2] for event in events) == 1.5
    @test sprint(show, events[3]) == "Event(scroll, -0.25, 0.5)"

    # A held key repeats: more presses, flagged, with no release in between.
    empty!(window.events)
    feed_button!(window, Buttons.key_backspace, true)
    feed_button!(window, Buttons.key_backspace, true; repeat = true)
    feed_button!(window, Buttons.key_backspace, true; repeat = true)
    feed_button!(window, Buttons.key_backspace, false)
    events = poll_events!(window)
    @test [event.pressed for event in events] == [true, true, true, false]
    @test [event.repeat for event in events] == [false, true, true, false]
    @test all(event -> (Buttons.key_backspace in event.buttons) == event.pressed, events)
    @test sprint(show, events[2]) == "Event(button, key_backspace repeated)"
    @test count(event -> event.pressed && !event.repeat, events) == 1   # what a shortcut counts
    @test_throws ArgumentError feed_button!(window, Buttons.key_a, false; repeat = true)

    # Text arrives as its own events, alongside the button events for the keys.
    empty!(window.events)
    feed_button!(window, Buttons.key_a, true)
    feed_text!(window, "a")
    feed_button!(window, Buttons.key_a, false)
    feed_text!(window, "日本語")                       # an input method commits several characters
    feed_text!(window, "")                            # nothing entered: no event
    events = poll_events!(window)
    @test [event.tag for event in events] ==
          [EventTags.button, EventTags.text, EventTags.button, EventTags.text]
    @test [event.text for event in events] == ["", "a", "", "日本語"]
    @test events[2].button === Buttons.none && Buttons.key_a in events[2].buttons
    @test join(event.text for event in events) == "a日本語"
    @test sprint(show, events[2]) == "Event(text, \"a\")"
    @test fieldtype(Event, :text) === String

    # What an input method is composing, where that is the application's to show.
    empty!(window.events)
    feed_composition!(window, "にほ")
    feed_composition!(window, "")                     # the composing ends: this is an event
    feed_text!(window, "日本")
    events = poll_events!(window)
    @test [event.tag for event in events] == [EventTags.composition, EventTags.composition, EventTags.text]
    @test [event.text for event in events] == ["にほ", "", "日本"]
    @test sprint(show, events[1]) == "Event(composition, \"にほ\")"

    # Dragging and dropping, with no drop targets: nothing is taken, and the
    # mouse is not where the drag is.
    empty!(window.events)
    at = window.mouse
    feed_drag!(window, 5, 5; paths = true)
    feed_drag!(window, 5, 5; paths = true)           # there already: nothing new
    feed_drop!(window, ["/home/me/a.txt"], 5, 5)
    events = poll_events!(window)
    @test [(event.tag, event.target) for event in events] ==
          [(EventTags.drag, FrontPane.NO_ID), (EventTags.drag_end, FrontPane.NO_ID)]
    @test events[1].position == (5.0, 5.0) && all(isnan, events[2].position)
    @test isequal(events[1].mouse, at) && isequal(window.mouse, at)
    @test sprint(show, events[1]) == "Event(drag, 5.0, 5.0, ID(0, 0, 0, 1))"
    @test sprint(show, events[2]) == "Event(drag_end)"
    feed_drag_end!(window)                           # no drag to end: nothing
    @test length(poll_events!(window)) == 2
    feed_drop!(window, "words", 7, 8)                # a drop where no drag was: both events
    @test [event.tag for event in poll_events!(window)[3:end]] == [EventTags.drag, EventTags.drag_end]
    @test fieldtype(Event, :paths) === Vector{String} && fieldtype(Event, :target) === ID
    # The list of files X11 and Wayland hand over (RFC 2483, RFC 8089).
    list = "# a comment\r\nfile:///home/me/a%20b.txt\r\nfile://localhost/tmp/x\r\n" *
           "https://example.com/page\r\nfile://elsewhere.example/c\r\n" *
           "file:/short/form\r\nfile:///caf%C3%A9\nfile:///nul%00byte\r\n\r\nfile:///last"
    @test FrontPane._paths_from_uri_list(list) ==
          ["/home/me/a b.txt", "/tmp/x", "/short/form", "/café", "/last"]
    @test FrontPane._paths_from_uri_list("file://$(gethostname())/mine") == ["/mine"]
    @test FrontPane._paths_from_uri_list("FILE:///upper\0") == ["/upper"]
    @test FrontPane._paths_from_uri_list("file:///bad%zzpercent") == ["/bad%zzpercent"]
    @test isempty(FrontPane._paths_from_uri_list("")) && isempty(FrontPane._paths_from_uri_list("file://"))
    # And the other way, for the clipboard.
    hard = ["/plain/a-b_c.d~e", "/with space/ü%#?\n", "/not\xffutf8"]
    @test FrontPane._uri_list(["/a b/ü.txt", "/c"]) == "file:///a%20b/%C3%BC.txt\r\nfile:///c\r\n"
    @test FrontPane._paths_from_uri_list(FrontPane._uri_list(hard)) == hard
    @test FrontPane._gnome_copied_files(FrontPane._uri_list(["/a b", "/c"])) == "copy\nfile:///a%20b\nfile:///c"
    # As text: paths for local files, URIs for the rest; nothing for an empty list.
    @test FrontPane._files_from_uri_list("file:///a%20b\r\nhttps://example.com/\r\n").text ==
          "/a b\nhttps://example.com/"
    @test FrontPane._files_from_uri_list("# only a comment\r\n") == (paths = String[], text = nothing)
    # A link as Firefox offers it on X11 and Wayland: the URL, then its title.
    # Chromium's kind, in UTF-16 or not: URLs and titles by turns.
    moz = "file:///a%20b\nb\nhttps://example.com/x\nA title"
    for data in (moz, String(collect(reinterpret(UInt8, transcode(UInt16, moz)))))
        @test FrontPane._files_from_uris(FrontPane.MOZ_URL, data) ==
              (paths = ["/a b"], text = "/a b\nhttps://example.com/x")
    end
    @test FrontPane._files_from_uris(FrontPane.NETSCAPE_URL, "file:///a%20b\nThe title") ==
          (paths = ["/a b"], text = "/a b")
    @test FrontPane._files_from_uris(FrontPane.NETSCAPE_URL, "https://example.com/x\r\nTitle") ==
          (paths = String[], text = "https://example.com/x")
    @test FrontPane._files_from_uris("text/uri-list", "file:///c\r\n").paths == ["/c"]
    # A link that is no file, as Windows and macOS hand it over.
    @test FrontPane._dropped_files(String[], ["https://example.com/"]) ==
          (paths = String[], text = "https://example.com/")

    # Waiting returns at once when events are queued.
    @test wait_events!(window) === window.events && !isempty(window.events)
    empty!(window.events)

    # A headless window's clock stands still until time is fed, and events
    # carry the time they were fed at.
    @test FrontPane._clock(window.inbox) == 0
    feed_time!(window, 250)
    feed_button!(window, Buttons.key_q, true)
    feed_time!(window, 750)
    feed_button!(window, Buttons.key_q, false)
    @test [event.time for event in poll_events!(window)] == [250, 1000]
    empty!(window.events)
    @test_throws ArgumentError feed_time!(window, -1)

    # Waiting ends exactly when the deadline is reached.
    deadline = FrontPane._clock(window.inbox) + 1_000_000_000
    waiting = @async wait_events!(window, deadline)
    feed_time!(window, 999_999_999); yield()
    @test !istaskdone(waiting)
    feed_time!(window, 1); wait(waiting)
    @test isempty(window.events)
    @test wait_events!(window, deadline) === window.events      # a deadline passed does not wait

    # Sleeping is not ended by events, which wait for the next poll.
    deadline += 500
    sleeping = @async sleep_until(window, deadline)
    feed_button!(window, Buttons.key_s, true); yield()
    @test !istaskdone(sleeping)
    feed_time!(window, 500); wait(sleeping)
    @test isempty(window.events) && length(poll_events!(window)) == 1
    empty!(window.events)

    # When a frame was presented. For a headless window the event is fed.
    @test_throws ArgumentError request_frame_info!(window)      # not in a frame
    before = window.frame
    begin_drawing!(window)
    @test window.frame == before + 1
    @test request_frame_info!(window) === true
    @test end_drawing!(window)
    @test isempty(poll_events!(window))
    info = FrameInfo(window.frame, true, 5000, 8_333_333)
    waiting = @async wait_events!(window)
    yield()
    feed_frame_info!(window, info); wait(waiting)
    feed_frame_info!(window, FrameInfo(window.frame, false, 0, 0))
    feed_button!(window, Buttons.key_f, true)
    begin_drawing!(window)
    @test window.frame == before + 2
    @test [event.tag for event in window.frame_events] ==
          [EventTags.frame_info, EventTags.frame_info, EventTags.button]
    @test window.frame_events[1].frame_info === info && !window.frame_events[2].frame_info.shown
    @test window.frame_events[3].frame_info.frame == 0
    @test sprint(show, window.frame_events[1]) == "Event(frame_info, $(before + 1) shown)"
    @test sprint(show, window.frame_events[2]) == "Event(frame_info, $(before + 1) not shown)"
    end_drawing!(window)
    feed_button!(window, Buttons.key_f, false)
    empty!(poll_events!(window))

    # Asking the window to close ends waiting and sleeping, and they do not
    # start while it should close.
    for wait_for_it in (() -> wait_events!(window), () -> sleep_until(window, typemax(Int64)))
        waiting = @async wait_for_it()
        yield()
        @test !istaskdone(waiting)
        should_close!(window, true); wait(waiting)
        wait_for_it()
        should_close!(window, false)
    end
    @test isempty(window.events)

    # Waiting is woken by an event fed from another thread.
    feeder = Threads.@spawn (sleep(0.05); feed_button!(window, Buttons.key_q, true))
    start = time_ns()
    wait_events!(window)
    @test time_ns() - start < 5_000_000_000
    @test length(window.events) == 1 && window.events[1].button === Buttons.key_q
    wait(feeder)

    # Events fed concurrently are all delivered, with a consistent button state.
    empty!(window.events)
    @sync for _ in 1:4
        Threads.@spawn for _ in 1:250
            feed_button!(window, Buttons.key_x, true)
            feed_button!(window, Buttons.key_x, false)
        end
    end
    poll_events!(window)
    @test length(window.events) == 2000
    @test all(event -> (Buttons.key_x in event.buttons) == event.pressed, window.events)

    close(window)
    @test !isopen(window)
    close(window)                              # closing twice is fine
    feed_close!(window)                        # feeding a closed window is ignored
    @test isempty(empty!(window.events)) && isempty(poll_events!(window))
    @test wait_events!(window) === window.events
    @test_throws ArgumentError begin_drawing!(window)
    @test sprint(show, window) == "Window(closed)"
end

@testset "cursor and text input" begin
    window = headless(size = (32, 32))
    @test window.cursor === Cursors.arrow && window.text_input === nothing
    @test instances(Cursor) === (Cursors.arrow, Cursors.text, Cursors.hand, Cursors.crosshair,
                                 Cursors.resize_horizontal, Cursors.resize_vertical)
    @test set_cursor!(window, Cursors.text) === nothing
    @test window.cursor === Cursors.text && window.inbox.cursor === Cursors.text
    @test @atomic window.inbox.requests_pending
    # Setting what is already set asks nothing of the platform.
    @atomic window.inbox.requests_pending = false
    set_cursor!(window, Cursors.text)
    @test !(@atomic window.inbox.requests_pending)
    for cursor in instances(Cursor)
        set_cursor!(window, cursor)
        @test window.cursor === cursor
    end

    caret = PixelRect(10, 12, 1, 16)
    @test start_text_input!(window, caret) === nothing
    @test window.text_input === caret
    @test window.inbox.text_input && window.inbox.text_caret == (10, 12, 1, 16)
    @atomic window.inbox.requests_pending = false
    start_text_input!(window, caret)                  # unchanged
    @test !(@atomic window.inbox.requests_pending)
    start_text_input!(window, PixelRect(18, 12, 1, 16))    # the caret moved
    @test (@atomic window.inbox.requests_pending) && window.inbox.text_caret[1] == 18
    @test stop_text_input!(window) === nothing
    @test window.text_input === nothing && !window.inbox.text_input
    stop_text_input!(window)                          # stopping twice is fine

    close(window)
    @test_throws ArgumentError set_cursor!(window, Cursors.hand)
    @test_throws ArgumentError start_text_input!(window, caret)
    @test_throws ArgumentError stop_text_input!(window)
end

isdefined(FrontPane, :_x11_key_is_copy) && @testset "X11: a key press and its copy" begin
    # An input method sends each key press back; the time tells the two apart.
    copy(last, time) = FrontPane._x11_key_is_copy(Culong(last), Culong(time))
    @test !copy(0, 5000)                        # the key never went down before
    @test copy(5000, 5000) && !copy(5000, 5001)
    # Two presses read before their copies come back: both copies are copies.
    @test copy(5100, 5000) && copy(5100, 5100)
    # The server's 32 bits of milliseconds start over: a press after is new, its copy is not.
    @test !copy(0xffff_fff0, 0x10) && copy(0x10, 0x10) && copy(0x10, 0xffff_fff0)
    # Older by more than a copy can be: a new press, as after a key was not touched for weeks.
    @test !copy(3_000_000_000, 100_000_000) && !copy(5_000_000, 1000)
end

@testset "visibility" begin
    window = headless(size = (32, 32))
    empty!(poll_events!(window))
    @test window.visible
    feed_visible!(window, true)                     # no change: no event
    @test isempty(poll_events!(window))

    # A window that cannot be seen is not drawn, and is again when it can.
    begin_drawing!(window); @test end_drawing!(window)
    feed_visible!(window, false)
    @test wait_events!(window)[1].tag === EventTags.visibility && !window.visible
    @test sprint(show, window.events[1]) == "Event(visibility, hidden)"
    @test !window.events[1].visible
    empty!(window.events)
    begin_drawing!(window); @test end_drawing!(window) === false
    feed_visible!(window, false)
    @test isempty(poll_events!(window))
    feed_visible!(window, true)
    @test only(poll_events!(window)).visible && window.visible
    @test sprint(show, only(window.events)) == "Event(visibility, visible)"
    begin_drawing!(window); @test end_drawing!(window)
    close(window)
end

@static if FrontPane.X11_OR_WAYLAND
    @testset "double-click settings" begin
        # XSETTINGS, in either byte order: two integers, with a string and a
        # color between them.
        function xsettings(little::Bool)
            number(value, size) = (bytes = [(UInt32(value) >> 8i) % UInt8 for i in 0:size-1];
                                   little ? bytes : reverse(bytes))
            padded(text) = vcat(Vector{UInt8}(codeunits(text)), zeros(UInt8, (4 - ncodeunits(text) % 4) % 4))
            setting(type, name, value) = vcat(type, 0x00, number(ncodeunits(name), 2), padded(name),
                                              number(9, 4), value)
            return vcat(little ? 0x00 : 0x01, zeros(UInt8, 3), number(7, 4), number(4, 4),
                        setting(0x00, "Net/DoubleClickTime", number(650, 4)),
                        setting(0x01, "Net/ThemeName", vcat(number(6, 4), padded("Breeze"))),
                        setting(0x02, "Gtk/Color", zeros(UInt8, 8)),
                        setting(0x00, "Net/DoubleClickDistance", number(reinterpret(UInt32, Int32(-6)), 4)))
        end
        for little in (true, false)
            @test FrontPane._xsettings_integers(xsettings(little)) ==
                  Dict("Net/DoubleClickTime" => 650, "Net/DoubleClickDistance" => -6)
            # What is cut short is left out.
            @test FrontPane._xsettings_integers(xsettings(little)[1:end-2]) == Dict("Net/DoubleClickTime" => 650)
        end
        @test isempty(FrontPane._xsettings_integers(UInt8[0, 0, 0]))

        # The portal's answer: an integer in a variant in a variant, in either byte order.
        variant(little) = vcat(0x01, UInt8('v'), 0x00, 0x01, UInt8('i'), 0x00, 0x00, 0x00,
                               little ? [0xe8, 0x03, 0x00, 0x00] : [0x00, 0x00, 0x03, 0xe8])
        @test FrontPane._dbus_variant_integer(variant(true), 0, 12, true) == 1000
        @test FrontPane._dbus_variant_integer(variant(false), 0, 12, false) == 1000
        @test FrontPane._dbus_variant_integer(variant(true), 0, 11, true) === nothing
        @test FrontPane._dbus_variant_integer(UInt8[0x01, UInt8('s'), 0x00, 0x00, 0, 0, 0, 0, 0], 0, 9, true) === nothing
        @test FrontPane._dbus_unescape("/run/a%20b%zz%4") == codeunits("/run/a b%zz%4")
    end

    @testset "the portal's file dialog" begin
        FP = FrontPane
        # What the portal is asked: a window, a title, and options by name.
        options = FP.FileDialogOptions(true, false, false, "Save it", "/tmp/some dir", "out.txt",
                                       ["Text" => ["*.txt", "*.md"], "Nothing" => String[], "All" => ["*"]])
        call = FP._portal_file_chooser_call(UInt32(3), "wayland:abc", "token_1", options)
        @test FP._dbus_message_length(call) == length(call)
        @test FP._dbus_message_length(call[1:15]) == 0 && FP._dbus_message_length(UInt8['x'; call[2:end]]) == -1
        header = FP._dbus_header(call)
        @test header.kind == 0x01 && header.member == "SaveFile" && header.path == "/org/freedesktop/portal/desktop"
        @test header.stop == length(call) && header.body % 8 == 0
        reader = FP.DBusReader(call, header.body, header.stop, true, false)
        @test FP._dbus_read_string!(reader) == "wayland:abc" && FP._dbus_read_string!(reader) == "Save it"
        names = String[]
        stop = Int(FP._dbus_read_uint32!(reader))
        FP._dbus_take!(reader, 8, 0)
        stop += reader.at
        while !reader.failed && reader.at < stop
            FP._dbus_take!(reader, 8, 0)
            push!(names, FP._dbus_read_string!(reader))
            signature = FP._dbus_read_signature!(reader)
            # Whatever the value is, it is as long as its type says.
            @test FP._dbus_skip!(reader, signature, 1) == length(signature) + 1
        end
        @test !reader.failed && reader.at == header.stop
        @test names == ["handle_token", "modal", "current_name", "current_folder", "filters"]
        opening = FP._portal_file_chooser_call(UInt32(3), "", "t", FP.FileDialogOptions(
            false, true, true, "", "", "ignored", ["Text" => ["*.txt"]]))
        @test FP._dbus_header(opening).member == "OpenFile"
        @test !occursin("filters", String(copy(opening))) && !occursin("current_name", String(copy(opening)))
        @test occursin("directory", String(copy(opening))) && occursin("multiple", String(copy(opening)))

        # Its answer: a signal with a number and results by name, of which the
        # URIs are read and the rest passed over, whatever it holds.
        function response(code, uris; sender = ":1.7", interface = "org.freedesktop.portal.Request")
            body = UInt8[]
            FP._dbus_uint32!(body, code)
            FP._dbus_array!(body, 8) do entries
                FP._dbus_option!(entries, "choices", "a(ss)")
                FP._dbus_array!(entries, 8) do list
                    FP._dbus_align!(list, 8)
                    FP._dbus_string!(list, "encoding"); FP._dbus_string!(list, "utf8")
                end
                FP._dbus_option!(entries, "current_filter", "(sa(us))")
                FP._dbus_align!(entries, 8)
                FP._dbus_string!(entries, "Text")
                FP._dbus_array!(entries, 8) do globs
                    FP._dbus_align!(globs, 8)
                    FP._dbus_uint32!(globs, 0); FP._dbus_string!(globs, "*.txt")
                end
                FP._dbus_option!(entries, "uris", "as")
                FP._dbus_array!(entries, 4) do list
                    foreach(uri -> FP._dbus_string!(list, uri), uris)
                end
                FP._dbus_option!(entries, "writable", "b")
                FP._dbus_boolean!(entries, true)
            end
            # A signal, as the bus hands it on: with the connection it is from.
            fields = UInt8[]
            FP._dbus_field!(fields, 1, 'o', "/org/freedesktop/portal/desktop/request/1_42/token_1")
            FP._dbus_field!(fields, 2, 's', interface)
            FP._dbus_field!(fields, 3, 's', "Response")
            isempty(sender) || FP._dbus_field!(fields, 7, 's', sender)
            FP._dbus_field!(fields, 8, 'g', "ua{sv}")
            return FP._dbus_assemble(0x04, UInt32(9), fields, body)
        end
        uris = ["file:///tmp/a%20b.txt", "file:///tmp/c.txt"]
        message = response(0, uris)
        header = FP._dbus_header(message)
        @test header.kind == 0x04 && header.member == "Response" &&
              header.path == "/org/freedesktop/portal/desktop/request/1_42/token_1"
        @test header.sender == ":1.7" && header.interface == "org.freedesktop.portal.Request" &&
              header.serial == 9 && !header.no_reply
        @test FP._portal_response(message, header) == (0, uris)
        @test FP._portal_response(response(1, String[]), FP._dbus_header(response(1, String[]))) == (1, String[])
        # Cut short, or not what it should be: no answer, rather than a wrong one.
        @test FP._portal_response(message[1:end-3], header) === nothing
        @test FP._portal_response(message[1:header.body+2], header) === nothing
        @test FP._dbus_body_string(message, header) == ""
        # A type that is not whole is not passed over.
        @test FP._dbus_type_end(Vector{UInt8}("a{sv}"), 1) == 6 && FP._dbus_type_end(Vector{UInt8}("a{sv"), 1) == 0
        @test FP._dbus_type_end(Vector{UInt8}("(i(ss)ay)u"), 1) == 10 && FP._dbus_type_end(Vector{UInt8}("a"), 1) == 0
        # With no dialog open, a process that ends does not wait for any.
        @test isempty(FP.PORTAL_DIALOGS) && (@elapsed FP._portal_finish_dialogs()) < 0.5

        # Closing a dialog: the portal is asked until it says that it has, since
        # it cannot yet while the dialog is being made. A portal of two sockets:
        function answer(kind, serial)       # a method return (2) or an error (3) to `serial`, with nothing in it
            bytes = UInt8['l', kind, 0x00, 0x01]
            FP._dbus_uint32!(bytes, 0); FP._dbus_uint32!(bytes, 1)      # the body's length, its own serial
            FP._dbus_uint32!(bytes, 8)                                  # one field, of 8 bytes:
            append!(bytes, [0x05, 0x01, UInt8('u'), 0x00])              # the serial it answers
            return FP._dbus_align!(FP._dbus_uint32!(bytes, serial), 8)
        end
        pair = zeros(Cint, 2)
        @test ccall(:socketpair, Cint, (Cint, Cint, Cint, Ptr{Cint}), 1, 1 | 0o4000, 0, pair) == 0
        ours, theirs = pair
        answers_seen = FP.DBusHeader[]       # what else the portal's side was sent: answers to its calls
        function portal_side(answers)       # answers each `Close` with the next of `answers`
            closes, bytes = UInt32[], UInt8[]
            while length(closes) < length(answers)
                FP._dbus_await!(bytes, theirs, time_ns() + 5_000_000_000) || break
                while (total = FP._dbus_message_length(bytes)) > 0 && length(bytes) >= total
                    header = FP._dbus_header(bytes)
                    if header.kind != 0x01
                        push!(answers_seen, header)
                        deleteat!(bytes, 1:total)
                        continue
                    end
                    (header.member == "Close" && header.path == "/request/1") || return closes
                    push!(closes, only(reinterpret(UInt32, bytes[9:12])))
                    message = answer(answers[length(closes)], closes[end])
                    ccall(:send, Cssize_t, (Cint, Ptr{UInt8}, Csize_t, Cint), theirs, message, length(message), 0)
                    deleteat!(bytes, 1:total)
                end
            end
            return closes
        end
        asked = FP.FileDialog(FP.Inbox(1, 1, true), UInt64(1), options)
        closing(request, bytes = UInt8[]) =
            FP.PortalDialog(asked, ReentrantLock(), nothing, true, request, ":1.7", bytes)
        side = @async portal_side([0x03, 0x03, 0x02])
        seconds = @elapsed FP._portal_close_request!(closing("/request/1"), ours)
        @test fetch(side) == UInt32[16, 17, 18] && seconds < 1     # asked three times, each a little later
        side = @async portal_side([0x02])
        FP._portal_close_request!(closing("/request/1"), ours)
        @test fetch(side) == UInt32[16]
        # The dialog's answer, come meanwhile, ends it too: there is nothing left to close.
        answered = closing("/org/freedesktop/portal/desktop/request/1_42/token_1", response(1, String[]))
        @test (@elapsed FP._portal_close_request!(answered, ours)) < 1

        # Only the portal's `Response` is the dialog's answer: any connection
        # can send a signal that looks like one.
        token = "/org/freedesktop/portal/desktop/request/1_42/token_1"
        is_response(dialog, signal) = FP._portal_is_response(dialog, FP._dbus_header(signal))
        @test is_response(closing(token), response(0, uris))
        @test !is_response(closing(token), response(0, uris; sender = ":1.8"))
        @test !is_response(closing(token), response(0, uris; sender = ""))
        @test !is_response(closing(token), response(0, uris; interface = "org.example.Request"))
        @test !is_response(closing("/request/1"), response(0, uris))
        unanswered = FP.PortalDialog(asked, ReentrantLock(), nothing, false, token, "", UInt8[])
        @test !is_response(unanswered, response(0, uris)) && !is_response(unanswered, response(0, uris; sender = ""))

        # A method call that comes in is answered: `Ping` with nothing, others
        # with an error, and one that wants no answer with none.
        function call(serial, interface, member; flags = 0x00)
            fields = UInt8[]
            FP._dbus_field!(fields, 1, 'o', "/")
            FP._dbus_field!(fields, 2, 's', interface)
            FP._dbus_field!(fields, 3, 's', member)
            FP._dbus_field!(fields, 7, 's', ":1.99")
            message = FP._dbus_assemble(0x01, UInt32(serial), fields, UInt8[])
            message[3] = flags
            return message
        end
        # What is waiting on the portal's side; empty if nothing comes.
        sent() = (bytes = UInt8[]; FP._dbus_await!(bytes, theirs, time_ns() + 200_000_000); bytes)
        sent()                              # the `Close` that the answer above made needless
        function answer_to(message)
            @test FP._dbus_answer_call(ours, FP._dbus_header(message))
            bytes = sent()
            isempty(bytes) && return nothing
            @test FP._dbus_message_length(bytes) == length(bytes)
            return bytes
        end
        pong = answer_to(call(21, "org.freedesktop.DBus.Peer", "Ping"))
        @test FP._dbus_header(pong).kind == 0x02 && FP._dbus_header(pong).reply_serial == 21
        @test occursin(":1.99", String(copy(pong)))                         # sent back to who called
        unknown = answer_to(call(22, "org.freedesktop.DBus.Introspectable", "Introspect"))
        @test FP._dbus_header(unknown).kind == 0x03 && FP._dbus_header(unknown).reply_serial == 22
        @test occursin("org.freedesktop.DBus.Error.UnknownMethod", String(copy(unknown)))
        @test answer_to(call(23, "org.freedesktop.DBus.Peer", "Ping"; flags = 0x01)) === nothing
        # One that comes while a dialog is being closed does not get in the way.
        side = @async portal_side([0x02])
        FP._portal_close_request!(closing("/request/1", call(24, "org.example", "Anything")), ours)
        @test fetch(side) == UInt32[16]
        late = sent()                       # its answer, if the portal's side has not read it already
        isempty(late) || push!(answers_seen, FP._dbus_header(late))
        @test length(answers_seen) == 1 && answers_seen[1].kind == 0x03 && answers_seen[1].reply_serial == 24
        foreach(socket -> ccall(:close, Cint, (Cint,), socket), pair)
    end
end
