# The Win32 backend: Windows, through the functions of user32 and friends.
#
# Windows delivers everything about a window as numbered messages to a
# "window procedure", a function that is called on the thread that created
# the window, from inside that thread's message loop. Our platform thread
# creates every window, so every message arrives there.
#
# Structures are laid out for 64-bit Windows, the only kind Julia runs on.

@assert Sys.WORD_SIZE == 64 "the Win32 backend reads structures laid out for 64-bit Windows"

const user32 = "user32"
const kernel32 = "kernel32"
const imm32 = "imm32"
const gdi32 = "gdi32"
const dwmapi = "dwmapi"
const shell32 = "shell32"
const ole32 = "ole32"

const HWND = Ptr{Cvoid}

# Messages.
const WM_DESTROY, WM_MOVE, WM_SIZE, WM_SETFOCUS, WM_KILLFOCUS = 0x0002, 0x0003, 0x0005, 0x0007, 0x0008
const WM_PAINT, WM_CLOSE, WM_ERASEBKGND, WM_SETCURSOR = 0x000f, 0x0010, 0x0014, 0x0020
const WM_MOUSEACTIVATE, WM_INPUT = 0x0021, 0x00ff
const WM_KEYDOWN, WM_KEYUP, WM_CHAR, WM_SYSKEYDOWN, WM_SYSKEYUP = 0x0100, 0x0101, 0x0102, 0x0104, 0x0105
const WM_UNICHAR = 0x0109
const WM_MOUSEMOVE = 0x0200
const WM_LBUTTONDOWN, WM_LBUTTONUP = 0x0201, 0x0202
const WM_RBUTTONDOWN, WM_RBUTTONUP = 0x0204, 0x0205
const WM_MBUTTONDOWN, WM_MBUTTONUP = 0x0207, 0x0208
const WM_MOUSEWHEEL, WM_XBUTTONDOWN, WM_XBUTTONUP, WM_MOUSEHWHEEL = 0x020a, 0x020b, 0x020c, 0x020e
const WM_ENTERMENULOOP, WM_EXITMENULOOP, WM_CAPTURECHANGED = 0x0211, 0x0212, 0x0215
const WM_ENTERSIZEMOVE, WM_EXITSIZEMOVE = 0x0231, 0x0232
const WM_MOUSELEAVE, WM_DPICHANGED = 0x02a3, 0x02e0
const WM_WAKE = 0x8000                  # WM_APP: ours, sent by `_wake`
const WM_TIMER = 0x0113
const WM_SETICON, ICON_SMALL, ICON_BIG = 0x0080, 0, 1
const SM_CXICON, SM_CXSMICON = 11, 49

const VK_SHIFT, VK_CONTROL, VK_MENU = 0x10, 0x11, 0x12
const HTCLIENT = 1                      # "in the drawable area", for hit tests

# Raw input, for the mouse while it is locked (winuser.h).
const RIDEV_REMOVE = 0x00000001
const RID_INPUT = 0x10000003
const RIM_TYPEMOUSE = 0x00000000
const MOUSE_MOVE_ABSOLUTE, MOUSE_VIRTUAL_DESKTOP, MOUSE_ATTRIBUTES_CHANGED = 0x0001, 0x0002, 0x0004
const SM_CXSCREEN, SM_CYSCREEN = 0, 1
const SM_XVIRTUALSCREEN, SM_YVIRTUALSCREEN, SM_CXVIRTUALSCREEN, SM_CYVIRTUALSCREEN = 76, 77, 78, 79
const SM_CXDOUBLECLK, SM_CYDOUBLECLK = 36, 37

# Which device to get raw input from: usage page 1 ("generic desktop") and
# usage 2 is the mouse. 16 bytes: two USHORTs, a DWORD, an HWND.
struct RAWINPUTDEVICE
    usUsagePage::UInt16
    usUsage::UInt16
    dwFlags::UInt32
    hwndTarget::HWND
end
@assert sizeof(RAWINPUTDEVICE) == 16

# A RAWINPUT from the mouse: the RAWINPUTHEADER (DWORD dwType, DWORD dwSize,
# HANDLE hDevice, WPARAM wParam: 24 bytes) and then the RAWMOUSE (USHORT
# usFlags at 0, padding, the union of ULONG ulButtons / USHORT usButtonFlags,
# usButtonData at 4, ULONG ulRawButtons at 8, LONG lLastX at 12, LONG lLastY
# at 16, ULONG ulExtraInformation at 20). 48 bytes in all; the buffer has room
# to spare.
const RAWINPUTHEADER_SIZE = 24
const RAWMOUSE_FLAGS = RAWINPUTHEADER_SIZE + 0
const RAWMOUSE_LAST_X = RAWINPUTHEADER_SIZE + 12
const RAWMOUSE_LAST_Y = RAWINPUTHEADER_SIZE + 16
const RAWINPUT_BUFFER = 64

# Scan codes of the keys FrontPane knows: the number the keyboard itself
# gives a key, plus 0x100 for the keys that are marked "extended".
const WIN32_KEYS = Pair{Int,Button}[
    # The main block has the numbers that Linux took over as its key codes.
    PC_SCAN_CODES...,
    0x056 => Buttons.key_world_2, 0x057 => Buttons.key_f11, 0x058 => Buttons.key_f12,
    0x059 => Buttons.key_kp_equal,
    0x045 => Buttons.key_pause, 0x146 => Buttons.key_pause, 0x145 => Buttons.key_num_lock,
    0x11c => Buttons.key_kp_enter, 0x11d => Buttons.key_right_control,
    0x135 => Buttons.key_kp_divide, 0x137 => Buttons.key_print_screen,
    0x138 => Buttons.key_right_alt,
    0x147 => Buttons.key_home, 0x148 => Buttons.key_up, 0x149 => Buttons.key_page_up,
    0x14b => Buttons.key_left, 0x14d => Buttons.key_right, 0x14f => Buttons.key_end,
    0x150 => Buttons.key_down, 0x151 => Buttons.key_page_down, 0x152 => Buttons.key_insert,
    0x153 => Buttons.key_delete,
    0x15b => Buttons.key_left_super, 0x15c => Buttons.key_right_super, 0x15d => Buttons.key_menu,
    (0x063 + n => getproperty(Buttons, Symbol(:key_f, 12 + n)) for n in 1:11)...,
    0x076 => Buttons.key_f24,
]

const WIN32_KEY_TO_BUTTON = let table = zeros(UInt8, 512)
    for (code, button) in WIN32_KEYS
        table[code + 1] = Int(button)
    end
    table
end

# What the backend keeps for each window.
mutable struct Win32Window
    const hwnd::HWND
    const inbox::Inbox
    cursor::Ptr{Cvoid}              # the pointer shape to show over it
    mouse_inside::Bool
    captured::Int                   # how many mouse buttons are held, to follow a drag outside
    surrogate::UInt16               # the first half of a character that comes in two
    # Locking the mouse; see "Locking the mouse" below.
    focused::Bool                   # the window has the keyboard
    want_lock::Bool                 # what `_set_mouse_lock!` was last told
    locked::Bool                    # the lock is in effect: clipped, hidden, raw input on
    activating_click::Bool          # the window was activated by a click that is not over yet
    raw_last::Tuple{Float64,Float64}    # an absolute pointing device's last position; NaN for none
    # Its IDropTarget, see "Dragging and dropping".
    const drop_target::Vector{Ptr{Cvoid}}
    drag_files::Bool                # what is dragged over it offers files
    drag_text::Bool                 # ... and text
    const icons::NTuple{2,Ptr{Cvoid}}   # its big and small HICONs, destroyed with it; null for the class's
end

mutable struct Win32Backend <: Backend
    const instance::Ptr{Cvoid}
    const class::Vector{UInt16}             # the name of our window class
    const helper::HWND                      # an invisible window that receives `_wake`
    const windows::Dict{HWND,Win32Window}
    const cursors::Vector{Ptr{Cvoid}}       # by Int(cursor) + 1
    const message::Vector{UInt8}            # a MSG
    const raw::Vector{UInt8}                # a RAWINPUT, for WM_INPUT
    const raw_size::Base.RefValue{UInt32}
    woken::Bool
    modal::Int                              # how many of Windows's own loops we are inside
    blank::Ptr{Cvoid}                       # an invisible pointer shape, made when first needed
    const drop_functions::Vector{Ptr{Cvoid}}    # the IDropTarget of every window shares these
    # Every IDropTarget that Windows may still call, by its address, to keep
    # its memory until the last reference to it is let go of.
    const drop_targets::Dict{Ptr{Cvoid},Vector{Ptr{Cvoid}}}
    const ole::Bool                         # OLE started, so things can be dropped
    const link_format::UInt16               # a link from a browser, as UTF-16
    # The file dialog, see "The file dialog": those asked for and not yet
    # shown, the IFileDialog that is showing, or null, the number of its
    # `FileDialog`, and whether it was asked to close.
    const dialogs::Vector{FileDialog}
    dialog::Ptr{Cvoid}
    dialog_serial::UInt64
    dialog_closing::Bool
end

# ---------------------------------------------------------------------------
# Helpers.

_wide(string::String) = Base.cwstring(string)       # UTF-16, with a 0 at the end

_loword(value::Integer) = (value % UInt) & 0xffff
_hiword(value::Integer) = ((value % UInt) >> 16) & 0xffff
_signed16(value::Integer) = Int((value % UInt16) % Int16)

function _win32_error(what::String)
    code = ccall((:GetLastError, kernel32), UInt32, ())
    return "$what failed (Windows error $code)"
end

_win32_backend() = (platform = PLATFORM[]; platform === nothing ? nothing : platform.backend)

# ---------------------------------------------------------------------------
# Starting and stopping.

struct WNDCLASSEXW
    cbSize::UInt32
    style::UInt32
    lpfnWndProc::Ptr{Cvoid}
    cbClsExtra::Cint
    cbWndExtra::Cint
    hInstance::Ptr{Cvoid}
    hIcon::Ptr{Cvoid}
    hCursor::Ptr{Cvoid}
    hbrBackground::Ptr{Cvoid}
    lpszMenuName::Ptr{UInt16}
    lpszClassName::Ptr{UInt16}
    hIconSm::Ptr{Cvoid}
