# The platform: the one place that talks to the window system.
#
# Window systems want every window and event call to come from one particular
# OS thread, and Julia tasks do not stay on one. FrontPane therefore keeps
# all of that work on a thread it controls, turns what the OS reports into
# `Event`s in an `Inbox`, and executes the few requests (create / destroy a
# window, create its surface) that other threads send. Nothing outside this
# file and the backends needs to know which thread it is running on.
#
# There are two drivers, because window systems differ in which thread may
# use them:
#
# - Windows ties a window to the thread that created it, and a Julia task does
#   not stay on one thread. There FrontPane starts a native thread of its
#   own that sleeps in the window system. Julia never schedules tasks on it,
#   so it can block for as long as it likes.
#
# - Everywhere else the work is done by the task that draws: `poll_events!`
#   and `wait_events!` look at the window system themselves, right there, and
#   requests such as opening a window are carried out by the task that makes
#   them. This keeps a window's events and its frames in one order, which
#   matters most when a window is resized. Under Wayland a resize goes in
#   steps that each consist of agreeing to a size and then showing a frame of
#   that size; with a separate thread agreeing while the application's task
#   draws, frames of the old size go out after the new size was agreed to, and
#   the window stretches or shifts while it is dragged. Under X11 the graphics
#   driver uses the same connection as the events, and a second thread reading
#   from it loses track of what has arrived.
#
#   Linux lets any thread do this, one at a time. macOS only accepts the
#   thread the process started on, which is also Julia's first thread; a task
#   that draws on another thread leaves the work to the task described next.
#
#   Nothing runs on a schedule. A task that waits in `wait_events!` is woken
#   when the window system's connection has something to read, and then
#   looks; see "Waking tasks that wait for events" below. Where there is no
#   such connection to watch (macOS), waiting looks every few milliseconds
#   for as long as it lasts.
#
# What actually talks to the window system is a backend, one per window
# system, in `backends/`. A backend is a type with methods for the functions
# listed under "The backend interface" below.
#
# Rules for platform code (`_execute!`, `_pump!`, and everything in a backend
# that they call): it must not yield to the Julia scheduler (no `wait`, no
# `ReentrantLock`, no printing, no tasks) and must not let an exception escape
# into C. On the native thread that is because the thread does not belong to
# the scheduler; on the main thread it is what keeps two pumps from
# interleaving.

"""
A window system. Each subtype has methods for:

- `_start_backend(::Type{B}, platform) -> B`: connect to the window system,
  or throw an error that says why not.
- `_vulkan_extensions(backend) -> Vector{String}`: the Vulkan instance
  extensions needed to draw to its windows.
- `_process_events!(backend, platform; block)`: handle what the window system
  has to report, posting events to the inboxes of the windows concerned; with
  `block`, first sleep until there is something or `_wake` is called.
- `_wake(backend)`: make a blocked `_process_events!` return. This is the one
  method that may be called from any thread.
- `_create_window!(backend, platform, request)`: create a window for the
  request, setting `request.handle`, or `request.error`. It is given the
  icon of `request.icon`, the images of which it picks from (see `open_window`).
- `_destroy_window!(backend, platform, handle)`.
- `_create_surface!(backend, request)`: create a Vulkan surface, setting
  `request.surface`, or `request.error`.
- `_show_pixels!(backend, request)`: show a frame the software renderer drew
  in the window `request.handle`: `request.width` x `request.height` pixels of
  8-bit sRGB, each B G R and a byte that means nothing, at `request.pixels`,
  top row first. The pixels are only there until this returns.
- `_pace_shown!(backend, handle) -> Bool`: called by the task that draws,
  after `_show_pixels!` and `_after_present`: wait until the window system is
  ready for the next frame, and say whether it could tell. Optional: where it
  cannot, frames are shown at most `SHOW_INTERVAL_NS` apart.
- `_set_cursor!(backend, handle, cursor)`.
- `_set_text_input!(backend, handle, inbox, active, caret)`: tell the input
  method whether text is being entered, and where.
- `_get_clipboard(backend, platform) -> String`, `_set_clipboard!(backend, text)`.
- `_get_clipboard_paths(backend, platform) -> Vector{String}`: the files and
  folders on the clipboard. `_set_clipboard_paths!(backend, paths, text)`:
  put `paths`, which are absolute and not empty, on the clipboard, and `text`
  for programs that only take text, unless it is empty.
- `_set_mouse_lock!(backend, handle, inbox, locked, at)`: the application
  wants the mouse locked to the window, or no longer (see "Locking the mouse"
  below). `at` is where the pointer is to be put back on release, in pixels.
  Optional: without it, the lock never takes effect.
- `_double_click(backend) -> (time, distance)`: the user's double-click
  setting, read again for each new window: how many nanoseconds apart two
  clicks may be, and how far, in units of the display scale. Optional: where
  the window system does not say, `DOUBLE_CLICK_TIME` and
  `DOUBLE_CLICK_DISTANCE`.
- `_desktop_double_click(backend) -> (time, distance)` or `nothing`: the same,
  where the desktop has it rather than the window system. Not platform code:
  the task that opens a window calls it outside the platform, holding no
  lock, so that a desktop slow to answer holds up no other window. Optional:
  `nothing`, for what `_double_click` gives.
- `_open_system_dialog!(backend, platform, handle, dialog)` and
  `_close_system_dialog!(backend, platform, dialog)`: show the system's file
  dialog beside the window `handle`, and close it (see "File dialogs" below).
  Not platform code. Optional: by default they send the requests that
  `_show_file_dialog!(backend, handle, dialog)` and
  `_hide_file_dialog!(backend, dialog)` carry out, which are platform code,
  and by default do nothing: there is then no system dialog.
- `_stop!(backend, platform)`: disconnect; all windows are already destroyed.
"""
abstract type Backend end

# How close two clicks must be to make a double click where the window
# system does not say: GNOME's time, and a distance in units of the display
# scale.
const DOUBLE_CLICK_TIME = Int64(400_000_000)
const DOUBLE_CLICK_DISTANCE = 4.0

_double_click(::Backend) = (DOUBLE_CLICK_TIME, DOUBLE_CLICK_DISTANCE)
_desktop_double_click(::Backend) = nothing

# Whether the window system must be driven from the process's main thread.
# A `Ref` only so that the tests can exercise that driver on other systems;
# it must not change once a window has been opened.
const MAIN_THREAD_DRIVER = Ref(Sys.isapple())

# How often `wait_events!` looks for input where there is nothing to tell it
# that input has arrived (see `_wait_limit`).
const PUMP_INTERVAL = 0.004

