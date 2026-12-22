# The X11 backend: the X Window System, spoken to directly through Xlib.
#
# This runs on any X server, and under Wayland through Xwayland.
#
# Xlib is a C library built around structures and variadic functions. Events
# arrive in a 192-byte union, `XEvent`, which is read here by offset; the
# offsets are those of the 64-bit ABI, on which `long` and pointers are 8
# bytes. Variadic functions are called with every argument passed as a
# pointer-sized value, which is how the platforms Julia runs on pass them.
#
# The libraries are the system's copies, as with Wayland: the graphics driver
# presents frames through the same `Display`, with the system's libX11, and
# both must be one library. The system's libX11 also knows where this system
# keeps its locale and compose tables, and its libXcursor where the cursor
# themes are.

const libX11 = "libX11.so.6"
const libXcursor = "libXcursor.so.1"
const libXi = "libXi.so.6"
const libXext = "libXext.so.6"

# A 64-bit value as the Sync extension passes it.
struct XSyncValue
    hi::Cint
    lo::Cuint
end

@assert Sys.WORD_SIZE == 64 "the X11 backend reads Xlib structures laid out for 64-bit systems"

const XID = Culong
const XAtom = Culong

# Event types.
const X_KeyPress, X_KeyRelease = Cint(2), Cint(3)
const X_ButtonPress, X_ButtonRelease = Cint(4), Cint(5)
const X_MotionNotify, X_EnterNotify, X_LeaveNotify = Cint(6), Cint(7), Cint(8)
const X_FocusIn, X_FocusOut = Cint(9), Cint(10)
const X_Expose = Cint(12)
const X_VisibilityNotify, X_UnmapNotify, X_MapNotify = Cint(15), Cint(18), Cint(19)
const X_ConfigureNotify = Cint(22)
const X_PropertyNotify = Cint(28)
const X_SelectionClear, X_SelectionRequest, X_SelectionNotify = Cint(29), Cint(30), Cint(31)
const X_ClientMessage = Cint(33)
const X_GenericEvent = Cint(35)

# Events of the XInput extension, version 2.
const XI_DeviceChanged, XI_ButtonPress, XI_ButtonRelease, XI_Motion = Cint(1), Cint(4), Cint(5), Cint(6)
const XI_RawMotion = Cint(17)
const XIPointerEmulated = Cint(1 << 16)
const XIAllMasterDevices = Cint(1)

# Event masks.
const X_EVENT_MASK = Clong(1 << 0 | 1 << 1 |    # key press, key release
                           1 << 4 | 1 << 5 |    # enter, leave
                           1 << 15 |            # exposure
                           1 << 16 |            # visibility
                           1 << 17 |            # structure (size, close)
                           1 << 21 |            # focus change
                           1 << 22)             # properties (the window manager's state)
# Mouse buttons and motion, when they are not taken from the XInput extension.
const X_POINTER_MASK = Clong(1 << 2 | 1 << 3 | 1 << 6)
const X_BUTTON_MASK = Cuint(1 << 2 | 1 << 3)       # button press, button release
const X_PropertyChangeMask = Clong(1 << 22)

const X_ControlMask, X_Mod1Mask = Cuint(1 << 2), Cuint(1 << 3)

# Input method styles.
const XIMPreeditPosition, XIMPreeditNothing = Culong(0x0004), Culong(0x0008)
const XIMStatusNothing = Culong(0x0400)
const XBufferOverflow, XLookupChars, XLookupBoth = Cint(-1), Cint(2), Cint(4)

# The names of input method values. A list made by `XVaCreateNestedList`
# keeps the addresses of the names in it; as globals, they stay put.
const XNQueryInputStyle = "queryInputStyle"
const XNInputStyle = "inputStyle"
const XNClientWindow = "clientWindow"
const XNFocusWindow = "focusWindow"
const XNPreeditAttributes = "preeditAttributes"
const XNSpotLocation = "spotLocation"
const XNFontSet = "fontSet"

# Linux key codes ("evdev" codes) for the keys FrontPane knows. X servers on
# Linux, Xwayland included, number their keys with these plus 8.
const EVDEV_KEYS = Pair{Int,Button}[
    PC_SCAN_CODES...,
    86 => Buttons.key_world_2, 87 => Buttons.key_f11, 88 => Buttons.key_f12,
    96 => Buttons.key_kp_enter, 97 => Buttons.key_right_control, 98 => Buttons.key_kp_divide,
    99 => Buttons.key_print_screen, 100 => Buttons.key_right_alt,
    102 => Buttons.key_home, 103 => Buttons.key_up, 104 => Buttons.key_page_up,
    105 => Buttons.key_left, 106 => Buttons.key_right, 107 => Buttons.key_end,
    108 => Buttons.key_down, 109 => Buttons.key_page_down, 110 => Buttons.key_insert,
    111 => Buttons.key_delete, 117 => Buttons.key_kp_equal, 119 => Buttons.key_pause,
    125 => Buttons.key_left_super, 126 => Buttons.key_right_super, 127 => Buttons.key_menu,
    (182 + n => getproperty(Buttons, Symbol(:key_f, 12 + n)) for n in 1:12)...,
]

# X key code -> Int(button), 0 if unknown.
const X_KEY_TO_BUTTON = let table = zeros(UInt8, 256)
    for (code, button) in EVDEV_KEYS
        table[code + 8 + 1] = Int(button)
    end
    table
end

# An axis of a pointing device that scrolls: a wheel, or two fingers on a
# touchpad. The XInput extension reports its position as a number that keeps
# growing or shrinking, of which `increment` is the amount of one wheel notch.
mutable struct X11Scroller
    const number::Int           # which of the device's axes
    const vertical::Bool
    const increment::Float64
    last::Float64               # the position last seen; NaN when not known
end

# What the backend keeps for each window.
mutable struct X11Window
    const id::XID
    const inbox::Inbox
    input_context::Ptr{Cvoid}           # for text input; C_NULL if there is none
    positions_preedit::Bool             # the input method can be told where the caret is
    caret::NTuple{4,Float64}
    mouse::Tuple{Float64,Float64}       # the position last reported
    mapped::Bool                        # on a screen, as opposed to minimized or withdrawn
    obscured::Bool                      # completely covered by other windows
    hidden::Bool                        # the window manager says it is hidden
    # Resizing in step with the window manager, see `_x11_acknowledge_frames!`.
    sync_counter::XID                   # 0 if this is not available
    sync_value::Int64                   # what to set the counter to; -1 when nothing is asked
    sync_size::UInt64                   # the size that has to be drawn first; 0 until it is known
    sync_frame::UInt64                  # the count of frames when one of that size was first seen; 0 before
    sync_time::UInt64                   # and when that was
    # When each key code last went down, and when it last came up, see `_x11_key_is_copy`.
    const key_times::Vector{Culong}
    const key_release_times::Vector{Culong}
    # Locking the mouse, see `_set_mouse_lock!`.
    focused::Bool                       # the window has the keyboard
    want_lock::Bool                     # the application wants the mouse locked
    lock_at::Tuple{Float64,Float64}     # where to put the pointer back, in pixels
    locked::Bool                        # the pointer is grabbed
    lock_tried::UInt64                  # when grabbing it was last tried
end

# The atoms of the protocol for dragging and dropping, XDND (see "Dragging and dropping").
struct X11DndAtoms
    aware::XAtom
    enter::XAtom
    position::XAtom
    status::XAtom
    leave::XAtom
    drop::XAtom
    finished::XAtom
    selection::XAtom
    type_list::XAtom
    action_copy::XAtom
    uri_list::XAtom
    netscape_url::XAtom                 # how Firefox offers a link
    moz_url::XAtom                      # how programs built on Chromium offer what has a URL
    text_utf8::XAtom                    # text/plain;charset=utf-8
    text_plain::XAtom
    gnome_files::XAtom                  # x-special/gnome-copied-files, for the clipboard
end

X11DndAtoms(display::Ptr{Cvoid}) = X11DndAtoms(
    _x11_atom(display, "XdndAware"), _x11_atom(display, "XdndEnter"), _x11_atom(display, "XdndPosition"),
    _x11_atom(display, "XdndStatus"), _x11_atom(display, "XdndLeave"), _x11_atom(display, "XdndDrop"),
    _x11_atom(display, "XdndFinished"), _x11_atom(display, "XdndSelection"),
    _x11_atom(display, "XdndTypeList"), _x11_atom(display, "XdndActionCopy"),
    _x11_atom(display, "text/uri-list"), _x11_atom(display, NETSCAPE_URL), _x11_atom(display, MOZ_URL),
    _x11_atom(display, "text/plain;charset=utf-8"),
    _x11_atom(display, "text/plain"), _x11_atom(display, GNOME_COPIED_FILES))

mutable struct X11Backend <: Backend
    const display::Ptr{Cvoid}
    const connection::Cint              # the file descriptor of the connection to the server
    const wake_read::Cint               # a pipe that `_wake` writes to
    const wake_write::Cint
    const root::XID
    const helper::XID                   # an invisible window that owns the clipboard
    const scale::Float64
    const vulkan_display::Ptr{Cvoid}    # a connection of Vulkan's own: see `_create_surface!`
    const input_method::Ptr{Cvoid}      # C_NULL if there is none
    const input_style::Culong           # the style its input contexts are made with
    const font_set::Ptr{Cvoid}          # needed by input contexts that position the preedit
    const windows::Dict{XID,X11Window}
    const cursors::Vector{XID}          # by Int(cursor) + 1; 0 until first used
    const xinput::Cint                  # the XInput extension's number; 0 if it cannot be used
    scroll_device::Cint                 # the device `scrollers` describes
    const scrollers::Vector{X11Scroller}
    const event::Vector{UInt8}          # the event being handled
    const scratch::Vector{UInt8}        # a second event: one peeked at, or one being sent
    const text::Vector{UInt8}
    clipboard::String                   # what we put on the clipboard, while we own it
    clipboard_uris::String              # the files we put there, as a "text/uri-list"; empty for text
    owns_clipboard::Bool
    blank_cursor::XID                   # an invisible pointer; 0 until first used
    locked_window::XID                  # the window that has the mouse locked; 0 if none
    # What is being dragged over one of our windows, see "Dragging and dropping".
    drag_source::XID                    # the window it is dragged from; 0 while there is no drag
    drag_version::Int                   # of XDND, that the source speaks
    drag_files::Bool                    # it is on offer as a list of files
    drag_uris::XAtom                    # ... as this kind: text/uri-list, _NETSCAPE_URL or text/x-moz-url
    drag_text::XAtom                    # the kind of text it is on offer as; 0 for none
    drag_position::Tuple{Float64,Float64}   # where it is, in pixels of our window
    # Atoms.
    const wm_protocols::XAtom
    const wm_delete_window::XAtom
    const net_wm_name::XAtom
    const net_wm_state::XAtom
    const net_wm_state_hidden::XAtom
    const net_wm_sync_request::XAtom
    const net_wm_sync_request_counter::XAtom
    const sync::Bool                    # the server has the Sync extension
    const utf8_string::XAtom
    const clipboard_atom::XAtom
    const targets::XAtom
    const incr::XAtom
    const transfer::XAtom               # the property clipboard contents arrive in
    const xdnd::X11DndAtoms
end

# ---------------------------------------------------------------------------
# Small helpers.

_x11_atom(display::Ptr{Cvoid}, name::String) =
    ccall((:XInternAtom, libX11), XAtom, (Ptr{Cvoid}, Cstring, Cint), display, name, 0)