end

function _win32_procedure end     # defined below; named here for `@cfunction`

function _start_backend(::Type{Win32Backend}, platform::Platform)
    # Measure in real pixels on every monitor, rather than have Windows stretch
    # our windows on high-DPI displays. -4 is "per monitor, version 2"; older
    # systems only have the plainer call.
    if ccall((:SetProcessDpiAwarenessContext, user32), Cint, (Ptr{Cvoid},), Ptr{Cvoid}(-4 % UInt)) == 0
        ccall((:SetProcessDPIAware, user32), Cint, ())
    end
    instance = ccall((:GetModuleHandleW, kernel32), Ptr{Cvoid}, (Ptr{Cvoid},), C_NULL)
    class = _wide("FrontPane")
    procedure = @cfunction(_win32_procedure, Int, (HWND, UInt32, UInt, Int))
    class_converted = Base.cconvert(Ptr{UInt16}, class)
    registered = GC.@preserve class_converted begin
        # No background brush: Windows would paint it before every frame of
        # ours, which shows as flicker. Style 0x0003 redraws on any resize.
        info = Ref(WNDCLASSEXW(sizeof(WNDCLASSEXW), 0x0003, procedure, 0, 0, instance, C_NULL,
                               C_NULL, C_NULL, C_NULL, Base.unsafe_convert(Ptr{UInt16}, class_converted), C_NULL))
        ccall((:RegisterClassExW, user32), UInt16, (Ptr{WNDCLASSEXW},), info)
    end
    registered == 0 && error(_win32_error("registering the window class"))
    # A message-only window (parent -3), for messages that are about no window.
    helper = ccall((:CreateWindowExW, user32), HWND,
        (UInt32, Ptr{UInt16}, Ptr{UInt16}, UInt32, Cint, Cint, Cint, Cint, HWND, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
        0, class, _wide(""), 0, 0, 0, 0, 0, Ptr{Cvoid}(-3 % UInt), C_NULL, instance, C_NULL)
    helper == C_NULL && error(_win32_error("creating a window"))
    # Dragging and dropping goes through OLE, which this thread has to start
    # (S_OK, or S_FALSE if it already was). If it cannot, nothing can be
    # dropped, but the rest works.
    ole = ccall((:OleInitialize, ole32), Int32, (Ptr{Cvoid},), C_NULL) in (Int32(0), Int32(1))
    link_format = ccall((:RegisterClipboardFormatW, user32), UInt32, (Ptr{UInt16},),
                        _wide("UniformResourceLocatorW")) % UInt16
    return Win32Backend(instance, class, helper, Dict{HWND,Win32Window}(),
                        fill(C_NULL, length(instances(Cursor))), zeros(UInt8, 48),
                        zeros(UInt8, RAWINPUT_BUFFER), Ref(UInt32(0)), false, 0, C_NULL,
                        _win32_drop_functions(), Dict{Ptr{Cvoid},Vector{Ptr{Cvoid}}}(), ole, link_format,
                        FileDialog[], C_NULL, 0, false)
end

_vulkan_extensions(::Win32Backend) = ["VK_KHR_surface", "VK_KHR_win32_surface"]

# The double-click time, and the rectangle a second click must be in,
# centered on the first: its size at 96 DPI, which is in units of the scale.
function _double_click(::Win32Backend)
    milliseconds = ccall((:GetDoubleClickTime, user32), UInt32, ())
    width = ccall((:GetSystemMetricsForDpi, user32), Cint, (Cint, UInt32), SM_CXDOUBLECLK, 96)
    height = ccall((:GetSystemMetricsForDpi, user32), Cint, (Cint, UInt32), SM_CYDOUBLECLK, 96)
    time = milliseconds > 0 ? Int64(milliseconds) * 1_000_000 : DOUBLE_CLICK_TIME
    distance = width > 0 && height > 0 ? max(width, height) / 2 : DOUBLE_CLICK_DISTANCE
    return (time, distance)
end

function _stop!(backend::Win32Backend, platform::Platform)
    backend.blank == C_NULL || ccall((:DestroyCursor, user32), Cint, (Ptr{Cvoid},), backend.blank)
    # A file dialog that is still showing is told to go. This is then inside
    # its loop, which only ends after this returns: OLE is left as it is for
    # that, as the process is about to end.
    empty!(backend.dialogs)
    showing = backend.dialog != C_NULL
    showing && _win32_close_dialog!(backend)
    ccall((:DestroyWindow, user32), Cint, (HWND,), backend.helper)
    ccall((:UnregisterClassW, user32), Cint, (Ptr{UInt16}, Ptr{Cvoid}), backend.class, backend.instance)
    backend.ole && !showing && ccall((:OleUninitialize, ole32), Cvoid, ())
    return
end

# May be called from any thread. A message posted to a window is delivered
# even while Windows runs a loop of its own, unlike one posted to the thread.
function _wake(backend::Win32Backend)
    ccall((:PostMessageW, user32), Cint, (HWND, UInt32, UInt, Int), backend.helper, WM_WAKE, 0, 0)
    return
end

# ---------------------------------------------------------------------------
# The message loop.

function _process_events!(backend::Win32Backend, platform::Platform; block::Bool)
    # A file dialog that was asked for is shown from here, where no request
    # is being carried out, and this only goes on once it is closed (see
    # "The file dialog").
    _win32_show_dialogs!(backend)
    message = backend.message
    if block && !backend.woken
        # Sleep until there is a message. GC-safe, as is `DispatchMessageW`
        # below: while the user drags the edge of a window, Windows stays
        # inside it for as long as the drag lasts, calling our window
        # procedure all the while.
        result = @ccall gc_safe = true user32.GetMessageW(message::Ptr{UInt8}, C_NULL::HWND,
                                                          0::UInt32, 0::UInt32)::Cint
        result > 0 && _win32_dispatch(backend)
    end
    backend.woken = false
    # 1 is PM_REMOVE.
    while ccall((:PeekMessageW, user32), Cint, (Ptr{UInt8}, HWND, UInt32, UInt32, UInt32),
                message, C_NULL, 0, 0, 1) != 0
        _win32_dispatch(backend)
    end
    return
end

function _win32_dispatch(backend::Win32Backend)
    message = backend.message
    # Turns key presses into the characters they type, as WM_CHAR messages.
    ccall((:TranslateMessage, user32), Cint, (Ptr{UInt8},), message)
    @ccall gc_safe = true user32.DispatchMessageW(message::Ptr{UInt8})::Int
    return
end

# The window procedure: called by Windows, on the platform thread, with every
# message for one of our windows.
function _win32_procedure(hwnd::HWND, message::UInt32, wparam::UInt, lparam::Int)::Int
    try
        backend = _win32_backend()
        if backend isa Win32Backend
            if hwnd == backend.helper
                if message == WM_WAKE
                    backend.woken = true
                    # Normally the loop that called us goes on to do what we
                    # were woken for. Inside one of Windows's own loops, it is
                    # not in control, so the work is done right here.
                    backend.modal > 0 && _win32_work_while_modal!(backend)
                    return 0
                elseif message == WM_TIMER
                    # A file dialog that was asked to close and has not: again.
                    if backend.dialog != C_NULL && backend.dialog_closing
                        _win32_close_dialog!(backend)
                    else
                        ccall((:KillTimer, user32), Cint, (HWND, UInt), hwnd, wparam)
                    end
                    return 0
                end
            else
                window = get(backend.windows, hwnd, nothing)
                if window !== nothing
                    result = _win32_handle!(backend, window, message, wparam, lparam)
                    result === nothing || return result
                end
            end
        end
    catch
    end
    return ccall((:DefWindowProcW, user32), Int, (HWND, UInt32, UInt, Int), hwnd, message, wparam, lparam)
end

function _win32_work_while_modal!(backend::Win32Backend)
    platform = PLATFORM[]
    platform === nothing && return
    _execute_pending!(platform)
    (@atomic platform.state) === :running && _apply_window_requests!(platform)
    return
end

# Handle a message for a window. Returns the answer for Windows, or `nothing`
# to leave the message to Windows's default handling.
function _win32_handle!(backend::Win32Backend, window::Win32Window, message::UInt32,
                        wparam::UInt, lparam::Int)
    inbox = window.inbox
    hwnd = window.hwnd
    if message == WM_CLOSE
        _post!(inbox, EventTags.close)
        return 0                        # closing is up to the application
    elseif message == WM_SIZE
        # A minimized window is the one kind Windows reports as not seen.
        _post!(inbox, EventTags.visibility; state = wparam != 1)       # SIZE_MINIMIZED
        # The size of the drawable area; (0, 0) when minimized.
        size = _pack_size(_loword(lparam), _hiword(lparam))
        if size != @atomic inbox.framebuffer
            @atomic inbox.framebuffer = size
            _post!(inbox, EventTags.resize)
        end
        # The pointer is held to the drawable area by a rectangle on the
        # screen, which has to follow it.
        window.locked && _win32_clip!(window)
        return 0
    elseif message == WM_MOVE
        window.locked && _win32_clip!(window)
        return 0
    elseif message == WM_PAINT
        # Something needs to be drawn again. Say that it is taken care of, or
        # Windows keeps asking.
        ccall((:ValidateRect, user32), Cint, (HWND, Ptr{Cvoid}), hwnd, C_NULL)
        _post!(inbox, EventTags.resize)
        return 0
    elseif message == WM_ERASEBKGND
        return 1                        # nothing to erase: every frame covers everything
    elseif message == WM_ENTERSIZEMOVE || message == WM_ENTERMENULOOP
        backend.modal += 1
    elseif message == WM_EXITSIZEMOVE || message == WM_EXITMENULOOP
        backend.modal = max(0, backend.modal - 1)
        # A lock that waited for the loop to end (a drag of the title bar, the
        # window's menu) takes effect now.
        window.activating_click = false
        _win32_update_lock!(backend, window)
    elseif message == WM_DPICHANGED
        # The window moved to a monitor with another scale. Windows suggests a
        # new position and size (a RECT of four Int32s) to keep its apparent size.
        @atomic inbox.scale = _loword(wparam) / 96
        rect = unsafe_load(Ptr{NTuple{4,Int32}}(lparam))
        ccall((:SetWindowPos, user32), Cint, (HWND, HWND, Cint, Cint, Cint, Cint, UInt32),
              hwnd, C_NULL, rect[1], rect[2], rect[3] - rect[1], rect[4] - rect[2], 0x0014)
        _post!(inbox, EventTags.resize)
        return 0
    elseif message == WM_KEYDOWN || message == WM_SYSKEYDOWN || message == WM_KEYUP || message == WM_SYSKEYUP
        _win32_key!(backend, window, message, wparam, lparam)
        # System keys are left to Windows as well, so that Alt+F4 and the like work.
        return (message == WM_SYSKEYDOWN || message == WM_SYSKEYUP) ? nothing : 0
    elseif message == WM_CHAR || message == WM_UNICHAR
        message == WM_UNICHAR && wparam == 0xffff && return 1      # "do you take WM_UNICHAR?" yes
        _win32_character!(window, message, wparam)
        return 0
    elseif message == WM_MOUSEMOVE
        if !window.mouse_inside
            window.mouse_inside = true
            # Ask to be told when the mouse leaves. TRACKMOUSEEVENT: size, flags (2: leave), window, time.
            track = Ref((UInt32(24), UInt32(2), hwnd, UInt32(0)))
            ccall((:TrackMouseEvent, user32), Cint, (Ptr{Cvoid},), track)
        end
        _post!(inbox, EventTags.motion; x = _signed16(_loword(lparam)),
               y = _signed16(_hiword(lparam)))
        return 0
    elseif message == WM_MOUSELEAVE
        window.mouse_inside = false
        _post!(inbox, EventTags.motion)
        return 0
    elseif WM_LBUTTONDOWN <= message <= WM_XBUTTONUP && message != WM_MOUSEWHEEL
        pressed = message in (WM_LBUTTONDOWN, WM_RBUTTONDOWN, WM_MBUTTONDOWN, WM_XBUTTONDOWN)
        released = message in (WM_LBUTTONUP, WM_RBUTTONUP, WM_MBUTTONUP, WM_XBUTTONUP)
        (pressed || released) || return nothing             # double clicks are not asked for
        button = message in (WM_LBUTTONDOWN, WM_LBUTTONUP) ? Buttons.mouse_left :
                 message in (WM_RBUTTONDOWN, WM_RBUTTONUP) ? Buttons.mouse_right :
                 message in (WM_MBUTTONDOWN, WM_MBUTTONUP) ? Buttons.mouse_middle :
                 _hiword(wparam) == 1 ? Buttons.mouse_4 : Buttons.mouse_5
        _post!(inbox, EventTags.motion; x = _signed16(_loword(lparam)),
               y = _signed16(_hiword(lparam)))
        _post!(inbox, EventTags.button; button = Int(button), pressed)
        # While a button is held, keep getting the mouse even outside the
        # window, so that a drag can go on there and its end is seen.
        if pressed
            window.captured += 1
            window.captured == 1 && ccall((:SetCapture, user32), HWND, (HWND,), hwnd)
        else
            window.captured = max(0, window.captured - 1)
            window.captured == 0 && ccall((:ReleaseCapture, user32), Cint, ())
        end
        # A click while the lock is wanted but not in effect, typically the
        # one that gave the window the keyboard back: `_post!` has kept it
        # from the application, and the lock takes effect now.
        if pressed && window.want_lock && !window.locked
            window.activating_click = false
            _win32_update_lock!(backend, window)
        end
        # The extra buttons are to be answered with 1.
        return message in (WM_XBUTTONDOWN, WM_XBUTTONUP) ? 1 : 0
    elseif message == WM_MOUSEWHEEL || message == WM_MOUSEHWHEEL
        # 120 is one notch; touchpads and fine wheels send smaller amounts.
        amount = _signed16(_hiword(wparam)) / 120
        _post!(inbox, EventTags.scroll; x = message == WM_MOUSEHWHEEL ? amount : 0.0,
               y = message == WM_MOUSEWHEEL ? amount : 0.0)
        return 0
    elseif message == WM_SETCURSOR
        if _loword(lparam) == HTCLIENT  # the mouse is over the drawable area
            ccall((:SetCursor, user32), Ptr{Cvoid}, (Ptr{Cvoid},),
                  window.locked ? backend.blank : window.cursor)
            return 1
        end
    elseif message == WM_INPUT
        window.locked && _win32_raw_input!(backend, window, lparam)
        return nothing                  # Windows wants to clean up after WM_INPUT itself
    elseif message == WM_MOUSEACTIVATE
        # A click on the window while another one has the keyboard. It is sent
        # before the window gets the keyboard, so locking is put off until the
        # click is over: a click in the drawable area is then kept from the
        # application (see `_post!`), and one on the title bar or a border
        # starts a drag or a button press that a locked pointer would break.
        window.activating_click = true
    elseif message == WM_CAPTURECHANGED
        # Windows let go of the mouse after a click on the title bar or its
        # buttons that activated the window (0: no window has it now).
        if lparam == 0 && window.activating_click
            window.activating_click = false
            _win32_update_lock!(backend, window)
        end
    elseif message == WM_SETFOCUS
        window.focused = true
        _post!(inbox, EventTags.focus; state = true)
        _win32_update_lock!(backend, window)
        return 0
    elseif message == WM_KILLFOCUS
        # The mouse is not ours to keep while another window has the keyboard.
        window.activating_click = false
        window.focused = false
        _win32_update_lock!(backend, window)
        # Releases that happen while another window has the keyboard are never
        # reported, so count everything as released now.
        lock(inbox.lock)
        held = inbox.buttons
        unlock(inbox.lock)
        for button in held
            _post!(inbox, EventTags.button; button = Int(button), pressed = false)
        end
        window.captured = 0
        _post!(inbox, EventTags.focus; state = false)
        return 0
    end
    return nothing
end

function _win32_key!(backend::Win32Backend, window::Win32Window, message::UInt32,
                     wparam::UInt, lparam::Int)
    inbox = window.inbox
    pressed = message == WM_KEYDOWN || message == WM_SYSKEYDOWN
    # Bits 16 to 23 of lparam are the scan code, bit 24 marks an extended key,
    # and bit 30 says the key was already down: this press is a repeat.
    code = Int((lparam >> 16) & 0xff) | (((lparam >> 24) & 1) != 0 ? 0x100 : 0)
    repeat = pressed && ((lparam >> 30) & 1) != 0
    button = Int(WIN32_KEY_TO_BUTTON[code + 1])

    if wparam == VK_CONTROL && code & 0x100 == 0
        # The AltGr key is reported as left Control followed at once by right
        # Alt. That Control is not a key the user pressed.
        next = zeros(UInt8, 48)
        if ccall((:PeekMessageW, user32), Cint, (Ptr{UInt8}, HWND, UInt32, UInt32, UInt32),
                 next, C_NULL, 0, 0, 0) != 0
            next_message = _field(next, UInt32, 8)
            next_wparam = _field(next, UInt, 16)
            next_lparam = _field(next, Int, 24)
            next_time = _field(next, UInt32, 32)
            if next_message in (WM_KEYDOWN, WM_SYSKEYDOWN, WM_KEYUP, WM_SYSKEYUP) &&
               next_wparam == VK_MENU && (next_lparam >> 24) & 1 != 0 &&
               next_time == ccall((:GetMessageTime, user32), Int32, ()) % UInt32
                return
            end
        end
    end
    button == 0 && return

    if !pressed && wparam == VK_SHIFT
        # With both Shift keys down, letting go of the first is not reported,
        # so when one is let go, both count as released.
        lock(inbox.lock)
        held = inbox.buttons
        unlock(inbox.lock)
        for shift in (Buttons.key_left_shift, Buttons.key_right_shift)
            shift in held && _post!(inbox, EventTags.button; button = Int(shift), pressed = false)
        end
    elseif !pressed && button == Int(Buttons.key_print_screen)
        # Print Screen only ever reports being let go.
        _post!(inbox, EventTags.button; button, pressed = true)
        _post!(inbox, EventTags.button; button, pressed = false)
    else
        _post!(inbox, EventTags.button; button, pressed, repeat)
    end
    return
end

# A character was typed. WM_CHAR brings UTF-16, in which a character outside
# the common range comes as two messages; WM_UNICHAR brings it whole.
function _win32_character!(window::Win32Window, message::UInt32, wparam::UInt)
    code = UInt32(wparam & 0xffffffff)
    if message == WM_CHAR
        if 0xd800 <= code <= 0xdbff
            window.surrogate = code % UInt16
            return
        elseif 0xdc00 <= code <= 0xdfff
            window.surrogate == 0 && return
            code = 0x10000 + ((UInt32(window.surrogate) - 0xd800) << 10) + (code - 0xdc00)
        end
        window.surrogate = 0
    end
    isvalid(Char, code) || return
    character = Char(code)
    iscntrl(character) && return        # Enter, Tab, Backspace and Control with a letter come as characters too
    _post!(window.inbox, EventTags.text; text = string(character))
    return
end

# ---------------------------------------------------------------------------
# Windows.

function _create_window!(backend::Win32Backend, platform::Platform, request::Request)
    style = UInt32(0x00cf0000)          # an ordinary window: title bar, borders, the three buttons
    # The size asked for is that of the drawable area, in units of the display
    # scale. Find the scale, then the size of the whole window around it.
    dpi = ccall((:GetDpiForSystem, user32), UInt32, ())
    dpi == 0 && (dpi = UInt32(96))
    scale = dpi / 96
    width = max(Int32(1), round(Int32, request.width * scale))
    height = max(Int32(1), round(Int32, request.height * scale))
    rect = Ref((Int32(0), Int32(0), width, height))
    ccall((:AdjustWindowRectExForDpi, user32), Cint, (Ptr{Cvoid}, UInt32, Cint, UInt32, UInt32),
          rect, style, 0, 0, dpi)
    outer_width, outer_height = rect[][3] - rect[][1], rect[][4] - rect[][2]
    use_default = Int32(-2147483648)    # let Windows choose where to put it
    hwnd = ccall((:CreateWindowExW, user32), HWND,
        (UInt32, Ptr{UInt16}, Ptr{UInt16}, UInt32, Cint, Cint, Cint, Cint, HWND, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
        0, backend.class, _wide(request.title), style, use_default, use_default,
        outer_width, outer_height, C_NULL, C_NULL, backend.instance, C_NULL)
    hwnd == C_NULL && error(_win32_error("creating a window"))
    window_dpi = ccall((:GetDpiForWindow, user32), UInt32, (HWND,), hwnd)
    window_dpi == 0 && (window_dpi = dpi)
    icons = _win32_icons(hwnd, request.icon, window_dpi)
    inbox = request.inbox::Inbox
    window = Win32Window(hwnd, inbox, _win32_cursor(backend, Cursors.arrow), false, 0, 0,
                         false, false, false, false, (NaN, NaN),
                         _win32_drop_target(backend, hwnd), false, false, icons)
    backend.windows[hwnd] = window

    # Things can be dragged to it.
    backend.ole && ccall((:RegisterDragDrop, ole32), Int32, (HWND, Ptr{Cvoid}), hwnd, window.drop_target)

    # The scale of the monitor it actually landed on, and its real size.
    @atomic inbox.scale = window_dpi / 96
    client = Ref((Int32(0), Int32(0), Int32(0), Int32(0)))
    ccall((:GetClientRect, user32), Cint, (HWND, Ptr{Cvoid}), hwnd, client)
    @atomic inbox.framebuffer = _pack_size(client[][3], client[][4])
    # Maximizing sends WM_SIZE with the new size; the size it was made with
    # is the one it goes back to.
    ccall((:ShowWindow, user32), Cint, (HWND, Cint), hwnd, request.maximized ? 3 : 1)  # SW_MAXIMIZE, SW_SHOWNORMAL
    # Showing the window normally gives it the keyboard (WM_SETFOCUS), but
    # Windows does not let a program that is not in front take it.
    window.focused || _post!(inbox, EventTags.focus; state = false)
    request.handle = hwnd
    return
end

function _destroy_window!(backend::Win32Backend, platform::Platform, handle::Ptr{Cvoid})
    window = pop!(backend.windows, handle, nothing)
    window === nothing && return
    window.captured > 0 && ccall((:ReleaseCapture, user32), Cint, ())
    # The window gets no more messages, so let go of the mouse now: the clip
    # and the raw input belong to the process, not to the window.
    _win32_unlock!(backend, window; warp = false)
    _win32_retire_drop_target!(backend, window.drop_target, handle)
    ccall((:DestroyWindow, user32), Cint, (HWND,), handle)
    for icon in unique(window.icons)
        icon == C_NULL || ccall((:DestroyIcon, user32), Cint, (Ptr{Cvoid},), icon)
    end
    return
end

_create_surface!(backend::Win32Backend, request::Request) = _vk_create_surface!(request, vkCreateWin32SurfaceKHR,
    @vkstruct VkWin32SurfaceCreateInfoKHR(hinstance = backend.instance, hwnd = request.handle))

struct BITMAPINFOHEADER
    biSize::UInt32
    biWidth::Int32
    biHeight::Int32                 # negative: the top row comes first
    biPlanes::UInt16
    biBitCount::UInt16
    biCompression::UInt32           # BI_RGB, 0: 32-bit pixels are B G R and a byte that is not used
    biSizeImage::UInt32
    biXPelsPerMeter::Int32
    biYPelsPerMeter::Int32
    biClrUsed::UInt32
    biClrImportant::UInt32
end

# A bitmap of 32-bit pixels that says where its colors and alpha are: with
# `BI_BITFIELDS` (3), B G R A in memory.
struct BITMAPV5HEADER
    header::BITMAPINFOHEADER
    masks::NTuple{4,UInt32}         # red, green, blue, alpha
    rest::NTuple{17,UInt32}         # the color space and what goes with it: none
end

struct ICONINFO
    fIcon::Int32                    # an icon, not a cursor
    xHotspot::UInt32
    yHotspot::UInt32
    hbmMask::Ptr{Cvoid}
    hbmColor::Ptr{Cvoid}
end

# The window's big icon, for the taskbar and Alt+Tab, and its small one, for
# the title bar, each made from the smallest image that is at least the
# size Windows has for it at `dpi`, or the largest: Windows scales them from
# there. One image may make both. Nulls for none.
function _win32_icons(hwnd::HWND, images::Vector{Matrix{RGBA{N0f8}}}, dpi::UInt32)
    isempty(images) && return (C_NULL, C_NULL)
    function nearest(metric)
        side = ccall((:GetSystemMetricsForDpi, user32), Cint, (Cint, UInt32), metric, dpi)
        index = findfirst(image -> size(image, 1) >= side, images)
        return something(index, length(images))
    end
    big, small = nearest(SM_CXICON), nearest(SM_CXSMICON)
    big_icon = _win32_icon(images[big])
    small_icon = small == big ? big_icon : _win32_icon(images[small])
    for (which, icon) in ((ICON_BIG, big_icon), (ICON_SMALL, small_icon))
        icon == C_NULL || ccall((:SendMessageW, user32), Int, (HWND, UInt32, UInt, Ptr{Cvoid}),
                                hwnd, WM_SETICON, which, icon)
    end
    return (big_icon, small_icon)
end

# An HICON of `pixels`, with straight alpha as Windows has it, or null if it
# cannot be made. (createIcon of GLFW)
function _win32_icon(pixels::Matrix{RGBA{N0f8}})
    height, width = size(pixels)
    header = Ref(BITMAPV5HEADER(BITMAPINFOHEADER(124, width, -height, 1, 32, 3, 0, 0, 0, 0, 0),
                                (0x00ff0000, 0x0000ff00, 0x000000ff, 0xff000000), ntuple(_ -> UInt32(0), 17)))
    bits = Ref{Ptr{Cvoid}}(C_NULL)
    dc = ccall((:GetDC, user32), Ptr{Cvoid}, (HWND,), C_NULL)
    color = ccall((:CreateDIBSection, gdi32), Ptr{Cvoid},
                  (Ptr{Cvoid}, Ptr{BITMAPV5HEADER}, UInt32, Ptr{Ptr{Cvoid}}, Ptr{Cvoid}, UInt32),
                  dc, header, 0, bits, C_NULL, 0)                 # DIB_RGB_COLORS
    ccall((:ReleaseDC, user32), Cint, (HWND, Ptr{Cvoid}), C_NULL, dc)
    (color == C_NULL || bits[] == C_NULL) && return C_NULL
    # The mask is not looked at where there is alpha, but there must be one.
    mask = ccall((:CreateBitmap, gdi32), Ptr{Cvoid}, (Cint, Cint, UInt32, UInt32, Ptr{Cvoid}),
                 width, height, 1, 1, C_NULL)
    icon = C_NULL
    if mask != C_NULL
        bytes = Ptr{UInt8}(bits[])
        for y in 1:height, x in 1:width
            pixel = pixels[y, x]
            at = 4 * ((y - 1) * width + x - 1)
            unsafe_store!(bytes, reinterpret(pixel.b), at + 1)
            unsafe_store!(bytes, reinterpret(pixel.g), at + 2)
            unsafe_store!(bytes, reinterpret(pixel.r), at + 3)
            unsafe_store!(bytes, reinterpret(pixel.alpha), at + 4)
        end
        info = Ref(ICONINFO(1, 0, 0, mask, color))
        icon = ccall((:CreateIconIndirect, user32), Ptr{Cvoid}, (Ptr{ICONINFO},), info)
        ccall((:DeleteObject, gdi32), Cint, (Ptr{Cvoid},), mask)
    end
    ccall((:DeleteObject, gdi32), Cint, (Ptr{Cvoid},), color)     # the icon has copies of both
    return icon
end

# A frame of the software renderer is copied into the window's client area.
function _show_pixels!(backend::Win32Backend, request::Request)
    hwnd = request.handle
    haskey(backend.windows, hwnd) || return
    width, height = Int32(request.width), Int32(request.height)
    header = Ref(BITMAPINFOHEADER(40, width, -height, 1, 32, 0, 0, 0, 0, 0, 0))
    dc = ccall((:GetDC, user32), Ptr{Cvoid}, (HWND,), hwnd)
    if dc == C_NULL
        request.error = _win32_error("getting the window's device context")
        return
    end
    lines = ccall((:SetDIBitsToDevice, gdi32), Cint,
                  (Ptr{Cvoid}, Cint, Cint, UInt32, UInt32, Cint, Cint, UInt32, UInt32, Ptr{Cvoid},
                   Ptr{BITMAPINFOHEADER}, UInt32),
                  dc, 0, 0, width, height, 0, 0, 0, height, request.pixels, header, 0)  # DIB_RGB_COLORS
    ccall((:ReleaseDC, user32), Cint, (HWND, Ptr{Cvoid}), hwnd, dc)
    lines == 0 && (request.error = _win32_error("showing a frame in the window"))
    return
end

# Wait for the desktop window manager to compose the screen once more, which
# it does once per refresh of the display, taking the frame in.
_pace_shown!(::Win32Backend, handle::Ptr{Cvoid}) =
    (@ccall gc_safe = true dwmapi.DwmFlush()::Int32) == 0

# The numbers of the system's cursors: arrow, text, hand, crosshair, and the
# two-headed arrows.
const WIN32_CURSORS = (32512, 32513, 32649, 32515, 32644, 32645)
@assert length(WIN32_CURSORS) == length(instances(Cursor))

function _win32_cursor(backend::Win32Backend, cursor::Cursor)
    index = Int(cursor) + 1
    if backend.cursors[index] == C_NULL
        backend.cursors[index] = ccall((:LoadCursorW, user32), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}),
                                       C_NULL, Ptr{Cvoid}(WIN32_CURSORS[index]))
    end
    return backend.cursors[index]