# --- File dialogs.
#
# A file dialog (`open_file_dialog!`) is a panel over the window, and beside it,
# where the system has one, the system's own file dialog, in a window of its
# own. Both are open at once and neither keeps the user from the other, so the
# dialog is shown without waiting for it, and never as one that takes the
# window's input away ("modal").
#
# `_open_system_dialog!` shows the dialog for a window and returns at once. When
# the user answers, the backend calls `_answer_file_dialog!` (events.jl) with
# what was chosen, as absolute paths, or with no paths if the dialog was
# closed without choosing: the window gets an `EventTags.file_dialog` event.
# A dialog that cannot be shown, or that ends in some other way, is simply
# never answered, and the overlay is what there is.
#
# `_close_system_dialog!` closes a dialog that is still open. By then the window
# no longer waits for its answer, so whatever a backend still reports for it
# is dropped: a backend need not tell a dialog it closed from one the user
# did.
#
# Neither is platform code: the task that draws calls them, holding no lock.
# A backend whose dialog is the window system's business, as on Windows and
# macOS, leaves them as they are, sending requests, and has methods for
# `_show_file_dialog!` and `_hide_file_dialog!`, which carry those out as
# platform code. One whose dialog is somebody else's, as the desktop portal's
# is on Linux, has methods for the first two instead.

# What a file dialog is asked for: the keywords of `open_file_dialog!`.
struct FileDialogOptions
    save::Bool                  # choose where to save a file, rather than what to open
    folders::Bool               # choose folders, not files
    multiple::Bool              # more than one can be chosen
    title::String
    folder::String              # where it starts; "" leaves that to the system
    name::String                # the file name it starts with, when saving
    filters::Vector{Pair{String,Vector{String}}}    # kinds of file: a name and patterns such as "*.png"
end

# One system file dialog: the window that waits for its answer, by its inbox,
# the number that tells it from every other, and what it is asked for.
struct FileDialog
    inbox::Inbox
    serial::UInt64
    options::FileDialogOptions
end

const FILE_DIALOG_COUNT = Threads.Atomic{UInt64}(0)

# A window opened with no icon of its own (see `open_window`).
const _NO_ICON = Matrix{RGBA{N0f8}}[]

mutable struct Request
    const op::Symbol                # :init, :create, :surface, :show, :destroy, :stop,
                                    # :get_clipboard, :set_clipboard,
                                    # :get_clipboard_paths, :set_clipboard_paths,
                                    # :show_file_dialog, :hide_file_dialog or :dialog_parent
    const title::String             # in for :create; the text, in for :set_clipboard
                                    # and :set_clipboard_paths
    const width::Cint               # in for :create, in units of the display scale
    const height::Cint
    const maximized::Bool           # in for :create
    const icon::Vector{Matrix{RGBA{N0f8}}}  # in for :create: square images, indexed [row, column],
                                            # the smallest first; none for no icon
    const inbox::Union{Nothing,Inbox}
    const instance::VkInstance      # in for :surface
    const vk::Union{Nothing,VulkanFunctions}  # in for :surface: the instance's functions
    const pixels::Ptr{Cvoid}        # in for :show
    const frame::Int                # in for :show: the window's number for it
    const dialog::Union{Nothing,FileDialog}    # in for :show_file_dialog and :hide_file_dialog
    handle::Ptr{Cvoid}              # in for :surface, :destroy, :show_file_dialog and
                                    # :dialog_parent, out for :create
    surface::VkSurfaceKHR           # out for :surface
    text::String                    # out for :get_clipboard and :dialog_parent
    paths::Vector{String}           # in for :set_clipboard_paths, out for :get_clipboard_paths
    double_click::Tuple{Int64,Float64}  # out for :create: see `_double_click`
    error::Union{Nothing,String}
    cause::Any                      # the exception behind `error`, if it was unexpected
    const done::Waker
end

"""
    FrontPane.PlatformError

Thrown when the code that talks to the window system fails in a way it does
not expect. `context` says what was going on and `cause` is the original
exception.
"""
struct PlatformError <: Exception
    context::String
    cause::Any
end
function Base.showerror(io::IO, err::PlatformError)
    print(io, err.context, ": ")
    showerror(io, err.cause)
end

# Failures cross from the platform thread to the caller as a message and,
# when the exception was not one of ours, the exception itself. It is kept
# rather than turned into text there: printing an exception of unknown type
# is a dynamic call, which a trimmed program (`juliac --trim`) cannot make.
@noinline _raise(message::String, @nospecialize(cause)) =
    cause === nothing ? error(message) : throw(PlatformError(message, cause))

# The message of an `error(...)` call. The field can hold any kind of string;
# ours are always `String`s.
function _message(err::ErrorException)
    message = err.msg
    return message isa String ? message : "the window system failed"
end

mutable struct Platform
    const main_thread::Bool                     # which driver is in use
    # With the second driver: whether the window system may be used from any
    # thread, one at a time, rather than from the main thread only. `turn` is
    # held by whoever is using it. It is a lock that waits without spinning:
    # a round can take a while, as when it reads what was dropped, and a task
    # that waits for it sleeps, letting the others of its thread run. Nobody
    # yields while holding it, so tasks of one thread never wait for each other.
    const any_thread::Bool
    const turn::ReentrantLock
    const lock::Threads.SpinLock
    const requests::Vector{Request}             # guarded by `lock`
    pumping::Bool                               # guarded by `lock`: the main thread has been asked for a round
    # The second driver: how many rounds of work have been done, a wake for
    # each, and what tells when the window system has something to say.
    @atomic rounds::UInt64
    const round_done::Waker
    watcher::Union{Nothing,FileWatching.FDWatcher}      # guarded by WATCH_LOCK
    const started::Waker
    @atomic state::Symbol                       # :starting, :running, :failed, :stopped
    error::String
    cause::Any                                  # see `PlatformError`
    vulkan_extensions::Vector{String}
    backend::Union{Nothing,Backend}             # set once, when the platform starts
    const inboxes::Dict{Ptr{Cvoid},Inbox}       # platform thread only
    const batch::Vector{Request}                # platform thread only
end

const PLATFORM = Ref{Union{Nothing,Platform}}(nothing)
const PLATFORM_LOCK = ReentrantLock()

# Julia's first thread is the thread the process started on.
_on_main_thread() = Threads.threadid() == 1

# The inbox of the window with this handle, for backends handling its events.
function _inbox_of(handle::Ptr{Cvoid})
    platform = PLATFORM[]
    platform === nothing && return nothing
    return get(platform.inboxes, handle, nothing)
