# Release Notes

All notable changes to this package will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## Unreleased

### Added

- `text_area!`, a widget for editing text of many lines, and
  `selectable_text!`, the same for text that is only read, selected and
  copied. Both wrap the text to their width, or with `wrap = false` scroll
  it sideways; scroll it with the wheel, the keyboard and bars of their
  own; and can show line numbers. The editor has
  undo and redo, keeps the indentation of a line on Enter, and can indent and
  unindent with Tab. They lay out and draw only the rows in view, so a text
  of a hundred megabytes, or a single line of that length, costs a frame no
  more than a page does.
- `Style` has a `line_spacing`, for how high the rows of these two are, as
  a multiple of the font's line height: 1.2 unless it is assigned.
- `TextArea`, the text of such a widget with its caret, scrolling and undo
  history, which the application makes and keeps; `set_text!` and
  `append_text!`, to change it from the program; and `use_text_area!`.
- Text to draw or measure (`draw_text!`, `measure_text`, `measure_ink`) can
  be a `StringView` from StringViews.jl as well as a `String`, so that a
  line of a longer text is drawn without copying it. StringViews is a new
  dependency.
- `open_file_dialog!`, which asks the user for files: a file to open,
  several, a folder, or where to save. While it is called it shows a panel
  over the window, onto which files or text naming them can be dropped and
  into which a path can be typed, and at the same time the system's own file
  dialog, where there is one: on Windows, on macOS, and on Linux through the
  XDG desktop portal. Nothing waits for the dialog: frames go on being drawn,
  and not calling it closes it. It returns a `FileDialogResult`. It is for
  asking from a shortcut, a menu or the program.
- `file_picker!`, a button that opens that file dialog when clicked and keeps
  it open until it is answered, and, unless it is for saving, takes files
  dropped on the button itself. It returns a `WidgetResult` of the paths.
- `use_file_picker!` and `use_file_dialog!`, to make a file picker or an open
  file dialog return paths or a cancel in a test, and `feed_file_dialog!`, to
  answer in the system dialog's place, which is also how a file is chosen on
  a headless window.
- `EventTags.file_dialog`: the answer of the system's file dialog, as an
  event, so that a loop waiting in `wait_events!` wakes for it.
- `FrontPane.VALIDATION`, a scoped value for the default of `open_window`'s
  `validation` keyword, as `FrontPane.HEADLESS` and `FrontPane.SOFTWARE` are
  for theirs.

### Changed

- FrontPane precompiles with `precompile` statements in place of a
  PrecompileTools workload, which drew frames in a headless window, and
  PrecompileTools is no longer a dependency. The statements also compile the
  widgets whose arguments are of fixed types, the file dialog among them, so
  an application does not compile those itself: the first file dialog no
  longer pauses an application for about a second, and Gallery precompiles
  in 1.5 s instead of 2.6 s. FrontPane itself precompiles faster too.
- `FrontPane.HEADLESS` and `FrontPane.SOFTWARE` are `ScopedValue{Bool}`s that
  are `false` where they are not set. They were
  `ScopedValue{Union{Nothing,Bool}}`s that were `nothing` there, which meant
  the same.
- `validation = true` works with nothing installed. The Vulkan validation
  layer (`VK_LAYER_KHRONOS_validation`, version 1.4.363) comes with
  FrontPane, and a window is run under it whether it is drawn by the
  software renderer or a GPU, headless or on screen. It was the layer
  installed on the system, found through the system's Vulkan loader, and a
  software window was only validated where that loader was of version
  1.3.234 or newer.
- On macOS, the GPU is driven by KosmicKrisp, Mesa's Vulkan driver for Apple
  GPUs, version 26.3.1, which comes with FrontPane in place of MoltenVK. It
  is built for Apple silicon only and needs macOS 26 or later: on an Intel
  Mac or an older macOS, a window is drawn by the software renderer, with a
  warning, unless the Vulkan SDK is installed. A window that the GPU draws
  without the Vulkan SDK can now be validated too.
- The caret of a text field, a selectable label and a text area no longer
  goes between a letter and the combining marks that are drawn on it. The
  arrow keys, Delete and the mouse take the letter and its marks whole, so
  selecting a letter with the mouse selects its marks too, and a word that
  is double clicked includes them. Backspace still removes one character,
  so the last mark of a letter before the letter.
- A combining mark with nothing before it, as at the start of a text, is
  drawn on a dotted circle and takes room, where it was drawn at the pen,
  over the letter after it.
- A combining mark that has a width of its own, as in JuliaMono, and that
  does not attach to the character before it, a quotation mark for one, is
  drawn on that character, where it was drawn on the one after it.
- Laying out text takes a half to a third of the time it took, so measuring
  it, drawing it and wrapping it do. What is laid out is the same.
- `draw_text!` no longer renders or draws a glyph that cannot be seen,
  because it is outside the window or the clip. The whole line is still
  laid out, and the size returned is the same.

### Fixed

- On X11 with an input method (IBus, for one), when several key events were
  read at once, as after a frame that took long: a held key reported one
  press too many, and a key going down was reported before another key
  coming up that happened first. Presses and releases are now both reported
  as they arrive, each once. The text a key produces still comes when the
  input method has seen the key, which can be after the key came up.
- `dragged` counted a press on the interface as the start of a drag of the
  scene when the mouse left the interface in the same frame, and gave the
  whole way from the press. Whether a press is on the interface is now
  decided where it was pressed.
