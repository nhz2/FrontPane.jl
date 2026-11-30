# API todo

From an API review, roughly in order of how much they matter before a release.

## Before a release

- [x] **Two rectangle types.** `PixelRect` for the drawing functions, `Rect`
  (fractions of the window) for widgets, `background!`, `block_mouse!`,
  `drop_target!` and scroll areas. Layout functions take either and give back
  the kind they were given; `pixel_rect` / `relative_rect` are strict.
- [ ] **Naming.**
  - [x] `done_drawing!` → `end_drawing!`, to pair like the others.
  - [x] `feed_motion!` → `feed_mouse_position!`, `feed_mouse_moved!` →
    `feed_locked_motion!`, `mouse_moved` → `locked_motion`, `event.motion` →
    `event.locked_motion`.
  - [x] `feed_drag!(window)` → `feed_drag_end!(window)`, like
    `EventTags.drag_end`.
  - [x] `default_font()` → the constant `JULIAMONO`, like `DEJAVU_SANS`.
  - [x] `fit_text` → `text_box(window, text; padding = 0) -> Rect`, and
    `measure_ink(font, text; size) -> PixelRect` / `ink_box(window, text) -> Rect`
    for the glyphs' own box.
- [x] **`draw_image!` placement.** A matrix goes at `(x, y)`, unscaled; a
  `GPUTexture` into a `PixelRect`. The texture form is now `draw_texture!`.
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