end

# ---------------------------------------------------------------------------
# Request execution, on the platform thread.

function _start_platform!(platform::Platform)
    try
        backend = _start_backend(_backend_type(), platform)
        platform.backend = backend
        platform.vulkan_extensions = _vulkan_extensions(backend)
        @atomic platform.state = :running
    catch err
        if err isa ErrorException
            platform.error = _message(err)
        else
            platform.error, platform.cause = "the window system could not be started", err
        end
        backend = platform.backend
        if backend !== nothing
            try
                _stop!(backend, platform)
            catch
            end
        end
        @atomic platform.state = :failed
    end
    return
end

function _execute!(platform::Platform, request::Request)
    try
        op = request.op
        if op === :init
            (@atomic platform.state) === :starting && _start_platform!(platform)
        elseif (@atomic platform.state) !== :running
            request.error = isempty(platform.error) ? "the window system has shut down" :
                            platform.error
            request.cause = platform.cause
        else
            backend = platform.backend::Backend
            if op === :create
                request.double_click = _double_click(backend)
                _create_window!(backend, platform, request)
                request.error === nothing &&
                    (platform.inboxes[request.handle] = request.inbox::Inbox)
            elseif op === :surface
                _create_surface!(backend, request)
            elseif op === :show
                _show_pixels!(backend, request)
            elseif op === :destroy
                if haskey(platform.inboxes, request.handle)
                    delete!(platform.inboxes, request.handle)
                    _destroy_window!(backend, platform, request.handle)
                end
            elseif op === :get_clipboard
                request.text = _get_clipboard(backend, platform)
            elseif op === :set_clipboard
                _set_clipboard!(backend, request.title)
            elseif op === :get_clipboard_paths
                request.paths = _get_clipboard_paths(backend, platform)
            elseif op === :set_clipboard_paths
                _set_clipboard_paths!(backend, request.paths, request.title)
            elseif op === :show_file_dialog
                _show_file_dialog!(backend, request.handle, request.dialog::FileDialog)
            elseif op === :hide_file_dialog
                _hide_file_dialog!(backend, request.dialog::FileDialog)
            elseif op === :dialog_parent
                request.text = _dialog_parent(backend, request.handle)
            elseif op === :stop
                for handle in collect(keys(platform.inboxes))
                    delete!(platform.inboxes, handle)
                    _destroy_window!(backend, platform, handle)
                end
                _stop!(backend, platform)
                @atomic platform.state = :stopped
            end
        end
    catch err
        if err isa ErrorException
            request.error = _message(err)
        else
            request.error, request.cause = "internal error in the FrontPane platform code", err
        end
    end
    _notify!(request.done)
    return
end

# Requests that need no answer: the application says what it wants a window to
# look like (which cursor, whether text is being entered and where), and the
# platform thread makes it so the next time it runs.
function _apply_window_requests!(platform::Platform)
    backend = platform.backend::Backend
    for (handle, inbox) in platform.inboxes
        (@atomicswap inbox.requests_pending = false) || continue
        lock(inbox.lock)
        cursor, active, caret = inbox.cursor, inbox.text_input, inbox.text_caret
        want_lock, lock_at = inbox.want_lock, inbox.lock_at
        unlock(inbox.lock)
        try
            if cursor !== inbox.applied_cursor
                _set_cursor!(backend, handle, cursor)
                inbox.applied_cursor = cursor
            end
            _set_text_input!(backend, handle, inbox, active, caret)
            if want_lock != inbox.applied_lock
                inbox.applied_lock = want_lock
                _set_mouse_lock!(backend, handle, inbox, want_lock, lock_at)
            end
        catch
        end
    end
    return
end

# --- Locking the mouse.
#
# The application asks for the lock with `lock_mouse!`, and that stays its
# wish until it asks otherwise; `_set_mouse_lock!` passes it on. The backend
# then:
#
# - locks the pointer to the window and hides it, whenever the window has the
#   keyboard, and calls `_set_locked!(inbox, true)` once the lock is in effect;
# - while it is, posts how far the mouse moves, as
#   `_post!(inbox, EventTags.motion; x = dx, y = dy, relative = true)`, without
#   the system's acceleration where it can;
# - when the window loses the keyboard, or the application lets go, releases
#   the pointer, puts it back at `at`, shows it, and calls
#   `_set_locked!(inbox, false)`; when the window gets the keyboard back while
#   the lock is still wanted, locks it again;
# - posts `EventTags.focus` events with `state` when the window gets or loses
#   the keyboard.
#
# `_post!` drops positions while the lock is in effect and amounts while it is
# not, and the click that brings the window back, so a backend need not
# be exact about which it reports around those moments.
_set_mouse_lock!(::Backend, handle::Ptr{Cvoid}, inbox::Inbox, locked::Bool,
                 at::Tuple{Float64,Float64}) = nothing

_open_system_dialog!(::Backend, platform::Platform, handle::Ptr{Cvoid}, dialog::FileDialog) =
    (_request(platform, :show_file_dialog; handle, dialog); nothing)
_close_system_dialog!(::Backend, platform::Platform, dialog::FileDialog) =
    (_request(platform, :hide_file_dialog; dialog); nothing)
_show_file_dialog!(::Backend, handle::Ptr{Cvoid}, dialog::FileDialog) = nothing
_hide_file_dialog!(::Backend, dialog::FileDialog) = nothing
# What the desktop portal knows the window `handle` by, to keep its dialog
# with that window; "" where it cannot be told.
_dialog_parent(::Backend, handle::Ptr{Cvoid}) = ""

# The file extensions that the patterns of `filters` name, for a system whose
# dialog takes those rather than patterns: `png` for `*.png`. Empty if any
# pattern is of another form, such as `*`: then every file can be chosen.
function _filter_extensions(filters::Vector{Pair{String,Vector{String}}})
    extensions = String[]
    for (_, patterns) in filters, pattern in patterns
        extension = startswith(pattern, "*.") ? String(chop(pattern; head = 2, tail = 0)) : ""
        (isempty(extension) || any(character -> character in "*?[]./\\", extension)) && return String[]
        extension in extensions || push!(extensions, extension)
    end
    return extensions
end

# Called by the task that draws, after a frame, whether or not one was shown.
function _frame_done()
    platform = PLATFORM[]
    if platform !== nothing && !platform.main_thread && (@atomic platform.state) === :running
        _after_frame(platform.backend::Backend)
    end
    return
end

_show_pixels!(::Backend, request::Request) =
    (request.error = "this window system cannot show frames drawn by the software renderer"; nothing)
