# TODO

## Make applications simpler to write

The examples are the starting point for most applications, so what they repeat
belongs in OpenWindows. Today TriangleDemo and Gallery both write their own
`step!`/`main` loop, a `try`/`catch` around `App`, a `handle_events!` that ends
in `empty!(window.events)`, row layout helpers (Gallery's `Rows`, `row!`,
`named`), and a `click!` helper in their tests and precompile workloads.
Both now use the helpers below (items 1 to 4); Gallery's `Rows` remains.

In rough order of value:

1. **Input for the frame, already filtered for the interface.** Done:
   `begin_drawing!` polls and moves the queue to `window.frame_events`, and
   `pressed(window, button)`, `scrolled(window)` and `dragged(window)` give the
   application what the widgets leave. TriangleDemo has no event loop any more.
   The widgets read `window.frame_events` too, so Gallery's `handle_events!`
   goes through that after `begin_drawing!` instead of emptying the queue.

2. **A frame clock that tests control.** Done: every window has a clock in
   `Int64` nanoseconds since it opened; `window.time`, `window.dt`,
   `event.time`, `wait_events!` deadlines, `sleep_until` and
   `style.double_click` all use it. A headless window's clock only moves with
   `feed_time!`.

3. **No `run!`.** Decided against it: the loop is short and reads better
   written out. Done instead: `open_window(body; kwargs...)` closes the window
   when `body` returns or throws, and TriangleDemo's `App(window)` takes the window
   rather than opening one. Gallery's `App(window)` does too.

4. **Feeding input by widget `ID`.** Done: `feed_click!(window, id)` clicks
   the middle of where the widget could be seen in the last frame, and
   `feed_key!(window, key; holding)` presses and releases a key. TriangleDemo's
   and Gallery's tests use them; Gallery's tab test still clicks a pixel,
   since `choice!` is one widget. TriangleDemo and Gallery no longer have
   workloads: `precompile(main, (Vector{String},))` compiles as much, since the
   code is type-stable, without running anything.

5. **`Rows`, taken from Gallery.** Done: `Rows(area, height; gap)` and
   `row!(rows[, height])`, which scroll areas hand out too. Not done: a
   `row!(rows, "Speed")` that draws the label and returns the control's
   rectangle (Gallery's `named`).

6. **`perspective(window; fov, near, far)`.** Vulkan's clip space (y points down,
   depth 0 to 1) is a convention OpenWindows chose, so OpenWindows should supply
   the matching projection. It can return an `SMatrix` using only
   StaticArraysCore.

7. **Shaders written in Julia files.** Done: `glsl"""..."""vert` and
   `@glsl_file "path.frag"`, with glslang_jll as a dependency. Measured
   (2026-11-21, CubeDemo, glslang_jll 15.0.0): loading time and the startup of
   a `juliac --trim=safe` program are unchanged, and the program grows by
   13 KB. The bundle grows by 12 MB, because juliac copies glslang's artifact
   (executables and headers) although the program never runs them.

8. **Locking the mouse, for a first-person camera.** Built:
   `lock_mouse!(window, locked)`, `window.mouse_locked`, `event.motion` and
   `mouse_moved(window)` for amounts, `EventTags.focus` and `window.focused`,
   and for tests `feed_mouse_moved!` and `feed_focus!`. Motion of the wrong
   kind for the setting is dropped when events are taken in; the click that
   brings the window back is swallowed; the lock comes back by itself with
   the keyboard. TriangleDemo looks around with E.
   Verified: headless tests; on Wayland (KWin) end to end in a nested
   compositor driven by fake input; on X11 (Xwayland) locking, release,
   pointer put back, focus and retries, but not real motion. Windows and
   macOS are written but have never run. Still to check by hand: moving,
   clicking and scrolling while locked, on the real session, under Wayland
   and X11; then Windows and macOS when a machine is at hand.

Next: 5 and 6, or the mouse lock (8).

## TriangleDemo

Renamed from CubeDemo on 2026-11-24: two crossed triangles in place of the
lit cube, so the 3D part has no normals or lighting. Gallery has its own cube.

- Once the items above exist, rewrite it so it is enjoyable to read from start
  to end. Likely under 100 lines for the application file.
- Consider changing what it does to what most 3D applications need: drag to
  orbit, scroll to zoom, and a panel with speed, paused and reset. The title
  text field and the distance slider show less once `pressed` handles
  typing versus shortcuts.
- A first-person camera (item 8): E toggles it when no widget wants the keys,
  `pressed(window, Buttons.key_e) && lock_mouse!(window, !window.mouse_locked)`,
  and while it is on, `mouse_moved(window)` turns the view. With it off, the
  pointer is back for the controls.
