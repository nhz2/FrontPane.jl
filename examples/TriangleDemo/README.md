# TriangleDemo

A small application built on [FrontPane](../..): two spinning
triangles drawn with Vulkan, with controls drawn over them. It is a package
rather than a script, so that it precompiles and can be tested.

```
TriangleDemo/
├── src/
│   ├── TriangleDemo.jl    the application: state, main loop, controls
│   └── triangles.jl       the 3D part: the triangles, their transform, drawing them
└── test/
    ├── Project.toml       what the tests use
    └── runtests.jl        tests, run without a display
```

## Running it

Install it as an app, which puts a `triangledemo` command in `~/.julia/bin`:

```
pkg> app add https://github.com/nhz2/FrontPane.jl:examples/TriangleDemo
$ triangledemo
```

Or run it from a checkout of FrontPane, with that checkout:

```
julia --project=examples -e 'using Pkg; Pkg.instantiate()'     # once
julia --project=examples -m TriangleDemo
```

`Project.toml` gets FrontPane from GitHub in its `[sources]`, since an
installed app has only its own directory, not the rest of this repository. In
the checkout, `examples` and the examples are projects of FrontPane's
workspace, which uses the FrontPane they are in instead. So run Pkg with
`--project=examples` (or an example's `test`), not `--project=examples/TriangleDemo`:
there Pkg finds the two sources of FrontPane disagree and stops.

`-m TriangleDemo` runs the function marked `@main` in `src/TriangleDemo.jl`;
from the REPL, `using TriangleDemo; TriangleDemo.main()` does the same. The
controls change the speed, the distance and the first triangle's color,
dragging the scene turns the triangles, scrolling zooms, Space pauses, E looks
around with the mouse until Escape, and Escape quits.

## Reading it

`src/TriangleDemo.jl` reads top to bottom: the state, the main loop, then what
a frame does. Three choices in it make the rest of this page possible:

- **The state is one structure, apart from the window.** `State` holds the
  speed, the angle, the title and so on; `App(window)` holds the window, the scene and
  a `State`; `main` opens the window and gives it to `App`.
- **One function does one frame.** `step!(app)` takes in input, advances the
  triangles by the time since the last frame (`window.dt`), and draws. `main`
  is a loop around it; tests call it themselves. A
  headless window's clock only moves when they feed it time, so nothing
  depends on the real clock.
- **Tests find controls by their `ID`.** `feed_click!(window, RESET)` and
  `use_slider!(window, SPEED, 2)` need no coordinates, so the layout stays
  where the controls are drawn, in `interface!`, as rows handed out by `Rows`.

`src/triangles.jl` is the 3D part, and can be read on its own: the triangles,
each three corners and a color, in GPU memory; the 4×4 matrix that places them
in front of the camera with perspective (StaticArrays and Rotations.jl); and
the GPU objects that draw them, all in one draw call. It works the same for
any number of triangles. These two cross, so the depth buffer decides which
one shows at each pixel.

## Precompilation

Without it, the first frame waits more than a second for the compiler. The
last line of `src/TriangleDemo.jl` compiles `main` while the package
precompiles, and the code is stored in the package's cache:

```julia
precompile(main, (Vector{String},))
```

Nothing is run. The demo is type-stable, so the compiler knows every call
`main` makes, and compiling it compiles all of them, including what only runs
when a control is clicked or a key is pressed. A change that makes some type
unknowable to the compiler leaves what is behind it to be compiled on first
use; `@code_warntype` shows where.

With it, loading the package takes about 0.5 s and opening the window and
drawing the first frame 0.07 s; without it, the first frame takes 1.3 s.

Do not read files from the package's directory at run time, so the program
does not depend on where the package is installed. The shaders are compiled
into constants with `compile_glsl`.

## Testing

```
julia --project=examples -e 'using Pkg; Pkg.test("TriangleDemo")'
```

`test/runtests.jl` uses the application as a user would, without a display:
use its controls (or feed it mouse and keyboard input), step, and look at the
state or at `screenshot(app.window)`.

```julia
use_checkbox!(window, PAUSED, true) # tick the checkbox, as a user would
step!(app)
@test state.paused
angle = state.angle
feed_time!(window, 1_000_000_000)   # a second passes
step!(app)
@test state.angle == angle          # and the triangles have not moved
```

They run with the software renderer, so they work the same on a laptop and on
a CI machine with no screen or GPU.