_pace_shown!(::Backend, handle::Ptr{Cvoid}) = false
# Whether `_end_frame!` is to wait until the graphics driver has presented the
# frame, where the driver can say so (`_wait_presented`).
_paced_by_driver(::Backend) = false

# What a backend has to do after the drawing task has used the window system
# for a frame; nothing, for most.
_after_frame(::Backend) = nothing

# --- One frame per refresh of the display.
#
# A frame should go out when the display is ready for it and not sooner.
# Usually the graphics driver sees to that by making the handing over of a
# frame wait. Not always: while a window is resized, every frame gets a new
# set of images, nothing waits, and an application could hand over frames of
# one size after the other much faster than they are shown. They queue up,
# and the window is then seen going through all those sizes, one per refresh,
# long after the mouse has stopped. A backend that can tell when the window
# system has taken a frame holds the next one back until then.
#
# It is also the better moment to wait: the next frame is then drawn from
# input read after the wait, not before it.

# How long to wait for a frame to be taken. A window that is covered is not
# asked for frames at all; it is then drawn a few times a second.
const FRAME_WAIT_NS = 100_000_000

# Tell the backend that a frame for the window `handle` is about to be handed
# over: number `frame` of the window. With `wants_info`, which is only given if
# `_has_frame_info`, it is to post an `EventTags.frame_info` event for it.
_frame_begins(::Backend, handle::Ptr{Cvoid}, frame::Int, wants_info::Bool) = nothing
# Frame `frame` was not handed over after all: if its event is still to come,
# post that it was not shown, and expect no answer, which would be about the
# next frame.
_frame_withdrawn(::Backend, handle::Ptr{Cvoid}, frame::Int) = nothing
# Whether the window system can say when a frame was presented.
_has_frame_info(::Backend) = false
# Whether the window system has yet to take the frame last handed over.
_frame_pending(::Backend, handle::Ptr{Cvoid}) = false
# Sleep until the window system has something to say, or for so many milliseconds.
_wait_readable(::Backend, milliseconds::Integer) = nothing

function _can_request_frame_info()
    platform = PLATFORM[]
    return platform !== nothing && _may_pump(platform) && (@atomic platform.state) === :running &&
           _has_frame_info(platform.backend::Backend)
end

_before_present(handle::Ptr{Cvoid}, frame::Int, wants_info::Bool) =
    _tell_backend(_frame_begins, handle, frame, wants_info)
_present_failed(handle::Ptr{Cvoid}, frame::Int) = _tell_backend(_frame_withdrawn, handle, frame)

function _tell_backend(tell::F, arguments::Vararg{Any,N}) where {F,N}
    platform = PLATFORM[]
    (platform === nothing || !_may_pump(platform)) && return
    lock(platform.turn)
    try
        (@atomic platform.state) === :running && tell(platform.backend::Backend, arguments...)
    finally
        unlock(platform.turn)
    end
    return
end

function _after_present(handle::Ptr{Cvoid})
    platform = PLATFORM[]
    (platform === nothing || !_may_pump(platform)) && return
    deadline = time_ns() + FRAME_WAIT_NS
    while (@atomic platform.state) === :running
        backend = platform.backend::Backend
        # Look at the window system, and not for longer than it takes: others
        # may want a turn while this task sleeps.
        lock(platform.turn)
        pending = try
            _frame_pending(backend, handle) && (_pump!(platform); _frame_pending(backend, handle))
        finally
            unlock(platform.turn)
        end
        pending || break
        now = time_ns()
        now >= deadline && break
        _wait_readable(backend, (deadline - now) ÷ 1_000_000 + 1)
    end
    return
end

# Called from any thread after raising `requests_pending` on an inbox.
function _wake_platform()
    platform = PLATFORM[]
    # The main-thread driver looks again within a few milliseconds by itself.
    if platform !== nothing && !platform.main_thread && (@atomic platform.state) === :running
        _wake(platform.backend::Backend)
    end
    return
end

function _execute_pending!(platform::Platform)
    batch = platform.batch
    lock(platform.lock)
    try
        append!(batch, platform.requests)
        empty!(platform.requests)
    finally
        unlock(platform.lock)
    end
    # Each is taken out before it is carried out: carrying one out can, on
    # Windows, run a loop of the system's, which gets here again for the rest.
    while !isempty(batch)
        _execute!(platform, popfirst!(batch))
    end
    return
end

# ---------------------------------------------------------------------------
# Driver 1: a native thread that blocks in the window system.

function _platform_thread_main(platform::Platform)
    _start_platform!(platform)
    _notify!(platform.started)
    while (@atomic platform.state) === :running
        # Sleeps until the OS has events or another thread wakes it.
        _process_events!(platform.backend::Backend, platform; block = true)
        _execute_pending!(platform)
        (@atomic platform.state) === :running && _apply_window_requests!(platform)
    end
    return
end

function _platform_thread_entry(arg::Ptr{Cvoid})::Ptr{Cvoid}
    platform = unsafe_pointer_to_objref(arg)::Platform
    try
        _platform_thread_main(platform)
    catch err
        platform.error, platform.cause = "the FrontPane platform thread failed", err
        @atomic platform.state = :failed
    end
    _notify!(platform.started)
    return C_NULL
end

# Start a thread that runs `entry(platform)`. `platform` is handed over as the
# Julia object it is (C's `jl_value_t*`), which the new thread holds on to
# after this returns; it stays rooted through the PLATFORM global.
function _spawn_native_thread(entry::Ptr{Cvoid}, platform::Platform)
    @static if Sys.iswindows()
        # Windows gives a thread 1 MB of stack unless asked, which the Julia
        # compiler can exceed when it compiles something on this thread. Ask
        # for 8 MB, what Linux gives; the flag says the size is the room to
        # reserve, not memory to commit at once.
        handle = ccall((:CreateThread, "kernel32"), Ptr{Cvoid},
                       (Ptr{Cvoid}, Csize_t, Ptr{Cvoid}, Any, UInt32, Ptr{UInt32}),
                       C_NULL, 8 << 20, entry, platform, 0x00010000, C_NULL)
        handle == C_NULL && error("could not start the FrontPane platform thread")
        ccall((:CloseHandle, "kernel32"), Cint, (Ptr{Cvoid},), handle)
    else
        thread = Ref{UInt}(0)
        ret = ccall(:pthread_create, Cint, (Ptr{UInt}, Ptr{Cvoid}, Ptr{Cvoid}, Any),
                    thread, C_NULL, entry, platform)
        ret == 0 || throw(SystemError("pthread_create", ret))
        ccall(:pthread_detach, Cint, (UInt,), thread[])
    end
    return