_handle(id::XID) = Ptr{Cvoid}(UInt(id))
_window_id(handle::Ptr{Cvoid}) = XID(UInt(handle))

# The file dialog is the desktop portal's (see "The file dialog" in dbus.jl,
# which is included after this file), which knows a window by its ID.
_open_system_dialog!(::X11Backend, platform::Platform, handle::Ptr{Cvoid}, dialog::FileDialog) =
    _portal_open_file_dialog!(platform, handle, dialog)
_close_system_dialog!(::X11Backend, ::Platform, dialog::FileDialog) = _portal_close_file_dialog!(dialog)
_dialog_parent(::X11Backend, handle::Ptr{Cvoid}) = "x11:" * string(UInt(handle); base = 16)

# Xlib's own handler for errors reported by the server ends the process. Most
# such errors are harmless here (a window that went away while a request for
# it was on its way), so they are noted and otherwise ignored.
const X11_LAST_ERROR = Ref{Cint}(0)

function _x11_on_error(display::Ptr{Cvoid}, event::Ptr{Cvoid})::Cint
    # XErrorEvent: type, display, resourceid, serial, error_code ...
    X11_LAST_ERROR[] = unsafe_load(Ptr{UInt8}(event + 32))
    return 0
end

# ---------------------------------------------------------------------------
# Starting and stopping.

function _start_backend(::Type{X11Backend}, platform::Platform)
    # Vulkan uses its connection from threads of its own.
    ccall((:XInitThreads, libX11), Cint, ()) == 0 &&
        error("the X library cannot be used from more than one thread")
    display = ccall((:XOpenDisplay, libX11), Ptr{Cvoid}, (Ptr{Cvoid},), C_NULL)
    display == C_NULL && error(
        "could not connect to an X server" *
        (haskey(ENV, "DISPLAY") ? " at DISPLAY=$(ENV["DISPLAY"])." :
         ": the DISPLAY environment variable is not set. Is this a graphical session?"))
    ccall((:XSetErrorHandler, libX11), Ptr{Cvoid}, (Ptr{Cvoid},),
          @cfunction(_x11_on_error, Cint, (Ptr{Cvoid}, Ptr{Cvoid})))
    root = ccall((:XDefaultRootWindow, libX11), XID, (Ptr{Cvoid},), display)

    pipe = zeros(Cint, 2)
    ccall(:pipe, Cint, (Ptr{Cint},), pipe) == 0 || error("could not create a pipe")
    for fd in pipe      # non-blocking (O_NONBLOCK), so that neither end can stall
        flags = ccall(:fcntl, Cint, (Cint, Cint), fd, 3)                    # F_GETFL
        ccall(:fcntl, Cint, (Cint, Cint, Cint), fd, 4, flags | 0o4000)      # F_SETFL
    end

    # A held key reports presses only, rather than a release and a press each time.
    supported = Ref{Cint}(0)
    ccall((:XkbSetDetectableAutoRepeat, libX11), Cint, (Ptr{Cvoid}, Cint, Ptr{Cint}),
          display, 1, supported)

    # The scale of the display is the "Xft.dpi" setting, relative to 96.
    scale = 1.0
    dpi = ccall((:XGetDefault, libX11), Cstring, (Ptr{Cvoid}, Cstring, Cstring), display, "Xft", "dpi")
    if dpi != C_NULL
        value = tryparse(Float64, unsafe_string(dpi))
        value !== nothing && 48 <= value <= 960 && (scale = value / 96)
    end

    helper = ccall((:XCreateSimpleWindow, libX11), XID,
                   (Ptr{Cvoid}, XID, Cint, Cint, Cuint, Cuint, Cuint, Culong, Culong),
                   display, root, -10, -10, 1, 1, 0, 0, 0)
    ccall((:XSelectInput, libX11), Cint, (Ptr{Cvoid}, XID, Clong), display, helper,
          X_PropertyChangeMask)

    input_method, input_style, font_set = _x11_open_input_method(display)
    vulkan_display = ccall((:XOpenDisplay, libX11), Ptr{Cvoid}, (Ptr{Cvoid},), C_NULL)
    vulkan_display == C_NULL && error("could not connect to the X server a second time, for drawing")

    return X11Backend(display, ccall((:XConnectionNumber, libX11), Cint, (Ptr{Cvoid},), display),
        pipe[1], pipe[2], root, helper, scale, vulkan_display, input_method, input_style, font_set,
        Dict{XID,X11Window}(), zeros(XID, length(instances(Cursor))),
        _x11_find_xinput(display), -1, X11Scroller[],
        zeros(UInt8, 192), zeros(UInt8, 192), zeros(UInt8, 256), "", "", false, XID(0), XID(0),
        XID(0), 0, false, XAtom(0), XAtom(0), (NaN, NaN),
        _x11_atom(display, "WM_PROTOCOLS"), _x11_atom(display, "WM_DELETE_WINDOW"),
        _x11_atom(display, "_NET_WM_NAME"), _x11_atom(display, "_NET_WM_STATE"),
        _x11_atom(display, "_NET_WM_STATE_HIDDEN"), _x11_atom(display, "_NET_WM_SYNC_REQUEST"),
        _x11_atom(display, "_NET_WM_SYNC_REQUEST_COUNTER"), _x11_has_sync(display),
        _x11_atom(display, "UTF8_STRING"),
        _x11_atom(display, "CLIPBOARD"), _x11_atom(display, "TARGETS"),
        _x11_atom(display, "INCR"), _x11_atom(display, "FRONTPANE_TRANSFER"), X11DndAtoms(display))
end

_vulkan_extensions(::X11Backend) = ["VK_KHR_surface", "VK_KHR_xlib_surface"]

# The double-click settings are the XSETTINGS `Net/DoubleClickTime` (in
# milliseconds) and `Net/DoubleClickDistance` (in pixels: X's, which are
# `backend.scale` times the units of the scale), which the settings daemon of GNOME or Plasma, or xsettingsd,
# publishes: the property `_XSETTINGS_SETTINGS` of the window that owns the
# selection `_XSETTINGS_S<screen>`.
function _double_click(backend::X11Backend)
    display = backend.display
    screen = ccall((:XDefaultScreen, libX11), Cint, (Ptr{Cvoid},), display)
    owner = ccall((:XGetSelectionOwner, libX11), XID, (Ptr{Cvoid}, XAtom),
                  display, _x11_atom(display, "_XSETTINGS_S$screen"))
    settings = Dict{String,Int32}()
    if owner != 0
        property = _x11_atom(display, "_XSETTINGS_SETTINGS")
        type, format = Ref{XAtom}(0), Ref{Cint}(0)
        count, remaining = Ref{Culong}(0), Ref{Culong}(0)
        data = Ref{Ptr{UInt8}}(C_NULL)
        # If the owner has just gone, this fails and leaves `data` empty.
        ccall((:XGetWindowProperty, libX11), Cint,
              (Ptr{Cvoid}, XID, XAtom, Clong, Clong, Cint, XAtom,
               Ptr{XAtom}, Ptr{Cint}, Ptr{Culong}, Ptr{Culong}, Ptr{Ptr{UInt8}}),
              display, owner, property, 0, 65536, 0, 0, type, format, count, remaining, data)
        if data[] != C_NULL
            format[] == 8 && (settings = _xsettings_integers(unsafe_wrap(Array, data[], Int(count[]))))
            ccall((:XFree, libX11), Cint, (Ptr{Cvoid},), data[])
        end
    end
    milliseconds = get(settings, "Net/DoubleClickTime", Int32(0))
    pixels = get(settings, "Net/DoubleClickDistance", Int32(-1))
    return (milliseconds > 0 ? Int64(milliseconds) * 1_000_000 : DOUBLE_CLICK_TIME,
            pixels >= 0 ? pixels / backend.scale : DOUBLE_CLICK_DISTANCE)
end

# The settings of type integer in an `_XSETTINGS_SETTINGS` property, by name.
# It is: the byte order (0 for least significant byte first), 3 bytes of
# padding, a 4-byte serial and the number of settings, then each setting: its
# type (0 integer, 1 string, 2 color), a byte of padding, the length of its
# name in 2 bytes, the name padded to 4 bytes, a 4-byte serial and the value:
# 4 bytes for an integer, a 4-byte length and the text padded to 4 bytes for a
# string, 4 times 2 bytes for a color.
function _xsettings_integers(bytes::AbstractVector{UInt8})
    found = Dict{String,Int32}()
    length(bytes) >= 12 || return found
    little = bytes[1] == 0x00
    function number(at, size)       # unsigned, of `size` bytes from `at`
        value = UInt32(0)
        for i in 0:size-1
            value = value << 8 | bytes[little ? at + size - 1 - i : at + i]
        end
        return value
    end
    padded(n) = (n + 3) & ~3
    at = 13
    for _ in 1:number(9, 4)
        at + 3 <= length(bytes) || break
        type, name_length = bytes[at], Int(number(at + 2, 2))
        name_at = at + 4
        at = name_at + padded(name_length) + 4
        if type == 0x00
            at + 3 <= length(bytes) || break
            found[String(bytes[name_at:name_at+name_length-1])] = reinterpret(Int32, number(at, 4))
            at += 4
        elseif type == 0x01
            at + 3 <= length(bytes) || break
            at += 4 + padded(Int(number(at, 4)))
        elseif type == 0x02
            at += 8
        else
            break
        end
    end
    return found
end
_event_descriptor(backend::X11Backend) = Int(backend.connection)
# Nothing but the server makes work here, except what is tried again until
# it takes: see `_process_events!`.
_x11_retrying(backend::X11Backend) = _x11_awaiting_frames(backend) || _x11_lock_pending(backend)
_next_deadline(backend::X11Backend) = _x11_retrying(backend) ? time_ns() + 10_000_000 : typemax(UInt64)

function _stop!(backend::X11Backend, platform::Platform)
    backend.input_method == C_NULL ||
        ccall((:XCloseIM, libX11), Cint, (Ptr{Cvoid},), backend.input_method)
    ccall((:XDestroyWindow, libX11), Cint, (Ptr{Cvoid}, XID), backend.display, backend.helper)
    ccall((:XCloseDisplay, libX11), Cint, (Ptr{Cvoid},), backend.vulkan_display)
    ccall((:XCloseDisplay, libX11), Cint, (Ptr{Cvoid},), backend.display)
    ccall(:close, Cint, (Cint,), backend.wake_read)
    ccall(:close, Cint, (Cint,), backend.wake_write)
    return
end

# May be called from any thread. A full pipe means a wake is already on its way.
function _wake(backend::X11Backend)
    byte = Ref{UInt8}(1)
    ccall(:write, Cssize_t, (Cint, Ptr{UInt8}, Csize_t), backend.wake_write, byte, 1)
    return
end

# ---------------------------------------------------------------------------
# Text input.
#
# Key presses become text through an "input method". The one built into Xlib
# handles the keyboard layout, dead keys and compose sequences. A separate
# program, for languages such as Chinese, Japanese and Korean, can take its
# place; it shows what is being composed in a window of its own, which it puts
# at the caret if it is of the kind that can be told where the caret is.