end

function _set_cursor!(backend::Win32Backend, handle::Ptr{Cvoid}, cursor::Cursor)
    window = get(backend.windows, handle, nothing)
    window === nothing && return
    window.cursor = _win32_cursor(backend, cursor)
    # Windows asks for the shape whenever the mouse moves; show it now as well
    # if the mouse is there and still, and not hidden by the lock.
    window.mouse_inside && !window.locked &&
        ccall((:SetCursor, user32), Ptr{Cvoid}, (Ptr{Cvoid},), window.cursor)
    return
end

function _set_text_input!(::Win32Backend, handle::Ptr{Cvoid}, inbox::Inbox, active::Bool,
                          caret::NTuple{4,Float64})
    # Give the window its default input context while text is being entered,
    # and none otherwise, so that keys reach the application as plain key
    # presses when no text field is active. 0x0010 is IACE_DEFAULT.
    ccall((:ImmAssociateContextEx, imm32), Cint, (HWND, Ptr{Cvoid}, UInt32),
          handle, C_NULL, active ? UInt32(0x0010) : UInt32(0))
    active || return
    context = ccall((:ImmGetContext, imm32), Ptr{Cvoid}, (HWND,), handle)
    context == C_NULL && return
    x, y = round(Int32, caret[1]), round(Int32, caret[2])
    bottom = round(Int32, caret[2] + caret[4])
    # Where the text being composed goes. COMPOSITIONFORM: style (0x20: exactly
    # there), a point, a rectangle.
    composition = Ref((Int32(0x0020), x, y, Int32(0), Int32(0), Int32(0), Int32(0)))
    ccall((:ImmSetCompositionWindow, imm32), Cint, (Ptr{Cvoid}, Ptr{Cvoid}), context, composition)
    # Where the list of candidates goes: under the caret. CANDIDATEFORM: index,
    # style (0x40: at that point), a point, a rectangle.
    candidates = Ref((Int32(0), Int32(0x0040), x, bottom, Int32(0), Int32(0), Int32(0), Int32(0)))
    ccall((:ImmSetCandidateWindow, imm32), Cint, (Ptr{Cvoid}, Ptr{Cvoid}), context, candidates)
    ccall((:ImmReleaseContext, imm32), Cint, (HWND, Ptr{Cvoid}), handle, context)
    return
