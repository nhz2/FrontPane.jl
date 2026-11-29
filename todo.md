# API todo

From an API review, roughly in order of how much they matter before a release.

## Before a release

- [x] **Two rectangle types.** `PixelRect` for the drawing functions, `Rect`
  (fractions of the window) for widgets, `background!`, `block_mouse!`,
  `drop_target!` and scroll areas. Layout functions take either and give back
  the kind they were given; `pixel_rect` / `relative_rect` are strict.
- [ ] **Widget units.** Relative-only layout fights fixed-size text
  (`row_height = max(0.05, fit_text(window, "")[2])`). Consider logical
  (scale-independent) pixels for widgets, with relative as an option.
- [ ] **`draw_text!` size.** Default `size` to `style.font_size * window.scale`,
  as widgets do, instead of a required keyword.
- [ ] **Export list.** ~110 names. Generic ones (`Rect`, `Window`, `Button`,
  `Style`, `Font`, `ID`, `Vertex`, `pressed`, `inset`, `row!`) clash with
  GeometryBasics/Makie and others. Move the test-only names (`feed_*!`,
  `use_*!`, `screenshot`) to a `FrontPane.Testing` submodule or make them
  `public` instead of exported.
- [ ] **`draw_pipeline!(commands, ...)`.** It takes `commands.command_buffer`
  while `begin_pass!`, `draw_gui!`, `end_pass!` and `submit_commands!` take
  `commands`. Add a `Commands` method.
- [ ] **Naming.**
  - [ ] `done_drawing!` → `end_drawing!`, to pair like the others.
  - [ ] `feed_motion!` (absolute), `feed_mouse_moved!` (relative) and
    `mouse_moved` (relative): names do not say which is which.
  - [ ] `feed_drag!(window)` with no position means "drag ended": make it
    `feed_drag_end!`, like `EventTags.drag_end`.
  - [ ] `default_font()` is a function, `DEJAVU_SANS` a constant: pick one.
  - [ ] `get_clipboard` / `set_clipboard!` → `clipboard` / `clipboard!`?
  - [ ] `fit_text` (relative) vs `measure_text` (pixels).
- [ ] **`draw_image!` placement.** A matrix goes at `(x, y)`, unscaled; a
  `GPUTexture` into a `Rect`. Accept a `Rect` for both.
- [ ] **Shared mutable empties.** `event.paths` of non-drop events is the global
  `_NO_PATHS` (`src/events.jl`), and `target.drops` with nothing dropped is the
  global `_NO_DROPS` (`src/gui/widgets.jl`). A user `push!` corrupts every later
  one.
- [ ] **`Window` fields.** Public and internal fields share one mutable struct;
  `window.size = ...` or `window.cursor = ...` is allowed. Restrict
  `propertynames` / `setproperty!` to the documented fields.

## Smaller

- [ ] `ID` from any hashable values (`ID(:speed)`, `ID("files", i)`), next to
  the integer form.
- [ ] A relative timeout for `wait_events!` (`timeout = 0.05` or a
  `Dates.Period`) next to the absolute deadline.
- [ ] `pressed(window, key)` filters out what the interface took, while
  `event.pressed` does not: a name that says so?
- [ ] `label!` returns the window; other widgets return their value. Return
  `nothing`.