function _x11_open_input_method(display::Ptr{Cvoid})
    # Xlib reads the user's locale to choose the input method. An empty
    # string means "from the environment"; 0 is LC_CTYPE, which is all we set.
    locale = ccall(:setlocale, Cstring, (Cint, Cstring), 0, "")
    if locale == C_NULL || ccall((:XSupportsLocale, libX11), Cint, ()) == 0
        ccall(:setlocale, Cstring, (Cint, Cstring), 0, "C")
    end
    ccall((:XSetLocaleModifiers, libX11), Cstring, (Cstring,), "")
    method = ccall((:XOpenIM, libX11), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
                   display, C_NULL, C_NULL, C_NULL)
    if method == C_NULL
        # No input method program answered: fall back to the built-in one.
        ccall((:XSetLocaleModifiers, libX11), Cstring, (Cstring,), "@im=none")
        method = ccall((:XOpenIM, libX11), Ptr{Cvoid},
                       (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}), display, C_NULL, C_NULL, C_NULL)
    end
    method == C_NULL && return C_NULL, Culong(0), C_NULL

    # Ask which styles it offers. XIMStyles: unsigned short count; XIMStyle *styles.
    positions = false
    styles = Ref{Ptr{Cvoid}}(C_NULL)
    @ccall libX11.XGetIMValues(method::Ptr{Cvoid};
        XNQueryInputStyle::Cstring, styles::Ptr{Ptr{Cvoid}}, C_NULL::Ptr{Cvoid})::Cstring
    if styles[] != C_NULL
        count = unsafe_load(Ptr{UInt16}(styles[]))
        list = unsafe_load(Ptr{Ptr{Culong}}(styles[] + 8))
        for i in 1:count
            unsafe_load(list, i) == (XIMPreeditPosition | XIMStatusNothing) && (positions = true)
        end
        ccall((:XFree, libX11), Cint, (Ptr{Cvoid},), styles[])
    end
    font_set = C_NULL
    if positions
        # That style insists on being given a font, although nothing is drawn with it.
        missing_list, missing_count, default = Ref{Ptr{Cvoid}}(C_NULL), Ref{Cint}(0), Ref{Cstring}(C_NULL)
        font_set = ccall((:XCreateFontSet, libX11), Ptr{Cvoid},
                         (Ptr{Cvoid}, Cstring, Ptr{Ptr{Cvoid}}, Ptr{Cint}, Ptr{Cstring}),
                         display, "-*-*-*-R-Normal--14-*-*-*-*-*-*-*,*", missing_list, missing_count, default)
        missing_list[] == C_NULL ||
            ccall((:XFreeStringList, libX11), Cvoid, (Ptr{Cvoid},), missing_list[])
        font_set == C_NULL && (positions = false)
    end
    style = (positions ? XIMPreeditPosition : XIMPreeditNothing) | XIMStatusNothing
    return method, style, font_set
end

function _x11_create_input_context(backend::X11Backend, id::XID)
    backend.input_method == C_NULL && return C_NULL, false
    display = backend.display
    if backend.input_style & XIMPreeditPosition != 0
        context = _x11_with_spot((Int16(0), Int16(0)), backend.font_set) do attributes
            @ccall libX11.XCreateIC(backend.input_method::Ptr{Cvoid};
                XNInputStyle::Cstring, backend.input_style::Culong,
                XNClientWindow::Cstring, id::XID, XNFocusWindow::Cstring, id::XID,
                XNPreeditAttributes::Cstring, attributes::Ptr{Cvoid}, C_NULL::Ptr{Cvoid})::Ptr{Cvoid}
        end
        context == C_NULL || return context, true
    end
    # The style every input method has: it shows what is composed where it likes.
    context = @ccall libX11.XCreateIC(backend.input_method::Ptr{Cvoid};
        XNInputStyle::Cstring, (XIMPreeditNothing | XIMStatusNothing)::Culong,
        XNClientWindow::Cstring, id::XID, XNFocusWindow::Cstring, id::XID, C_NULL::Ptr{Cvoid})::Ptr{Cvoid}
    return context, false
end

# Call `f` with a list of preedit attributes that puts the text being composed
# at `spot`, an XPoint, and gives the font set unless it is null. The list
# holds the address of the point, which is only read when `f` hands the list
# on, so the point is kept alive until `f` returns.
function _x11_with_spot(f::F, spot::NTuple{2,Int16}, font_set::Ptr{Cvoid} = C_NULL) where {F}
    point = Ref(spot)
    converted = Base.cconvert(Ptr{NTuple{2,Int16}}, point)
    return GC.@preserve converted begin
        address = Base.unsafe_convert(Ptr{NTuple{2,Int16}}, converted)
        attributes = font_set == C_NULL ?
            @ccall(libX11.XVaCreateNestedList(0::Cint; XNSpotLocation::Cstring, address::Ptr{NTuple{2,Int16}},
                                              C_NULL::Ptr{Cvoid})::Ptr{Cvoid}) :
            @ccall(libX11.XVaCreateNestedList(0::Cint; XNSpotLocation::Cstring, address::Ptr{NTuple{2,Int16}},
                                              XNFontSet::Cstring, font_set::Ptr{Cvoid}, C_NULL::Ptr{Cvoid})::Ptr{Cvoid})
        try
            f(attributes)
        finally
            ccall((:XFree, libX11), Cint, (Ptr{Cvoid},), attributes)
        end
    end
end

function _set_text_input!(backend::X11Backend, handle::Ptr{Cvoid}, inbox::Inbox, active::Bool,
                          caret::NTuple{4,Float64})
    window = get(backend.windows, _window_id(handle), nothing)
    window === nothing && return
    (active && window.positions_preedit && caret != window.caret) || return
    window.caret = caret
    # The spot is where the text being composed starts: the caret, on the baseline.
    clamp16(value) = Int16(clamp(round(value), -32768, 32767))
    _x11_with_spot((clamp16(caret[1]), clamp16(caret[2] + caret[4]))) do attributes
        @ccall libX11.XSetICValues(window.input_context::Ptr{Cvoid};
            XNPreeditAttributes::Cstring, attributes::Ptr{Cvoid}, C_NULL::Ptr{Cvoid})::Cstring
    end
    ccall((:XFlush, libX11), Cint, (Ptr{Cvoid},), backend.display)
    return
end

# ---------------------------------------------------------------------------
# Windows.

function _create_window!(backend::X11Backend, platform::Platform, request::Request)
    display = backend.display
    # X measures in pixels; the size asked for is in units of the display scale.
    width = max(1, round(Int, request.width * backend.scale))
    height = max(1, round(Int, request.height * backend.scale))
    id = ccall((:XCreateSimpleWindow, libX11), XID,
               (Ptr{Cvoid}, XID, Cint, Cint, Cuint, Cuint, Cuint, Culong, Culong),
               display, backend.root, 0, 0, width, height, 0, 0, 0)
    id == 0 && error("could not create a window")
    # No background: the server would paint it before every frame of ours,
    # which shows as flicker while the window is resized.
    ccall((:XSetWindowBackgroundPixmap, libX11), Cint, (Ptr{Cvoid}, XID, XID), display, id, 0)
    if backend.xinput != 0
        # Buttons and motion from the XInput extension, for every pointer.
        _x11_select_events(display, id,
            UInt8[1 << XI_DeviceChanged | 1 << XI_ButtonPress | 1 << XI_ButtonRelease | 1 << XI_Motion])
    end
    ccall((:XSelectInput, libX11), Cint, (Ptr{Cvoid}, XID, Clong), display, id,
          backend.xinput != 0 ? X_EVENT_MASK : X_EVENT_MASK | X_POINTER_MASK)
    # Ask to be told when the user closes the window, instead of being cut off.
    # Also offer to resize in step with the window manager, where that is possible.
    sync_counter = backend.sync ? ccall((:XSyncCreateCounter, libXext), XID, (Ptr{Cvoid}, XSyncValue),
                                        display, XSyncValue(0, 0)) : XID(0)
    protocols = sync_counter != 0 ? [backend.wm_delete_window, backend.net_wm_sync_request] :
                                    [backend.wm_delete_window]
    ccall((:XSetWMProtocols, libX11), Cint, (Ptr{Cvoid}, XID, Ptr{XAtom}, Cint),
          display, id, protocols, length(protocols))
    if sync_counter != 0
        # A CARDINAL (atom 6) of 32 bits, which Xlib takes as a C long.
        counter = Ref(Culong(sync_counter))
        ccall((:XChangeProperty, libX11), Cint,
              (Ptr{Cvoid}, XID, XAtom, XAtom, Cint, Cint, Ptr{Culong}, Cint),
              display, id, backend.net_wm_sync_request_counter, 6, 32, 0, counter, 1)
    end
    title = request.title
    ccall((:XStoreName, libX11), Cint, (Ptr{Cvoid}, XID, Cstring), display, id, title)
    ccall((:XChangeProperty, libX11), Cint,
          (Ptr{Cvoid}, XID, XAtom, XAtom, Cint, Cint, Ptr{UInt8}, Cint),
          display, id, backend.net_wm_name, backend.utf8_string, 8, 0, title, sizeof(title))
    # Things can be dropped on it: the version of XDND it speaks, an ATOM (atom 4).
    version = Ref(Culong(X11_XDND_VERSION))
    ccall((:XChangeProperty, libX11), Cint,
          (Ptr{Cvoid}, XID, XAtom, XAtom, Cint, Cint, Ptr{Culong}, Cint),
          display, id, backend.xdnd.aware, 4, 32, 0, version, 1)
    # WM_CLASS (atom 67, a STRING, atom 31): what desktops group windows by.
    class = "frontpane\0FrontPane\0"
    ccall((:XChangeProperty, libX11), Cint,
          (Ptr{Cvoid}, XID, XAtom, XAtom, Cint, Cint, Ptr{UInt8}, Cint),
          display, id, 67, 31, 8, 0, class, sizeof(class))
    isempty(request.icon) || _x11_set_icon(display, id, request.icon)
    if request.maximized
        # Window managers take up the state a window has when it is mapped.
        # The size it was made with is the one it goes back to.
        states = Culong[_x11_atom(display, "_NET_WM_STATE_MAXIMIZED_VERT"),
                        _x11_atom(display, "_NET_WM_STATE_MAXIMIZED_HORZ")]
        ccall((:XChangeProperty, libX11), Cint,
              (Ptr{Cvoid}, XID, XAtom, XAtom, Cint, Cint, Ptr{Culong}, Cint),
              display, id, backend.net_wm_state, 4, 32, 0, states, length(states))  # ATOM is atom 4
    end

    inbox = request.inbox::Inbox
    @atomic inbox.framebuffer = _pack_size(width, height)
    @atomic inbox.scale = backend.scale
    context, positions = _x11_create_input_context(backend, id)
    backend.windows[id] = X11Window(id, inbox, context, positions, (NaN, NaN, NaN, NaN),
                                    (NaN, NaN), true, false, false, sync_counter, -1, 0, 0, 0, zeros(Culong, 256),
                                    zeros(Culong, 256),
                                    false, false, (NaN, NaN), false, 0)
    # Without this the window shows whatever pointer the screen behind it has.
    _set_cursor!(backend, _handle(id), Cursors.arrow)
    ccall((:XMapWindow, libX11), Cint, (Ptr{Cvoid}, XID), display, id)
    ccall((:XFlush, libX11), Cint, (Ptr{Cvoid},), display)
    request.handle = _handle(id)
    return
end

