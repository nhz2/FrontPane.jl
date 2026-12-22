# The Wayland backend: Linux desktops that run a Wayland compositor.
#
# Wayland is a protocol spoken over a socket; libwayland-client is the library
# that speaks it, and it has to be the one used here, because the graphics
# driver presents frames through the same connection and needs libwayland's
# objects to do it. It is the system's copy rather than a bundled one for the
# same reason: the driver is the system's, and both must be one library.
# Keyboard layouts are handled with libxkbcommon, likewise the system's copy,
# which knows where this system keeps its tables for composing characters.
#
# libwayland is used at its lowest level, which suits calling from Julia:
# every request is one call of `wl_proxy_marshal_array_flags` with the number
# of the request and its arguments, and every event arrives at one function,
# `_wl_dispatch`, with the number of the event and its arguments.
#
# Windows get their title bar and borders from the compositor ("server-side
# decorations"). A compositor that does not offer that, or that cannot be
# asked for a pointer shape by name, is left to the X11 backend, which such
# compositors run for programs like this one.
#
# Input methods (for Chinese, Japanese, Korean, ...) are reached through the
# text-input protocol, version 3, while the application says that text is
# being entered. Under Wayland the input method only shows its candidates; the
# text being composed is the application's to show, and is passed on to it as
# `EventTags.composition` events. Otherwise, and where there is no input
# method, text is what the keyboard layout and dead keys produce.
#
# Locking the mouse needs two protocols that most compositors offer: pointer
# constraints, to hold the pointer still, and relative pointer, to hear how
# far the mouse moves while it is held. A compositor without the first never
# lets the lock take effect; without the second, a locked mouse reports nothing.

const libwayland = "libwayland-client.so.0"
const libxkbcommon = "libxkbcommon.so.0"

# ---------------------------------------------------------------------------
# Talking to libwayland.

# An argument of a request or an event: a C union, eight bytes.
const WlArgument = UInt64
_wl_uint(value::Integer) = WlArgument(value % UInt32)
_wl_int(value::Integer) = WlArgument(reinterpret(UInt32, Int32(value)))
_wl_object(proxy::Ptr{Cvoid}) = WlArgument(UInt(proxy))
_wl_fixed(value::Real) = _wl_int(round(Int32, clamp(value * 256, -2.0^31, 2.0^31 - 1)))  # 24.8 fixed point
const WL_NEW = WlArgument(0)                                    # where a request names the object it creates

_wl_version(proxy::Ptr{Cvoid}) = ccall((:wl_proxy_get_version, libwayland), UInt32, (Ptr{Cvoid},), proxy)

# The arguments of a request, which C takes as an array of them: numbers made
# above, and strings, which are passed by their address. Passed to C, the
# strings are kept alive until libwayland has read them.
struct WlArguments{T<:Tuple}
    values::T
end

# What `cconvert` makes of the arguments: the array for C, and what it made of
# each argument.
struct _WlConvertedArguments{N,T<:Tuple}
    array::Base.RefValue{NTuple{N,WlArgument}}
    converted::T
end
struct _WlConvertedString{C}
    converted::C
end

_wl_cconvert(value::WlArgument) = value
_wl_cconvert(text::String) = _WlConvertedString(Base.cconvert(Cstring, text))
_wl_unsafe_convert(value::WlArgument) = value
_wl_unsafe_convert(text::_WlConvertedString) =
    WlArgument(UInt(Ptr{UInt8}(Base.unsafe_convert(Cstring, text.converted))))

Base.cconvert(::Type{Ptr{WlArgument}}, arguments::WlArguments{<:NTuple{N,Any}}) where {N} =
    _WlConvertedArguments(Ref{NTuple{N,WlArgument}}(), map(_wl_cconvert, arguments.values))

function Base.unsafe_convert(::Type{Ptr{WlArgument}}, arguments::_WlConvertedArguments)
    arguments.array[] = map(_wl_unsafe_convert, arguments.converted)
    return Base.unsafe_convert(Ptr{WlArgument}, arguments.array)
end

# Send request number `opcode` to `proxy`. A request that creates an object
# names its interface, and the new object is returned.
function _wl_send(proxy::Ptr{Cvoid}, opcode::Integer, arguments::Vararg{Union{WlArgument,String},N};
                  interface::Ptr{Cvoid} = C_NULL, version::Integer = 0, destroy::Bool = false) where {N}
    return ccall((:wl_proxy_marshal_array_flags, libwayland), Ptr{Cvoid},
        (Ptr{Cvoid}, UInt32, Ptr{Cvoid}, UInt32, UInt32, Ptr{WlArgument}),
        proxy, opcode, interface, version == 0 ? _wl_version(proxy) : version, destroy ? 1 : 0,
        WlArguments(arguments))
end

_wl_destroy(proxy::Ptr{Cvoid}, opcode::Integer) =
    proxy == C_NULL ? C_NULL : _wl_send(proxy, opcode; destroy = true)

# The arguments of an event, by position (from 1) and kind.
_arg_uint(arguments::Ptr{WlArgument}, i::Int) = unsafe_load(arguments, i) % UInt32
_arg_int(arguments::Ptr{WlArgument}, i::Int) = reinterpret(Int32, unsafe_load(arguments, i) % UInt32)
_arg_fixed(arguments::Ptr{WlArgument}, i::Int) = _arg_int(arguments, i) / 256       # 24.8 fixed point
_arg_object(arguments::Ptr{WlArgument}, i::Int) = Ptr{Cvoid}(UInt(unsafe_load(arguments, i)))
function _arg_string(arguments::Ptr{WlArgument}, i::Int)
    text = Ptr{UInt8}(UInt(unsafe_load(arguments, i)))
    return text == C_NULL ? "" : unsafe_string(text)
end
# A `wl_array` of 32-bit numbers: { size in bytes, allocated, data }.
function _arg_uints(arguments::Ptr{WlArgument}, i::Int)
    array = Ptr{UInt}(UInt(unsafe_load(arguments, i)))
    array == C_NULL && return UInt32[]
    count = Int(unsafe_load(array, 1)) ÷ 4
    data = Ptr{UInt32}(unsafe_load(array, 3))
    return UInt32[unsafe_load(data, k) for k in 1:count]
end

# What libwayland needs to know of an interface: its requests and events, in
# order, with the kinds of their arguments as a string of letters (u and i for
# numbers, f fixed point, s a string, o an object, n a new object, a an array,
# h a file descriptor; ? before one that may be missing).
struct WlMessage
    name::Ptr{UInt8}
    signature::Ptr{UInt8}
    types::Ptr{Ptr{Cvoid}}
end
struct WlInterface
    name::Ptr{UInt8}
    version::Cint
    method_count::Cint
    methods::Ptr{WlMessage}
    event_count::Cint
    events::Ptr{WlMessage}
end

# A copy of `text` that is never freed, for interfaces that live as long as the process.
_wl_c_string(text::String) = ccall(:strdup, Ptr{UInt8}, (Cstring,), text)

function _wl_messages(messages::Vector{Pair{String,String}})
    isempty(messages) && return Ptr{WlMessage}(C_NULL)
    list = Ptr{WlMessage}(Libc.malloc(sizeof(WlMessage) * length(messages)))
    for (index, (name, signature)) in enumerate(messages)
        # One entry per argument, saying which interface an object has. None
        # of the messages here needs that, so they are all left empty.
        count = max(1, length(signature))
        types = Ptr{Ptr{Cvoid}}(Libc.calloc(count, sizeof(Ptr{Cvoid})))
        unsafe_store!(list, WlMessage(_wl_c_string(name), _wl_c_string(signature), types), index)
    end
    return list
end

# The interfaces of the core protocol are part of libwayland. Those of the
# protocols on top of it are, in a C program, generated from their XML
# description and compiled in; here they are built in memory, once, from the
# same information. The memory is never freed.
function _wl_interface(name::String, version::Integer, requests::Vector{Pair{String,String}},
                       events::Vector{Pair{String,String}})
    interface = Ptr{WlInterface}(Libc.malloc(sizeof(WlInterface)))
    unsafe_store!(interface, WlInterface(_wl_c_string(name), version, length(requests),
                                         _wl_messages(requests), length(events), _wl_messages(events)))
    return Ptr{Cvoid}(interface)
end

# Requests and events by number, as the protocol descriptions order them.
const WL_DISPLAY_GET_REGISTRY = 1
const WL_REGISTRY_BIND = 0
const WL_COMPOSITOR_CREATE_SURFACE = 0
const WL_SURFACE_DESTROY, WL_SURFACE_ATTACH, WL_SURFACE_DAMAGE, WL_SURFACE_FRAME = 0, 1, 2, 3
const WL_SURFACE_COMMIT, WL_SURFACE_SET_BUFFER_SCALE = 6, 8
const WL_SHM_CREATE_POOL, WL_SHM_POOL_CREATE_BUFFER, WL_SHM_POOL_DESTROY, WL_BUFFER_DESTROY = 0, 0, 1, 0
const WL_SHM_FORMAT_ARGB8888 = 0        # B G R A in memory, A multiplied in; every compositor has it
const WL_SHM_FORMAT_XRGB8888 = 1        # B G R X in memory; every compositor has it too
const WL_SEAT_GET_POINTER, WL_SEAT_GET_KEYBOARD = 0, 1
const WL_POINTER_SET_CURSOR, WL_POINTER_RELEASE, WL_KEYBOARD_RELEASE = 0, 1, 0
const WL_DATA_DEVICE_MANAGER_CREATE_DATA_SOURCE, WL_DATA_DEVICE_MANAGER_GET_DATA_DEVICE = 0, 1
const WL_DATA_DEVICE_SET_SELECTION = 1
const WL_DATA_OFFER_ACCEPT, WL_DATA_OFFER_RECEIVE, WL_DATA_OFFER_DESTROY = 0, 1, 2
const WL_DATA_OFFER_FINISH, WL_DATA_OFFER_SET_ACTIONS = 3, 4
const WL_DND_ACTION_COPY = UInt32(1)
const WL_DATA_SOURCE_OFFER, WL_DATA_SOURCE_DESTROY = 0, 1
const XDG_WM_BASE_GET_XDG_SURFACE, XDG_WM_BASE_PONG = 2, 3
const XDG_SURFACE_DESTROY, XDG_SURFACE_GET_TOPLEVEL, XDG_SURFACE_ACK_CONFIGURE = 0, 1, 4
const XDG_TOPLEVEL_DESTROY, XDG_TOPLEVEL_SET_TITLE, XDG_TOPLEVEL_SET_APP_ID = 0, 2, 3
const XDG_TOPLEVEL_SET_MAXIMIZED = 9
const XDG_DECORATION_MANAGER_GET_TOPLEVEL_DECORATION = 1
const XDG_TOPLEVEL_DECORATION_DESTROY, XDG_TOPLEVEL_DECORATION_SET_MODE = 0, 1
const XDG_TOPLEVEL_DECORATION_MODE_SERVER_SIDE = 2
const WP_VIEWPORTER_GET_VIEWPORT = 1
const WP_VIEWPORT_DESTROY, WP_VIEWPORT_SET_DESTINATION = 0, 2
const WP_FRACTIONAL_SCALE_MANAGER_GET_FRACTIONAL_SCALE = 1
const WP_FRACTIONAL_SCALE_DESTROY = 0
const WP_CURSOR_SHAPE_MANAGER_GET_POINTER = 1
const WP_CURSOR_SHAPE_DEVICE_DESTROY, WP_CURSOR_SHAPE_DEVICE_SET_SHAPE = 0, 1
const ZWP_POINTER_CONSTRAINTS_LOCK_POINTER = 1
const ZWP_LOCKED_POINTER_DESTROY, ZWP_LOCKED_POINTER_SET_CURSOR_POSITION_HINT = 0, 1
const ZWP_RELATIVE_POINTER_MANAGER_GET_RELATIVE_POINTER = 1
const ZWP_TEXT_INPUT_MANAGER_GET_TEXT_INPUT = 1
const ZWP_TEXT_INPUT_ENABLE, ZWP_TEXT_INPUT_DISABLE, ZWP_TEXT_INPUT_SET_CONTENT_TYPE = 1, 2, 5
const ZWP_TEXT_INPUT_SET_CURSOR_RECTANGLE, ZWP_TEXT_INPUT_COMMIT = 6, 7
const ZXDG_EXPORTER_EXPORT_TOPLEVEL, ZXDG_EXPORTED_DESTROY = 1, 0
const WP_PRESENTATION_FEEDBACK = 1
const XDG_TOPLEVEL_ICON_MANAGER_CREATE_ICON, XDG_TOPLEVEL_ICON_MANAGER_SET_ICON = 1, 2
const XDG_TOPLEVEL_ICON_DESTROY, XDG_TOPLEVEL_ICON_ADD_BUFFER = 0, 2
const XDG_TOPLEVEL_STATE_MAXIMIZED, XDG_TOPLEVEL_STATE_FULLSCREEN = UInt32(1), UInt32(2)
const XDG_TOPLEVEL_STATE_TILED_LEFT, XDG_TOPLEVEL_STATE_TILED_BOTTOM = UInt32(5), UInt32(8)
const XDG_TOPLEVEL_STATE_SUSPENDED = UInt32(9)
# A lock that the compositor takes up again by itself each time the pointer
# comes back to the window, rather than ending it for good the first time.
const ZWP_LIFETIME_PERSISTENT = UInt32(2)