end

# ---------------------------------------------------------------------------
# Driver 2: polling from the process's main thread.

# Whether the calling thread may do platform work itself.
_may_pump(platform::Platform) = platform.main_thread && (platform.any_thread || _on_main_thread())

# One round of platform work, unless another thread is in the middle of one.
function _try_pump!(platform::Platform)
    trylock(platform.turn) || return false
    try
        _pump!(platform)
    finally
        unlock(platform.turn)
    end
    return true
end

# One round of platform work. The caller holds `platform.turn`. It has no
# yield points, so two tasks of one thread never interleave in it either.
function _pump!(platform::Platform)
    if (@atomic platform.state) === :running
        _process_events!(platform.backend::Backend, platform; block = false)
    end
    _execute_pending!(platform)
    (@atomic platform.state) === :running && _apply_window_requests!(platform)
    @atomic platform.rounds += 1
    _notify!(platform.round_done)
    return
end

# Have the main thread do a round of platform work soon: for the systems that
# only accept that thread, when the work is asked for from another.
function _pump_on_main_thread(platform::Platform)
    lock(platform.lock)
    start = !platform.pumping
    platform.pumping = true
    unlock(platform.lock)
    start || return
    task = Task(() -> _main_thread_round(platform))
    task.sticky = true
    if ccall(:jl_set_task_tid, Cint, (Any, Cint), task, 0) == 0
        lock(platform.lock)
        platform.pumping = false
        unlock(platform.lock)
        error("could not reach the main thread to talk to the window system")
    end
    schedule(task)
    return
end

function _main_thread_round(platform::Platform)
    # Cleared first: what is asked for from here on gets a round of its own.
    lock(platform.lock)
    platform.pumping = false
    unlock(platform.lock)
    _try_pump!(platform)
    return
end

# Called by `poll_events!` and `wait_events!`: look at the window system right
# now, on the task that is about to draw. This is what keeps a window's
# events and its frames in one order. Where only the main thread may and this
# is another, that thread is asked to; the events are there by the next call.
#
# Many produce events and one takes them, the task of `inbox`'s window. If
# somebody else has the turn, which can take a while, as when it reads what
# was dropped, that task does not wait for it while it has events to take:
# whoever has the turn posts what it finds. With none, it waits for the
# turn, asleep, and looks itself: it may have been woken to take in what has
# arrived, and is about to sleep otherwise.
function _pump_inline(inbox::Inbox)
    platform = PLATFORM[]
    platform === nothing && return
    if _may_pump(platform)
        _try_pump!(platform) && return
        _has_pending(inbox) && return
        lock(platform.turn)
        try
            _pump!(platform)
        finally
            unlock(platform.turn)
        end
    elseif platform.main_thread
        _pump_on_main_thread(platform)
    end
    return
end

# --- Waking tasks that wait for events.
#
# Nothing here runs on a schedule. A window system that is reached through a
# connection, as on Linux, has a file descriptor that becomes readable when it
# has something to say. One task waits for that, and then wakes whoever is
# waiting in `wait_events!`, who look at the window system themselves. While
# nothing happens, nothing runs.

# The file descriptor to watch for a backend that has one; -1 otherwise.
_event_descriptor(::Backend) = -1

# When a backend next has something to do by itself, such as repeating a held
# key, as a `time_ns()` value.
_next_deadline(::Backend) = typemax(UInt64)

const WATCH_LOCK = ReentrantLock()

# Wake every task that waits for events, and return the number of rounds of
# platform work done before that. The number is read with `platform.turn`
# held, when no round is under way, so whoever is woken does one that starts
# after this and takes in what there is. They are woken once the turn is free
# again, so that they do not find it taken by this.
function _wake_waiters(platform::Platform, inboxes::Vector{Inbox})
    lock(platform.turn)
    rounds = try
        append!(empty!(inboxes), values(platform.inboxes))
        @atomic platform.rounds
    finally
        unlock(platform.turn)
    end
    foreach(_wake, inboxes)
    empty!(inboxes)
    return rounds
end

# The watching task only ever wakes others. It never looks at the window
# system itself: an application that does not get around to its events is
# stuck, and should look it.
function _watch_task(platform::Platform, watcher::FileWatching.FDWatcher)
    inboxes = Inbox[]
    try
        while true
            wait(watcher)                       # throws once the watcher is closed
            rounds = _wake_waiters(platform, inboxes)
            # What arrived stays readable until somebody takes it in, so
            # watching again before that would only find the same thing.
            while (@atomic platform.rounds) == rounds
                _wait!(platform.round_done)
            end
        end
    catch
        # Closed: there is nothing left to watch.
    end
    return
end

# Start watching if there is a window and stop when there is none.
function _update_watch(platform::Platform)
    platform.main_thread || return
    lock(platform.turn)
    windows = length(platform.inboxes)
    backend = platform.backend
    unlock(platform.turn)
    wanted = windows > 0 && backend !== nothing && (@atomic platform.state) === :running
    if wanted
        _start_watch(platform, _event_descriptor(backend::Backend))
    else
        _stop_watch(platform)
    end
    return
end

function _start_watch(platform::Platform, descriptor::Int)
    descriptor < 0 && return        # nothing to watch: see `_wait_limit`
    @lock WATCH_LOCK begin
        platform.watcher === nothing || return
        watcher = FileWatching.FDWatcher(RawFD(descriptor), true, false)
        platform.watcher = watcher
        Threads.@spawn _watch_task(platform, watcher)
    end
    return
end

function _stop_watch(platform::Platform)
    @lock WATCH_LOCK begin
        watcher = platform.watcher
        platform.watcher = nothing
        if watcher !== nothing
            close(watcher)
            # The task may be waiting for a round of work instead; let it go on
            # and find the watcher closed.
            @atomic platform.rounds += 1
            _notify!(platform.round_done)
        end
    end
    return
end

# Until when `wait_events!` may sleep at most, however long it was asked to
# wait: until the backend has something of its own to do, and, where nothing
# tells when input has arrived, only a moment.
function _wait_limit(now::UInt64)
    platform = PLATFORM[]
    (platform === nothing || !platform.main_thread) && return typemax(UInt64)
    backend = platform.backend
    backend === nothing && return typemax(UInt64)
    limit = _next_deadline(backend)
    watched = _may_pump(platform) && _event_descriptor(backend) >= 0
    return watched ? limit : min(limit, now + round(UInt64, 1e9 * PUMP_INTERVAL))