end

# ---------------------------------------------------------------------------
# Locking the mouse (see "Locking the mouse" in platform.jl). While locked,
# the pointer is held to the drawable area with ClipCursor, so that a click
# cannot land on another window, and is hidden; how far the mouse moves comes
# from raw input (WM_INPUT), which is what the device reports, before the
# pointer's acceleration and before it stops at the edge of the clip. This
# is what GLFW does for its "disabled" cursor (win32_window.c).
#
# The lock is in effect when the application wants it and the window has the
# keyboard, except while one of Windows's own loops runs (a drag of the
# title bar, a menu) and while the click that activated the window is not
# over; those only put off its start.

function _set_mouse_lock!(backend::Win32Backend, handle::Ptr{Cvoid}, inbox::Inbox, locked::Bool,
                          at::Tuple{Float64,Float64})
    window = get(backend.windows, handle, nothing)
    window === nothing && return
    window.want_lock = locked
    _win32_update_lock!(backend, window)
    return
end

function _win32_update_lock!(backend::Win32Backend, window::Win32Window)
    if !(window.want_lock && window.focused)
        _win32_unlock!(backend, window)
    elseif !window.locked && !window.activating_click && backend.modal == 0
        _win32_lock!(backend, window)
    end
    return
end

function _win32_lock!(backend::Win32Backend, window::Win32Window)
    # Raw input from the mouse, to this window, while it is in front.
    device = Ref(RAWINPUTDEVICE(0x0001, 0x0002, 0, window.hwnd))
    if ccall((:RegisterRawInputDevices, user32), Cint, (Ptr{RAWINPUTDEVICE}, UInt32, UInt32),
             device, 1, sizeof(RAWINPUTDEVICE)) == 0
        return                          # with no way to tell how far the mouse moves, leave it free
    end
    window.locked = true
    window.raw_last = (NaN, NaN)
    _win32_clip!(window)
    ccall((:SetCursor, user32), Ptr{Cvoid}, (Ptr{Cvoid},), _win32_blank_cursor(backend))
    _set_locked!(window.inbox, true)
    return