# The names of the pointer shapes in the cursor-shape protocol.
const WAYLAND_CURSOR_SHAPES = (
    UInt32(1),      # arrow: default
    UInt32(9),      # text
    UInt32(4),      # hand: pointer
    UInt32(8),      # crosshair
    UInt32(26),     # resize_horizontal: ew_resize
    UInt32(27),     # resize_vertical: ns_resize
)
@assert length(WAYLAND_CURSOR_SHAPES) == length(instances(Cursor))

# Which kind of object an event is for; given to libwayland with each object
# that has events, and handed back by it with every one of them.
const WL_REGISTRY, WL_WM_BASE, WL_XDG_SURFACE, WL_TOPLEVEL, WL_SURFACE, WL_FRACTIONAL_SCALE = 1, 2, 3, 4, 5, 6
const WL_SEAT, WL_POINTER, WL_KEYBOARD, WL_DATA_DEVICE, WL_DATA_OFFER, WL_DATA_SOURCE = 7, 8, 9, 10, 11, 12
const WL_DECORATION, WL_FRAME, WL_LOCKED_POINTER, WL_RELATIVE_POINTER, WL_BUFFER = 13, 14, 15, 16, 17
const WL_TEXT_INPUT, WL_EXPORTED, WL_PRESENTATION, WL_FEEDBACK = 18, 19, 20, 21

# ---------------------------------------------------------------------------
# State.

# Shared memory that frames of the software renderer are handed to the
# compositor in (`_show_pixels!`), used again once the compositor releases it.
mutable struct WaylandFrame
    const buffer::Ptr{Cvoid}            # the wl_buffer
    const memory::Ptr{Cvoid}
    const width::Int
    const height::Int
    busy::Bool                          # the compositor has it
end

mutable struct WaylandWindow
    const surface::Ptr{Cvoid}           # the wl_surface, which is also the handle
    const xdg_surface::Ptr{Cvoid}
    const toplevel::Ptr{Cvoid}
    const decoration::Ptr{Cvoid}
    const viewport::Ptr{Cvoid}          # null if sizes are in whole multiples
    const fractional_scale::Ptr{Cvoid}
    const inbox::Inbox
    width::Int32                        # in the compositor's units ("logical pixels")
    height::Int32
    scale::Int32                        # pixels per unit, times 120
    next_width::Int32                   # what the compositor has asked for and not yet got
    next_height::Int32
    # The size it last had while it was not maximized, full screen or tiled,
    # which it goes back to when the compositor leaves the size to it.
    normal_width::Int32
    normal_height::Int32
    suspended::Bool
    configured::Bool                    # the compositor has said how it wants the window
    frame_callback::Ptr{Cvoid}          # answers when the compositor has taken the last frame; null once it has
    # The wp_presentation_feedback of each frame that a `frame_info` event is
    # still to come for, with the frame's number.
    const feedbacks::Vector{Tuple{Ptr{Cvoid},Int}}
    const frames::Vector{WaylandFrame}  # what the software renderer's frames are shown from
    cursor::Cursor
    # The lock of the mouse, while the application wants it: the
    # zwp_locked_pointer_v1, and whether the compositor has it in effect.
    locked_pointer::Ptr{Cvoid}
    pointer_locked::Bool
    # What the application says of entering text: whether it is being entered,
    # and where the caret is, in pixels.
    text_active::Bool
    caret::NTuple{4,Float64}
    # What another program can know the window by, to keep a window of its
    # own with it, as the desktop portal does its file dialog (see
    # `_dialog_parent`): the zxdg_exported_v2, null until it is asked for,
    # and the name the compositor gave.
    exported::Ptr{Cvoid}
    exported_name::String
end

mutable struct WaylandBackend <: Backend
    const display::Ptr{Cvoid}
    const connection::Cint              # the file descriptor of the connection
    const wake_read::Cint               # a pipe that `_wake` writes to
    const wake_write::Cint
    registry::Ptr{Cvoid}
    # The compositor's services, as far as it has them.
    compositor::Ptr{Cvoid}
    wm_base::Ptr{Cvoid}
    seat::Ptr{Cvoid}
    decoration_manager::Ptr{Cvoid}
    viewporter::Ptr{Cvoid}
    fractional_scale_manager::Ptr{Cvoid}
    cursor_shape_manager::Ptr{Cvoid}
    data_device_manager::Ptr{Cvoid}
    pointer_constraints::Ptr{Cvoid}
    relative_pointer_manager::Ptr{Cvoid}
    shm::Ptr{Cvoid}                     # shared memory, for frames of the software renderer
    compositor_version::UInt32
    # The interfaces that are not part of libwayland.
    const interfaces::Dict{String,Ptr{Cvoid}}
    const windows::Dict{Ptr{Cvoid},WaylandWindow}       # by wl_surface
    # The mouse.
    pointer::Ptr{Cvoid}
    cursor_device::Ptr{Cvoid}
    pointer_window::Union{Nothing,WaylandWindow}        # the window the mouse is over
    pointer_serial::UInt32                              # of its arrival there
    relative_pointer::Ptr{Cvoid}        # reports how far the mouse moves, also while locked
    lock_taken::Bool                    # some window's lock took effect, not yet reported
    # The keyboard.
    keyboard::Ptr{Cvoid}
    keyboard_window::Union{Nothing,WaylandWindow}       # the window that has the keyboard
    xkb_context::Ptr{Cvoid}
    xkb_keymap::Ptr{Cvoid}
    xkb_state::Ptr{Cvoid}
    compose_table::Ptr{Cvoid}
    compose_state::Ptr{Cvoid}
    repeat_rate::Int32                  # of a held key, per second; 0 for none
    repeat_delay::Int32                 # before it starts, in milliseconds
    repeat_key::UInt32                  # the key that is repeating, as an XKB key code; 0 for none
    repeat_text::String
    repeat_at::UInt64                   # when it repeats next
    serial::UInt32                      # of the newest key or button event
    # The clipboard.
    data_device::Ptr{Cvoid}
    const offers::Dict{Ptr{Cvoid},Vector{String}}       # the kinds of data of each offer made to us
    selection::Ptr{Cvoid}               # the offer that is the clipboard now, or null
    source::Ptr{Cvoid}                  # what we put on the clipboard, while it is there
    clipboard::String
    clipboard_uris::String              # the files we put there, as a "text/uri-list"; empty for text
    # What is being dragged over one of our windows, see "Dragging and dropping".
    drag_offer::Ptr{Cvoid}              # null while there is no drag
    drag_window::Union{Nothing,WaylandWindow}
    drag_position::Tuple{Float64,Float64}   # in pixels
    drag_serial::UInt32                 # of its `enter`, for `accept`
    drag_files::Bool                    # it is on offer as a list of files
    drag_uris::String                   # ... as this kind: WAYLAND_URI_LIST, NETSCAPE_URL or MOZ_URL
    drag_text::String                   # the kind of text it is on offer as; "" for none
    drag_accepted::String               # what we last told it we would take; "" for nothing
    drag_action::UInt32                 # what the compositor chose to do with it; 0 for nothing
    const text::Vector{UInt8}
    # The input method.
    text_input_manager::Ptr{Cvoid}
    text_input::Ptr{Cvoid}              # the zwp_text_input_v3 of the seat, or null
    text_window::Union{Nothing,WaylandWindow}           # the window text can be entered in
    text_enabled::Bool                  # the input method is in use there
    text_caret::NTuple{4,Int32}         # where it was last told the caret is, in the compositor's units
    composing::String                   # what the application was last told is being composed
    next_composing::String              # what the input method has said since its last `done`
    next_text::String
    exporter::Ptr{Cvoid}                # the zxdg_exporter_v2, which names windows for other programs, or null
    icon_manager::Ptr{Cvoid}            # the xdg_toplevel_icon_manager_v1, which takes windows' icons, or null
    presentation::Ptr{Cvoid}            # the wp_presentation, which says when frames are presented, or null
    presentation_clock::Cint            # the clock it says that in, for `clock_gettime`; -1 until it says which
end

# Events arrive with nothing but the object they are for. Platform thread only.
const WAYLAND = Ref{Union{Nothing,WaylandBackend}}(nothing)

# The description of an interface of the core protocol, which libwayland has.
_wl_core_interface(name::Symbol) = Libdl.dlsym(Libdl.dlopen(libwayland), name)

# ---------------------------------------------------------------------------
# Events.

# Called by libwayland for every event of every object of ours, from inside
# `wl_display_dispatch_pending` on the platform thread.
function _wl_dispatch(kind::Ptr{Cvoid}, proxy::Ptr{Cvoid}, opcode::UInt32, message::Ptr{Cvoid},
                      arguments::Ptr{WlArgument})::Cint
    try
        backend = WAYLAND[]
        backend === nothing || _wl_event!(backend, Int(UInt(kind)), proxy, Int(opcode), arguments)
    catch
    end
    return 0
end

function _wl_listen(proxy::Ptr{Cvoid}, kind::Int)
    ccall((:wl_proxy_add_dispatcher, libwayland), Cint, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
          proxy, @cfunction(_wl_dispatch, Cint, (Ptr{Cvoid}, Ptr{Cvoid}, UInt32, Ptr{Cvoid}, Ptr{WlArgument})),
          Ptr{Cvoid}(UInt(kind)), C_NULL)
    return proxy
end