# _NET_WM_ICON: CARDINALs (atom 6) of 32 bits, which Xlib takes as C longs:
# for each image the width, the height, then each pixel as 0xAARRGGBB, with
# straight alpha, the top row first. Window managers pick from them, and
# scale to the sizes they show. They go in one request, so the largest
# images are left out of one that would be too long for the server.
function _x11_set_icon(display::Ptr{Cvoid}, id::XID, images::Vector{Matrix{RGBA{N0f8}}})
    longest = ccall((:XExtendedMaxRequestSize, libX11), Clong, (Ptr{Cvoid},), display)
    longest == 0 && (longest = ccall((:XMaxRequestSize, libX11), Clong, (Ptr{Cvoid},), display))
    data = Culong[]
    for pixels in images                        # the smallest first
        height, width = size(pixels)
        length(data) + 2 + width * height + 8 <= longest || break    # 8: the request's own words
        push!(data, width, height)
        for y in 1:height, x in 1:width
            color = pixels[y, x]
            push!(data, Culong(reinterpret(color.alpha)) << 24 | Culong(reinterpret(color.r)) << 16 |
                        Culong(reinterpret(color.g)) << 8 | Culong(reinterpret(color.b)))
        end
    end
    isempty(data) && return
    ccall((:XChangeProperty, libX11), Cint,
          (Ptr{Cvoid}, XID, XAtom, XAtom, Cint, Cint, Ptr{Culong}, Cint),
          display, id, _x11_atom(display, "_NET_WM_ICON"), 6, 32, 0, data, length(data))
    return
end

function _destroy_window!(backend::X11Backend, platform::Platform, handle::Ptr{Cvoid})
    id = _window_id(handle)
    window = pop!(backend.windows, id, nothing)
    window === nothing && return
    # The server lets go of the pointer when its window goes, but not of the
    # mouse's raw motion.
    window.locked && _x11_unlock!(backend, window)
    window.input_context == C_NULL ||
        ccall((:XDestroyIC, libX11), Cvoid, (Ptr{Cvoid},), window.input_context)
    window.sync_counter == 0 ||
        ccall((:XSyncDestroyCounter, libXext), Cint, (Ptr{Cvoid}, XID), backend.display, window.sync_counter)
    ccall((:XDestroyWindow, libX11), Cint, (Ptr{Cvoid}, XID), backend.display, id)
    ccall((:XFlush, libX11), Cint, (Ptr{Cvoid},), backend.display)
    return
end

# Vulkan gets a connection to the server of its own to draw into the window
# over. Whoever reads from a connection takes in everything that has arrived
# on it, and a graphics driver reads from its connection on threads of its own
# while frames are shown: over ours it would take in input too, which would
# then wait inside Xlib, where watching the connection does not find it. This
# way nobody else reads from ours, and it is readable exactly when there is
# something for us. A window is the server's, so any connection can draw into
# it, once the server has heard of it: hence the XSync.
function _create_surface!(backend::X11Backend, request::Request)
    ccall((:XSync, libX11), Cint, (Ptr{Cvoid}, Cint), backend.display, 0)
    return _vk_create_surface!(request, vkCreateXlibSurfaceKHR,
        @vkstruct VkXlibSurfaceCreateInfoKHR(dpy = backend.vulkan_display, window = _window_id(request.handle)))
end

# A frame of the software renderer is put into the window as an image. Its
# pixels are 32 bits, B G R and a byte the server does not look at, which is
# how a 24-bit TrueColor window takes them from a little-endian client. The
# window has the screen's default visual, as `_create_window!` makes it.
# XSync waits for the server to have taken the frame; X says nothing about
# when it reaches the screen, so `_pace_shown!` is not defined here.
function _show_pixels!(backend::X11Backend, request::Request)
    id = _window_id(request.handle)
    haskey(backend.windows, id) || return
    display = backend.display
    screen = ccall((:XDefaultScreen, libX11), Cint, (Ptr{Cvoid},), display)
    visual = ccall((:XDefaultVisual, libX11), Ptr{Cvoid}, (Ptr{Cvoid}, Cint), display, screen)
    depth = ccall((:XDefaultDepth, libX11), Cint, (Ptr{Cvoid}, Cint), display, screen)
    width, height = Cuint(request.width), Cuint(request.height)
    image = ccall((:XCreateImage, libX11), Ptr{Cvoid},
                  (Ptr{Cvoid}, Ptr{Cvoid}, Cuint, Cint, Cint, Ptr{Cvoid}, Cuint, Cuint, Cint, Cint),
                  display, visual, depth, 2, 0, request.pixels, width, height, 32, 4 * width)   # ZPixmap
    if image == C_NULL
        request.error = "could not make an image of the frame to show"
        return
    end
    # The XImage: bits_per_pixel at 48, then the red, green and blue masks.
    layout = (unsafe_load(Ptr{Cint}(image + 48)), unsafe_load(Ptr{Culong}(image + 56)),
              unsafe_load(Ptr{Culong}(image + 64)), unsafe_load(Ptr{Culong}(image + 72)))
    if layout == (32, 0xff0000, 0x00ff00, 0x0000ff)
        unsafe_store!(Ptr{Cint}(image + 24), 0)         # byte_order: LSBFirst, as the pixels are
        gc = ccall((:XDefaultGC, libX11), Ptr{Cvoid}, (Ptr{Cvoid}, Cint), display, screen)
        ccall((:XPutImage, libX11), Cint,
              (Ptr{Cvoid}, XID, Ptr{Cvoid}, Ptr{Cvoid}, Cint, Cint, Cint, Cint, Cuint, Cuint),
              display, id, gc, image, 0, 0, 0, 0, width, height)
    else
        request.error = "the X server's windows take pixels in a layout the software renderer " *
                        "does not draw ($(layout[1]) bits)"
    end
    # The pixels are not Xlib's to free, only the XImage around them.
    unsafe_store!(Ptr{Ptr{Cvoid}}(image + 16), C_NULL)
    ccall((:XFree, libX11), Cint, (Ptr{Cvoid},), image)
    ccall((:XSync, libX11), Cint, (Ptr{Cvoid}, Cint), display, 0)
    return
end

# Nothing else keeps finished frames from waiting in the driver's queue: X11
# does not say when it is ready for the next one, as Wayland does.
_paced_by_driver(::X11Backend) = true

# Names in the cursor theme, then the shape in the classic cursor font to fall back on.
const X11_CURSORS = (
    (("default", "left_ptr"), 68),              # arrow
    (("text", "xterm"), 152),                   # text
    (("pointer", "hand2"), 60),                 # hand
    (("crosshair",), 34),                       # crosshair
    (("ew-resize", "sb_h_double_arrow"), 108),  # resize_horizontal
    (("ns-resize", "sb_v_double_arrow"), 116),  # resize_vertical
)
@assert length(X11_CURSORS) == length(instances(Cursor))

# The cursor library that comes with FrontPane knows which theme and size
# the user has chosen, but looks for themes where the machine it was built on
# kept them, finds nothing, and would settle for the small black pointers
# built into X. So the theme's files are found here, the way the library does
# it on a system of its own: in the usual directories, following a theme to
# the themes it inherits from.
function _x11_cursor_directories()
    custom = get(ENV, "XCURSOR_PATH", "")
    isempty(custom) || return String[expanduser(String(path)) for path in split(custom, ':'; keepempty = false)]
    home = homedir()
    directories = String[joinpath(get(ENV, "XDG_DATA_HOME", joinpath(home, ".local", "share")), "icons"),
                         joinpath(home, ".icons")]
    for data in split(get(ENV, "XDG_DATA_DIRS", "/usr/local/share:/usr/share"), ':'; keepempty = false)
        push!(directories, joinpath(String(data), "icons"))
    end
    push!(directories, "/usr/share/pixmaps")
    return directories
end

# The themes a theme falls back on: the `Inherits` line of its index file.
function _x11_theme_parents(index::String)
    parents = String[]
    for line in eachline(index)
        startswith(line, "Inherits") || continue
        position = findfirst('=', line)
        position === nothing && continue
        for name in split(line[nextind(line, position):end], (',', ';', ':'); keepempty = false)
            push!(parents, String(strip(name)))
        end
    end
    return parents
end

function _x11_find_cursor(directories::Vector{String}, theme::String, names, seen::Vector{String})
    (theme in seen || length(seen) >= 16) && return ""
    push!(seen, theme)
    parents = String[]
    for directory in directories
        for name in names
            file = joinpath(directory, theme, "cursors", name)
            isfile(file) && return file
        end
        index = joinpath(directory, theme, "index.theme")
        isempty(parents) && isfile(index) && append!(parents, _x11_theme_parents(index))
    end
    for parent in parents
        file = _x11_find_cursor(directories, parent, names, seen)
        isempty(file) || return file
    end
    return ""
end

# The file of the first of `names` that the user's cursor theme has, or "".
function _x11_cursor_file(display::Ptr{Cvoid}, names)
    try
        chosen = ccall((:XcursorGetTheme, libXcursor), Cstring, (Ptr{Cvoid},), display)
        theme = chosen == C_NULL ? "default" : unsafe_string(chosen)
        directories = _x11_cursor_directories()
        seen = String[]
        file = _x11_find_cursor(directories, theme, names, seen)
        isempty(file) && (file = _x11_find_cursor(directories, "default", names, seen))
        return file
    catch
        return ""
    end
end

function _set_cursor!(backend::X11Backend, handle::Ptr{Cvoid}, cursor::Cursor)
    index = Int(cursor) + 1
    if backend.cursors[index] == 0
        names, shape = X11_CURSORS[index]
        id = XID(0)
        # The pointer of the user's theme, at the user's size.
        file = _x11_cursor_file(backend.display, names)
        isempty(file) || (id = ccall((:XcursorFilenameLoadCursor, libXcursor), XID,
                                     (Ptr{Cvoid}, Cstring), backend.display, file))
        for name in names
            id != 0 && break
            id = ccall((:XcursorLibraryLoadCursor, libXcursor), XID, (Ptr{Cvoid}, Cstring),
                       backend.display, name)
        end
        id == 0 && (id = ccall((:XCreateFontCursor, libX11), XID, (Ptr{Cvoid}, Cuint),
                               backend.display, shape))
        backend.cursors[index] = id
    end
    ccall((:XDefineCursor, libX11), Cint, (Ptr{Cvoid}, XID, XID),
          backend.display, _window_id(handle), backend.cursors[index])
    ccall((:XFlush, libX11), Cint, (Ptr{Cvoid},), backend.display)
    return
end

# ---------------------------------------------------------------------------
# Events.

# Sleep until the server has sent something or `_wake` was called.
function _x11_wait(backend::X11Backend, timeout_ms::Integer)
    # Xlib may already have read events that are waiting to be handled.
    ccall((:XPending, libX11), Cint, (Ptr{Cvoid},), backend.display) > 0 && return true
    fds = Ref((backend.connection, Int16(1), Int16(0), backend.wake_read, Int16(1), Int16(0)))
    ready = @ccall gc_safe = true poll(fds::Ptr{Cvoid}, 2::Culong, timeout_ms::Cint)::Cint
    # Empty the pipe, so that the next wait blocks again.
    buffer = backend.text
    while ccall(:read, Cssize_t, (Cint, Ptr{UInt8}, Csize_t), backend.wake_read, buffer, length(buffer)) > 0
    end
    return ready > 0
end