end

# ---------------------------------------------------------------------------
# The interface used by the rest of the package, callable from any task.

# Which backend to use: there is one for each kind of system.
function _backend_type()
    @static if X11_OR_WAYLAND
        return LinuxBackend         # Wayland or X11, see backends/wayland.jl
    elseif Sys.iswindows()
        return Win32Backend
    elseif Sys.isapple()
        return CocoaBackend
    else
        error("FrontPane has no support for this operating system's window system")
    end
end

"""
Return the running platform, starting it on first use.
"""
function _platform()
    @lock PLATFORM_LOCK begin
        platform = PLATFORM[]
        if platform === nothing
            ccall(:jl_generating_output, Cint, ()) == 1 && error(
                "on-screen windows cannot be opened while precompiling; " *
                "use `open_window(headless = true, software = true)` in precompile workloads.")
            # On Linux the window system does not care which thread uses it, so
            # it is used by the task that draws.
            linux = X11_OR_WAYLAND
            platform = Platform(MAIN_THREAD_DRIVER[] || linux, linux,
                                ReentrantLock(), Threads.SpinLock(), Request[], false,
                                UInt64(0), Waker(), nothing,
                                Waker(), :starting, "", nothing, String[], nothing,
                                Dict{Ptr{Cvoid},Inbox}(), Request[])
            PLATFORM[] = platform
            if platform.main_thread
                _request(platform, :init)
            else
                entry = @cfunction(_platform_thread_entry, Ptr{Cvoid}, (Ptr{Cvoid},))
                _spawn_native_thread(entry, platform)
                while (@atomic platform.state) === :starting
                    _wait!(platform.started)
                end
            end
            atexit(_stop_platform)
        end
        state = @atomic platform.state
        state === :stopped && error("the FrontPane window system has shut down")
        state === :running || @invoke _raise(platform.error::String, platform.cause::Any)
        return platform
    end
end

# Hand `request` to the platform thread, or run it here if this is it.
# Returns true if it ran here.
function _dispatch!(platform::Platform, request::Request)
    if _may_pump(platform)
        lock(platform.turn)
        try
            _execute!(platform, request)
        finally
            unlock(platform.turn)
        end
        return true
    end
    lock(platform.lock)
    try
        push!(platform.requests, request)
    finally
        unlock(platform.lock)
    end
    if platform.main_thread
        _pump_on_main_thread(platform)
    else
        _wake(platform.backend::Backend)
    end
    return false
end

# A request with what it takes; what it gives back starts out empty.
Request(op::Symbol; title::String = "", width::Integer = 0, height::Integer = 0,
        maximized::Bool = false, icon::Vector{Matrix{RGBA{N0f8}}} = _NO_ICON,
        inbox::Union{Nothing,Inbox} = nothing, instance::VkInstance = VkInstance(C_NULL),
        vk::Union{Nothing,VulkanFunctions} = nothing, pixels::Ptr{Cvoid} = C_NULL,
        frame::Int = 0, dialog::Union{Nothing,FileDialog} = nothing,
        handle::Ptr{Cvoid} = C_NULL, paths::Vector{String} = _NO_PATHS) =
    Request(op, title, width, height, maximized, icon, inbox, instance, vk, pixels, frame, dialog, handle,
            VkSurfaceKHR(C_NULL), "",
            paths, (DOUBLE_CLICK_TIME, DOUBLE_CLICK_DISTANCE), nothing, nothing, Waker())

function _request(platform::Platform, op::Symbol; title::String = "", width::Integer = 0,
                  height::Integer = 0, maximized::Bool = false, icon::Vector{Matrix{RGBA{N0f8}}} = _NO_ICON,
                  inbox::Union{Nothing,Inbox} = nothing,
                  instance::VkInstance = VkInstance(C_NULL), vk::Union{Nothing,VulkanFunctions} = nothing,
                  pixels::Ptr{Cvoid} = C_NULL, frame::Int = 0,
                  dialog::Union{Nothing,FileDialog} = nothing,
                  handle::Ptr{Cvoid} = C_NULL, paths::Vector{String} = _NO_PATHS)
    request = Request(op; title, width, height, maximized, icon, inbox, instance, vk, pixels, frame, dialog, handle, paths)
    _dispatch!(platform, request) || _wait!(request.done)
    # With a window more or less, there may be something to watch, or no longer.
    (op === :create || op === :destroy) && _update_watch(platform)
    message = request.error
    message === nothing || @invoke _raise(message::String, request.cause::Any)
    return request
end

function _stop_platform()
    platform = PLATFORM[]
    platform === nothing && return
    (@atomic platform.state) === :running || return
    for window in collect(OPEN_WINDOWS)
        try
            close(window)
        catch
        end
    end
    # A file dialog of the portal's is closed by a task, which is given the
    # time to: the dialog is not this process's, and would outlive it.
    @static if X11_OR_WAYLAND
        _portal_finish_dialogs()
    end
    _stop_watch(platform)
    request = Request(:stop)
    _dispatch!(platform, request) && return
    # Give the platform thread a moment to hand its windows back to the OS,
    # but never hold up process exit for it.
    deadline = time_ns() + 2_000_000_000
    while (@atomic platform.state) === :running && time_ns() < deadline
        sleep(0.005)
    end
    return
end

# ---------------------------------------------------------------------------
# For the backends: C structures that are kept as bytes, such as events.

# Read the number of type `T` at `offset` bytes into `buffer`.
function _field(buffer::Vector{UInt8}, ::Type{T}, offset::Int) where {T}
    converted = Base.cconvert(Ptr{UInt8}, buffer)
    GC.@preserve converted unsafe_load(Ptr{T}(Base.unsafe_convert(Ptr{UInt8}, converted) + offset))
end

# Make a Vulkan surface with `create`, one of the `vkCreate...SurfaceKHR`
# functions, from `info`, for a `:surface` request.
function _vk_create_surface!(request::Request, create::F, info) where {F}
    surface = Ref(VkSurfaceKHR(C_NULL))
    code = create(request.vk::VulkanFunctions, request.instance, info, C_NULL, surface)
    if code == VK_SUCCESS
        request.surface = surface[]
    else
        request.error = "could not create a Vulkan surface for the window (" * vulkan_result_name(code) * ")"
    end
    return
end

# Write `value` at `offset` bytes into `buffer`.
function _set_field!(buffer::Vector{UInt8}, offset::Int, value::T) where {T}
    converted = Base.cconvert(Ptr{UInt8}, buffer)
    GC.@preserve converted unsafe_store!(Ptr{T}(Base.unsafe_convert(Ptr{UInt8}, converted) + offset), value)
    return