function _wl_event!(backend::WaylandBackend, kind::Int, proxy::Ptr{Cvoid}, opcode::Int,
                    arguments::Ptr{WlArgument})
    if kind == WL_REGISTRY
        opcode == 0 && _wl_global!(backend, _arg_uint(arguments, 1), _arg_string(arguments, 2),
                                   _arg_uint(arguments, 3))
    elseif kind == WL_WM_BASE
        # "Are you still there?"
        opcode == 0 && _wl_send(proxy, XDG_WM_BASE_PONG, _wl_uint(_arg_uint(arguments, 1)))
    elseif kind == WL_TOPLEVEL
        window = _wl_window(backend, WL_TOPLEVEL, proxy)
        window === nothing && return
        if opcode == 0          # configure: the size and state the compositor wants
            width, height = _arg_int(arguments, 1), _arg_int(arguments, 2)
            states = _arg_uints(arguments, 3)
            if width > 0 && height > 0
                window.next_width, window.next_height = width, height
                normal = !any(state -> state == XDG_TOPLEVEL_STATE_MAXIMIZED ||
                                       state == XDG_TOPLEVEL_STATE_FULLSCREEN ||
                                       XDG_TOPLEVEL_STATE_TILED_LEFT <= state <= XDG_TOPLEVEL_STATE_TILED_BOTTOM,
                              states)
                normal && ((window.normal_width, window.normal_height) = (width, height))
            else
                # Zero leaves the size to us. Coming back from being
                # maximized, that is the size from before, which the
                # compositor may never have known if the window opened so.
                window.next_width, window.next_height = window.normal_width, window.normal_height
            end
            window.suspended = XDG_TOPLEVEL_STATE_SUSPENDED in states
        elseif opcode == 1      # close
            _post!(window.inbox, EventTags.close)
        end
    elseif kind == WL_XDG_SURFACE
        window = _wl_window(backend, WL_XDG_SURFACE, proxy)
        if opcode == 0 && window !== nothing
            # The end of a set of changes. Agree to it; the frame that follows
            # is drawn at the new size.
            _wl_send(proxy, XDG_SURFACE_ACK_CONFIGURE, _wl_uint(_arg_uint(arguments, 1)))
            window.configured = true
            _wl_apply_size!(window, window.next_width, window.next_height, window.scale)
            # Suspended: minimized, on another desktop or completely covered.
            _post!(window.inbox, EventTags.visibility; state = !window.suspended)
        end
    elseif kind == WL_FRACTIONAL_SCALE
        window = _wl_window(backend, WL_FRACTIONAL_SCALE, proxy)
        opcode == 0 && window !== nothing &&
            _wl_apply_size!(window, window.width, window.height, Int32(_arg_uint(arguments, 1)))
    elseif kind == WL_SURFACE
        # Without the fractional scale protocol, whole multiples are said here.
        window = get(backend.windows, proxy, nothing)
        if opcode == 2 && window !== nothing && window.fractional_scale == C_NULL
            factor = max(_arg_int(arguments, 1), Int32(1))
            _wl_send(proxy, WL_SURFACE_SET_BUFFER_SCALE, _wl_int(factor))
            _wl_apply_size!(window, window.width, window.height, Int32(120) * factor)
        end
    elseif kind == WL_BUFFER
        # The compositor is done with a frame of the software renderer.
        if opcode == 0
            for window in values(backend.windows), frame in window.frames
                frame.buffer == proxy && (frame.busy = false)
            end
        end
    elseif kind == WL_FRAME
        # The compositor has taken the frame and is ready for the next one.
        for window in values(backend.windows)
            window.frame_callback == proxy && (window.frame_callback = C_NULL)
        end
        ccall((:wl_proxy_destroy, libwayland), Cvoid, (Ptr{Cvoid},), proxy)
    elseif kind == WL_PRESENTATION
        opcode == 0 && (backend.presentation_clock = _arg_uint(arguments, 1) % Cint)
    elseif kind == WL_FEEDBACK
        # presented (1): seconds as two halves, nanoseconds, the time to the
        # next refresh, and more; or discarded (2).
        opcode == 0 && return
        for window in values(backend.windows)
            index = findfirst(feedback -> feedback[1] == proxy, window.feedbacks)
            index === nothing && continue
            frame = window.feedbacks[index][2]
            deleteat!(window.feedbacks, index)
            if opcode == 1
                seconds = Int64(_arg_uint(arguments, 1)) << 32 | _arg_uint(arguments, 2)
                presented_ns = _wl_presentation_time(backend, seconds * 1_000_000_000 + _arg_uint(arguments, 3))
                shown_at = presented_ns - window.inbox.opened % Int64      # on the window's clock
                info = FrameInfo(frame, true, shown_at, _arg_uint(arguments, 4))
            else
                info = FrameInfo(frame, false, 0, 0)
            end
            _post!(window.inbox, EventTags.frame_info; frame_info = info)
        end
        ccall((:wl_proxy_destroy, libwayland), Cvoid, (Ptr{Cvoid},), proxy)
    elseif kind == WL_SEAT
        opcode == 0 && _wl_seat_capabilities!(backend, _arg_uint(arguments, 1))
    elseif kind == WL_POINTER
        _wl_pointer_event!(backend, opcode, arguments)
    elseif kind == WL_KEYBOARD
        _wl_keyboard_event!(backend, opcode, arguments)
    elseif kind == WL_RELATIVE_POINTER
        # relative_motion: time (2), the move (2), and the move before the
        # system's acceleration, which is what a camera wants.
        window = backend.pointer_window
        opcode == 0 && window !== nothing && window.pointer_locked &&
            _post!(window.inbox, EventTags.motion; x = _wl_pixels(window, _arg_fixed(arguments, 5)),
                   y = _wl_pixels(window, _arg_fixed(arguments, 6)), relative = true)
    elseif kind == WL_LOCKED_POINTER
        window = _wl_window(backend, WL_LOCKED_POINTER, proxy)
        window === nothing && return
        if opcode == 0          # locked
            window.pointer_locked = true
            backend.pointer_window === window && _wl_show_cursor(backend)
            _wl_lock_hint!(window)
            # Reported after everything that arrived with it is handled; see
            # `_wl_report_locks!`.
            backend.lock_taken = true
        elseif opcode == 1      # unlocked: the window lost the pointer or the keyboard
            window.pointer_locked = false
            backend.pointer_window === window && _wl_show_cursor(backend)
            _set_locked!(window.inbox, false)
        end
    elseif kind == WL_EXPORTED
        # handle: the name the compositor knows the window by.
        if opcode == 0
            for window in values(backend.windows)
                window.exported == proxy && (window.exported_name = _arg_string(arguments, 1))
            end
        end
    elseif kind == WL_TEXT_INPUT
        _wl_text_event!(backend, opcode, arguments)
    elseif kind == WL_DATA_DEVICE
        if opcode == 0          # data_offer: a new offer, whose kinds of data follow
            offer = _arg_object(arguments, 1)
            backend.offers[offer] = String[]
            _wl_listen(offer, WL_DATA_OFFER)
        elseif 1 <= opcode <= 4 # enter, leave, motion, drop: see "Dragging and dropping"
            _wl_drag_event!(backend, opcode, arguments)
        elseif opcode == 5      # selection: this offer, or nothing, is the clipboard now
            offer = _arg_object(arguments, 1)
            for other in collect(keys(backend.offers))
                (other == offer || other == backend.drag_offer) && continue
                _wl_destroy(other, WL_DATA_OFFER_DESTROY)
                delete!(backend.offers, other)
            end
            backend.selection = offer
        end
    elseif kind == WL_DATA_OFFER
        kinds = get(backend.offers, proxy, nothing)
        opcode == 0 && kinds !== nothing && push!(kinds, _arg_string(arguments, 1))
        # action: what the compositor chose to do with what is dragged, from
        # what we would and the program it comes from allows.
        opcode == 2 && proxy == backend.drag_offer && (backend.drag_action = _arg_uint(arguments, 1))
    elseif kind == WL_DATA_SOURCE
        if opcode == 1          # send: another program wants what we put on the clipboard
            descriptor = _arg_int(arguments, 2)
            wanted = _arg_string(arguments, 1)
            text = wanted == WAYLAND_URI_LIST ? backend.clipboard_uris :
                   wanted == GNOME_COPIED_FILES ? _gnome_copied_files(backend.clipboard_uris) : backend.clipboard
            converted = Base.cconvert(Ptr{UInt8}, text)
            GC.@preserve converted begin
                start = Base.unsafe_convert(Ptr{UInt8}, converted)
                written = 0
                while written < sizeof(text)
                    count = ccall(:write, Cssize_t, (Cint, Ptr{UInt8}, Csize_t),
                                  descriptor, start + written, sizeof(text) - written)
                    count <= 0 && break
                    written += count
                end
            end
            ccall(:close, Cint, (Cint,), descriptor)
        elseif opcode == 2      # cancelled: something else is on the clipboard now
            _wl_destroy(proxy, WL_DATA_SOURCE_DESTROY)
            proxy == backend.source &&
                ((backend.source, backend.clipboard, backend.clipboard_uris) = (C_NULL, "", ""))
        end
    end
    return
end

# The window an object belongs to.
function _wl_window(backend::WaylandBackend, kind::Int, proxy::Ptr{Cvoid})
    for window in values(backend.windows)
        object = kind == WL_TOPLEVEL ? window.toplevel : kind == WL_XDG_SURFACE ? window.xdg_surface :
                 kind == WL_LOCKED_POINTER ? window.locked_pointer : window.fractional_scale
        object == proxy && return window
    end
    return nothing
end

# The compositor announced one of its services.
function _wl_global!(backend::WaylandBackend, name::UInt32, interface::String, version::UInt32)
    bind(description::Ptr{Cvoid}, wanted::Integer) = _wl_send(backend.registry,
        WL_REGISTRY_BIND, _wl_uint(name), interface, _wl_uint(min(version, wanted)), WL_NEW;
        interface = description, version = min(version, wanted))
    extension(wanted::Integer) = bind(backend.interfaces[interface], wanted)
    if interface == "wl_compositor"
        backend.compositor_version = min(version, UInt32(6))
        backend.compositor = bind(_wl_core_interface(:wl_compositor_interface), 6)
    elseif interface == "xdg_wm_base"
        backend.wm_base = _wl_listen(extension(6), WL_WM_BASE)
    elseif interface == "wl_seat" && backend.seat == C_NULL
        # Version 5: the mouse wheel is reported in one way, not in three.
        backend.seat = _wl_listen(bind(_wl_core_interface(:wl_seat_interface), 5), WL_SEAT)
    elseif interface == "zxdg_decoration_manager_v1"
        backend.decoration_manager = extension(1)
    elseif interface == "wp_viewporter"
        backend.viewporter = extension(1)
    elseif interface == "wp_fractional_scale_manager_v1"
        backend.fractional_scale_manager = extension(1)
    elseif interface == "wp_cursor_shape_manager_v1"
        backend.cursor_shape_manager = extension(1)
    elseif interface == "wl_data_device_manager"
        backend.data_device_manager = bind(_wl_core_interface(:wl_data_device_manager_interface), 3)
    elseif interface == "zwp_pointer_constraints_v1"
        backend.pointer_constraints = extension(1)
    elseif interface == "zwp_relative_pointer_manager_v1"
        backend.relative_pointer_manager = extension(1)
    elseif interface == "zwp_text_input_manager_v3"
        backend.text_input_manager = extension(1)
    elseif interface == "zxdg_exporter_v2"
        backend.exporter = extension(1)
    elseif interface == "xdg_toplevel_icon_manager_v1"
        # It says which sizes it would like icons in; it is given the ones there are.
        backend.icon_manager = extension(1)
    elseif interface == "wp_presentation"
        # Version 1: the time to the next refresh is 0 when the rate varies.
        # Version 2 may give some rate then, without saying that it varies.
        backend.presentation = _wl_listen(extension(1), WL_PRESENTATION)
    elseif interface == "wl_shm"
        backend.shm = bind(_wl_core_interface(:wl_shm_interface), 1)
    end
    return
end

# Take on a size, in the compositor's units, and a scale; tell the
# application if the size in pixels or the scale changed.
function _wl_apply_size!(window::WaylandWindow, width::Int32, height::Int32, scale::Int32)
    inbox = window.inbox
    window.width, window.height, window.scale = width, height, scale
    # Rounded half up, as the protocol asks.
    pixels(units::Int32) = max(1, (units * scale + 60) ÷ 120)
    size = _pack_size(pixels(width), pixels(height))
    inbox.logical_width, inbox.logical_height = width, height
    changed = size != @atomic inbox.framebuffer
    changed |= scale / 120 != @atomic inbox.scale
    @atomic inbox.framebuffer = size
    @atomic inbox.scale = scale / 120
    # Frames are drawn at the size in pixels, and shown at the size in units.
    window.viewport == C_NULL ||
        _wl_send(window.viewport, WP_VIEWPORT_SET_DESTINATION, _wl_int(width), _wl_int(height))
    # Where the pointer is to be put back is said in units, which may have changed.
    changed && _wl_lock_hint!(window)
    changed && _post!(inbox, EventTags.resize)
    return
end

# Positions arrive in the compositor's units.
_wl_pixels(window::WaylandWindow, position::Float64) = position * window.scale / 120

function _wl_seat_capabilities!(backend::WaylandBackend, capabilities::UInt32)
    if capabilities & 1 != 0 && backend.pointer == C_NULL
        backend.pointer = _wl_listen(_wl_send(backend.seat, WL_SEAT_GET_POINTER, WL_NEW;
            interface = _wl_core_interface(:wl_pointer_interface)), WL_POINTER)
        backend.cursor_shape_manager == C_NULL ||
            (backend.cursor_device = _wl_send(backend.cursor_shape_manager, WP_CURSOR_SHAPE_MANAGER_GET_POINTER,
                WL_NEW, _wl_object(backend.pointer); interface = backend.interfaces["wp_cursor_shape_device_v1"]))
        backend.relative_pointer_manager == C_NULL ||
            (backend.relative_pointer = _wl_listen(_wl_send(backend.relative_pointer_manager,
                ZWP_RELATIVE_POINTER_MANAGER_GET_RELATIVE_POINTER, WL_NEW, _wl_object(backend.pointer);
                interface = backend.interfaces["zwp_relative_pointer_v1"]), WL_RELATIVE_POINTER))
        # A lock asked for while there was no mouse to lock.
        for window in values(backend.windows)
            window.inbox.applied_lock && _wl_lock!(backend, window)
        end
    end
    if capabilities & 2 != 0 && backend.keyboard == C_NULL
        backend.keyboard = _wl_listen(_wl_send(backend.seat, WL_SEAT_GET_KEYBOARD, WL_NEW;
            interface = _wl_core_interface(:wl_keyboard_interface)), WL_KEYBOARD)
    end
    return
