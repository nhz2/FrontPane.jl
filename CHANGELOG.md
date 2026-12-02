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

### Changed

- `draw_text!` no longer renders or draws a glyph that cannot be seen,
  because it is outside the window or the clip. The whole line is still
  laid out, and the size returned is the same.