function _process_events!(backend::X11Backend, platform::Platform; block::Bool)
    # While a window manager is waiting for an answer, or the mouse is waiting
    # to be locked (see `_x11_retry_locks!`), look often; otherwise sleep
    # until there is something.
    block && _x11_wait(backend, _x11_retrying(backend) ? 10 : -1)
    display = backend.display
    event = backend.event
    while ccall((:XPending, libX11), Cint, (Ptr{Cvoid},), display) > 0
        ccall((:XNextEvent, libX11), Cint, (Ptr{Cvoid}, Ptr{UInt8}), display, event)
        # Every event is offered to the input method first. One it takes for
        # itself is not ours to act on, except that the key still went down.
        filtered = ccall((:XFilterEvent, libX11), Cint, (Ptr{UInt8}, XID), event, 0) != 0
        try
            if _field(event, Cint, 0) == X_GenericEvent
                # An event of an extension: its contents are fetched separately.
                if backend.xinput != 0 && _field(event, Cint, 32) == backend.xinput &&
                   ccall((:XGetEventData, libX11), Cint, (Ptr{Cvoid}, Ptr{UInt8}), display, event) != 0
                    try
                        _x11_xinput_event!(backend, _field(event, Cint, 36), _field(event, Ptr{Cvoid}, 48))
                    finally
                        ccall((:XFreeEventData, libX11), Cvoid, (Ptr{Cvoid}, Ptr{UInt8}), display, event)
                    end
                end
            else
                _x11_handle!(backend, filtered)
            end
        catch
        end
    end
    _x11_acknowledge_frames!(backend)
    _x11_retry_locks!(backend)
    return
end

function _x11_handle!(backend::X11Backend, filtered::Bool)
    event = backend.event
    type = _field(event, Cint, 0)
    id = _field(event, XID, 32)             # the window, for most events
    if type == X_SelectionRequest
        return _x11_answer_selection_request!(backend)
    elseif type == X_SelectionClear
        backend.owns_clipboard = false
        backend.clipboard = ""
        return
    end
    type == X_ConfigureNotify && (id = _field(event, XID, 40))
    window = get(backend.windows, id, nothing)
    window === nothing && return
    inbox = window.inbox

    # A key that the input method takes for itself still went down, and came
    # up: both are told as they come, which is the order they happened in.
    if type == X_KeyPress
        _x11_key!(backend, window, filtered)
    elseif type == X_KeyRelease
        _x11_key_released!(backend, window)
    elseif filtered
        return
    elseif type == X_ButtonPress || type == X_ButtonRelease
        pressed = type == X_ButtonPress
        _x11_mouse_button!(window, Int(_field(event, Cuint, 84)), pressed,
                           Float64(_field(event, Cint, 64)), Float64(_field(event, Cint, 68)))
    elseif type == X_MotionNotify || type == X_EnterNotify
        window.mouse = (Float64(_field(event, Cint, 64)), Float64(_field(event, Cint, 68)))
        _post!(inbox, EventTags.motion; x = window.mouse[1], y = window.mouse[2])
        # What a wheel did while the mouse was elsewhere is not for this window.
        type == X_EnterNotify && _x11_forget_scroll_positions!(backend)
    elseif type == X_LeaveNotify
        # Mode 1 and 2 are a pointer grab starting and ending, as when a button
        # is held down: the mouse has not really left.
        if _field(event, Cint, 80) == 0
            window.mouse = (NaN, NaN)
            _post!(inbox, EventTags.motion)
        end
    elseif type == X_FocusIn
        window.input_context == C_NULL ||
            ccall((:XSetICFocus, libX11), Cvoid, (Ptr{Cvoid},), window.input_context)
        if !_x11_grab_focus_change(event)
            window.focused = true
            _post!(inbox, EventTags.focus; state = true)
            window.want_lock && !window.locked && _x11_lock!(backend, window)
        end
    elseif type == X_FocusOut
        window.input_context == C_NULL ||
            ccall((:XUnsetICFocus, libX11), Cvoid, (Ptr{Cvoid},), window.input_context)
        # Releases that happen while another window has the keyboard are never
        # reported, so count everything as released now. That includes the
        # moment the window manager takes the keyboard for itself, as for
        # Alt+Tab, although the window still has it in name.
        lock(inbox.lock)
        held = inbox.buttons
        unlock(inbox.lock)
        for button in held
            _post!(inbox, EventTags.button; button = Int(button), pressed = false)
        end
        if !_x11_grab_focus_change(event)
            window.focused = false
            window.locked && _x11_unlock!(backend, window)
            _post!(inbox, EventTags.focus; state = false)
        end
    elseif type == X_MapNotify || type == X_UnmapNotify
        window.mapped = type == X_MapNotify
        # The server has let go of the pointer of a window that is taken off
        # the screen; usually the window loses the keyboard as well, but not
        # always. Once it is back, `_x11_retry_locks!` locks the mouse again.
        !window.mapped && window.locked && _x11_unlock!(backend, window, false)
        _x11_post_visibility!(window)
    elseif type == X_VisibilityNotify
        window.obscured = _field(event, Cint, 40) == 2      # VisibilityFullyObscured
        _x11_post_visibility!(window)
    elseif type == X_PropertyNotify
        if _field(event, XAtom, 40) == backend.net_wm_state
            window.hidden = _x11_state_hidden(backend, window.id)
            _x11_post_visibility!(window)
        end
    elseif type == X_ConfigureNotify
        width, height = _field(event, Cint, 56), _field(event, Cint, 60)
        # This is the size the window manager is waiting to see drawn.
        window.sync_value >= 0 && (window.sync_size = _pack_size(width, height))
        if _pack_size(width, height) != @atomic inbox.framebuffer
            @atomic inbox.framebuffer = _pack_size(width, height)
            _post!(inbox, EventTags.resize)
        end
    elseif type == X_Expose
        _field(event, Cint, 56) == 0 && _post!(inbox, EventTags.resize)     # the last of a series
    elseif type == X_ClientMessage
        if _field(event, XAtom, 40) == backend.wm_protocols &&
           _field(event, Clong, 56) % XAtom == backend.wm_delete_window
            _post!(inbox, EventTags.close)
        elseif _field(event, XAtom, 40) == backend.wm_protocols &&
               _field(event, Clong, 56) % XAtom == backend.net_wm_sync_request
            # The window manager is about to resize the window, and will wait
            # for the counter to reach this value: 64 bits, sent as two halves.
            window.sync_value = (_field(event, Clong, 80) % UInt32 % Int64) << 32 |
                                (_field(event, Clong, 72) % UInt32 % Int64)
            window.sync_size = 0
            window.sync_frame = 0
        else
            _x11_drag_message!(backend, window)
        end
    end
    return
end

# Whether a FocusIn or FocusOut event is only about a keyboard grab starting
# or ending (mode NotifyGrab, 1, or NotifyUngrab, 2), as when the window
# manager takes the keyboard while Alt+Tab is held: the window keeps the
# keyboard unless a further event says otherwise. XFocusChangeEvent: the window
# at 32, the mode at 40, the detail at 44.
function _x11_grab_focus_change(event::Vector{UInt8})
    mode = _field(event, Cint, 40)
    return mode == 1 || mode == 2
end

# There are three ways a window is said not to be seen, and window managers
# differ in which they use for a minimized window: it is taken off the screen
# ("unmapped"), it is marked hidden, or it is reported as completely covered.
function _x11_post_visibility!(window::X11Window)
    _post!(window.inbox, EventTags.visibility;
           state = window.mapped && !window.obscured && !window.hidden)
    return
end

# Whether the window manager has marked the window as hidden, which is what
# it does to a minimized window: `_NET_WM_STATE` contains `_NET_WM_STATE_HIDDEN`.
function _x11_state_hidden(backend::X11Backend, id::XID)
    type, format = Ref{XAtom}(0), Ref{Cint}(0)
    count, remaining = Ref{Culong}(0), Ref{Culong}(0)
    data = Ref{Ptr{UInt8}}(C_NULL)
    ccall((:XGetWindowProperty, libX11), Cint,
          (Ptr{Cvoid}, XID, XAtom, Clong, Clong, Cint, XAtom,
           Ptr{XAtom}, Ptr{Cint}, Ptr{Culong}, Ptr{Culong}, Ptr{Ptr{UInt8}}),
          backend.display, id, backend.net_wm_state, 0, 64, 0, 4,     # type ATOM is atom 4
          type, format, count, remaining, data)
    data[] == C_NULL && return false
    hidden = false
    if type[] == 4 && format[] == 32
        # Xlib hands over 32-bit items as C longs.
        atoms = Ptr{Culong}(data[])
        for i in 1:Int(count[])
            unsafe_load(atoms, i) == backend.net_wm_state_hidden && (hidden = true)
        end
    end
    ccall((:XFree, libX11), Cint, (Ptr{Cvoid},), data[])
    return hidden
end

function _x11_has_sync(display::Ptr{Cvoid})
    event, error = Ref{Cint}(0), Ref{Cint}(0)
    ccall((:XSyncQueryExtension, libXext), Cint, (Ptr{Cvoid}, Ptr{Cint}, Ptr{Cint}), display, event, error) == 0 &&
        return false
    major, minor = Ref{Cint}(3), Ref{Cint}(0)
    return ccall((:XSyncInitialize, libXext), Cint, (Ptr{Cvoid}, Ptr{Cint}, Ptr{Cint}), display, major, minor) != 0
end

# Resizing in step with the window manager (the `_NET_WM_SYNC_REQUEST`
# protocol). Without it, while the user drags an edge, the window manager
# shows the window at each new size at once, before a frame of that size has
# been drawn, and what is not drawn yet shows as black. With it, the window
# manager says which size comes next, and holds back until it is told that
# the size has been drawn, by a counter reaching the value it named.
#
# The task that draws notes the size of every frame it hands over
# (`inbox.presented`) and wakes this thread, which tells the window manager
# once the frame it is waiting for is among them. A window manager that gets
# no answer goes on after a moment, so an application that is not drawing
# only makes resizing a little slower.
#
# "Handed over" is not "sent": the graphics driver passes frames to the
# server from a thread of its own, a little later. So the answer waits for
# the frame after the first one of the right size, by which time the first
# has gone out, or for a short time if no further frame comes, as with an
# application that only draws when something changes.
const X11_SYNC_PATIENCE_NS = 30_000_000

_x11_awaiting_frames(backend::X11Backend) =
    any(window -> window.sync_value >= 0 && window.sync_size != 0, values(backend.windows))

function _x11_acknowledge_frames!(backend::X11Backend)
    told = false
    for window in values(backend.windows)
        (window.sync_value >= 0 && window.sync_size != 0) || continue
        (@atomic window.inbox.presented) == window.sync_size || continue
        frames = @atomic window.inbox.frames
        if window.sync_frame == 0
            window.sync_frame, window.sync_time = frames, time_ns()
            continue
        end
        (frames > window.sync_frame || time_ns() - window.sync_time > X11_SYNC_PATIENCE_NS) || continue
        value = window.sync_value
        ccall((:XSyncSetCounter, libXext), Cint, (Ptr{Cvoid}, XID, XSyncValue), backend.display,
              window.sync_counter, XSyncValue((value >> 32) % Cint, value % Cuint))
        window.sync_value = -1
        told = true
    end
    told && ccall((:XFlush, libX11), Cint, (Ptr{Cvoid},), backend.display)
    return
end