end

# Show the pointer shape the window under the mouse has asked for, or none
# while its lock is in effect. The cursor-shape protocol has no shape for
# "none"; setting no image as the pointer does it.
function _wl_show_cursor(backend::WaylandBackend)
    window = backend.pointer_window
    window === nothing && return
    if window.pointer_locked
        _wl_send(backend.pointer, WL_POINTER_SET_CURSOR, _wl_uint(backend.pointer_serial),
                 _wl_object(C_NULL), _wl_int(0), _wl_int(0))
    elseif backend.cursor_device != C_NULL
        _wl_send(backend.cursor_device, WP_CURSOR_SHAPE_DEVICE_SET_SHAPE, _wl_uint(backend.pointer_serial),
                 _wl_uint(WAYLAND_CURSOR_SHAPES[Int(window.cursor) + 1]))
    end
    return
end

# --- Locking the mouse. The lock is asked for once and kept until the
# application lets go: with a persistent lifetime the compositor ends it when
# the window loses the pointer or the keyboard and takes it up again when the
# window has both back, saying so each time with `locked` and `unlocked`.

function _wl_lock!(backend::WaylandBackend, window::WaylandWindow)
    (window.locked_pointer != C_NULL || backend.pointer_constraints == C_NULL || backend.pointer == C_NULL) &&
        return
    # No region: anywhere on the window will do.
    window.locked_pointer = _wl_listen(_wl_send(backend.pointer_constraints, ZWP_POINTER_CONSTRAINTS_LOCK_POINTER,
        WL_NEW, _wl_object(window.surface), _wl_object(backend.pointer), _wl_object(C_NULL),
        _wl_uint(ZWP_LIFETIME_PERSISTENT); interface = backend.interfaces["zwp_locked_pointer_v1"]),
        WL_LOCKED_POINTER)
    return
end

# Tell the compositor where the application takes the pointer to be, so that it
# puts the pointer there when the lock is let go. Like most of a surface's
# state this takes effect with the next frame, so it is said each time the
# lock takes effect rather than when it is let go: letting go destroys the
# lock at once, with only what the frames since have carried. Each time,
# because a compositor may forget it when a lock ends (KWin does), and the
# lock may come back with the pointer somewhere else.
function _wl_lock_hint!(window::WaylandWindow)
    window.pointer_locked || return
    x, y = last(_lock_request(window.inbox))
    (isfinite(x) && isfinite(y)) || return
    units(position::Float64, limit::Int32) = clamp(position * 120 / window.scale, 0, limit)
    _wl_send(window.locked_pointer, ZWP_LOCKED_POINTER_SET_CURSOR_POSITION_HINT,
             _wl_fixed(units(x, window.width)), _wl_fixed(units(y, window.height)))
    return
end

function _wl_unlock!(backend::WaylandBackend, window::WaylandWindow)
    window.locked_pointer == C_NULL && return
    _wl_destroy(window.locked_pointer, ZWP_LOCKED_POINTER_DESTROY)
    window.locked_pointer = C_NULL
    if window.pointer_locked
        window.pointer_locked = false
        backend.pointer_window === window && _wl_show_cursor(backend)
    end
    _set_locked!(window.inbox, false)
    return
end

# A lock that took effect is reported once all that arrived with it has been
# handled. When the click that gives a window back the keyboard also brings its
# lock back, compositors tend to say "locked" before passing on the click, and
# that click is not to be reported (see `_post!`), which it is only while the
# lock is not yet in effect.
function _wl_report_locks!(backend::WaylandBackend)
    backend.lock_taken || return
    backend.lock_taken = false
    for window in values(backend.windows)
        window.pointer_locked && _set_locked!(window.inbox, true)
    end
    return
end

# The mouse buttons, as Linux numbers them: left, right, middle, side, extra, ...
const WAYLAND_FIRST_BUTTON = 0x110

function _wl_pointer_event!(backend::WaylandBackend, opcode::Int, arguments::Ptr{WlArgument})
    if opcode == 0              # enter: serial, surface, x, y
        window = get(backend.windows, _arg_object(arguments, 2), nothing)
        backend.pointer_window = window
        backend.pointer_serial = _arg_uint(arguments, 1)
        window === nothing && return
        _wl_show_cursor(backend)
        _post!(window.inbox, EventTags.motion; x = _wl_pixels(window, _arg_fixed(arguments, 3)),
               y = _wl_pixels(window, _arg_fixed(arguments, 4)))
        return
    end
    window = backend.pointer_window
    window === nothing && return
    inbox = window.inbox
    if opcode == 1              # leave
        backend.pointer_window = nothing
        _post!(inbox, EventTags.motion)             # a move to nowhere
    elseif opcode == 2          # motion: time, x, y
        _post!(inbox, EventTags.motion; x = _wl_pixels(window, _arg_fixed(arguments, 2)),
               y = _wl_pixels(window, _arg_fixed(arguments, 3)))
    elseif opcode == 3          # button: serial, time, button, state
        backend.serial = _arg_uint(arguments, 1)
        number = Int(_arg_uint(arguments, 3)) - WAYLAND_FIRST_BUTTON
        0 <= number < _MOUSE_BUTTON_COUNT &&
            _post!(inbox, EventTags.button; button = _FIRST_MOUSE_BUTTON + number,
                   pressed = _arg_uint(arguments, 4) != 0)
    elseif opcode == 4          # axis: time, axis, value
        # Ten units are one notch of a wheel; touchpads send fractions. The
        # wheel turning away from the user is negative here and positive for us.
        amount = _arg_fixed(arguments, 3) / 10
        _arg_uint(arguments, 2) == 0 ? _post!(inbox, EventTags.scroll; x = 0.0, y = -amount) :
                                       _post!(inbox, EventTags.scroll; x = amount, y = 0.0)
    end
    return
end

# --- The keyboard. The compositor sends the layout and reports keys by
# position; what a key means, and what text it makes, is worked out here with
# libxkbcommon.

function _wl_free_keymap!(backend::WaylandBackend)
    backend.compose_state == C_NULL || ccall((:xkb_compose_state_unref, libxkbcommon), Cvoid, (Ptr{Cvoid},), backend.compose_state)
    backend.compose_table == C_NULL || ccall((:xkb_compose_table_unref, libxkbcommon), Cvoid, (Ptr{Cvoid},), backend.compose_table)
    backend.xkb_state == C_NULL || ccall((:xkb_state_unref, libxkbcommon), Cvoid, (Ptr{Cvoid},), backend.xkb_state)
    backend.xkb_keymap == C_NULL || ccall((:xkb_keymap_unref, libxkbcommon), Cvoid, (Ptr{Cvoid},), backend.xkb_keymap)
    backend.compose_state = backend.compose_table = backend.xkb_state = backend.xkb_keymap = C_NULL
    return
end

# The layout arrives as a file to read: the text of an XKB keymap.
function _wl_load_keymap!(backend::WaylandBackend, format::UInt32, descriptor::Int32, size::UInt32)
    try
        format == 1 || return                   # the only format there is
        memory = ccall(:mmap, Ptr{Cvoid}, (Ptr{Cvoid}, Csize_t, Cint, Cint, Cint, Int64),
                       C_NULL, size, 1, 2, descriptor, 0)      # to read, private
        memory == Ptr{Cvoid}(-1) && return
        keymap = ccall((:xkb_keymap_new_from_buffer, libxkbcommon), Ptr{Cvoid},
                       (Ptr{Cvoid}, Ptr{Cvoid}, Csize_t, Cint, Cint),
                       backend.xkb_context, memory, max(size, 1) - 1, 1, 0)   # without the final NUL
        ccall(:munmap, Cint, (Ptr{Cvoid}, Csize_t), memory, size)
        keymap == C_NULL && return
        _wl_free_keymap!(backend)
        backend.xkb_keymap = keymap
        backend.xkb_state = ccall((:xkb_state_new, libxkbcommon), Ptr{Cvoid}, (Ptr{Cvoid},), keymap)
        # Dead keys and the Compose key, by the rules of the user's language.
        locale = get(ENV, "LC_ALL", "")
        isempty(locale) && (locale = get(ENV, "LC_CTYPE", ""))
        isempty(locale) && (locale = get(ENV, "LANG", ""))
        isempty(locale) && (locale = "C")
        backend.compose_table = ccall((:xkb_compose_table_new_from_locale, libxkbcommon), Ptr{Cvoid},
                                      (Ptr{Cvoid}, Cstring, Cint), backend.xkb_context, locale, 0)
        backend.compose_table == C_NULL ||
            (backend.compose_state = ccall((:xkb_compose_state_new, libxkbcommon), Ptr{Cvoid},
                                           (Ptr{Cvoid}, Cint), backend.compose_table, 0))
    finally
        ccall(:close, Cint, (Cint,), descriptor)
    end
    return
end

_xkb_modifier_active(backend::WaylandBackend, name::String) =
    ccall((:xkb_state_mod_name_is_active, libxkbcommon), Cint, (Ptr{Cvoid}, Cstring, Cint),
          backend.xkb_state, name, 8) > 0                      # as they take effect

# The text that pressing `code` makes, if any.
function _wl_key_text!(backend::WaylandBackend, code::UInt32)
    backend.xkb_state == C_NULL && return ""
    # Control and Alt with a key are commands, not text.
    (_xkb_modifier_active(backend, "Control") || _xkb_modifier_active(backend, "Mod1")) && return ""
    buffer = backend.text
    count = Cint(0)
    composing = backend.compose_state
    if composing != C_NULL
        symbol = ccall((:xkb_state_key_get_one_sym, libxkbcommon), UInt32, (Ptr{Cvoid}, UInt32),
                       backend.xkb_state, code)
        # 0: the key took no part. 1: more keys are needed. 2: done. 3: gave up.
        accepted = ccall((:xkb_compose_state_feed, libxkbcommon), Cint, (Ptr{Cvoid}, UInt32), composing, symbol)
        status = ccall((:xkb_compose_state_get_status, libxkbcommon), Cint, (Ptr{Cvoid},), composing)
        if accepted != 0 && status == 1
            return ""
        elseif accepted != 0 && status == 2
            count = ccall((:xkb_compose_state_get_utf8, libxkbcommon), Cint, (Ptr{Cvoid}, Ptr{UInt8}, Csize_t),
                          composing, buffer, length(buffer))
            ccall((:xkb_compose_state_reset, libxkbcommon), Cvoid, (Ptr{Cvoid},), composing)
            return _wl_printable(buffer, count)
        elseif accepted != 0 && status == 3
            ccall((:xkb_compose_state_reset, libxkbcommon), Cvoid, (Ptr{Cvoid},), composing)
            return ""
        end
    end
    count = ccall((:xkb_state_key_get_utf8, libxkbcommon), Cint, (Ptr{Cvoid}, UInt32, Ptr{UInt8}, Csize_t),
                  backend.xkb_state, code, buffer, length(buffer))
    return _wl_printable(buffer, count)
end

function _wl_printable(buffer::Vector{UInt8}, count::Integer)
    (0 < count < length(buffer)) || return ""
    text = String(buffer[1:count])
    return isvalid(text) ? filter(c -> !(c < ' ' || '\x7f' <= c < '\ua0'), text) : ""
end