end

# Undo `_win32_lock!`; with `warp`, put the pointer back where the
# application knows the mouse to be.
function _win32_unlock!(backend::Win32Backend, window::Win32Window; warp::Bool = true)
    window.locked || return
    window.locked = false
    # Removing takes no window: there is one registration per device for the process.
    device = Ref(RAWINPUTDEVICE(0x0001, 0x0002, RIDEV_REMOVE, C_NULL))
    ccall((:RegisterRawInputDevices, user32), Cint, (Ptr{RAWINPUTDEVICE}, UInt32, UInt32),
          device, 1, sizeof(RAWINPUTDEVICE))
    ccall((:ClipCursor, user32), Cint, (Ptr{Cvoid},), C_NULL)
    if warp
        # The position `_set_locked!` gives the application, which is the
        # newest the application asked for, rather than the `at` that came with
        # the request: the two differ if it let go and locked again in between.
        x, y = _lock_request(window.inbox)[2]
        if isfinite(x) && isfinite(y)
            point = Ref((round(Int32, clamp(x, -1.0f6, 1.0f6)), round(Int32, clamp(y, -1.0f6, 1.0f6))))
            if ccall((:ClientToScreen, user32), Cint, (HWND, Ptr{Cvoid}), window.hwnd, point) != 0
                ccall((:SetCursorPos, user32), Cint, (Cint, Cint), point[][1], point[][2])
            end
        end
    end
    # Show the pointer again. Windows only shows the shape a thread sets
    # while the pointer is over one of its windows, so this does nothing if
    # the pointer is elsewhere.
    ccall((:SetCursor, user32), Ptr{Cvoid}, (Ptr{Cvoid},), window.cursor)
    _set_locked!(window.inbox, false)
    return
end

# Hold the pointer to the drawable area, a rectangle in screen coordinates.
# Done again whenever the window moves or changes size.
function _win32_clip!(window::Win32Window)
    hwnd = window.hwnd
    client = Ref((Int32(0), Int32(0), Int32(0), Int32(0)))
    ccall((:GetClientRect, user32), Cint, (HWND, Ptr{Cvoid}), hwnd, client)
    left, top, right, bottom = client[]
    if right <= left || bottom <= top
        # Minimized: there is no area to hold the pointer to, and the window
        # is far off the screen.
        ccall((:ClipCursor, user32), Cint, (Ptr{Cvoid},), C_NULL)
        return
    end
    # A RECT is two POINTs, each converted on its own.
    corner = Ref((left, top))
    far_corner = Ref((right, bottom))
    ccall((:ClientToScreen, user32), Cint, (HWND, Ptr{Cvoid}), hwnd, corner)
    ccall((:ClientToScreen, user32), Cint, (HWND, Ptr{Cvoid}), hwnd, far_corner)
    rect = Ref((corner[][1], corner[][2], far_corner[][1], far_corner[][2]))
    ccall((:ClipCursor, user32), Cint, (Ptr{Cvoid},), rect)
    return
end

# An invisible pointer shape. Setting no shape at all (NULL) hides the pointer
# too, except in a Remote Desktop session, where it stays; GLFW found this
# and uses an invisible shape there. A monochrome cursor whose AND mask is all
# ones and XOR mask all zeros leaves the screen as it is. 32 by 32 pixels, one
# bit each: 128 bytes per mask. NULL if it cannot be made.
function _win32_blank_cursor(backend::Win32Backend)
    if backend.blank == C_NULL
        and_mask = fill(0xff, 128)
        xor_mask = zeros(UInt8, 128)
        backend.blank = ccall((:CreateCursor, user32), Ptr{Cvoid},
                              (Ptr{Cvoid}, Cint, Cint, Cint, Cint, Ptr{UInt8}, Ptr{UInt8}),
                              backend.instance, 0, 0, 32, 32, and_mask, xor_mask)
    end
    return backend.blank
end

# WM_INPUT, while locked: post how far the mouse moved.
function _win32_raw_input!(backend::Win32Backend, window::Win32Window, lparam::Int)
    buffer = backend.raw
    backend.raw_size[] = UInt32(length(buffer))
    copied = ccall((:GetRawInputData, user32), UInt32, (Ptr{Cvoid}, UInt32, Ptr{UInt8}, Ptr{UInt32}, UInt32),
                   Ptr{Cvoid}(lparam), RID_INPUT, buffer, backend.raw_size, RAWINPUTHEADER_SIZE)
    # (UINT)-1 is an error, such as a buffer too small for what came.
    (copied == typemax(UInt32) || copied < RAWMOUSE_LAST_Y + 4) && return
    kind, flags = _field(buffer, UInt32, 0), _field(buffer, UInt16, RAWMOUSE_FLAGS)
    last_x, last_y = _field(buffer, Int32, RAWMOUSE_LAST_X), _field(buffer, Int32, RAWMOUSE_LAST_Y)
    (kind != RIM_TYPEMOUSE || flags & MOUSE_ATTRIBUTES_CHANGED != 0) && return
    if flags & MOUSE_MOVE_ABSOLUTE != 0
        # Some devices say where the pointer is rather than how far it moved:
        # Remote Desktop, virtual machines, pen tablets. The position is from
        # 0 to 65535 across the primary screen, or across all of them; the
        # amount is how far it is from the last.
        if flags & MOUSE_VIRTUAL_DESKTOP != 0
            left = ccall((:GetSystemMetrics, user32), Cint, (Cint,), SM_XVIRTUALSCREEN)
            top = ccall((:GetSystemMetrics, user32), Cint, (Cint,), SM_YVIRTUALSCREEN)
            width = ccall((:GetSystemMetrics, user32), Cint, (Cint,), SM_CXVIRTUALSCREEN)
            height = ccall((:GetSystemMetrics, user32), Cint, (Cint,), SM_CYVIRTUALSCREEN)
        else
            left = top = Cint(0)
            width = ccall((:GetSystemMetrics, user32), Cint, (Cint,), SM_CXSCREEN)
            height = ccall((:GetSystemMetrics, user32), Cint, (Cint,), SM_CYSCREEN)
        end
        x = left + last_x / 65535 * width
        y = top + last_y / 65535 * height
        previous_x, previous_y = window.raw_last
        window.raw_last = (x, y)
        # The first position since the lock only says where the device is.
        (isnan(previous_x) || isnan(previous_y)) && return
        dx, dy = x - previous_x, y - previous_y
    else
        dx, dy = Float64(last_x), Float64(last_y)
    end
    # Reports of buttons and the wheel come this way as well, with no movement.
    (dx == 0 && dy == 0) && return
    _post!(window.inbox, EventTags.motion; x = dx, y = dy, relative = true)
    return