function _x11_mouse_button!(window::X11Window, number::Int, pressed::Bool, x::Float64, y::Float64)
    inbox = window.inbox
    if (x, y) != window.mouse
        window.mouse = (x, y)
        _post!(inbox, EventTags.motion; x, y)        # where it happened
    end
    if number == 1 || number == 2 || number == 3 || number == 8 || number == 9
        button = number == 1 ? Buttons.mouse_left : number == 2 ? Buttons.mouse_middle :
                 number == 3 ? Buttons.mouse_right : number == 8 ? Buttons.mouse_4 : Buttons.mouse_5
        _post!(inbox, EventTags.button; button = Int(button), pressed)
    elseif pressed && 4 <= number <= 7
        # A wheel that is reported as presses of buttons 4 to 7, one per notch.
        _post!(inbox, EventTags.scroll;
               x = number == 7 ? 1.0 : number == 6 ? -1.0 : 0.0,
               y = number == 4 ? 1.0 : number == 5 ? -1.0 : 0.0)
    end
    return
end

# ---------------------------------------------------------------------------
# The XInput extension, for scrolling in small steps.
#
# The core protocol only knows a wheel as buttons that are pressed once per
# notch. The XInput extension, from version 2.1, also says how far a wheel or
# two fingers on a touchpad have moved, in fractions of a notch. To get that,
# buttons and motion are taken from the extension instead of the core protocol
# (never both, which would report everything twice).

function _x11_find_xinput(display::Ptr{Cvoid})
    opcode, event, error = Ref{Cint}(0), Ref{Cint}(0), Ref{Cint}(0)
    ccall((:XQueryExtension, libX11), Cint, (Ptr{Cvoid}, Cstring, Ptr{Cint}, Ptr{Cint}, Ptr{Cint}),
          display, "XInputExtension", opcode, event, error) == 0 && return Cint(0)
    major, minor = Ref{Cint}(2), Ref{Cint}(1)
    status = ccall((:XIQueryVersion, libXi), Cint, (Ptr{Cvoid}, Ptr{Cint}, Ptr{Cint}), display, major, minor)
    (status == 0 && (major[], minor[]) >= (2, 1)) || return Cint(0)
    return opcode[]
end

# Learn which axes of a device scroll. XIDeviceInfo has the number of classes
# at offset 28 and the array of pointers to them at 32; a scroll class (type 3)
# has the axis number at 8, the direction at 12 and the increment at 16.
function _x11_query_scrollers!(backend::X11Backend, device::Cint)
    empty!(backend.scrollers)
    backend.scroll_device = device
    count = Ref{Cint}(0)
    info = ccall((:XIQueryDevice, libXi), Ptr{Cvoid}, (Ptr{Cvoid}, Cint, Ptr{Cint}),
                 backend.display, device, count)
    info == C_NULL && return
    if count[] >= 1
        classes = unsafe_load(Ptr{Ptr{Ptr{Cvoid}}}(info + 32))
        for i in 1:unsafe_load(Ptr{Cint}(info + 28))
            class = unsafe_load(classes, i)
            unsafe_load(Ptr{Cint}(class)) == 3 || continue
            increment = unsafe_load(Ptr{Cdouble}(class + 16))
            (isfinite(increment) && increment != 0) || continue
            push!(backend.scrollers, X11Scroller(unsafe_load(Ptr{Cint}(class + 8)),
                                                 unsafe_load(Ptr{Cint}(class + 12)) == 1,
                                                 increment, NaN))
        end
    end
    ccall((:XIFreeDeviceInfo, libXi), Cvoid, (Ptr{Cvoid},), info)
    return
end

function _x11_forget_scroll_positions!(backend::X11Backend)
    for scroller in backend.scrollers
        scroller.last = NaN
    end
    return
end

# Handle an XInput event. `data` points to an XIDeviceEvent, of which these
# are the fields read: the device at 48, the button number at 56, the window
# at 72, the position at 104 and 112 (as doubles), flags at 120, and at 144
# the axes that changed: a mask length, a mask with a bit per axis, and the
# values of the axes whose bit is set, in order.
function _x11_xinput_event!(backend::X11Backend, type::Cint, data::Ptr{Cvoid})
    type == XI_RawMotion && return _x11_raw_motion!(backend, data)
    device = unsafe_load(Ptr{Cint}(data + 48))
    if type == XI_DeviceChanged
        # Another physical device took over the pointer; its axes differ.
        _x11_query_scrollers!(backend, device)
        return
    end
    (type == XI_Motion || type == XI_ButtonPress || type == XI_ButtonRelease) || return
    window = get(backend.windows, unsafe_load(Ptr{XID}(data + 72)), nothing)
    window === nothing && return
    x = unsafe_load(Ptr{Cdouble}(data + 104))
    y = unsafe_load(Ptr{Cdouble}(data + 112))
    if type != XI_Motion
        # A wheel also arrives as made-up button presses, for programs that do
        # not know better; those are marked, and left out here.
        unsafe_load(Ptr{Cint}(data + 120)) & XIPointerEmulated == 0 &&
            _x11_mouse_button!(window, Int(unsafe_load(Ptr{Cint}(data + 56))),
                               type == XI_ButtonPress, x, y)
        return
    end
    if (x, y) != window.mouse
        window.mouse = (x, y)
        _post!(window.inbox, EventTags.motion; x, y)
    end
    device == backend.scroll_device || _x11_query_scrollers!(backend, device)
    isempty(backend.scrollers) && return
    mask_bytes = Int(unsafe_load(Ptr{Cint}(data + 144)))
    mask = unsafe_load(Ptr{Ptr{UInt8}}(data + 152))
    values = unsafe_load(Ptr{Ptr{Cdouble}}(data + 160))
    scroll_x = scroll_y = 0.0
    index = 0                               # of the next value
    for axis in 0:8 * mask_bytes - 1
        unsafe_load(mask, axis >> 3 + 1) >> (axis & 7) & 1 == 1 || continue
        index += 1
        for scroller in backend.scrollers
            scroller.number == axis || continue
            value = unsafe_load(values, index)
            if !isnan(scroller.last)
                moved = (value - scroller.last) / scroller.increment
                # A growing value is the wheel turning toward the user, or to the right.
                scroller.vertical ? (scroll_y -= moved) : (scroll_x += moved)
            end
            scroller.last = value
        end
    end
    (scroll_x != 0 || scroll_y != 0) &&
        _post!(window.inbox, EventTags.scroll; x = scroll_x, y = scroll_y)
    return
end

# An input method takes each key press and then sends it back, so presses
# arrive twice, and releases do too. The time of the press tells the copy from
# a new press: the copy is as old as the newest press of its key that was
# seen, `last`, or a little older, when more presses of the key were read
# before it came back (a key that is held, and a frame that takes long). The
# same goes for releases, with the newest release of the key.
#
# Presses and releases are both posted when they are first seen, not when the
# copy comes: were one posted then and the other not, a key that went down
# after another came up could be told first.
#
# The server counts milliseconds in 32 bits, which start over every 49.7 days,
# so "older" is by less than `X_KEY_COPY_SPAN`. A press that is older by more
# is the count having gone round, or a time that someone made up, and is new.
# Zero is a key that never went down.
const X_KEY_COPY_SPAN = UInt32(60_000)
_x11_key_is_copy(last::Culong, time::Culong) = last != 0 && (last - time) % UInt32 < X_KEY_COPY_SPAN

# A key went down. This posts the button event, and the text it produced.
function _x11_key!(backend::X11Backend, window::X11Window, filtered::Bool)
    event = backend.event
    inbox = window.inbox
    code = Int(_field(event, Cuint, 84))
    time = _field(event, Culong, 56)
    state = _field(event, Cuint, 80)
    button = 0 < code < 256 ? Int(X_KEY_TO_BUTTON[code + 1]) : 0

    # A press is posted once, not again for the copy an input method sends
    # back (see `_x11_key_is_copy`). Only a new press is remembered: a copy
    # that was would make the copy of a later press look new.
    # Code 0 marks an event the input method made up to deliver text.
    if 0 < code < 256 && !_x11_key_is_copy(window.key_times[code + 1], time)
        window.key_times[code + 1] = time
        if button != 0
            lock(inbox.lock)
            repeat = _has(inbox.buttons, button % UInt8)   # still down: the key is repeating
            unlock(inbox.lock)
            _post!(inbox, EventTags.button; button, pressed = true, repeat)
        end
    end
    filtered && return

    # The text, if the press completes any.
    buffer = backend.text
    count = Cint(0)
    if window.input_context != C_NULL
        status = Ref{Cint}(0)
        count = ccall((:Xutf8LookupString, libX11), Cint,
                      (Ptr{Cvoid}, Ptr{UInt8}, Ptr{UInt8}, Cint, Ptr{Culong}, Ptr{Cint}),
                      window.input_context, event, buffer, length(buffer), C_NULL, status)
        if status[] == XBufferOverflow
            resize!(buffer, count + 1)
            count = ccall((:Xutf8LookupString, libX11), Cint,
                          (Ptr{Cvoid}, Ptr{UInt8}, Ptr{UInt8}, Cint, Ptr{Culong}, Ptr{Cint}),
                          window.input_context, event, buffer, length(buffer), C_NULL, status)
        end
        (status[] == XLookupChars || status[] == XLookupBoth) || (count = Cint(0))
    else
        count = ccall((:XLookupString, libX11), Cint,
                      (Ptr{UInt8}, Ptr{UInt8}, Cint, Ptr{Culong}, Ptr{Cvoid}),
                      event, buffer, length(buffer), C_NULL, C_NULL)
    end
    # Control and Alt with a key are commands, not text.
    (count > 0 && state & (X_ControlMask | X_Mod1Mask) == 0) || return
    text = String(buffer[1:count])
    isvalid(text) || return
    text = filter(!iscntrl, text)       # Enter, Tab, Backspace and Escape come as characters too
    isempty(text) || _post!(inbox, EventTags.text; text)
    return
end

function _x11_key_released!(backend::X11Backend, window::X11Window)
    event = backend.event
    code = Int(_field(event, Cuint, 84))
    # Told once, not again for the copy an input method sends back.
    if 0 < code < 256
        time = _field(event, Culong, 56)
        _x11_key_is_copy(window.key_release_times[code + 1], time) && return
        window.key_release_times[code + 1] = time
    end
    # A server that cannot leave them out reports a held key as a release and
    # a press at the same moment, again and again. Such a release is not one.
    display = backend.display
    if ccall((:XEventsQueued, libX11), Cint, (Ptr{Cvoid}, Cint), display, 1) > 0      # QueuedAfterReading
        next = backend.scratch
        ccall((:XPeekEvent, libX11), Cint, (Ptr{Cvoid}, Ptr{UInt8}), display, next)
        if _field(next, Cint, 0) == X_KeyPress && _field(next, XID, 32) == window.id &&
           _field(next, Cuint, 84) == code && _field(next, Culong, 56) - _field(event, Culong, 56) < 20
            return
        end
    end
    button = 0 < code < 256 ? Int(X_KEY_TO_BUTTON[code + 1]) : 0
    button == 0 || _post!(window.inbox, EventTags.button; button, pressed = false)
    return
end