function _wl_keyboard_event!(backend::WaylandBackend, opcode::Int, arguments::Ptr{WlArgument})
    if opcode == 0              # keymap: format, file descriptor, size
        _wl_load_keymap!(backend, _arg_uint(arguments, 1), _arg_int(arguments, 2), _arg_uint(arguments, 3))
    elseif opcode == 1          # enter: serial, surface, keys
        window = get(backend.windows, _arg_object(arguments, 2), nothing)
        backend.keyboard_window = window
        window === nothing || _post!(window.inbox, EventTags.focus; state = true)
    elseif opcode == 2          # leave
        window = backend.keyboard_window
        backend.keyboard_window = nothing
        backend.repeat_key = 0
        window === nothing && return
        _post!(window.inbox, EventTags.focus; state = false)
        # Releases that happen while another window has the keyboard are never
        # reported, so count everything as released now.
        inbox = window.inbox
        lock(inbox.lock)
        held = inbox.buttons
        unlock(inbox.lock)
        for button in held
            _post!(inbox, EventTags.button; button = Int(button), pressed = false)
        end
    elseif opcode == 3          # key: serial, time, key, state
        backend.serial = _arg_uint(arguments, 1)
        window = backend.keyboard_window
        window === nothing && return
        code = _arg_uint(arguments, 3) + UInt32(8)      # as XKB and X11 number keys
        pressed = _arg_uint(arguments, 4) != 0
        button = code < 256 ? Int(X_KEY_TO_BUTTON[code + 1]) : 0
        button == 0 || _post!(window.inbox, EventTags.button; button, pressed)
        if pressed
            text = _wl_key_text!(backend, code)
            isempty(text) || _post!(window.inbox, EventTags.text; text)
            # A held key repeats, which under Wayland is the program's to do.
            if backend.repeat_rate > 0 && backend.xkb_keymap != C_NULL &&
               ccall((:xkb_keymap_key_repeats, libxkbcommon), Cint, (Ptr{Cvoid}, UInt32), backend.xkb_keymap, code) != 0
                backend.repeat_key, backend.repeat_text = code, text
                backend.repeat_at = time_ns() + UInt64(backend.repeat_delay) * 1_000_000
            end
        elseif code == backend.repeat_key
            backend.repeat_key = 0
        end
    elseif opcode == 4          # modifiers: serial, held, latched, locked, layout
        backend.xkb_state == C_NULL || ccall((:xkb_state_update_mask, libxkbcommon), Cint,
            (Ptr{Cvoid}, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32), backend.xkb_state,
            _arg_uint(arguments, 2), _arg_uint(arguments, 3), _arg_uint(arguments, 4), 0, 0, _arg_uint(arguments, 5))
    elseif opcode == 5          # repeat_info: rate, delay
        backend.repeat_rate, backend.repeat_delay = _arg_int(arguments, 1), _arg_int(arguments, 2)
    end
    return
end

# Report the held key again for as often as it is due.
function _wl_repeat_keys!(backend::WaylandBackend)
    window = backend.keyboard_window
    (backend.repeat_key == 0 || window === nothing || backend.repeat_rate <= 0) && return
    code = backend.repeat_key
    button = code < 256 ? Int(X_KEY_TO_BUTTON[code + 1]) : 0
    interval = UInt64(1_000_000_000) ÷ UInt64(backend.repeat_rate)
    now = time_ns()
    count = 0
    while backend.repeat_at <= now && count < 8         # after a stall, do not catch up for ever
        button == 0 || _post!(window.inbox, EventTags.button; button, pressed = true, repeat = true)
        isempty(backend.repeat_text) || _post!(window.inbox, EventTags.text; text = backend.repeat_text)
        backend.repeat_at += interval
        count += 1
    end
    backend.repeat_at <= now && (backend.repeat_at = now + interval)
    return
end

# --- The input method. There is one text input for the seat; the compositor
# says which window text can be entered in (the one with the keyboard), and
# there the input method is put to use while the application enters text.
# What the application asks takes effect with `commit`, and what the input
# method answers with `done`.

# Put the input method to use in `window`, tell it where the caret is, or let
# it go, as the application has asked.
function _wl_text_sync!(backend::WaylandBackend, window::WaylandWindow)
    input = backend.text_input
    (input == C_NULL || backend.text_window !== window) && return
    if !window.text_active
        _wl_text_stop!(backend)
        return
    end
    units(pixels::Float64) = round(Int32, clamp(pixels * 120 / window.scale, -1.0e6, 1.0e6))
    x, y, width, height = window.caret
    caret = (units(x), units(y), max(units(width), Int32(1)), max(units(height), Int32(1)))
    (backend.text_enabled && caret == backend.text_caret) && return
    if !backend.text_enabled
        # This starts afresh: nothing is being composed.
        _wl_send(input, ZWP_TEXT_INPUT_ENABLE)
        _wl_send(input, ZWP_TEXT_INPUT_SET_CONTENT_TYPE, _wl_uint(0), _wl_uint(0))    # ordinary text
    end
    # Where the list of candidates goes.
    _wl_send(input, ZWP_TEXT_INPUT_SET_CURSOR_RECTANGLE, _wl_int(caret[1]), _wl_int(caret[2]),
             _wl_int(caret[3]), _wl_int(caret[4]))
    _wl_send(input, ZWP_TEXT_INPUT_COMMIT)
    backend.text_enabled, backend.text_caret = true, caret
    return
end

# Let the input method go. What was being composed is dropped.
function _wl_text_stop!(backend::WaylandBackend)
    if backend.text_enabled
        _wl_send(backend.text_input, ZWP_TEXT_INPUT_DISABLE)
        _wl_send(backend.text_input, ZWP_TEXT_INPUT_COMMIT)
        backend.text_enabled = false
    end
    window = backend.text_window
    window === nothing || isempty(backend.composing) || _post!(window.inbox, EventTags.composition)
    backend.composing = backend.next_composing = backend.next_text = ""
    return
end

function _wl_text_event!(backend::WaylandBackend, opcode::Int, arguments::Ptr{WlArgument})
    if opcode == 0              # enter: text can be entered in this surface
        window = get(backend.windows, _arg_object(arguments, 1), nothing)
        backend.text_window = window
        window === nothing || _wl_text_sync!(backend, window)
    elseif opcode == 1          # leave
        _wl_text_stop!(backend)
        backend.text_window = nothing
    elseif opcode == 2          # preedit_string: the text being composed, and the caret in it
        backend.next_composing = _arg_string(arguments, 1)
    elseif opcode == 3          # commit_string: text that is entered
        backend.next_text = _arg_string(arguments, 1)
    elseif opcode == 5          # done: all of the above, since the last one, takes effect
        text, composing = backend.next_text, backend.next_composing
        backend.next_text = backend.next_composing = ""
        window = backend.text_window
        (window === nothing || !backend.text_enabled) && return
        # What was being composed goes, the text is entered, and what is
        # being composed now comes after it.
        text = filter(c -> !(c < ' ' || '\x7f' <= c < '\ua0'), text)
        isempty(text) || _post!(window.inbox, EventTags.text; text)
        if composing != backend.composing
            backend.composing = composing
            _post!(window.inbox, EventTags.composition; text = composing)
        end
    end
    # Not handled: delete_surrounding_text (4). The input method is not told
    # what text is around the caret, so it has nothing to ask to be deleted.
    return
end

# ---------------------------------------------------------------------------
# The backend interface.

function _wayland_interfaces()
    request(pairs::Pair{String,String}...) = Pair{String,String}[pairs...]
    none = Pair{String,String}[]
    return Dict{String,Ptr{Cvoid}}(
        "xdg_wm_base" => _wl_interface("xdg_wm_base", 6,
            request("destroy" => "", "create_positioner" => "n", "get_xdg_surface" => "no", "pong" => "u"),
            request("ping" => "u")),
        "xdg_surface" => _wl_interface("xdg_surface", 6,
            request("destroy" => "", "get_toplevel" => "n", "get_popup" => "n?oo",
                    "set_window_geometry" => "iiii", "ack_configure" => "u"),
            request("configure" => "u")),
        "xdg_toplevel" => _wl_interface("xdg_toplevel", 6,
            request("destroy" => "", "set_parent" => "?o", "set_title" => "s", "set_app_id" => "s",
                    "show_window_menu" => "ouii", "move" => "ou", "resize" => "ouu",
                    "set_max_size" => "ii", "set_min_size" => "ii", "set_maximized" => "",
                    "unset_maximized" => "", "set_fullscreen" => "?o", "unset_fullscreen" => "",
                    "set_minimized" => ""),
            request("configure" => "iia", "close" => "", "configure_bounds" => "4ii",
                    "wm_capabilities" => "5a")),
        "zxdg_decoration_manager_v1" => _wl_interface("zxdg_decoration_manager_v1", 1,
            request("destroy" => "", "get_toplevel_decoration" => "no"), none),
        "zxdg_toplevel_decoration_v1" => _wl_interface("zxdg_toplevel_decoration_v1", 1,
            request("destroy" => "", "set_mode" => "u", "unset_mode" => ""), request("configure" => "u")),
        "wp_viewporter" => _wl_interface("wp_viewporter", 1,
            request("destroy" => "", "get_viewport" => "no"), none),
        "wp_viewport" => _wl_interface("wp_viewport", 1,
            request("destroy" => "", "set_source" => "ffff", "set_destination" => "ii"), none),
        "wp_fractional_scale_manager_v1" => _wl_interface("wp_fractional_scale_manager_v1", 1,
            request("destroy" => "", "get_fractional_scale" => "no"), none),
        "wp_fractional_scale_v1" => _wl_interface("wp_fractional_scale_v1", 1,
            request("destroy" => ""), request("preferred_scale" => "u")),
        "wp_cursor_shape_manager_v1" => _wl_interface("wp_cursor_shape_manager_v1", 1,
            request("destroy" => "", "get_pointer" => "no", "get_tablet_tool_v2" => "no"), none),
        "wp_cursor_shape_device_v1" => _wl_interface("wp_cursor_shape_device_v1", 1,
            request("destroy" => "", "set_shape" => "uu"), none),
        "zwp_pointer_constraints_v1" => _wl_interface("zwp_pointer_constraints_v1", 1,
            request("destroy" => "", "lock_pointer" => "noo?ou", "confine_pointer" => "noo?ou"), none),
        "zwp_locked_pointer_v1" => _wl_interface("zwp_locked_pointer_v1", 1,
            request("destroy" => "", "set_cursor_position_hint" => "ff", "set_region" => "?o"),
            request("locked" => "", "unlocked" => "")),
        "zwp_relative_pointer_manager_v1" => _wl_interface("zwp_relative_pointer_manager_v1", 1,
            request("destroy" => "", "get_relative_pointer" => "no"), none),
        "zwp_relative_pointer_v1" => _wl_interface("zwp_relative_pointer_v1", 1,
            request("destroy" => ""), request("relative_motion" => "uuffff")),
        "zwp_text_input_manager_v3" => _wl_interface("zwp_text_input_manager_v3", 1,
            request("destroy" => "", "get_text_input" => "no"), none),
        "zwp_text_input_v3" => _wl_interface("zwp_text_input_v3", 1,
            request("destroy" => "", "enable" => "", "disable" => "", "set_surrounding_text" => "sii",
                    "set_text_change_cause" => "u", "set_content_type" => "uu",
                    "set_cursor_rectangle" => "iiii", "commit" => ""),
            request("enter" => "o", "leave" => "o", "preedit_string" => "?sii", "commit_string" => "?s",
                    "delete_surrounding_text" => "uu", "done" => "u")),
        "zxdg_exporter_v2" => _wl_interface("zxdg_exporter_v2", 1,
            request("destroy" => "", "export_toplevel" => "no"), none),
        "zxdg_exported_v2" => _wl_interface("zxdg_exported_v2", 1,
            request("destroy" => ""), request("handle" => "s")),
        "xdg_toplevel_icon_manager_v1" => _wl_interface("xdg_toplevel_icon_manager_v1", 1,
            request("destroy" => "", "create_icon" => "n", "set_icon" => "o?o"),
            request("icon_size" => "i", "done" => "")),
        "xdg_toplevel_icon_v1" => _wl_interface("xdg_toplevel_icon_v1", 1,
            request("destroy" => "", "set_name" => "s", "add_buffer" => "oi"), none),
        "wp_presentation" => _wl_interface("wp_presentation", 1,
            request("destroy" => "", "feedback" => "on"), request("clock_id" => "u")),
        "wp_presentation_feedback" => _wl_interface("wp_presentation_feedback", 1, none,
            request("sync_output" => "o", "presented" => "uuuuuuu", "discarded" => "")),
    )
end

# Send what is waiting, take in what has arrived and handle it, more than once
# where one answer leads to the next question.
function _wl_roundtrip(backend::WaylandBackend)
    # This waits for the compositor to answer. Other threads may collect
    # garbage meanwhile; the events it brings are handled as always.
    display = backend.display
    (@ccall gc_safe = true libwayland.wl_display_roundtrip(display::Ptr{Cvoid})::Cint) < 0 &&
        error("the connection to the Wayland compositor was lost")
    return
end