end

# ---------------------------------------------------------------------------
# The clipboard. Text on it is UTF-16 (format 13), in memory that is handed
# over to Windows.

function _get_clipboard(backend::Win32Backend, platform::Platform)
    ccall((:OpenClipboard, user32), Cint, (HWND,), backend.helper) == 0 && return ""
    text = ""
    try
        memory = ccall((:GetClipboardData, user32), Ptr{Cvoid}, (UInt32,), 13)
        if memory != C_NULL
            data = ccall((:GlobalLock, kernel32), Ptr{UInt16}, (Ptr{Cvoid},), memory)
            if data != C_NULL
                length = 0
                while unsafe_load(data, length + 1) != 0
                    length += 1
                end
                text = transcode(String, _copy_from_c!(Vector{UInt16}(undef, length), data))
                ccall((:GlobalUnlock, kernel32), Cint, (Ptr{Cvoid},), memory)
            end
        end
    finally
        ccall((:CloseClipboard, user32), Cint, ())
    end
    return isvalid(text) ? text : ""
end

function _set_clipboard!(backend::Win32Backend, text::String)
    wide = _wide(text)
    # 2 is GMEM_MOVEABLE, the kind of memory the clipboard takes.
    memory = ccall((:GlobalAlloc, kernel32), Ptr{Cvoid}, (UInt32, Csize_t), 2, sizeof(wide))
    memory == C_NULL && return
    data = ccall((:GlobalLock, kernel32), Ptr{UInt16}, (Ptr{Cvoid},), memory)
    wide_converted = Base.cconvert(Ptr{UInt16}, wide)
    GC.@preserve wide_converted unsafe_copyto!(data, Base.unsafe_convert(Ptr{UInt16}, wide_converted), length(wide))
    ccall((:GlobalUnlock, kernel32), Cint, (Ptr{Cvoid},), memory)
    if ccall((:OpenClipboard, user32), Cint, (HWND,), backend.helper) == 0
        ccall((:GlobalFree, kernel32), Ptr{Cvoid}, (Ptr{Cvoid},), memory)
        return
    end
    ccall((:EmptyClipboard, user32), Cint, ())
    # On success the memory belongs to Windows.
    ccall((:SetClipboardData, user32), Ptr{Cvoid}, (UInt32, Ptr{Cvoid}), 13, memory) == C_NULL &&
        ccall((:GlobalFree, kernel32), Ptr{Cvoid}, (Ptr{Cvoid},), memory)
    ccall((:CloseClipboard, user32), Cint, ())
    return
end

# Files on the clipboard are a list of paths (format 15, CF_HDROP), the same
# as dropped ones.
function _get_clipboard_paths(backend::Win32Backend, platform::Platform)
    ccall((:OpenClipboard, user32), Cint, (HWND,), backend.helper) == 0 && return String[]
    try
        drop = ccall((:GetClipboardData, user32), Ptr{Cvoid}, (UInt32,), 15)
        return drop == C_NULL ? String[] : _win32_dropped_files(drop).paths
    finally
        ccall((:CloseClipboard, user32), Cint, ())
    end
end

function _set_clipboard_paths!(backend::Win32Backend, paths::Vector{String}, text::String)
    # A DROPFILES: where the list starts (after these 20 bytes), a point and
    # whether it is in the frame, which mean nothing here, and that the paths
    # are UTF-16. Then the paths, each ending with a zero, and one more zero.
    list = UInt16[]
    for path in paths
        append!(list, transcode(UInt16, path))
        push!(list, 0x0000)
    end
    push!(list, 0x0000)
    header = UInt32[20, 0, 0, 0, 1]
    files = _win32_global(vcat(reinterpret(UInt8, header), reinterpret(UInt8, list)))
    files == C_NULL && return
    wide = _wide(text)
    words = isempty(text) ? C_NULL : _win32_global(collect(reinterpret(UInt8, wide)))
    if ccall((:OpenClipboard, user32), Cint, (HWND,), backend.helper) == 0
        ccall((:GlobalFree, kernel32), Ptr{Cvoid}, (Ptr{Cvoid},), files)
        words == C_NULL || ccall((:GlobalFree, kernel32), Ptr{Cvoid}, (Ptr{Cvoid},), words)
        return
    end
    ccall((:EmptyClipboard, user32), Cint, ())
    # On success the memory belongs to Windows.
    ccall((:SetClipboardData, user32), Ptr{Cvoid}, (UInt32, Ptr{Cvoid}), 15, files) == C_NULL &&
        ccall((:GlobalFree, kernel32), Ptr{Cvoid}, (Ptr{Cvoid},), files)
    words == C_NULL ||
        ccall((:SetClipboardData, user32), Ptr{Cvoid}, (UInt32, Ptr{Cvoid}), 13, words) != C_NULL ||
        ccall((:GlobalFree, kernel32), Ptr{Cvoid}, (Ptr{Cvoid},), words)
    ccall((:CloseClipboard, user32), Cint, ())
    return
end

# The bytes in memory of the kind the clipboard takes (2 is GMEM_MOVEABLE),
# or null if there is none to be had.
function _win32_global(bytes::Vector{UInt8})
    memory = ccall((:GlobalAlloc, kernel32), Ptr{Cvoid}, (UInt32, Csize_t), 2, length(bytes))
    memory == C_NULL && return C_NULL
    data = ccall((:GlobalLock, kernel32), Ptr{UInt8}, (Ptr{Cvoid},), memory)
    if data == C_NULL
        ccall((:GlobalFree, kernel32), Ptr{Cvoid}, (Ptr{Cvoid},), memory)
        return C_NULL
    end
    GC.@preserve bytes unsafe_copyto!(data, pointer(bytes), length(bytes))
    ccall((:GlobalUnlock, kernel32), Cint, (Ptr{Cvoid},), memory)
    return memory
end

# ---------------------------------------------------------------------------
# Dragging and dropping, through OLE (see "Dragging and dropping" in
# platform.jl for what is done with it).
#
# Each window has an IDropTarget, a COM object that Windows calls on this
# thread, while it waits for messages, as things are dragged over the window
# and dropped. Ours is three words: a pointer to a table of the functions
# below, which all share; the window's handle, null once the window is gone;
# and the count of references to it. Windows holds references to it from
# `RegisterDragDrop` until `RevokeDragDrop`, and a drag under way may hold
# one for longer, so its memory is kept in `backend.drop_targets` until the
# window is gone and the count is down to nothing.
#
# What is dragged comes as an IDataObject, which is asked for files
# (CF_HDROP, a list of paths, as WM_DROPFILES gives them), a link
# ("UniformResourceLocatorW", which browsers give, taken as files are; see
# "Dragging and dropping" in platform.jl) and text (CF_UNICODETEXT, UTF-16).
# (IDropTarget and IDataObject in Microsoft's documentation; GLFW only takes
# files, through WM_DROPFILES.)

struct FORMATETC
    format::UInt16
    device::Ptr{Cvoid}
    aspect::UInt32
    index::Int32
    tymed::UInt32
end

struct STGMEDIUM
    tymed::UInt32
    handle::Ptr{Cvoid}
    release::Ptr{Cvoid}
end

const CF_UNICODETEXT, CF_HDROP = UInt16(13), UInt16(15)
const DROPEFFECT_NONE, DROPEFFECT_COPY = UInt32(0), UInt32(1)
const S_OK, E_NOINTERFACE = Int32(0), reinterpret(Int32, 0x80004002)
const IDATAOBJECT_GETDATA, IDATAOBJECT_QUERYGETDATA = 3, 5

# The whole of what is dragged (DVASPECT_CONTENT, every index), in memory (TYMED_HGLOBAL).
_win32_format(format::UInt16) = FORMATETC(format, C_NULL, 1, -1, 1)

# The function at `index` in the table of the COM object `object`.
_win32_method(object::Ptr{Cvoid}, index::Int) =
    unsafe_load(unsafe_load(Ptr{Ptr{Ptr{Cvoid}}}(object)), index + 1)

_win32_offers(data::Ptr{Cvoid}, format::UInt16) =
    ccall(_win32_method(data, IDATAOBJECT_QUERYGETDATA), Int32, (Ptr{Cvoid}, Ref{FORMATETC}),
          data, _win32_format(format)) == S_OK

# What `read` makes of what `data` holds as `format`, which it is given as a
# handle to memory; `nothing` if `data` will not give it.
function _win32_get_data(read::F, data::Ptr{Cvoid}, format::UInt16) where {F}
    medium = Ref(STGMEDIUM(0, C_NULL, C_NULL))
    ccall(_win32_method(data, IDATAOBJECT_GETDATA), Int32, (Ptr{Cvoid}, Ref{FORMATETC}, Ptr{STGMEDIUM}),
          data, _win32_format(format), medium) == S_OK || return nothing
    try
        return medium[].tymed == 1 && medium[].handle != C_NULL ? read(medium[].handle) : nothing
    finally
        ccall((:ReleaseStgMedium, ole32), Cvoid, (Ptr{STGMEDIUM},), medium)
    end
end

# The paths in a list of files (an HDROP).
function _win32_dropped_files(drop::Ptr{Cvoid})
    paths = String[]
    # An index of all ones asks how many there are; no buffer asks how long
    # one is, in UTF-16 units and without the zero at its end.
    count = ccall((:DragQueryFileW, shell32), UInt32, (Ptr{Cvoid}, UInt32, Ptr{UInt16}, UInt32),
                  drop, 0xffffffff, C_NULL, 0)
    for index in 0:Int(count)-1
        units = ccall((:DragQueryFileW, shell32), UInt32, (Ptr{Cvoid}, UInt32, Ptr{UInt16}, UInt32),
                      drop, index, C_NULL, 0)
        buffer = zeros(UInt16, units + 1)
        copied = ccall((:DragQueryFileW, shell32), UInt32, (Ptr{Cvoid}, UInt32, Ptr{UInt16}, UInt32),
                       drop, index, buffer, units + 1)
        copied > 0 && push!(paths, transcode(String, buffer[1:copied]))
    end
    return _dropped_files(paths)
