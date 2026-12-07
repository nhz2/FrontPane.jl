# Release Notes

All notable changes to this package will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## Unreleased

### Added

- `enabled` keyword on every widget the user can change. A disabled widget is grayed out (with the new
  `Style` color `disabled` in place of `accent`), ignores the mouse and keyboard, and returns its value
  unchanged, but still blocks clicks to what is behind it. The text of a disabled `text_field!` or
  `text_area!` can still be selected and copied. `use_*!` on a disabled widget throws.