function _start_backend(::Type{WaylandBackend}, platform::Platform)
    display = ccall((:wl_display_connect, libwayland), Ptr{Cvoid}, (Ptr{Cvoid},), C_NULL)
    display == C_NULL && error("could not connect to a Wayland compositor" *
        (haskey(ENV, "WAYLAND_DISPLAY") ? "." : " (WAYLAND_DISPLAY is not set)."))
    pipe = Ref((Cint(-1), Cint(-1)))
    # Close-on-exec and non-blocking, on both ends.
    ccall(:pipe2, Cint, (Ptr{Cvoid}, Cint), pipe, 0o2000000 | 0o4000) == 0 ||
        error("could not create a pipe")
    backend = WaylandBackend(display, ccall((:wl_display_get_fd, libwayland), Cint, (Ptr{Cvoid},), display),
        pipe[][1], pipe[][2], C_NULL, C_NULL, C_NULL, C_NULL, C_NULL, C_NULL, C_NULL, C_NULL, C_NULL,
        C_NULL, C_NULL, C_NULL, 0, _wayland_interfaces(), Dict{Ptr{Cvoid},WaylandWindow}(),
        C_NULL, C_NULL, nothing, 0, C_NULL, false,
        C_NULL, nothing, ccall((:xkb_context_new, libxkbcommon), Ptr{Cvoid}, (Cint,), 0), C_NULL, C_NULL,
        C_NULL, C_NULL, 0, 0, 0, "", 0, 0,
        C_NULL, Dict{Ptr{Cvoid},Vector{String}}(), C_NULL, C_NULL, "", "", C_NULL, nothing, (NaN, NaN), UInt32(0), false, "", "", "", UInt32(0),
        zeros(UInt8, 256),
        C_NULL, C_NULL, nothing, false, (Int32(0), Int32(0), Int32(0), Int32(0)), "", "", "", C_NULL, C_NULL,
        C_NULL, Cint(-1))
    WAYLAND[] = backend
    try
        backend.registry = _wl_listen(_wl_send(display, WL_DISPLAY_GET_REGISTRY, WL_NEW;
            interface = _wl_core_interface(:wl_registry_interface)), WL_REGISTRY)
        _wl_roundtrip(backend)          # the compositor lists its services
        _wl_roundtrip(backend)          # and they say what they have to say
        (backend.compositor == C_NULL || backend.wm_base == C_NULL) &&
            error("the Wayland compositor does not offer ordinary windows (xdg-shell)")
        backend.decoration_manager == C_NULL &&
            error("the Wayland compositor does not draw title bars for programs (xdg-decoration)")
        backend.cursor_shape_manager == C_NULL &&
            error("the Wayland compositor cannot be asked for a pointer shape (cursor-shape)")
        if backend.data_device_manager != C_NULL && backend.seat != C_NULL
            backend.data_device = _wl_listen(_wl_send(backend.data_device_manager,
                WL_DATA_DEVICE_MANAGER_GET_DATA_DEVICE, WL_NEW, _wl_object(backend.seat);
                interface = _wl_core_interface(:wl_data_device_interface)), WL_DATA_DEVICE)
            _wl_roundtrip(backend)
        end
        # Without this there are no input methods, and all else works.
        backend.text_input_manager == C_NULL || backend.seat == C_NULL ||
            (backend.text_input = _wl_listen(_wl_send(backend.text_input_manager,
                ZWP_TEXT_INPUT_MANAGER_GET_TEXT_INPUT, WL_NEW, _wl_object(backend.seat);
                interface = backend.interfaces["zwp_text_input_v3"]), WL_TEXT_INPUT))
    catch
        _stop!(backend, platform)
        rethrow()
    end
    return backend
end

_vulkan_extensions(::WaylandBackend) = ["VK_KHR_surface", "VK_KHR_wayland_surface"]

# Wayland does not carry the double-click time. GNOME's setting does, read
# through the desktop portal; Plasma keeps it the same as its own. There is
# no distance.
function _desktop_double_click(::WaylandBackend)
    milliseconds = _portal_integer("org.gnome.desktop.peripherals.mouse", "double-click")
    time = milliseconds !== nothing && milliseconds > 0 ? milliseconds * 1_000_000 : DOUBLE_CLICK_TIME
    return (time, DOUBLE_CLICK_DISTANCE)
end

# The file dialog is the desktop portal's (see "The file dialog" in dbus.jl).
_open_system_dialog!(::WaylandBackend, platform::Platform, handle::Ptr{Cvoid}, dialog::FileDialog) =
    _portal_open_file_dialog!(platform, handle, dialog)
_close_system_dialog!(::WaylandBackend, ::Platform, dialog::FileDialog) = _portal_close_file_dialog!(dialog)

# The portal knows a window by the name the compositor gives it for other
# programs (xdg-foreign). It is asked for once, and stands until the window
# is destroyed. Where the compositor gives none, the dialog is a window like
# any other, with no tie to ours.
function _dialog_parent(backend::WaylandBackend, handle::Ptr{Cvoid})
    window = get(backend.windows, handle, nothing)
    (window === nothing || backend.exporter == C_NULL) && return ""
    if window.exported == C_NULL
        window.exported = _wl_listen(_wl_send(backend.exporter, ZXDG_EXPORTER_EXPORT_TOPLEVEL, WL_NEW,
            _wl_object(window.surface); interface = backend.interfaces["zxdg_exported_v2"]), WL_EXPORTED)
        _wl_roundtrip(backend)          # the name comes at once
    end
    return isempty(window.exported_name) ? "" : "wayland:" * window.exported_name
end

_event_descriptor(backend::WaylandBackend) = Int(backend.connection)
# A held key is due to repeat.
_next_deadline(backend::WaylandBackend) =
    backend.repeat_key != 0 && backend.keyboard_window !== nothing ? backend.repeat_at : typemax(UInt64)

function _stop!(backend::WaylandBackend, platform::Platform)
    _wl_free_keymap!(backend)
    backend.xkb_context == C_NULL ||
        ccall((:xkb_context_unref, libxkbcommon), Cvoid, (Ptr{Cvoid},), backend.xkb_context)
    backend.xkb_context = C_NULL
    ccall((:wl_display_disconnect, libwayland), Cvoid, (Ptr{Cvoid},), backend.display)
    ccall(:close, Cint, (Cint,), backend.wake_read)
    ccall(:close, Cint, (Cint,), backend.wake_write)
    WAYLAND[] === backend && (WAYLAND[] = nothing)
    return
end

function _wake(backend::WaylandBackend)
    byte = Ref{UInt8}(1)
    ccall(:write, Cssize_t, (Cint, Ptr{UInt8}, Csize_t), backend.wake_write, byte, 1)
    return
end

# Sleeps until the compositor has something to say, `_wake` is called, or a
# held key is due to repeat. The graphics driver reads from the same
# connection on the task that draws; libwayland is made for that, and nothing
# either reader takes in is kept from the other.
function _process_events!(backend::WaylandBackend, platform::Platform; block::Bool)
    display = backend.display
    # Announce that this thread is about to read; first handle what is already here.
    while ccall((:wl_display_prepare_read, libwayland), Cint, (Ptr{Cvoid},), display) != 0
        ccall((:wl_display_dispatch_pending, libwayland), Cint, (Ptr{Cvoid},), display)
    end
    ccall((:wl_display_flush, libwayland), Cint, (Ptr{Cvoid},), display)
    timeout = Cint(0)
    if block
        timeout = Cint(-1)
        if backend.repeat_key != 0 && backend.keyboard_window !== nothing
            now = time_ns()
            timeout = backend.repeat_at <= now ? Cint(0) : Cint(min((backend.repeat_at - now) ÷ 1_000_000 + 1, 1000))
        end
    end
    # struct pollfd { int fd; short events; short revents; }, twice. POLLIN is 1.
    fds = Ref((backend.connection, Int16(1), Int16(0), backend.wake_read, Int16(1), Int16(0)))
    @ccall gc_safe = true poll(fds::Ptr{Cvoid}, 2::Culong, timeout::Cint)::Cint
    if fds[][3] & 1 != 0
        ccall((:wl_display_read_events, libwayland), Cint, (Ptr{Cvoid},), display)
    else
        ccall((:wl_display_cancel_read, libwayland), Cvoid, (Ptr{Cvoid},), display)
    end
    buffer = backend.text
    while ccall(:read, Cssize_t, (Cint, Ptr{UInt8}, Csize_t), backend.wake_read, buffer, length(buffer)) > 0
    end
    ccall((:wl_display_dispatch_pending, libwayland), Cint, (Ptr{Cvoid},), display)
    _wl_report_locks!(backend)
    _wl_repeat_keys!(backend)
    ccall((:wl_display_flush, libwayland), Cint, (Ptr{Cvoid},), display)
    return
end

function _create_window!(backend::WaylandBackend, platform::Platform, request::Request)
    interfaces = backend.interfaces
    surface = _wl_listen(_wl_send(backend.compositor, WL_COMPOSITOR_CREATE_SURFACE, WL_NEW;
        interface = _wl_core_interface(:wl_surface_interface)), WL_SURFACE)
    xdg_surface = _wl_listen(_wl_send(backend.wm_base, XDG_WM_BASE_GET_XDG_SURFACE, WL_NEW, _wl_object(surface);
        interface = interfaces["xdg_surface"]), WL_XDG_SURFACE)
    toplevel = _wl_listen(_wl_send(xdg_surface, XDG_SURFACE_GET_TOPLEVEL, WL_NEW;
        interface = interfaces["xdg_toplevel"]), WL_TOPLEVEL)
    # The title bar and borders are the compositor's to draw.
    decoration = _wl_listen(_wl_send(backend.decoration_manager, XDG_DECORATION_MANAGER_GET_TOPLEVEL_DECORATION,
        WL_NEW, _wl_object(toplevel); interface = interfaces["zxdg_toplevel_decoration_v1"]), WL_DECORATION)
    _wl_send(decoration, XDG_TOPLEVEL_DECORATION_SET_MODE, _wl_uint(XDG_TOPLEVEL_DECORATION_MODE_SERVER_SIDE))
    # Scales that are not whole numbers need both of these.
    fractional = backend.fractional_scale_manager != C_NULL && backend.viewporter != C_NULL
    viewport = !fractional ? C_NULL : _wl_send(backend.viewporter, WP_VIEWPORTER_GET_VIEWPORT, WL_NEW,
        _wl_object(surface); interface = interfaces["wp_viewport"])
    fractional_scale = !fractional ? C_NULL : _wl_listen(_wl_send(backend.fractional_scale_manager,
        WP_FRACTIONAL_SCALE_MANAGER_GET_FRACTIONAL_SCALE, WL_NEW, _wl_object(surface);
        interface = interfaces["wp_fractional_scale_v1"]), WL_FRACTIONAL_SCALE)

    title, name = request.title, "frontpane"
    '\0' in title && (title = String(first(split(title, '\0'))))      # a C string ends at a NUL
    _wl_send(toplevel, XDG_TOPLEVEL_SET_TITLE, title)
    _wl_send(toplevel, XDG_TOPLEVEL_SET_APP_ID, name)
    icon = _wl_icon(backend, request.icon)
    icon === nothing || _wl_send(backend.icon_manager, XDG_TOPLEVEL_ICON_MANAGER_SET_ICON,
                                 _wl_object(toplevel), _wl_object(icon.icon))
    # Asked before the first commit, the compositor's first configure has the
    # maximized size, and the first frame is drawn at it.
    request.maximized && _wl_send(toplevel, XDG_TOPLEVEL_SET_MAXIMIZED)
    inbox = request.inbox::Inbox
    window = WaylandWindow(surface, xdg_surface, toplevel, decoration, viewport, fractional_scale, inbox,
                           request.width, request.height, 120, request.width, request.height,
                           request.width, request.height, false, false, C_NULL, Tuple{Ptr{Cvoid},Int}[], WaylandFrame[],
                           Cursors.arrow, C_NULL, false,
                           false, (0.0, 0.0, 0.0, 0.0), C_NULL, "")
    backend.windows[surface] = window
    _wl_apply_size!(window, window.width, window.height, window.scale)
    # A first commit with nothing to show asks the compositor how it wants the
    # window; its answer is waited for, so that the first frame fits.
    _wl_send(surface, WL_SURFACE_COMMIT)
    # The icon is the window's from that commit on, and what it was made of can go.
    icon === nothing || _wl_destroy_icon(icon)
    for _ in 1:10
        window.configured && break
        _wl_roundtrip(backend)
    end
    request.handle = surface
    return