end

# What is dropped as files: the files, or else a link, which is no local file.
function _win32_dropped_items(data::Ptr{Cvoid})
    files = _win32_get_data(_win32_dropped_files, data, CF_HDROP)
    files === nothing || return files
    backend = _win32_backend()
    (backend isa Win32Backend && backend.link_format != 0) || return nothing
    link = _win32_get_data(_win32_dropped_text, data, backend.link_format)
    return link === nothing ? nothing : _dropped_files(String[], [link])
end

# UTF-16 text that ends with a zero, or with the memory.
function _win32_dropped_text(memory::Ptr{Cvoid})
    data = ccall((:GlobalLock, kernel32), Ptr{UInt16}, (Ptr{Cvoid},), memory)
    data == C_NULL && return nothing
    units = 0
    try
        limit = Int(ccall((:GlobalSize, kernel32), Csize_t, (Ptr{Cvoid},), memory)) ÷ 2
        while units < limit && unsafe_load(data, units + 1) != 0
            units += 1
        end
        text = transcode(String, _copy_from_c!(Vector{UInt16}(undef, units), data))
        return isvalid(text) ? text : nothing
    finally
        ccall((:GlobalUnlock, kernel32), Cint, (Ptr{Cvoid},), memory)
    end
end

function _win32_drop_target(backend::Win32Backend, hwnd::HWND)
    target = Ptr{Cvoid}[pointer(backend.drop_functions), hwnd, C_NULL]
    backend.drop_targets[Ptr{Cvoid}(pointer(target))] = target
    return target
end

# The window is going: Windows is to call its IDropTarget no more, and any
# call that still comes finds no window.
function _win32_retire_drop_target!(backend::Win32Backend, target::Vector{Ptr{Cvoid}}, hwnd::HWND)
    target[2] = C_NULL
    backend.ole && ccall((:RevokeDragDrop, ole32), Int32, (HWND,), hwnd)
    target[3] == C_NULL && delete!(backend.drop_targets, Ptr{Cvoid}(pointer(target)))
    return
end

function _win32_drop_window(this::Ptr{Cvoid})
    backend = _win32_backend()
    backend isa Win32Backend || return nothing
    hwnd = unsafe_load(Ptr{HWND}(this), 2)
    return hwnd == C_NULL ? nothing : get(backend.windows, hwnd, nothing)
end

# A POINTL, which comes in one register, on the screen, in pixels of the window.
function _win32_client_point(window::Win32Window, point::UInt64)
    client = Ref((reinterpret(Int32, point % UInt32), reinterpret(Int32, (point >> 32) % UInt32)))
    ccall((:ScreenToClient, user32), Cint, (HWND, Ptr{NTuple{2,Int32}}), window.hwnd, client)
    return Float64(client[][1]), Float64(client[][2])
end

# IUnknown: the object is an IUnknown and an IDropTarget, whose GUIDs are
# {00000000-0000-0000-C000-000000000046} and {00000122-...}.
function _win32_drop_query(this::Ptr{Cvoid}, interface::Ptr{Cvoid}, out::Ptr{Ptr{Cvoid}})::Int32
    words = unsafe_load(Ptr{NTuple{2,UInt64}}(interface))
    known = words[2] == 0x46000000000000c0 && (words[1] == 0 || words[1] == 0x122)
    unsafe_store!(out, known ? this : C_NULL)
    known && _win32_drop_add_ref(this)      # the caller releases what it is given
    return known ? S_OK : E_NOINTERFACE
end

function _win32_drop_add_ref(this::Ptr{Cvoid})::UInt32
    count = unsafe_load(Ptr{UInt}(this), 3) + 1
    unsafe_store!(Ptr{UInt}(this), count, 3)
    return count % UInt32
end

function _win32_drop_release(this::Ptr{Cvoid})::UInt32
    count = unsafe_load(Ptr{UInt}(this), 3)
    count == 0 && return UInt32(0)
    count -= 1
    unsafe_store!(Ptr{UInt}(this), count, 3)
    # The last reference to the target of a window that is gone: its memory
    # can go too. Nothing of it is touched after this.
    if count == 0 && unsafe_load(Ptr{HWND}(this), 2) == C_NULL
        backend = _win32_backend()
        backend isa Win32Backend && delete!(backend.drop_targets, this)
    end
    return count % UInt32
end

function _win32_drag_enter(this::Ptr{Cvoid}, data::Ptr{Cvoid}, keys::UInt32, point::UInt64,
                           effect::Ptr{UInt32})::Int32
    try
        window = _win32_drop_window(this)
        backend = _win32_backend()
        if window !== nothing && backend isa Win32Backend
            window.drag_files = _win32_offers(data, CF_HDROP) ||
                                (backend.link_format != 0 && _win32_offers(data, backend.link_format))
            window.drag_text = _win32_offers(data, CF_UNICODETEXT)
        end
    catch
    end
    return _win32_drag_over(this, keys, point, effect)
end

# Asked again and again while the drag is over the window, moving or not:
# whether it would be taken here, and how. Only ever as a copy, so that the
# program it comes from never takes the drop as a move and deletes the files.
function _win32_drag_over(this::Ptr{Cvoid}, keys::UInt32, point::UInt64, effect::Ptr{UInt32})::Int32
    answer = DROPEFFECT_NONE
    try
        window = _win32_drop_window(this)
        if window !== nothing
            x, y = _win32_client_point(window, point)
            _drag_over!(window.inbox, x, y, window.drag_files, window.drag_text) &&
                unsafe_load(effect) & DROPEFFECT_COPY != 0 && (answer = DROPEFFECT_COPY)
        end
    catch
    end
    unsafe_store!(effect, answer)
    return S_OK
end

function _win32_drag_leave(this::Ptr{Cvoid})::Int32
    try
        window = _win32_drop_window(this)
        window === nothing || _drag_end!(window.inbox)
    catch
    end
    return S_OK
end

function _win32_drop(this::Ptr{Cvoid}, data::Ptr{Cvoid}, keys::UInt32, point::UInt64,
                     effect::Ptr{UInt32})::Int32
    answer = DROPEFFECT_NONE
    try
        window = _win32_drop_window(this)
        if window !== nothing
            x, y = _win32_client_point(window, point)
            dropped = _drop!(window.inbox, x, y, window.drag_files, window.drag_text,
                             () -> _win32_dropped_items(data),
                             () -> _win32_get_data(_win32_dropped_text, data, CF_UNICODETEXT))
            dropped && unsafe_load(effect) & DROPEFFECT_COPY != 0 && (answer = DROPEFFECT_COPY)
        end
    catch
    end
    unsafe_store!(effect, answer)
    return S_OK
end

# The table of an IDropTarget: IUnknown's three functions, then its own four.
_win32_drop_functions() = Ptr{Cvoid}[
    @cfunction(_win32_drop_query, Int32, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}})),
    @cfunction(_win32_drop_add_ref, UInt32, (Ptr{Cvoid},)),
    @cfunction(_win32_drop_release, UInt32, (Ptr{Cvoid},)),
    @cfunction(_win32_drag_enter, Int32, (Ptr{Cvoid}, Ptr{Cvoid}, UInt32, UInt64, Ptr{UInt32})),
    @cfunction(_win32_drag_over, Int32, (Ptr{Cvoid}, UInt32, UInt64, Ptr{UInt32})),
    @cfunction(_win32_drag_leave, Int32, (Ptr{Cvoid},)),
    @cfunction(_win32_drop, Int32, (Ptr{Cvoid}, Ptr{Cvoid}, UInt32, UInt64, Ptr{UInt32})),
]

# ---------------------------------------------------------------------------
# The file dialog: Windows's own, an IFileOpenDialog or IFileSaveDialog.
#
# Its `Show` only returns when the dialog is closed, running a message loop
# of its own meanwhile, as Windows does while the edge of a window is
# dragged: our windows get their messages from it, and `_wake` reaches the
# helper window, where the work the platform thread is woken for is then done
# (see `_win32_work_while_modal!`). So the dialog is shown on the platform
# thread and nothing waits for it. It is given no owner: Windows would keep
# the mouse and the keyboard from a window that owned it, and the window is
# to stay in use.
#
# `Show` is not called while a request is carried out: the request would not
# end before the dialog did. `_show_file_dialog!` only notes the dialog,
# and `_process_events!` shows it. Closing it is `IFileDialog::Close`, called
# from inside its loop, after which `Show` returns.

struct GUID
    a::UInt32
    b::UInt16
    c::UInt16
    d::NTuple{8,UInt8}
end

const CLSID_FILE_OPEN_DIALOG = GUID(0xdc1c5a9c, 0xe88a, 0x4dde, (0xa5, 0xa1, 0x60, 0xf8, 0x2a, 0x20, 0xae, 0xf7))
const CLSID_FILE_SAVE_DIALOG = GUID(0xc0b4e2f3, 0xba21, 0x4773, (0x8d, 0xba, 0x33, 0x5e, 0xc9, 0x46, 0xeb, 0x8b))
const IID_FILE_OPEN_DIALOG = GUID(0xd57c7288, 0xd4ad, 0x4768, (0xbe, 0x02, 0x9d, 0x96, 0x95, 0x32, 0xd9, 0x60))
const IID_FILE_SAVE_DIALOG = GUID(0x84bccd23, 0x5fde, 0x4cdb, (0xae, 0xa4, 0xaf, 0x64, 0xb8, 0x3d, 0x78, 0xab))
const IID_SHELL_ITEM = GUID(0x43826d1e, 0xe718, 0x42ee, (0xbc, 0x55, 0xa1, 0xe2, 0x61, 0xc3, 0x7b, 0xfe))

