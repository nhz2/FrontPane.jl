# The platform: the one place that talks to the window system.
#
# Window systems want every window and event call to come from one particular
# OS thread, and Julia tasks do not stay on one. OpenWindows therefore keeps
# all of that work on a thread it controls, turns what the OS reports into
# `Event`s in an `Inbox`, and executes the few requests (create / destroy a
# window, create its surface) that other threads send. Nothing outside this
# file and the backends needs to know which thread it is running on.
#
# There are two drivers, because window systems differ in which thread may
# use them:
#
# - Windows ties a window to the thread that created it, and a Julia task does
#   not stay on one thread. There OpenWindows starts a native thread of its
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
  request, setting `request.handle`, or `request.error`.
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
- `_set_mouse_lock!(backend, handle, inbox, locked, at)`: the application
  wants the mouse locked to the window, or no longer (see "Locking the mouse"
  below). `at` is where the pointer is to be put back on release, in pixels.
  Optional: without it, the lock never takes effect.
- `_stop!(backend, platform)`: disconnect; all windows are already destroyed.
"""
abstract type Backend end

# Whether the window system must be driven from the process's main thread.
# A `Ref` only so that the tests can exercise that driver on other systems;
# it must not change once a window has been opened.
const MAIN_THREAD_DRIVER = Ref(Sys.isapple())

# How often `wait_events!` looks for input where there is nothing to tell it
# that input has arrived (see `_wait_limit`).
const PUMP_INTERVAL = 0.004

mutable struct Request
    const op::Symbol                # :init, :create, :surface, :show, :destroy, :stop,
                                    # :get_clipboard or :set_clipboard
    const title::String             # in for :create; the text, in for :set_clipboard
    const width::Cint
    const height::Cint
    const inbox::Union{Nothing,Inbox}
    const instance::VkInstance      # in for :surface
    const vk::Union{Nothing,VulkanFunctions}  # in for :surface: the instance's functions
    const pixels::Ptr{Cvoid}        # in for :show
    handle::Ptr{Cvoid}              # in for :surface and :destroy, out for :create
    surface::VkSurfaceKHR           # out for :surface
    text::String                    # out for :get_clipboard
    error::Union{Nothing,String}
    cause::Any                      # the exception behind `error`, if it was unexpected
    const done::Waker
end

"""
    OpenWindows.PlatformError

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
    # held by whoever is using it.
    const any_thread::Bool
    const turn::Threads.SpinLock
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
            request.error, request.cause = "internal error in the OpenWindows platform code", err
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
                 at::Tuple{Float32,Float32}) = nothing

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

# Tell the backend that a frame for the window `handle` is about to be handed over.
_frame_begins(::Backend, handle::Ptr{Cvoid}) = nothing
# Whether the window system has yet to take the frame last handed over.
_frame_pending(::Backend, handle::Ptr{Cvoid}) = false
# Sleep until the window system has something to say, or for so many milliseconds.
_wait_readable(::Backend, milliseconds::Integer) = nothing

function _before_present(handle::Ptr{Cvoid})
    platform = PLATFORM[]
    (platform === nothing || !_may_pump(platform)) && return
    lock(platform.turn)
    try
        (@atomic platform.state) === :running && _frame_begins(platform.backend::Backend, handle)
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
    for request in batch
        _execute!(platform, request)
    end
    empty!(batch)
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
        platform.error, platform.cause = "the OpenWindows platform thread failed", err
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
        handle == C_NULL && error("could not start the OpenWindows platform thread")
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
function _pump_inline()
    platform = PLATFORM[]
    platform === nothing && return
    if _may_pump(platform)
        _try_pump!(platform)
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

function _wake_waiters(platform::Platform)
    # If somebody is at work on the window system right now, they will wake
    # whoever their events are for.
    trylock(platform.turn) || return
    try
        for inbox in values(platform.inboxes)
            _wake(inbox)
        end
    finally
        unlock(platform.turn)
    end
    return
end

# The watching task only ever wakes others. It never looks at the window
# system itself: an application that does not get around to its events is
# stuck, and should look it.
function _watch_task(platform::Platform, watcher::FileWatching.FDWatcher)
    try
        while true
            wait(watcher)                       # throws once the watcher is closed
            rounds = @atomic platform.rounds
            _wake_waiters(platform)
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

# Help the libraries we bundle find the pieces that live on this system.
# Cheap and idempotent, so it simply runs every time a window is opened; a
# "done" flag would be frozen as true by the precompile workload.
function _prepare_environment()
    if X11_OR_WAYLAND
        # The bundled xkbcommon looks for keyboard data where its build machine
        # kept it. Point it at this system's copy, so that dead keys and
        # compose sequences work and it does not print errors about a missing
        # Compose file.
        if !haskey(ENV, "XLOCALEDIR")
            for dir in ("/usr/share/X11/locale", "/usr/local/share/X11/locale", "/usr/lib/X11/locale")
                if isdir(dir)
                    ENV["XLOCALEDIR"] = dir
                    break
                end
            end
        end
    end
    return
end

# Which backend to use: there is one for each kind of system.
function _backend_type()
    @static if X11_OR_WAYLAND
        return LinuxBackend         # Wayland or X11, see backends/wayland.jl
    elseif Sys.iswindows()
        return Win32Backend
    elseif Sys.isapple()
        return CocoaBackend
    else
        error("OpenWindows has no support for this operating system's window system")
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
            _prepare_environment()
            # On Linux the window system does not care which thread uses it, so
            # it is used by the task that draws.
            linux = X11_OR_WAYLAND
            platform = Platform(MAIN_THREAD_DRIVER[] || linux, linux,
                                Threads.SpinLock(), Threads.SpinLock(), Request[], false,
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
        state === :stopped && error("the OpenWindows window system has shut down")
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
        inbox::Union{Nothing,Inbox} = nothing, instance::VkInstance = VkInstance(C_NULL),
        vk::Union{Nothing,VulkanFunctions} = nothing, pixels::Ptr{Cvoid} = C_NULL,
        handle::Ptr{Cvoid} = C_NULL) =
    Request(op, title, width, height, inbox, instance, vk, pixels, handle, VkSurfaceKHR(C_NULL), "",
            nothing, nothing, Waker())

function _request(platform::Platform, op::Symbol; title::String = "", width::Integer = 0,
                  height::Integer = 0, inbox::Union{Nothing,Inbox} = nothing,
                  instance::VkInstance = VkInstance(C_NULL), vk::Union{Nothing,VulkanFunctions} = nothing,
                  pixels::Ptr{Cvoid} = C_NULL, handle::Ptr{Cvoid} = C_NULL)
    request = Request(op; title, width, height, inbox, instance, vk, pixels, handle)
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
    OpenWindows.copy_to_mapped!(mapped::Ptr, data::AbstractArray{T}; offset = 0) -> mapped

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
[`GPUBuffer`](@ref).
"""
function copy_to_mapped!(mapped::Ptr, data::AbstractArray{T}; offset::Integer = 0) where {T}
    isbitstype(T) || throw(ArgumentError("only arrays of plain data can be copied to C's memory, not of `$T`"))
    _copy_to_mapped!(Ptr{Cvoid}(mapped + offset), data)
    return mapped
end

"""
    OpenWindows.copy_from_mapped!(data::AbstractArray{T}, mapped::Ptr; offset = 0) -> data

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
