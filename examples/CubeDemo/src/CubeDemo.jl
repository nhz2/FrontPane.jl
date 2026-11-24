"""
    CubeDemo

A small application built on OpenWindows: a spinning cube drawn with Vulkan,
with controls over it. Run it with `CubeDemo.main()`, or
`julia --project -m CubeDemo`.

- `src/CubeDemo.jl` (this file): the application, its state, and its controls.
- `src/cube.jl`: the 3D part, from the cube's corners to the GPU.
"""
module CubeDemo

using Colors
using OpenWindows
using Rotations: RotX, RotY
using StaticArrays: SA, SA_F32, SMatrix, SVector, @SMatrix, push

include("cube.jl")

"Everything that changes while the demo runs, apart from the window, so tests can set and check it."
Base.@kwdef mutable struct State
    speed::Float64 = 1.0            # radians per second
    distance::Float64 = 5.0         # from the camera to the cube
    angle::Float64 = 0.0
    yaw::Float64 = 0.0              # where the camera looks: radians to the right
    pitch::Float64 = 0.0            # ... and down
    clicks::Int = 0                 # left clicks while looking around
    paused::Bool = false
    color::RGB{Float32} = RGB(0.85, 0.29, 0.23)     # of the cube, in sRGB as pickers have it
    title::String = "A spinning cube"
end

"""
    App(window)

The demo running in `window`: the window, the [`Scene`](@ref) on the GPU, and
the [`State`](@ref). Closing the window also frees the scene.
"""
struct App
    window::Window
    scene::Scene
    state::State
end

App(window::Window) = App(window, Scene(window), State())

"""
    main() -> 0

Run the demo until its window is closed. `@main` makes this the entry point of
`julia -m CubeDemo`, which passes the command-line arguments and takes the
result as the exit code.
"""
function (@main)(arguments = String[])
    open_window(; title = "OpenWindows cube", size = (800, 600),
                background = RGB(0.02, 0.02, 0.04)) do window       # closed when this ends
        app = App(window)
        while !should_close(window)
            # Animating, so do not wait for input. An application that only
            # changes on input would call `wait_events!(window)` first.
            step!(app)
            # A hidden window draws nothing, so nothing paces the loop: rest
            # until something happens, or 50 ms at most.
            window.visible || wait_events!(window, window.time + 50_000_000)
        end
    end
    return 0
end

"""
    step!(app) -> Bool

Do one frame: take in input, advance the cube by the time since the last frame,
and draw. Returns whether a frame was shown.
"""
function step!(app::App)
    window, state = app.window, app.state
    begin_drawing!(window)              # takes in the input, and sets `window.dt`, in nanoseconds
    # The input that is not for the controls: scrolling zooms, dragging turns,
    # Space pauses, E looks around with the mouse, Escape stops looking or quits.
    _, scroll = scrolled(window)
    state.distance = clamp(state.distance * 0.9^scroll, 2.5, 50.0)
    state.angle += 0.01 * dragged(window)[1]
    pressed(window, Buttons.key_space) && (state.paused = !state.paused)
    pressed(window, Buttons.key_e) && lock_mouse!(window, !window.mouse_locked)
    if pressed(window, Buttons.key_escape)
        window.mouse_locked ? lock_mouse!(window, false) : should_close!(window, true)
    end
    window.mouse_locked && pressed(window, Buttons.mouse_left) && (state.clicks += 1)
    dx, dy = mouse_moved(window)                        # only while the mouse is locked
    state.yaw += 0.003 * dx
    state.pitch = clamp(state.pitch + 0.003 * dy, -1.5, 1.5)
    state.paused || (state.angle += state.speed * window.dt / 1e9)
    interface!(app)
    # The interface is complete. Record the frame: the cube, and the interface over it.
    commands = begin_commands!(window)
    commands === nothing && return false    # dropped: the window is hidden, or was just resized
    begin_pass!(commands)                   # the window's render pass, cleared to the background
    draw_scene(app.scene, window, commands.command_buffer, state.angle, state.distance,
               state.yaw, state.pitch; state.color)
    draw_gui!(commands)
    submit_commands!(commands)              # ends the pass; to the GPU and the display, and waits for them
    return true
end

# What the controls are known by, from one frame to the next, and to the tests.
const SPEED, DISTANCE, TITLE, PAUSED, RESET, COLOR = ID(1, 1), ID(1, 2), ID(1, 3), ID(1, 4), ID(1, 5), ID(1, 6)

# Draw the controls, let them change the state, and draw the title.
function interface!(app::App)
    window, state = app.window, app.state
    at = layout(window)
    background!(window, at.panel)               # also keeps clicks on it from the scene
    # Each control has a label beside it, and is given the same text as its
    # `name`, which screen readers read out.
    label!(window, at.speed_name, "Speed")
    state.speed = slider!(window, SPEED, at.speed, state.speed, 0:0.25:4; name = "Speed")
    label!(window, at.distance_name, "Distance")
    state.distance = slider!(window, DISTANCE, at.distance, state.distance, (2.5, 50.0); name = "Distance")
    label!(window, at.color_name, "Color")
    # Clicking the swatch opens a popup over the rest of the interface.
    state.color = color_picker!(window, COLOR, at.color, state.color; name = "Color")
    label!(window, at.title_name, "Title")
    state.title = text_field!(window, TITLE, at.title, state.title; name = "Title")
    state.paused = checkbox!(window, PAUSED, at.paused, "Paused", state.paused)
    if button!(window, RESET, at.reset, "Reset view")
        state.angle, state.distance, state.speed, state.yaw, state.pitch = 0.0, 5.0, 1.0, 0.0, 0.0
    end
    # The title, centered at the bottom. Text is placed in pixels.
    size = 20 * window.scale
    width, height = measure_text(window, state.title; size)
    draw_text!(window, state.title, (window.size[1] - width) / 2,
               window.size[2] - height - 16 * window.scale; size)
    # While looking around, how to stop, and the clicks counted, at the top.
    if window.mouse_locked
        hint = "Looking around. Clicks: $(state.clicks). Escape to stop."
        width, _ = measure_text(window, hint; size)
        draw_text!(window, hint, (window.size[1] - width) / 2, 16 * window.scale; size)
    end
    return
end

"""
    layout(window) -> NamedTuple

Where each control goes, in fractions of the window's width and height. Tests
use it to find where to click.
"""
function layout(window::Window)
    # Text does not shrink with the window: rows are at least a line of text
    # high, and the names get the width of the longest one.
    row_height = max(0.045, fit_text(window, "")[2])
    names = fit_text(window, "Distance"; padding = 0)[1]
    gap = 0.012
    panel = Rect(0.02, 0.025, 0.38, 5 * row_height + 4 * gap + 0.03)
    rows = split_rows(inset(panel, 0.012, 0.015), 5; gap)
    name(row) = first(cut_left(row, names; gap))
    control(row) = last(cut_left(row, names; gap))
    paused, reset = split_columns(rows[5], 2; gap)
    return (; panel,
            speed_name = name(rows[1]), speed = control(rows[1]),
            distance_name = name(rows[2]), distance = control(rows[2]),
            color_name = name(rows[3]), color = control(rows[3]),
            title_name = name(rows[4]), title = control(rows[4]),
            paused, reset)
end

# Compile `main` while the package precompiles, so the first frame does not wait
# for the compiler. Nothing is run: the code is type-stable, so this compiles
# everything `main` calls, also what only runs when a control is clicked.
precompile(main, (Vector{String},))

end # module CubeDemo