end

function _destroy_window!(backend::WaylandBackend, platform::Platform, handle::Ptr{Cvoid})
    window = pop!(backend.windows, handle, nothing)
    window === nothing && return
    backend.pointer_window === window && (backend.pointer_window = nothing)
    backend.drag_window === window && _wl_drag_end!(backend)
    backend.keyboard_window === window && ((backend.keyboard_window, backend.repeat_key) = (nothing, 0))
    if backend.text_window === window
        _wl_text_stop!(backend)
        backend.text_window = nothing
    end
    window.frame_callback == C_NULL ||
        ccall((:wl_proxy_destroy, libwayland), Cvoid, (Ptr{Cvoid},), window.frame_callback)
    window.frame_callback = C_NULL
    for (feedback, _) in window.feedbacks
        ccall((:wl_proxy_destroy, libwayland), Cvoid, (Ptr{Cvoid},), feedback)
    end
    empty!(window.feedbacks)
    foreach(_wl_destroy_frame, window.frames)
    empty!(window.frames)
    _wl_destroy(window.locked_pointer, ZWP_LOCKED_POINTER_DESTROY)
    window.locked_pointer = C_NULL
    _wl_destroy(window.exported, ZXDG_EXPORTED_DESTROY)
    window.exported = C_NULL
    _wl_destroy(window.fractional_scale, WP_FRACTIONAL_SCALE_DESTROY)
    _wl_destroy(window.viewport, WP_VIEWPORT_DESTROY)
    _wl_destroy(window.decoration, XDG_TOPLEVEL_DECORATION_DESTROY)
    _wl_destroy(window.toplevel, XDG_TOPLEVEL_DESTROY)
    _wl_destroy(window.xdg_surface, XDG_SURFACE_DESTROY)
    _wl_destroy(window.surface, WL_SURFACE_DESTROY)
    ccall((:wl_display_flush, libwayland), Cint, (Ptr{Cvoid},), backend.display)
    return
end

# A time on the compositor's clock, in nanoseconds, as a `time_ns()` value. It
# can be a little ahead of now; `age` is then negative.
function _wl_presentation_time(backend::WaylandBackend, time::Int64)
    now = Ref((Clong(0), Clong(0)))     # struct timespec
    ccall(:clock_gettime, Cint, (Cint, Ptr{Cvoid}), backend.presentation_clock, now)
    age = Int64(now[][1]) * 1_000_000_000 + now[][2] - time
    return time_ns() % Int64 - age
end

function _frame_withdrawn(backend::WaylandBackend, handle::Ptr{Cvoid}, frame::Int)
    window = get(backend.windows, handle, nothing)
    window === nothing && return
    index = findfirst(feedback -> feedback[2] == frame, window.feedbacks)
    index === nothing && return
    proxy, _ = window.feedbacks[index]
    deleteat!(window.feedbacks, index)
    ccall((:wl_proxy_destroy, libwayland), Cvoid, (Ptr{Cvoid},), proxy)
    _post!(window.inbox, EventTags.frame_info; frame_info = FrameInfo(frame, false, 0, 0))
    return
end

_has_frame_info(backend::WaylandBackend) = backend.presentation_clock != -1

# Ask to be told when the compositor has taken the frame that is about to be
# handed over, and, if wanted, when it is presented. The requests take effect
# with that frame.
function _frame_begins(backend::WaylandBackend, handle::Ptr{Cvoid}, frame::Int, wants_info::Bool)
    window = get(backend.windows, handle, nothing)
    window === nothing && return
    if wants_info
        feedback = _wl_listen(_wl_send(backend.presentation, WP_PRESENTATION_FEEDBACK, _wl_object(window.surface),
            WL_NEW; interface = backend.interfaces["wp_presentation_feedback"]), WL_FEEDBACK)
        push!(window.feedbacks, (feedback, frame))
    end
    # One that was never answered (the window is covered) still stands.
    window.frame_callback == C_NULL || return
    window.frame_callback = _wl_listen(_wl_send(window.surface, WL_SURFACE_FRAME, WL_NEW;
        interface = _wl_core_interface(:wl_callback_interface), version = 1), WL_FRAME)
    return
end

function _frame_pending(backend::WaylandBackend, handle::Ptr{Cvoid})
    window = get(backend.windows, handle, nothing)
    return window !== nothing && window.frame_callback != C_NULL
end

# A frame of the software renderer goes to the compositor in shared memory,
# attached to the surface as a swapchain's images are: the viewport or the
# buffer scale sets the size it is shown at, and the frame callback of
# `_frame_begins` says when it has been taken. The compositor says when it is
# done with the memory, which then takes a later frame: there are as many
# pieces as the compositor holds on to at once, two or three.
function _show_pixels!(backend::WaylandBackend, request::Request)
    window = get(backend.windows, request.handle, nothing)
    window === nothing && return
    _wl_commit_pixels!(backend, window, request) || _frame_withdrawn(backend, request.handle, request.frame)
    return
end

# Returns whether the frame was committed.
function _wl_commit_pixels!(backend::WaylandBackend, window::WaylandWindow, request::Request)
    if backend.shm == C_NULL
        request.error = "the Wayland compositor offers no shared memory (wl_shm) to show frames in"
        return false
    end
    width, height = Int(request.width), Int(request.height)
    # A frame drawn for a scale the window no longer has (it moved to another
    # screen meanwhile) is left out: a buffer must be a whole multiple of the
    # buffer scale, or the compositor ends the connection.
    factor = window.viewport == C_NULL ? cld(Int(window.scale), 120) : 1
    (width % factor == 0 && height % factor == 0) || return false
    # Memory of another size is of no use any more, once it is free.
    filter!(window.frames) do frame
        (frame.busy || (frame.width, frame.height) == (width, height)) && return true
        _wl_destroy_frame(frame)
        return false
    end
    index = findfirst(frame -> !frame.busy, window.frames)
    frame = if index === nothing
        created = _wl_create_frame(backend, width, height)
        if created === nothing
            request.error = "could not make shared memory for a frame"
            return false
        end
        push!(window.frames, created)
        created
    else
        window.frames[index]
    end
    unsafe_copyto!(Ptr{UInt8}(frame.memory), Ptr{UInt8}(request.pixels), 4 * width * height)
    frame.busy = true
    surface = window.surface
    _wl_send(surface, WL_SURFACE_ATTACH, _wl_object(frame.buffer), _wl_int(0), _wl_int(0))
    _wl_send(surface, WL_SURFACE_DAMAGE, _wl_int(0), _wl_int(0),
             _wl_int(typemax(Int32)), _wl_int(typemax(Int32)))
    _wl_send(surface, WL_SURFACE_COMMIT)
    ccall((:wl_display_flush, libwayland), Cint, (Ptr{Cvoid},), backend.display)
    return true
end

function _wl_create_frame(backend::WaylandBackend, width::Int, height::Int)
    made = _wl_shm_buffer(backend, width, height, WL_SHM_FORMAT_XRGB8888)
    made === nothing && return nothing
    buffer, memory = made
    return WaylandFrame(_wl_listen(buffer, WL_BUFFER), memory, width, height, false)
end

function _wl_destroy_frame(frame::WaylandFrame)
    _wl_destroy(frame.buffer, WL_BUFFER_DESTROY)
    ccall(:munmap, Cint, (Ptr{Cvoid}, Csize_t), frame.memory, 4 * frame.width * frame.height)
    return
end

# A wl_buffer of `width` x `height` pixels of four bytes in `format`, in
# shared memory, and the address of that memory, which starts out zeros; or
# `nothing` if it cannot be made. The memory is unmapped with `munmap`.
function _wl_shm_buffer(backend::WaylandBackend, width::Int, height::Int, format::Integer)
    size = 4 * width * height
    # A file with no name, where the compositor's socket is: what there is on
    # every system (`memfd_create` needs glibc 2.27).
    directory = get(ENV, "XDG_RUNTIME_DIR", "")
    path = Vector{UInt8}(joinpath(isempty(directory) ? tempdir() : directory, "frontpane-XXXXXX"))
    push!(path, 0x00)
    fd = ccall(:mkostemp, Cint, (Ptr{UInt8}, Cint), path, 0o2000000)       # O_CLOEXEC
    fd < 0 && return nothing
    ccall(:unlink, Cint, (Ptr{UInt8},), path)
    try
        ccall(:ftruncate, Cint, (Cint, Int64), fd, size) == 0 || return nothing
        memory = ccall(:mmap, Ptr{Cvoid}, (Ptr{Cvoid}, Csize_t, Cint, Cint, Cint, Int64),
                       C_NULL, size, 0x3, 0x1, fd, 0)                # read and write, shared
        memory == Ptr{Cvoid}(typemax(UInt)) && return nothing
        # libwayland sends a copy of the descriptor; this one is closed below.
        pool = _wl_send(backend.shm, WL_SHM_CREATE_POOL, WL_NEW, _wl_int(fd), _wl_int(size);
                        interface = _wl_core_interface(:wl_shm_pool_interface))
        buffer = _wl_send(pool, WL_SHM_POOL_CREATE_BUFFER, WL_NEW, _wl_int(0), _wl_int(width),
            _wl_int(height), _wl_int(4 * width), _wl_uint(format);
            interface = _wl_core_interface(:wl_buffer_interface))
        _wl_destroy(pool, WL_SHM_POOL_DESTROY)              # the buffer keeps the memory
        return buffer, memory
    finally
        ccall(:close, Cint, (Cint,), fd)
    end
end

# A window's icon, on its way to the compositor (xdg-toplevel-icon): the
# xdg_toplevel_icon_v1, and its pictures, each a buffer in shared memory and
# the length of its side.
struct WaylandIcon
    icon::Ptr{Cvoid}
    pictures::Vector{Tuple{Ptr{Cvoid},Ptr{Cvoid},Int}}
end

# The icon of `images`, which are square, as the protocol has it; `nothing`
# if there are none or the compositor takes no icons. The compositor picks
# from them, and scales to the sizes it shows.
function _wl_icon(backend::WaylandBackend, images::Vector{Matrix{RGBA{N0f8}}})
    (isempty(images) || backend.icon_manager == C_NULL || backend.shm == C_NULL) && return nothing
    # Alpha multiplied in, in the sRGB encoding, as compositors blend.
    premultiplied(channel::N0f8, alpha::UInt8) = UInt8((UInt16(reinterpret(channel)) * alpha + 0x7f) ÷ 0xff)
    pictures = Tuple{Ptr{Cvoid},Ptr{Cvoid},Int}[]
    for pixels in images
        side = size(pixels, 1)
        made = _wl_shm_buffer(backend, side, side, WL_SHM_FORMAT_ARGB8888)
        made === nothing && continue
        buffer, memory = made
        bytes = Ptr{UInt8}(memory)
        for y in 1:side, x in 1:side
            color = pixels[y, x]
            alpha = reinterpret(color.alpha)
            at = 4 * ((y - 1) * side + x - 1)
            unsafe_store!(bytes, premultiplied(color.b, alpha), at + 1)
            unsafe_store!(bytes, premultiplied(color.g, alpha), at + 2)
            unsafe_store!(bytes, premultiplied(color.r, alpha), at + 3)
            unsafe_store!(bytes, alpha, at + 4)
        end
        push!(pictures, (buffer, memory, side))
    end
    isempty(pictures) && return nothing
    icon = _wl_send(backend.icon_manager, XDG_TOPLEVEL_ICON_MANAGER_CREATE_ICON, WL_NEW;
                    interface = backend.interfaces["xdg_toplevel_icon_v1"])
    for (buffer, _, _) in pictures
        _wl_send(icon, XDG_TOPLEVEL_ICON_ADD_BUFFER, _wl_object(buffer), _wl_int(1))  # at scale 1
    end
    return WaylandIcon(icon, pictures)
end

# Once the icon is set and committed: the toplevel keeps it, and the buffers
# may go when the icon has.
function _wl_destroy_icon(icon::WaylandIcon)
    _wl_destroy(icon.icon, XDG_TOPLEVEL_ICON_DESTROY)
    for (buffer, memory, side) in icon.pictures
        _wl_destroy(buffer, WL_BUFFER_DESTROY)
        ccall(:munmap, Cint, (Ptr{Cvoid}, Csize_t), memory, 4 * side * side)
    end
    return
end

# `_after_present` has waited for the frame callback.
_pace_shown!(::WaylandBackend, handle::Ptr{Cvoid}) = true