# Where the functions used here are in the tables of these objects.
const IUNKNOWN_RELEASE = 2
const IFILEDIALOG_SHOW, IFILEDIALOG_SETFILETYPES, IFILEDIALOG_SETOPTIONS, IFILEDIALOG_GETOPTIONS = 3, 4, 9, 10
const IFILEDIALOG_SETFOLDER, IFILEDIALOG_SETFILENAME, IFILEDIALOG_SETTITLE, IFILEDIALOG_GETRESULT = 12, 15, 17, 20
const IFILEDIALOG_SETDEFAULTEXTENSION, IFILEDIALOG_CLOSE, IFILEOPENDIALOG_GETRESULTS = 22, 23, 27
const ISHELLITEM_GETDISPLAYNAME, ISHELLITEMARRAY_GETCOUNT, ISHELLITEMARRAY_GETITEMAT = 5, 7, 8
const FOS_PICKFOLDERS, FOS_FORCEFILESYSTEM, FOS_ALLOWMULTISELECT = UInt32(0x20), UInt32(0x40), UInt32(0x200)
const SIGDN_FILESYSPATH = 0x80058000
# What `Show` returns when the dialog is closed without choosing, by the
# user or by `Close`, which is given it to return.
const WIN32_CANCELLED = reinterpret(Int32, 0x800704c7)
const WIN32_DIALOG_TIMER = UInt(1)

_win32_release(object::Ptr{Cvoid}) =
    object == C_NULL ? UInt32(0) : ccall(_win32_method(object, IUNKNOWN_RELEASE), UInt32, (Ptr{Cvoid},), object)

# Text for Windows, which ends at a NUL.
_win32_text(text::String) = _wide(replace(text, '\0' => ""))

_show_file_dialog!(backend::Win32Backend, handle::Ptr{Cvoid}, dialog::FileDialog) =
    (backend.ole && push!(backend.dialogs, dialog); nothing)

function _hide_file_dialog!(backend::Win32Backend, dialog::FileDialog)
    filter!(waiting -> waiting.serial != dialog.serial, backend.dialogs)
    backend.dialog != C_NULL && backend.dialog_serial == dialog.serial && _win32_close_dialog!(backend)
    return
end

# Tell the dialog that is showing to close. It does when its loop next runs;
# should it not, as it might if it were not quite open yet, a timer asks again.
function _win32_close_dialog!(backend::Win32Backend)
    backend.dialog_closing ||
        ccall((:SetTimer, user32), UInt, (HWND, UInt, UInt32, Ptr{Cvoid}), backend.helper, WIN32_DIALOG_TIMER, 250, C_NULL)
    backend.dialog_closing = true
    ccall(_win32_method(backend.dialog, IFILEDIALOG_CLOSE), Int32, (Ptr{Cvoid}, Int32), backend.dialog, WIN32_CANCELLED)
    return
end

function _win32_show_dialogs!(backend::Win32Backend)
    while backend.dialog == C_NULL && !isempty(backend.dialogs)
        dialog = popfirst!(backend.dialogs)
        try
            _win32_show_dialog!(backend, dialog)
        catch
            # No dialog, then: the file picker's panel is all there is.
        end
    end
    return
end

# Show `dialog`, and when the user has answered it, say so. Returns once it
# is closed.
function _win32_show_dialog!(backend::Win32Backend, dialog::FileDialog)
    options = dialog.options
    created = Ref{Ptr{Cvoid}}(C_NULL)
    # 1 is CLSCTX_INPROC_SERVER.
    result = ccall((:CoCreateInstance, ole32), Int32, (Ref{GUID}, Ptr{Cvoid}, UInt32, Ref{GUID}, Ptr{Ptr{Cvoid}}),
                   options.save ? CLSID_FILE_SAVE_DIALOG : CLSID_FILE_OPEN_DIALOG, C_NULL, 1,
                   options.save ? IID_FILE_SAVE_DIALOG : IID_FILE_OPEN_DIALOG, created)
    this = created[]
    (result == S_OK && this != C_NULL) || return
    paths = String[]
    answered = false
    try
        _win32_prepare_dialog(this, options)
        backend.dialog, backend.dialog_serial, backend.dialog_closing = this, dialog.serial, false
        backend.modal += 1
        show = _win32_method(this, IFILEDIALOG_SHOW)
        # GC-safe, as it lasts for as long as the dialog is open.
        result = @ccall gc_safe = true $show(this::Ptr{Cvoid}, C_NULL::HWND)::Int32
        if result == S_OK
            paths = options.save ? _win32_dialog_result(this) : _win32_dialog_results(this)
            answered = true
        elseif result == WIN32_CANCELLED
            answered = !backend.dialog_closing      # the user's doing, not ours
        end
    finally
        backend.modal = max(0, backend.modal - 1)
        backend.dialog, backend.dialog_serial, backend.dialog_closing = C_NULL, 0, false
        ccall((:KillTimer, user32), Cint, (HWND, UInt), backend.helper, WIN32_DIALOG_TIMER)
        _win32_release(this)
    end
    answered && _answer_file_dialog!(dialog.inbox, dialog.serial, paths)
    # A lock of the mouse that waited for the dialog to close takes effect now.
    foreach(window -> _win32_update_lock!(backend, window), values(backend.windows))
    return
end

# Set the dialog `this` up as `options` ask. What it will not take is left
# as it is: a dialog that starts in another folder is still a dialog.
function _win32_prepare_dialog(this::Ptr{Cvoid}, options::FileDialogOptions)
    flags = Ref{UInt32}(0)
    ccall(_win32_method(this, IFILEDIALOG_GETOPTIONS), Int32, (Ptr{Cvoid}, Ptr{UInt32}), this, flags)
    # Only what has a path: not a library, nor a file on a phone.
    wanted = flags[] | FOS_FORCEFILESYSTEM | (options.folders ? FOS_PICKFOLDERS : UInt32(0)) |
             (options.multiple ? FOS_ALLOWMULTISELECT : UInt32(0))
    ccall(_win32_method(this, IFILEDIALOG_SETOPTIONS), Int32, (Ptr{Cvoid}, UInt32), this, wanted)
    isempty(options.title) ||
        ccall(_win32_method(this, IFILEDIALOG_SETTITLE), Int32, (Ptr{Cvoid}, Ptr{UInt16}), this, _win32_text(options.title))
    options.save && !isempty(options.name) &&
        ccall(_win32_method(this, IFILEDIALOG_SETFILENAME), Int32, (Ptr{Cvoid}, Ptr{UInt16}), this, _win32_text(options.name))
    if !isempty(options.folder)
        item = Ref{Ptr{Cvoid}}(C_NULL)
        found = ccall((:SHCreateItemFromParsingName, shell32), Int32, (Ptr{UInt16}, Ptr{Cvoid}, Ref{GUID}, Ptr{Ptr{Cvoid}}),
                      _win32_text(abspath(options.folder)), C_NULL, IID_SHELL_ITEM, item)
        if found == S_OK && item[] != C_NULL
            ccall(_win32_method(this, IFILEDIALOG_SETFOLDER), Int32, (Ptr{Cvoid}, Ptr{Cvoid}), this, item[])
            _win32_release(item[])
        end
    end
    # Kinds of file: a name, and its patterns with `;` between them.
    kinds = filter(kind -> !isempty(kind.second), options.filters)
    if !isempty(kinds) && !options.folders
        texts = Vector{UInt16}[]
        for (name, patterns) in kinds
            push!(texts, _win32_text(name), _win32_text(join(patterns, ';')))
        end
        GC.@preserve texts begin
            table = Ptr{UInt16}[pointer(text) for text in texts]
            ccall(_win32_method(this, IFILEDIALOG_SETFILETYPES), Int32, (Ptr{Cvoid}, UInt32, Ptr{Ptr{UInt16}}),
                  this, length(kinds), table)
        end
    end
    if options.save
        # What a name typed without an extension is given: that of the name
        # it starts with, or else of the first kind of file.
        extension = String(lstrip(splitext(options.name)[2], '.'))
        isempty(extension) && (extensions = _filter_extensions(kinds); isempty(extensions) || (extension = extensions[1]))
        isempty(extension) ||
            ccall(_win32_method(this, IFILEDIALOG_SETDEFAULTEXTENSION), Int32, (Ptr{Cvoid}, Ptr{UInt16}), this, _win32_text(extension))
    end
    return
end

# The path of a shell item, which is then let go of; "" if it has none.
function _win32_item_path!(item::Ptr{Cvoid})
    item == C_NULL && return ""
    name = Ref{Ptr{UInt16}}(C_NULL)
    result = ccall(_win32_method(item, ISHELLITEM_GETDISPLAYNAME), Int32, (Ptr{Cvoid}, UInt32, Ptr{Ptr{UInt16}}),
                   item, SIGDN_FILESYSPATH, name)
    _win32_release(item)
    (result == S_OK && name[] != C_NULL) || return ""
    units = 0
    while unsafe_load(name[], units + 1) != 0
        units += 1
    end
    path = transcode(String, _copy_from_c!(Vector{UInt16}(undef, units), name[]))
    ccall((:CoTaskMemFree, ole32), Cvoid, (Ptr{Cvoid},), name[])
    return path
end

# What was chosen in a dialog for saving: one file.
function _win32_dialog_result(this::Ptr{Cvoid})
    item = Ref{Ptr{Cvoid}}(C_NULL)
    ccall(_win32_method(this, IFILEDIALOG_GETRESULT), Int32, (Ptr{Cvoid}, Ptr{Ptr{Cvoid}}), this, item)
    path = _win32_item_path!(item[])
    return isempty(path) ? String[] : String[path]
end

# What was chosen in a dialog for opening.
function _win32_dialog_results(this::Ptr{Cvoid})
    paths = String[]
    items = Ref{Ptr{Cvoid}}(C_NULL)
    ccall(_win32_method(this, IFILEOPENDIALOG_GETRESULTS), Int32, (Ptr{Cvoid}, Ptr{Ptr{Cvoid}}), this, items)
    items[] == C_NULL && return paths
    count = Ref{UInt32}(0)
    ccall(_win32_method(items[], ISHELLITEMARRAY_GETCOUNT), Int32, (Ptr{Cvoid}, Ptr{UInt32}), items[], count)
    for index in 0:Int(count[])-1
        item = Ref{Ptr{Cvoid}}(C_NULL)
        ccall(_win32_method(items[], ISHELLITEMARRAY_GETITEMAT), Int32, (Ptr{Cvoid}, UInt32, Ptr{Ptr{Cvoid}}),
              items[], index, item)
        path = _win32_item_path!(item[])
        isempty(path) || push!(paths, path)
    end
    _win32_release(items[])
    return paths
end