end

# Copy `source` to memory that C owns, such as memory Vulkan has mapped.
# `source` is laid out as an `Array{T}` (see `copy_to_mapped!`).
function _copy_to_mapped!(destination::Ptr{Cvoid}, source::AbstractArray{T}) where {T}
    converted = Base.cconvert(Ptr{T}, source)
    GC.@preserve converted unsafe_copyto!(Ptr{T}(destination), Base.unsafe_convert(Ptr{T}, converted),
                                          length(source))
    return
end

# Fill `destination` from memory that C owns, starting at `source`.
function _copy_from_c!(destination::AbstractArray{T}, source::Ptr) where {T}
    converted = Base.cconvert(Ptr{T}, destination)
    GC.@preserve converted unsafe_copyto!(Base.unsafe_convert(Ptr{T}, converted), Ptr{T}(source),
                                          length(destination))
    return destination
end

"""
    FrontPane.copy_to_mapped!(mapped::Ptr, data::AbstractArray{T}; offset = 0) -> mapped

Copy `data`, an array of plain data such as `Float32`s or isbits structs, to
memory that Vulkan has mapped (`vkMapMemory`), `offset` bytes from `mapped`.
The memory must be C's, and have room for `length(data) * sizeof(T)` bytes
there.

`data`'s elements must be laid out in memory as those of an `Array{T}` of
the same size are: one after another, in column-major order, as in an
`Array`, a `Memory`, or a contiguous view or reinterpretation of one. Its
memory is reached as `ccall` reaches it, with `Base.cconvert(Ptr{T}, data)`.

This is the way to hand Julia's data to mapped memory: it keeps `data` alive
while it is copied, as `ccall` would. [`write_buffer!`](@ref) does it for a
[`CPUBuffer`](@ref).
"""
function copy_to_mapped!(mapped::Ptr, data::AbstractArray{T}; offset::Integer = 0) where {T}
    isbitstype(T) || throw(ArgumentError("only arrays of plain data can be copied to C's memory, not of `$T`"))
    _copy_to_mapped!(Ptr{Cvoid}(mapped + offset), data)
    return mapped
end

"""
    FrontPane.copy_from_mapped!(data::AbstractArray{T}, mapped::Ptr; offset = 0) -> data

Fill `data`, an array of plain data, from memory that Vulkan has mapped,
`offset` bytes from `mapped`: what the GPU wrote, once it is done (after its
fence or semaphore) and made visible to the host (a barrier to
`VK_ACCESS_2_HOST_READ_BIT` at `VK_PIPELINE_STAGE_2_HOST_BIT`).

`data`'s elements must be laid out in memory as those of an `Array{T}` of
the same size are: one after another, in column-major order, as in an
`Array`, a `Memory`, or a contiguous view or reinterpretation of one. Its
memory is reached as `ccall` reaches it, with `Base.cconvert(Ptr{T}, data)`.
"""
function copy_from_mapped!(data::AbstractArray{T}, mapped::Ptr; offset::Integer = 0) where {T}
    isbitstype(T) || throw(ArgumentError("only arrays of plain data can be copied from C's memory, not of `$T`"))
    return _copy_from_c!(data, mapped + offset)
end

# ---------------------------------------------------------------------------
# Dragging and dropping.
#
# Every backend reports a drag from another program through these three,
# which do what the application asked for: they find the drop target under
# the pointer (`inbox.drop_targets`, from `drop_target!`) and decide what of
# what is on offer it gets. `files` and `text` say what the drag offers.
#
# - `_drag_over!` when the drag comes over a window and as it moves, or
#   whenever the window system asks. Returns whether the window would take
#   it, for the program it comes from to show.
# - `_drop!` when it is let go of. It asks for what the target there takes
#   with `fetch_files()` and `fetch_text()`, which are only called for what is
#   on offer, posts it, and ends the drag. `fetch_files` returns what
#   `_dropped_files` or `_files_from_uri_list` make, or `nothing`;
#   `fetch_text` a valid `String`, or `nothing`.
# - `_drag_end!` when the drag leaves, or is given up.
#
# The drop target is looked for when the drag gets to a place, among the drop
# targets as they are then, and not again while it stays there, whatever the
# application draws meanwhile and however often the window system asks:
# Windows and macOS keep asking about a drag that does not move, X11 and
# Wayland do not, and this way all of them behave as the latter. A drop where
# the drag was last goes to the target found for it then, which is the one
# the user was shown.
#
# The target is the last one in the list that has the pointer in it: the
# frame puts them in order, those on top last. If it does not take what is
# on offer, nothing does: it covers the ones before it.
#
# A target that takes paths gets files as paths. One that takes text gets
# files as text: their paths, one per line, with the URI of anything that is
# not a local file; or, with no files, text as it is. Files come first because
# file managers offer them as text too, but some as their URIs, and a path is
# what the application expects on every system.
#
# "Files" is whatever comes as a list of URIs: what X11 and Wayland call a
# "text/uri-list", which a link from a browser is too. What is in the list is
# only known once it is dropped, so a link is on offer as files everywhere,
# and a target that takes only paths gets nothing for one that is not a
# local file. Windows and macOS keep links apart from files; they are put
# with them here, so that every system behaves the same.

_takes(target::DropTarget, files::Bool, text::Bool) =
    (target.paths && files) || (target.text && (text || files))

# The drop target for a drag at (x, y), or `_NO_TARGET`; always that while
# the mouse is locked: the mouse is then the application's, and the pointer
# is not where it seems to be. Posts a drag event if the drag was not there
# already.
function _drag_target!(inbox::Inbox, x::Float64, y::Float64, files::Bool, text::Bool)
    target = _NO_TARGET
    lock(inbox.lock)
    try
        inbox.dragging && inbox.drag_at == (x, y) && return inbox.drag_target
        if !inbox.locked
            for candidate in Iterators.reverse(inbox.drop_targets)
                left, top, width, height = candidate.rect
                if left <= x < left + width && top <= y < top + height
                    _takes(candidate, files, text) && (target = candidate)
                    break
                end
            end
        end
    finally
        unlock(inbox.lock)
    end
    _post!(inbox, EventTags.drag; x, y, target)
    return target
end

_drag_over!(inbox::Inbox, x::Real, y::Real, files::Bool, text::Bool) =
    _drag_target!(inbox, Float64(x), Float64(y), files, text).id != NO_ID

_drag_end!(inbox::Inbox) = (_post!(inbox, EventTags.drag_end); nothing)