# ---------------------------------------------------------------------------
# Locking the mouse (see "Locking the mouse" in platform.jl).
#
# The pointer is grabbed: confined to the window, with every button going to
# it, and an invisible pointer in place of the window's own for as long as the
# grab lasts. The window's own pointer is never changed, so it is back when
# the grab ends. How far the mouse moves comes from the XInput extension's raw
# motion, which reports what the device did, before the pointer was
# accelerated or stopped at the edge of the window, and which goes to the root
# window whoever has the pointer (from XInput 2.1, which `_x11_find_xinput`
# insists on). Without the extension the lock never takes effect: there would
# be nothing to report the movement with.
#
# A grab takes the pointer from XInput events: while it lasts, buttons and the
# wheel arrive as core events for the window, which `_x11_handle!` turns into
# the same button and scroll events (the wheel as whole notches only).
#
# Under Xwayland, a grab with an invisible pointer becomes a Wayland pointer
# lock or confinement, and raw motion the compositor's relative motion.

const X11_LOCK_RETRY_NS = 20_000_000

function _set_mouse_lock!(backend::X11Backend, handle::Ptr{Cvoid}, inbox::Inbox, locked::Bool,
                          at::Tuple{Float64,Float64})
    window = get(backend.windows, _window_id(handle), nothing)
    window === nothing && return
    window.want_lock = locked
    window.lock_at = at
    if locked
        window.focused && !window.locked && _x11_lock!(backend, window)
    else
        window.locked && _x11_unlock!(backend, window)
    end
    return
end

# Try to lock the mouse to the window, which has the keyboard. This can fail,
# for example while the window manager holds the pointer during Alt+Tab or
# while a window is being dragged; `_x11_retry_locks!` tries again.
function _x11_lock!(backend::X11Backend, window::X11Window)
    backend.xinput == 0 && return false
    window.lock_tried = time_ns()
    display = backend.display
    # Only a window with the keyboard holds the lock, so another one that does
    # has missed that it lost the keyboard.
    if backend.locked_window != 0 && backend.locked_window != window.id
        other = get(backend.windows, backend.locked_window, nothing)
        other === nothing ? (backend.locked_window = 0) : _x11_unlock!(backend, other)
    end
    # Not `owner_events`, so that every button event goes to the window,
    # whatever window the pointer is over; modes GrabModeAsync (1), so that
    # nothing is held up; no motion events, as those are positions, which are
    # not posted while locked. A grab on a window that the pointer is outside
    # of moves the pointer into it. Time CurrentTime (0).
    status = ccall((:XGrabPointer, libX11), Cint,
                   (Ptr{Cvoid}, XID, Cint, Cuint, Cint, Cint, XID, XID, Culong),
                   display, window.id, 0, X_BUTTON_MASK, 1, 1, window.id,
                   _x11_blank_cursor(backend), 0)
    # 0 is GrabSuccess; the others say that someone else has the pointer or
    # that the window is not on the screen.
    status == 0 || return false
    _x11_select_raw_motion(backend, true)
    backend.locked_window = window.id
    window.locked = true
    ccall((:XFlush, libX11), Cint, (Ptr{Cvoid},), display)
    _set_locked!(window.inbox, true)
    return true
end

# Let go of the pointer and, with `warp`, put it back where it was when the
# lock was asked for.
function _x11_unlock!(backend::X11Backend, window::X11Window, warp::Bool = true)
    display = backend.display
    # Moved while still grabbed: Xwayland only moves the pointer while it is
    # invisible and confined, when it tells the compositor where to put it on
    # release.
    x, y = window.lock_at
    if warp && isfinite(x) && isfinite(y)
        ccall((:XWarpPointer, libX11), Cint,
              (Ptr{Cvoid}, XID, XID, Cint, Cint, Cuint, Cuint, Cint, Cint),
              display, 0, window.id, 0, 0, 0, 0,
              round(Cint, clamp(x, -32768, 32767)), round(Cint, clamp(y, -32768, 32767)))
        window.mouse = (x, y)
    end
    ccall((:XUngrabPointer, libX11), Cint, (Ptr{Cvoid}, Culong), display, 0)
    window.locked = false
    if backend.locked_window == window.id
        backend.locked_window = 0
        _x11_select_raw_motion(backend, false)
    end
    # A wheel's position was not followed during the grab.
    _x11_forget_scroll_positions!(backend)
    ccall((:XFlush, libX11), Cint, (Ptr{Cvoid},), display)
    _set_locked!(window.inbox, false)
    return
end

# Whether a window waits for the mouse to be locked.
_x11_lock_pending(backend::X11Backend) =
    backend.xinput != 0 &&
    any(window -> window.want_lock && window.focused && !window.locked, values(backend.windows))

# Try again to lock the mouse where that failed. Grabbing asks the server and
# waits for its answer, so not after every event.
function _x11_retry_locks!(backend::X11Backend)
    backend.xinput == 0 && return
    for window in values(backend.windows)
        (window.want_lock && window.focused && !window.locked) || continue
        time_ns() - window.lock_tried >= X11_LOCK_RETRY_NS && _x11_lock!(backend, window)
    end
    return
end

# Select the XInput events of `window` whose bits are set in `mask`, for all
# pointers together (the "master" devices; each physical device reports
# through one, and selecting both would report everything twice).
function _x11_select_events(display::Ptr{Cvoid}, window::XID, mask::Vector{UInt8})
    converted = Base.cconvert(Ptr{UInt8}, mask)
    GC.@preserve converted begin
        # XIEventMask: device, mask length, mask.
        event_mask = Ref((XIAllMasterDevices, Cint(length(mask)), Base.unsafe_convert(Ptr{UInt8}, converted)))
        ccall((:XISelectEvents, libXi), Cint, (Ptr{Cvoid}, XID, Ptr{Cvoid}, Cint), display, window, event_mask, 1)
    end
    return
end

# Start or stop taking raw motion. Event 17 is bit 1 of the third byte.
_x11_select_raw_motion(backend::X11Backend, on::Bool) = _x11_select_events(backend.display, backend.root,
    UInt8[0x00, 0x00, on ? UInt8(1 << (XI_RawMotion - 16)) : 0x00])

# An invisible pointer: one pixel, transparent, as the mask that says which
# pixels are drawn is empty. XColor, for its two colors, is 16 bytes.
function _x11_blank_cursor(backend::X11Backend)
    backend.blank_cursor == 0 || return backend.blank_cursor
    display = backend.display
    data = Ref(0x00)
    pixmap = ccall((:XCreateBitmapFromData, libX11), XID, (Ptr{Cvoid}, XID, Ptr{UInt8}, Cuint, Cuint),
                   display, backend.root, data, 1, 1)
    pixmap == 0 && return XID(0)            # None: the pointer is not hidden
    color = Ref(ZEROS_16)
    backend.blank_cursor = ccall((:XCreatePixmapCursor, libX11), XID,
                                 (Ptr{Cvoid}, XID, XID, Ptr{Cvoid}, Ptr{Cvoid}, Cuint, Cuint),
                                 display, pixmap, pixmap, color, color, 0, 0)
    ccall((:XFreePixmap, libX11), Cint, (Ptr{Cvoid}, XID), display, pixmap)
    return backend.blank_cursor
end

# Raw motion, which has no window: it is for the one with the lock. `data`
# points to an XIRawEvent: the device at 48, then at 64 the axes that changed
# (a mask length, a mask with a bit per axis, and their values after
# acceleration), and at 88 the same values before it. The values are those of
# the axes whose bit is set, in order, so x and y (axes 0 and 1) come first.
function _x11_raw_motion!(backend::X11Backend, data::Ptr{Cvoid})
    window = get(backend.windows, backend.locked_window, nothing)
    (window === nothing || !window.locked) && return
    unsafe_load(Ptr{Cint}(data + 64)) >= 1 || return
    mask = unsafe_load(unsafe_load(Ptr{Ptr{UInt8}}(data + 72)))
    values = unsafe_load(Ptr{Ptr{Cdouble}}(data + 88))
    dx = dy = 0.0
    index = 0
    mask & 0x01 != 0 && (dx = unsafe_load(values, index += 1))
    mask & 0x02 != 0 && (dy = unsafe_load(values, index += 1))
    (dx != 0 || dy != 0) &&
        _post!(window.inbox, EventTags.motion; x = dx, y = dy, relative = true)
    return
end

# ---------------------------------------------------------------------------
# The clipboard.
#
# X has no clipboard that holds data. A window "owns" the clipboard, and when
# another program pastes, it asks the owner for the contents there and then.
# So copying means becoming the owner and answering such requests for as long
# as we are, and pasting means asking the owner and waiting for the answer.

_set_clipboard!(backend::X11Backend, text::String) = _x11_set_clipboard!(backend, text, "")

_set_clipboard_paths!(backend::X11Backend, paths::Vector{String}, text::String) =
    _x11_set_clipboard!(backend, text, _uri_list(paths))

# Put `text` on the clipboard, or, if `uris` is not empty, files, as a
# "text/uri-list", with `text` for programs that only take text, if any.
function _x11_set_clipboard!(backend::X11Backend, text::String, uris::String)
    backend.clipboard, backend.clipboard_uris = text, uris
    ccall((:XSetSelectionOwner, libX11), Cint, (Ptr{Cvoid}, XAtom, XID, Culong),
          backend.display, backend.clipboard_atom, backend.helper, 0)
    backend.owns_clipboard = ccall((:XGetSelectionOwner, libX11), XID, (Ptr{Cvoid}, XAtom),
                                   backend.display, backend.clipboard_atom) == backend.helper
    ccall((:XFlush, libX11), Cint, (Ptr{Cvoid},), backend.display)
    return
end

# Another program wants what we put on the clipboard.
function _x11_answer_selection_request!(backend::X11Backend)
    event = backend.event
    display = backend.display
    requestor = _field(event, XID, 40)
    selection = _field(event, XAtom, 48)
    target = _field(event, XAtom, 56)
    property = _field(event, XAtom, 64)
    property == 0 && (property = target)        # what old programs mean by "none"
    answered = XAtom(0)
    if selection == backend.clipboard_atom && backend.owns_clipboard
        uris = backend.clipboard_uris
        files = !isempty(uris)
        as_text = !files || !isempty(backend.clipboard)
        xdnd = backend.xdnd
        # What is asked for, if we have it: text, or files in one of two ways.
        data = target == backend.utf8_string && as_text ? backend.clipboard :
               target == xdnd.uri_list && files ? uris :
               target == xdnd.gnome_files && files ? _gnome_copied_files(uris) : nothing
        if target == backend.targets
            # The formats on offer, as a list of atoms (type ATOM is atom 4).
            formats = XAtom[backend.targets]
            files && push!(formats, xdnd.uri_list, xdnd.gnome_files)
            as_text && push!(formats, backend.utf8_string)
            ccall((:XChangeProperty, libX11), Cint,
                  (Ptr{Cvoid}, XID, XAtom, XAtom, Cint, Cint, Ptr{XAtom}, Cint),
                  display, requestor, property, 4, 32, 0, formats, length(formats))
            answered = property
        elseif data !== nothing &&
               sizeof(data) < 4 * ccall((:XMaxRequestSize, libX11), Clong, (Ptr{Cvoid},), display) - 128
            ccall((:XChangeProperty, libX11), Cint,
                  (Ptr{Cvoid}, XID, XAtom, XAtom, Cint, Cint, Ptr{UInt8}, Cint),
                  display, requestor, property, target, 8, 0, data, sizeof(data))
            answered = property
        end
    end
    # Tell the requestor it is there, or, with property 0, that it was refused.
    reply = fill!(backend.scratch, 0x00)
    _set_field!(reply, 0, X_SelectionNotify)
    _set_field!(reply, 24, display)
    _set_field!(reply, 32, requestor)
    _set_field!(reply, 40, selection)
    _set_field!(reply, 48, target)
    _set_field!(reply, 56, answered)
    _set_field!(reply, 64, _field(event, Culong, 72))       # the time of the request
    ccall((:XSendEvent, libX11), Cint, (Ptr{Cvoid}, XID, Cint, Clong, Ptr{UInt8}),
          display, requestor, 0, 0, reply)
    ccall((:XFlush, libX11), Cint, (Ptr{Cvoid},), display)
    return
