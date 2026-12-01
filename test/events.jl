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
                                   EventTags.drop_text, EventTags.drop_paths)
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
end