# Returns whether anything was dropped.
function _drop!(inbox::Inbox, x::Real, y::Real, files::Bool, text::Bool, fetch_files::F,
                fetch_text::G) where {F,G}
    target = _drag_target!(inbox, Float64(x), Float64(y), files, text)
    dropped = false
    if target.id != NO_ID
        items = files ? fetch_files() : nothing
        if target.paths && items !== nothing && !isempty(items.paths)
            dropped = _post!(inbox, EventTags.drop_paths; x, y, paths = items.paths, target)
        elseif target.text
            string = items === nothing ? nothing : items.text
            string === nothing && text && (string = fetch_text())
            string === nothing || (dropped = _post!(inbox, EventTags.drop_text; x, y, text = string, target))
        end
    end
    _drag_end!(inbox)
    return dropped
end

# What a drag offers as files, for `_drop!`: the paths of the local files, and
# the whole list as text, or `nothing` if it is empty: `lines`, a path for
# each local file and the URI of anything else.
_dropped_files(paths::Vector{String}, lines::Vector{String} = paths) =
    (paths = paths, text = _lines_as_text(lines))

_lines_as_text(lines::Vector{String}) = isempty(lines) ? nothing : (text = join(lines, '\n'); isvalid(text) ? text : nothing)

# X11 and Wayland hand over dropped files as a "text/uri-list": one URI per
# line, lines ending in CR LF, and lines that start with # are comments
# (RFC 2483). A local file is `file:///path` or `file://host/path`, with
# bytes that are not plain letters written as %XX (RFC 8089). Paths are bytes
# on these systems, so a path is kept as it is even if it is not UTF-8.
function _files_from_uri_list(list::String)
    paths, lines = String[], String[]
    for line in eachsplit(list, '\n')
        uri = rstrip(line, ('\r', ' ', '\t', '\0'))
        (isempty(uri) || startswith(uri, '#')) && continue
        path = _path_from_file_uri(uri)
        path === nothing || push!(paths, path)
        push!(lines, path === nothing ? String(uri) : path)
    end
    return (paths = paths, text = _lines_as_text(lines))
end

_paths_from_uri_list(list::String) = _files_from_uri_list(list).paths

# Firefox offers a link it drags on X11 and Wayland not as a "text/uri-list"
# but as "_NETSCAPE_URL": the URL, then its title, on lines of their own.
# Taken as a list of that one URI.
const NETSCAPE_URL = "_NETSCAPE_URL"
_files_from_netscape_url(data::String) = _files_from_uri_list(String(first(eachsplit(data, '\n'))))

# Programs built on Chromium, VS Code among them, offer what they drag that
# has a URL, a file from VS Code's list of files as much as a link, as
# "text/x-moz-url" and not as a "text/uri-list": URLs and their titles on
# lines by turns, in UTF-16 (Firefox started it). The bytes come in a `String`.
# Chromium only ever puts one URL in it: of several files dragged, the first.
# The others are only in the text on offer, a path per line, which cannot be
# told from one path with a line break in it, so the first is all there is.
const MOZ_URL = "text/x-moz-url"
function _files_from_moz_url(data::String)
    bytes = codeunits(data)
    text = data
    if iseven(length(bytes)) && any(iszero, bytes)      # UTF-16, low byte first
        units = UInt16[UInt16(bytes[i]) | UInt16(bytes[i+1]) << 8 for i in 1:2:length(bytes)]
        !isempty(units) && units[1] == 0xfeff && popfirst!(units)
        text = transcode(String, units)
    end
    lines = collect(eachsplit(text, '\n'))
    return _files_from_uri_list(join(lines[1:2:end], '\n'))
end

# What a drag offers as files, from the list of URIs it holds as `kind`.
_files_from_uris(kind::AbstractString, data::String) =
    kind == NETSCAPE_URL ? _files_from_netscape_url(data) :
    kind == MOZ_URL ? _files_from_moz_url(data) : _files_from_uri_list(data)

# The other way, for the clipboard: absolute paths as a "text/uri-list". Every
# byte that is not a plain letter, a digit or one of `-._~/` is written as %XX.
function _uri_list(paths::Vector{String})
    list = IOBuffer()
    for path in paths
        write(list, "file://")
        for byte in codeunits(path)
            plain = UInt8('a') <= byte <= UInt8('z') || UInt8('A') <= byte <= UInt8('Z') ||
                    UInt8('0') <= byte <= UInt8('9') || byte in codeunits("-._~/")
            plain ? write(list, byte) : write(list, '%', uppercase(string(byte; base = 16, pad = 2)))
        end
        write(list, "\r\n")
    end
    return String(take!(list))
end

# What GNOME's file manager puts on the clipboard, and takes from it, for
# copied files: the word "copy" and the URIs, one per line.
const GNOME_COPIED_FILES = "x-special/gnome-copied-files"
_gnome_copied_files(uris::String) = "copy\n" * join(eachsplit(uris, "\r\n"; keepempty = false), '\n')

function _path_from_file_uri(uri::AbstractString)
    bytes = codeunits(uri)
    prefix = codeunits("file:")
    (length(bytes) > length(prefix) && lowercase(String(bytes[1:length(prefix)])) == "file:") || return nothing
    rest = bytes[length(prefix)+1:end]
    if length(rest) >= 2 && rest[1] == UInt8('/') && rest[2] == UInt8('/')
        # An authority: empty or "localhost" for this machine. Another host's
        # name may also be this machine's; anything else is not a local file.
        slash = findnext(==(UInt8('/')), rest, 3)
        slash === nothing && return nothing
        host = lowercase(String(rest[3:slash-1]))
        isempty(host) || host == "localhost" || host == lowercase(gethostname()) || return nothing
        rest = rest[slash:end]
    end
    (!isempty(rest) && rest[1] == UInt8('/')) || return nothing
    path = UInt8[]
    i = 1
    while i <= length(rest)
        byte = rest[i]
        # Two hex digits and nothing else: `tryparse` alone would take a sign too.
        if byte == UInt8('%') && i + 2 <= length(rest) && all(isxdigit ∘ Char, view(rest, i+1:i+2))
            push!(path, parse(UInt8, String(rest[i+1:i+2]); base = 16))
            i += 3
            continue
        end
        # A query or a fragment is not part of a file's path.
        (byte == UInt8('?') || byte == UInt8('#')) && break
        push!(path, byte)
        i += 1
    end
    # A path cannot hold a zero byte, which would end it early for C.
    (isempty(path) || 0x00 in path) && return nothing
    return String(path)
end