end

# Wait for an event of the given type for the helper window, for up to a
# second, leaving all other events in the queue. Returns whether it came; the
# event is then in `backend.scratch`.
function _x11_await_helper_event!(backend::X11Backend, type::Cint)
    deadline = time_ns() + 1_000_000_000
    while true
        ccall((:XCheckTypedWindowEvent, libX11), Cint, (Ptr{Cvoid}, XID, Cint, Ptr{UInt8}),
              backend.display, backend.helper, type, backend.scratch) != 0 && return true
        now = time_ns()
        now >= deadline && return false
        fds = Ref((backend.connection, Int16(1), Int16(0)))
        @ccall gc_safe = true poll(fds::Ptr{Cvoid}, 1::Culong, (cld(deadline - now, 1_000_000) % Cint)::Cint)::Cint
    end
end

# Take the contents of the transfer property off the helper window.
# Returns the bytes and the type of the property.
function _x11_take_property!(backend::X11Backend)
    type, format = Ref{XAtom}(0), Ref{Cint}(0)
    count, remaining = Ref{Culong}(0), Ref{Culong}(0)
    data = Ref{Ptr{UInt8}}(C_NULL)
    ccall((:XGetWindowProperty, libX11), Cint,
          (Ptr{Cvoid}, XID, XAtom, Clong, Clong, Cint, XAtom,
           Ptr{XAtom}, Ptr{Cint}, Ptr{Culong}, Ptr{Culong}, Ptr{Ptr{UInt8}}),
          backend.display, backend.helper, backend.transfer, 0, typemax(Clong) ÷ 4, 1, 0,
          type, format, count, remaining, data)
    bytes = data[] == C_NULL || format[] != 8 ? UInt8[] :
            _copy_from_c!(Vector{UInt8}(undef, count[]), data[])
    data[] == C_NULL || ccall((:XFree, libX11), Cint, (Ptr{Cvoid},), data[])
    return bytes, type[]
end

function _get_clipboard(backend::X11Backend, platform::Platform)
    display = backend.display
    backend.owns_clipboard && return backend.clipboard
    ccall((:XGetSelectionOwner, libX11), XID, (Ptr{Cvoid}, XAtom), display, backend.clipboard_atom) == 0 &&
        return ""
    bytes = _x11_receive!(backend, backend.clipboard_atom, backend.utf8_string, Culong(0))
    bytes === nothing && return ""       # refused: it is not text
    text = String(bytes)
    return isvalid(text) ? text : ""
end

function _get_clipboard_paths(backend::X11Backend, platform::Platform)
    backend.owns_clipboard && return _paths_from_uri_list(backend.clipboard_uris)
    ccall((:XGetSelectionOwner, libX11), XID, (Ptr{Cvoid}, XAtom), backend.display, backend.clipboard_atom) == 0 &&
        return String[]
    bytes = _x11_receive!(backend, backend.clipboard_atom, backend.xdnd.uri_list, Culong(0))
    return bytes === nothing ? String[] : _paths_from_uri_list(String(bytes))
end

# Ask the owner of `selection` for its contents as `target`, in a property of
# our helper window, and wait for them. `time` is that of the event that
# asked, or 0 for "now". Returns the bytes, or `nothing` if the owner refused
# or did not answer.
function _x11_receive!(backend::X11Backend, selection::XAtom, target::XAtom, time::Culong)
    display = backend.display
    ccall((:XDeleteProperty, libX11), Cint, (Ptr{Cvoid}, XID, XAtom), display, backend.helper, backend.transfer)
    ccall((:XConvertSelection, libX11), Cint, (Ptr{Cvoid}, XAtom, XAtom, XAtom, XID, Culong),
          display, selection, target, backend.transfer, backend.helper, time)
    ccall((:XFlush, libX11), Cint, (Ptr{Cvoid},), display)
    _x11_await_helper_event!(backend, X_SelectionNotify) || return nothing
    _field(backend.scratch, XAtom, 56) == 0 && return nothing
    bytes, type = _x11_take_property!(backend)
    if type == backend.incr
        # Too large for one piece: the owner sends a piece each time we take
        # the last one away, and an empty one at the end.
        empty!(bytes)
        while _x11_await_helper_event!(backend, X_PropertyNotify)
            (_field(backend.scratch, XAtom, 40) == backend.transfer &&
             _field(backend.scratch, Cint, 56) == 0) || continue       # 0: a new value
            piece, _ = _x11_take_property!(backend)
            isempty(piece) && break
            append!(bytes, piece)
        end
    end
    return bytes
end

# ---------------------------------------------------------------------------
# Dragging and dropping, through XDND
# (https://www.freedesktop.org/wiki/Specifications/XDND/; see "Dragging and
# dropping" in platform.jl for what is done with it).
#
# A window that takes drops says so with its XdndAware property. The program
# that something is dragged from then sends it client messages: XdndEnter with
# the kinds of data on offer, XdndPosition each time the pointer moves, which
# it answers with XdndStatus to say whether it would take it, and finally
# XdndLeave, or XdndDrop. On a drop, it asks for the data as it would for the
# clipboard's (XdndSelection is the selection), and answers with XdndFinished.
# Files come as a "text/uri-list". (The XDND code in GLFW's x11_window.c)

const X11_XDND_VERSION = 5

function _x11_drag_message!(backend::X11Backend, window::X11Window)
    event = backend.event
    xdnd = backend.xdnd
    type = _field(event, XAtom, 40)
    data(i::Int) = _field(event, Clong, 56 + 8 * i)     # data.l[i], from 0
    source = data(0) % XID
    if type == xdnd.enter
        version = Int((data(1) >> 24) & 0xff)
        backend.drag_source = version <= X11_XDND_VERSION ? source : XID(0)
        backend.drag_version = version
        backend.drag_position = (NaN, NaN)
        # Up to three kinds are in the message; more are in a property of the source.
        kinds = data(1) & 1 != 0 ? _x11_drag_kinds(backend, source) : XAtom[data(i) % XAtom for i in 2:4]
        backend.drag_uris = xdnd.uri_list in kinds ? xdnd.uri_list :
                            xdnd.netscape_url in kinds ? xdnd.netscape_url :
                            xdnd.moz_url in kinds ? xdnd.moz_url : XAtom(0)
        backend.drag_files = backend.drag_uris != 0
        backend.drag_text = XAtom(0)
        for kind in (backend.utf8_string, xdnd.text_utf8, xdnd.text_plain)
            backend.drag_text == 0 && kind in kinds && (backend.drag_text = kind)
        end
    elseif source != backend.drag_source || source == 0
        return
    elseif type == xdnd.position
        # Where the pointer is, on the screen: x in the high 16 bits, y in the low ones.
        packed = data(2)
        x, y = Ref{Cint}(0), Ref{Cint}(0)
        child = Ref{XID}(0)
        ccall((:XTranslateCoordinates, libX11), Cint,
              (Ptr{Cvoid}, XID, XID, Cint, Cint, Ptr{Cint}, Ptr{Cint}, Ptr{XID}),
              backend.display, backend.root, window.id, Cint((packed >> 16) & 0xffff),
              Cint(packed & 0xffff), x, y, child)
        backend.drag_position = (Float64(x[]), Float64(y[]))
        taken = _drag_over!(window.inbox, x[], y[], backend.drag_files, backend.drag_text != 0)
        # Taken or not, only as a copy, and with no rectangle to stay quiet in:
        # ask again on every move.
        _x11_send_drag_message!(backend, source, xdnd.status, window.id, Clong(taken),
                                0, 0, taken && backend.drag_version >= 2 ? Clong(xdnd.action_copy) : 0)
    elseif type == xdnd.leave
        backend.drag_source = 0
        _drag_end!(window.inbox)
    elseif type == xdnd.drop
        backend.drag_source = 0
        time = backend.drag_version >= 1 ? data(2) % Culong : Culong(0)
        text = backend.drag_text
        x, y = backend.drag_position
        dropped = !isnan(x) && _drop!(window.inbox, x, y, backend.drag_files, text != 0,
            () -> (bytes = _x11_receive!(backend, xdnd.selection, backend.drag_uris, time);
                   bytes === nothing ? nothing : _files_from_uris(
                       backend.drag_uris == xdnd.netscape_url ? NETSCAPE_URL :
                       backend.drag_uris == xdnd.moz_url ? MOZ_URL : "", String(bytes))),
            () -> (bytes = _x11_receive!(backend, xdnd.selection, text, time);
                   bytes === nothing ? nothing : (string = String(bytes); isvalid(string) ? string : nothing)))
        isnan(x) && _drag_end!(window.inbox)
        backend.drag_version >= 2 &&
            _x11_send_drag_message!(backend, source, xdnd.finished, window.id, Clong(dropped),
                                    dropped ? Clong(xdnd.action_copy) : 0, 0, 0)
    end
    return
end

# The kinds of data a drag offers, from the XdndTypeList property of its
# source: atoms, which Xlib hands over as C longs.
function _x11_drag_kinds(backend::X11Backend, source::XID)
    type, format = Ref{XAtom}(0), Ref{Cint}(0)
    count, remaining = Ref{Culong}(0), Ref{Culong}(0)
    data = Ref{Ptr{UInt8}}(C_NULL)
    ccall((:XGetWindowProperty, libX11), Cint,
          (Ptr{Cvoid}, XID, XAtom, Clong, Clong, Cint, XAtom,
           Ptr{XAtom}, Ptr{Cint}, Ptr{Culong}, Ptr{Culong}, Ptr{Ptr{UInt8}}),
          backend.display, source, backend.xdnd.type_list, 0, 1024, 0, 4,
          type, format, count, remaining, data)
    kinds = data[] == C_NULL || format[] != 32 ? XAtom[] :
            _copy_from_c!(Vector{XAtom}(undef, count[]), data[])
    data[] == C_NULL || ccall((:XFree, libX11), Cint, (Ptr{Cvoid},), data[])
    return kinds
end

# Send an XDND message to the window `to`: a ClientMessage with 32-bit data,
# five C longs.
function _x11_send_drag_message!(backend::X11Backend, to::XID, type::XAtom, l0::XID, l1::Clong,
                                 l2::Clong, l3::Clong, l4::Clong)
    message = fill!(backend.scratch, 0x00)
    _set_field!(message, 0, X_ClientMessage)
    _set_field!(message, 24, backend.display)
    _set_field!(message, 32, to)
    _set_field!(message, 40, type)
    _set_field!(message, 48, Cint(32))
    _set_field!(message, 56, l0 % Clong)
    _set_field!(message, 64, l1)
    _set_field!(message, 72, l2)
    _set_field!(message, 80, l3)
    _set_field!(message, 88, l4)
    ccall((:XSendEvent, libX11), Cint, (Ptr{Cvoid}, XID, Cint, Clong, Ptr{UInt8}),
          backend.display, to, 0, 0, message)
    ccall((:XFlush, libX11), Cint, (Ptr{Cvoid},), backend.display)
    return
end
