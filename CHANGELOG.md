# Release Notes

All notable changes to this package will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## Unreleased

### Added

- `file_picker!`, a widget that asks the user for files: a file to open,
  several, a folder, or where to save. While it is called it shows a panel
  over the window, onto which files or text naming them can be dropped and
  into which a path can be typed, and at the same time the system's own file
  dialog, where there is one: on Windows, on macOS, and on Linux through the
  XDG desktop portal. Nothing waits for the dialog: frames go on being drawn,
  and not calling the widget closes it. It returns a `FilePickerResult`.
- `use_file_picker!`, to make an open file picker return paths or a cancel
  in a test, and `feed_file_dialog!`, to answer in the system dialog's place,
  which is also how a file is chosen on a headless window.
- `EventTags.file_dialog`: the answer of the system's file dialog, as an
  event, so that a loop waiting in `wait_events!` wakes for it.