function _wait_readable(backend::WaylandBackend, milliseconds::Integer)
    ccall((:wl_display_flush, libwayland), Cint, (Ptr{Cvoid},), backend.display)
    fds = Ref((backend.connection, Int16(1), Int16(0)))
    @ccall gc_safe = true poll(fds::Ptr{Cvoid}, 1::Culong, Cint(milliseconds)::Cint)::Cint
    return
end

_create_surface!(backend::WaylandBackend, request::Request) = _vk_create_surface!(request, vkCreateWaylandSurfaceKHR,
    @vkstruct VkWaylandSurfaceCreateInfoKHR(display = backend.display, surface = request.handle))

function _set_cursor!(backend::WaylandBackend, handle::Ptr{Cvoid}, cursor::Cursor)
    window = get(backend.windows, handle, nothing)
    window === nothing && return
    window.cursor = cursor
    backend.pointer_window === window && _wl_show_cursor(backend)
    ccall((:wl_display_flush, libwayland), Cint, (Ptr{Cvoid},), backend.display)
    return
end

# `at` is not needed here: it is where the lock was asked for, which the
# compositor is told each time the lock takes effect (see `_wl_lock_hint!`).
function _set_mouse_lock!(backend::WaylandBackend, handle::Ptr{Cvoid}, inbox::Inbox, locked::Bool,
                          at::Tuple{Float64,Float64})
    window = get(backend.windows, handle, nothing)
    window === nothing && return
    locked ? _wl_lock!(backend, window) : _wl_unlock!(backend, window)
    ccall((:wl_display_flush, libwayland), Cint, (Ptr{Cvoid},), backend.display)
    return
end

function _set_text_input!(backend::WaylandBackend, handle::Ptr{Cvoid}, inbox::Inbox, active::Bool,
                          caret::NTuple{4,Float64})
    window = get(backend.windows, handle, nothing)
    window === nothing && return
    (window.text_active == active && (!active || window.caret == caret)) && return
    window.text_active, window.caret = active, caret
    _wl_text_sync!(backend, window)
    ccall((:wl_display_flush, libwayland), Cint, (Ptr{Cvoid},), backend.display)
    return
end

const WAYLAND_URI_LIST = "text/uri-list"
const WAYLAND_TEXT_KINDS = ("text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING")

# The clipboard is handed over through a pipe: the program that owns it writes
# what it holds into one end, on request.
function _get_clipboard(backend::WaylandBackend, platform::Platform)
    backend.source != C_NULL && return backend.clipboard     # it is ours
    offer = backend.selection
    kinds = get(backend.offers, offer, nothing)
    (offer == C_NULL || kinds === nothing) && return ""
    kind = ""                                               # the first of ours that is on offer
    for wanted in WAYLAND_TEXT_KINDS
        isempty(kind) && wanted in kinds && (kind = wanted)
    end
    isempty(kind) && return ""
    text = String(_wl_receive(backend, offer, kind))
    return isvalid(text) ? text : ""
end

# Ask for what `offer` holds as `kind`, and wait for it.
function _wl_receive(backend::WaylandBackend, offer::Ptr{Cvoid}, kind::String)
    bytes = UInt8[]
    pipe = Ref((Cint(-1), Cint(-1)))
    ccall(:pipe2, Cint, (Ptr{Cvoid}, Cint), pipe, 0o2000000) == 0 || return bytes
    reading, writing = pipe[]
    _wl_send(offer, WL_DATA_OFFER_RECEIVE, kind, _wl_int(writing))
    ccall(:close, Cint, (Cint,), writing)
    ccall((:wl_display_flush, libwayland), Cint, (Ptr{Cvoid},), backend.display)
    buffer = zeros(UInt8, 4096)
    deadline = time_ns() + 1_000_000_000         # a program that does not answer is not waited for
    while length(bytes) < 64_000_000
        remaining = (deadline - min(deadline, time_ns())) ÷ 1_000_000
        fds = Ref((reading, Int16(1), Int16(0)))
        (@ccall gc_safe = true poll(fds::Ptr{Cvoid}, 1::Culong, Cint(remaining)::Cint)::Cint) > 0 || break
        count = ccall(:read, Cssize_t, (Cint, Ptr{UInt8}, Csize_t), reading, buffer, length(buffer))
        count <= 0 && break
        append!(bytes, view(buffer, 1:count))
    end
    ccall(:close, Cint, (Cint,), reading)
    return bytes
end

_set_clipboard!(backend::WaylandBackend, text::String) = _wl_set_clipboard!(backend, text, "")

function _get_clipboard_paths(backend::WaylandBackend, platform::Platform)
    backend.source != C_NULL && return _paths_from_uri_list(backend.clipboard_uris)     # it is ours
    offer = backend.selection
    kinds = get(backend.offers, offer, nothing)
    (offer == C_NULL || kinds === nothing || !(WAYLAND_URI_LIST in kinds)) && return String[]
    return _paths_from_uri_list(String(_wl_receive(backend, offer, WAYLAND_URI_LIST)))
end

_set_clipboard_paths!(backend::WaylandBackend, paths::Vector{String}, text::String) =
    _wl_set_clipboard!(backend, text, _uri_list(paths))

# Put `text` on the clipboard, or, if `uris` is not empty, files, as a
# "text/uri-list", with `text` for programs that only take text, if any.
function _wl_set_clipboard!(backend::WaylandBackend, text::String, uris::String)
    (backend.data_device_manager == C_NULL || backend.data_device == C_NULL) && return
    source = _wl_listen(_wl_send(backend.data_device_manager, WL_DATA_DEVICE_MANAGER_CREATE_DATA_SOURCE, WL_NEW;
        interface = _wl_core_interface(:wl_data_source_interface)), WL_DATA_SOURCE)
    if !isempty(uris)
        _wl_send(source, WL_DATA_SOURCE_OFFER, WAYLAND_URI_LIST)
        _wl_send(source, WL_DATA_SOURCE_OFFER, GNOME_COPIED_FILES)
    end
    for kind in WAYLAND_TEXT_KINDS
        (isempty(uris) || !isempty(text)) && _wl_send(source, WL_DATA_SOURCE_OFFER, kind)
    end
    backend.source, backend.clipboard, backend.clipboard_uris = source, text, uris
    # The compositor only accepts this from the program the user last typed or clicked in.
    _wl_send(backend.data_device, WL_DATA_DEVICE_SET_SELECTION, _wl_object(source), _wl_uint(backend.serial))
    ccall((:wl_display_flush, libwayland), Cint, (Ptr{Cvoid},), backend.display)
    return
end

# ---------------------------------------------------------------------------
# Dragging and dropping (see "Dragging and dropping" in platform.jl for what
# is done with it).
#
# A drag over one of our windows comes to the data device as an offer, like
# the clipboard's, followed by `enter`, `motion` as it moves, and `leave`, or
# `drop` and then `leave`. As it moves, the window says which kind of data it
# would take, if any, and how: only as a copy, so that a file manager never
# takes a drop here as a move and deletes the files. On a drop it reads what
# it takes through a pipe and says it is finished. (The drag and drop code in
# GLFW's wl_window.c, which takes files only)

function _wl_drag_event!(backend::WaylandBackend, opcode::Int, arguments::Ptr{WlArgument})
    if opcode == 1              # enter: serial, surface, x, y, offer
        _wl_drag_end!(backend)                      # a drag whose `leave` never came
        offer = _arg_object(arguments, 5)
        kinds = get(backend.offers, offer, nothing)
        kinds === nothing && return
        backend.drag_offer = offer
        window = get(backend.windows, _arg_object(arguments, 2), nothing)
        window === nothing && return _wl_drag_end!(backend)
        backend.drag_window = window
        backend.drag_serial = _arg_uint(arguments, 1)
        backend.drag_uris = WAYLAND_URI_LIST in kinds ? WAYLAND_URI_LIST : NETSCAPE_URL in kinds ? NETSCAPE_URL :
                            MOZ_URL in kinds ? MOZ_URL : ""
        backend.drag_files = !isempty(backend.drag_uris)
        backend.drag_text = ""
        for kind in WAYLAND_TEXT_KINDS
            isempty(backend.drag_text) && kind in kinds && (backend.drag_text = kind)
        end
        backend.drag_accepted = "?"                 # not told anything yet
        backend.drag_action = 0
        _wl_drag_moved!(backend, window, _arg_fixed(arguments, 3), _arg_fixed(arguments, 4))
    elseif opcode == 2          # leave
        _wl_drag_end!(backend)
    elseif opcode == 3          # motion: time, x, y
        window = backend.drag_window
        window === nothing || _wl_drag_moved!(backend, window, _arg_fixed(arguments, 2), _arg_fixed(arguments, 3))
    elseif opcode == 4          # drop; `leave` follows
        # Not `offer`, which `enter` assigns: a captured variable assigned twice is boxed.
        window, drop_offer = backend.drag_window, backend.drag_offer
        window === nothing && return
        x, y = backend.drag_position
        text = backend.drag_text
        dropped = _drop!(window.inbox, x, y, backend.drag_files, !isempty(text),
               () -> _files_from_uris(backend.drag_uris, String(_wl_receive(backend, drop_offer, backend.drag_uris))),
               () -> (string = String(_wl_receive(backend, drop_offer, text)); isvalid(string) ? string : nothing))
        # Finishing is only allowed for a drop that was accepted, and for which
        # the compositor chose an action; anything else ends the connection.
        # A drop that gave nothing is not finished: the offer goes with the
        # `leave` that follows, which tells where it came from as much.
        dropped && _wl_version(drop_offer) >= 3 && !isempty(backend.drag_accepted) && backend.drag_action != 0 &&
            _wl_send(drop_offer, WL_DATA_OFFER_FINISH)
        ccall((:wl_display_flush, libwayland), Cint, (Ptr{Cvoid},), backend.display)
    end
    return
end

# The drag is at (x, y), in the window's own units: tell the program it comes
# from whether we would take it, if that changed.
function _wl_drag_moved!(backend::WaylandBackend, window::WaylandWindow, x::Float64, y::Float64)
    backend.drag_position = (_wl_pixels(window, x), _wl_pixels(window, y))
    taken = _drag_over!(window.inbox, backend.drag_position..., backend.drag_files, !isempty(backend.drag_text))
    accepted = !taken ? "" : backend.drag_files ? backend.drag_uris : backend.drag_text
    accepted == backend.drag_accepted && return
    backend.drag_accepted = accepted
    offer = backend.drag_offer
    _wl_send(offer, WL_DATA_OFFER_ACCEPT, _wl_uint(backend.drag_serial), taken ? accepted : WlArgument(0))
    action = taken ? WL_DND_ACTION_COPY : UInt32(0)
    _wl_version(offer) >= 3 && _wl_send(offer, WL_DATA_OFFER_SET_ACTIONS, _wl_uint(action), _wl_uint(action))
    return
end

# Forget the drag, and the offer it came with.
function _wl_drag_end!(backend::WaylandBackend)
    offer = backend.drag_offer
    if offer != C_NULL && offer != backend.selection
        _wl_destroy(offer, WL_DATA_OFFER_DESTROY)
        delete!(backend.offers, offer)
    end
    window = backend.drag_window
    window === nothing || _drag_end!(window.inbox)
    backend.drag_offer, backend.drag_window, backend.drag_files = C_NULL, nothing, false
    return
end

# ---------------------------------------------------------------------------
# Which backend a Linux desktop gets.

"""
The backend for Linux, chosen when the first window is opened: Wayland where
the session is a Wayland one and the compositor draws title bars for programs,
and X11 otherwise. Setting the environment variable `FRONTPANE_BACKEND` to
`wayland` or `x11` decides it instead.
"""
struct LinuxBackend <: Backend end

function _start_backend(::Type{LinuxBackend}, platform::Platform)
    choice = lowercase(get(ENV, "FRONTPANE_BACKEND", ""))
    choice == "x11" && return _start_backend(X11Backend, platform)
    choice == "wayland" && return _start_backend(WaylandBackend, platform)
    choice == "" || error("FRONTPANE_BACKEND is \"", choice, "\"; the backends here are \"wayland\" and \"x11\"")
    if haskey(ENV, "WAYLAND_DISPLAY")
        try
            return _start_backend(WaylandBackend, platform)
        catch
            # No usable Wayland compositor after all; it will be running X11 programs.
        end
    end
    return _start_backend(X11Backend, platform)
end
