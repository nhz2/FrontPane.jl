# `file_picker!`: files and folders, chosen by dropping them on the window,
# by typing a path, or in the system's file dialog, all at once.

# The parts of the picker's overlay (see `_POPUP`); only one is open at a time.
const _FILE_PICKER_FIELD = ID(1, 1, 0, _POPUP)      # the path being typed
const _FILE_PICKER_ACCEPT = ID(2, 1, 0, _POPUP)     # the button that takes it
const _FILE_PICKER_CANCEL = ID(3, 1, 0, _POPUP)
const _FILE_PICKER_COVER = ID(4, 1, 0, _POPUP)      # the drop target that keeps drops from what is under it

_in_file_picker(id::ID) = _in_popup(id) && id.b == 1

# An open file picker is the open popup, to have all of the mouse and the
# keyboard; what it keeps is in `Gui` (`file_picker` and the fields after
# it), as it stays open while something else, such as a locked mouse, closes
# the popup.
struct FilePickerPopup <: PopupState end

const _NO_FILTERS = Pair{String,Vector{String}}[]

# The color of what the picker says about a path it did not take.
const _FILE_PICKER_NOTICE = RGBA{Float32}(0.96, 0.70, 0.36, 1)

"""
    FilePickerResult

What [`file_picker!`](@ref) returns. In every frame, one of `chosen`,
`canceled` and `open` is `true`:

- `paths::Vector{String}`: what was chosen, as absolute paths: one path, or
  one or more of a picker for `multiple`. Empty unless `chosen`. The vector
  is yours to change.
- `chosen::Bool`: in this frame, the user chose `paths`: dropped them, typed
  one, or chose them in the system's file dialog.
- `canceled::Bool`: in this frame, the user closed the picker without
  choosing.
- `open::Bool`: neither yet: the picker is still open, and is to be called
  in the next frame too.
"""
struct FilePickerResult
    paths::Vector{String}
    chosen::Bool
    canceled::Bool
    open::Bool
end

"""
    file_picker!(window, id::ID, rect = Rect(0.1, 0.1, 0.8, 0.8); save = false, folders = false,
                 multiple = false, title = "", folder = "", name = "", filters = []) -> FilePickerResult

Ask the user for a file: one to open, or with `save = true`, where to save
one. It is open for as long as it is called, frame after frame, and shows two
things at once:

- Over the window, a panel filling `rect`, onto which files can be dropped
  from other programs, as can text that names them, with a field to type a
  path into. Everything else in the window is dimmed, and does not see the
  mouse or the keyboard meanwhile, as under a popup (see
  [`color_picker!`](@ref)).
- The system's own file dialog, in a window of its own, where the system has
  one: on Windows, on macOS, and on Linux wherever the XDG desktop portal
  offers one, which is most desktops. Where there is none, and on a headless
  window, the panel is all there is.

Whichever the user answers first counts, and takes the other away. Nothing
waits for the dialog: frames go on being drawn while it is open, and this
returns at once in each of them, with a [`FilePickerResult`](@ref): its
`chosen` is `true` in the frame the user chose, and its `paths` are then what
was chosen; its `canceled` is `true` in the frame the user gave up; in all
other frames its `open` is `true`. Stop calling it once it is not `open`:
the picker is then closed, and a call in a later frame opens it anew, with
the dialog.

```julia
if state.opening            # set by a button, say
    picked = file_picker!(window, ID(FILES, 1); title = "Open an image",
                          filters = ["Images" => ["*.png", "*.jpg"]])
    picked.chosen && load_image!(state, only(picked.paths))
    state.opening = picked.open
end
```

Not calling it in a frame closes it too, with the dialog, as does closing the
window. Only one file picker of a window can be open at a time: a call with
another `id` closes the one that was open, and two in one frame are an
`ArgumentError`.

- `save`: choose where to save a file, which need not exist, rather than a
  file to open, which must. The user is asked before an existing file is
  chosen, by the dialog or, for a typed or dropped path, by the panel, so
  that `chosen` means the file may be replaced. Not with `folders` or
  `multiple`.
- `folders`: choose folders, not files.
- `multiple`: more than one can be chosen: in the dialog, or by dropping
  several at once.
- `title`: what the panel and the dialog's window are headed with. By
  default it says what is asked for, such as "Open a file".
- `folder`: where the dialog starts, and what a typed path that is not
  absolute is taken from (by default, the current directory). `name`: the
  file name to start with, when saving.
- `filters`: the kinds of file the dialog offers to show, each a name and
  patterns: `["Images" => ["*.png", "*.jpg"], "All files" => ["*"]]`. They
  are a help for finding files in the dialog, not a check: a path that is
  typed or dropped is taken whatever its name, and so is what a dialog
  returns. Where the dialog takes file extensions rather than patterns (on
  macOS), only patterns of the form `*.png` count.

All of these are taken when the picker opens; changing them while it is open
changes nothing.

In the panel, Enter in the field or the button beside it takes the path
typed there, which may start with `~`, be quoted, or be a `file://` URL, as
may dropped text, which is one path per line. What does not fit what is
asked for (a path that does not exist, a folder where a file is wanted,
several where one is) is not taken: the panel says why, and stays open.
Escape or the Cancel button cancels, as does closing the dialog.

A loop that waits for events while the picker is open (see
[`wait_events!`](@ref)) is woken by the dialog's answer, which is an
`EventTags.file_dialog` event. To choose in a test, or on a headless window,
see [`use_file_picker!`](@ref) and [`feed_file_dialog!`](@ref);
[`feed_drop!`](@ref) drops on the picker, whose drop target has its `id`.
"""
function file_picker!(window::Window, id::ID, rect::Rect = Rect(0.1, 0.1, 0.8, 0.8); save::Bool = false,
                      folders::Bool = false, multiple::Bool = false, title::String = "", folder::String = "",
                      name::String = "", filters::Vector{Pair{String,Vector{String}}} = _NO_FILTERS)
    _check_drawing(window)
    save && (folders || multiple) && throw(ArgumentError(
        "a file picker with `save` chooses one file: it cannot also have `folders` or `multiple`"))
    gui = window.gui
    gui.file_picker != NO_ID && gui.file_picker != id && gui.file_picker_seen && throw(ArgumentError(
        "the file pickers $(gui.file_picker) and $id were both open in the same frame; a window has one at a time"))
    _claim_id!(gui, id)
    gui.used = true
    use = _take_use!(gui, id, :file_picker)

    opening = gui.file_picker != id
    if opening
        gui.file_picker == NO_ID || _end_file_picker!(window)   # another's
        # With no title, it is headed with what it asks for, as is the dialog.
        shown_title = !isempty(title) ? title : save ? "Save a file" :
                  folders ? (multiple ? "Choose folders" : "Choose a folder") :
                  multiple ? "Open files" : "Open a file"
        options = FileDialogOptions(save, folders, multiple, shown_title, folder, name, copy(filters))
        gui.file_picker = id
        gui.file_picker_text = save ? (isempty(folder) ? name : joinpath(folder, name)) :
                               isempty(folder) ? "" : joinpath(folder, "")
        gui.file_picker_message = gui.file_picker_replacing = ""
        _open_file_dialog!(window, id, options)
    end
    gui.file_picker_seen = true
    options = (gui.file_dialog::FileDialog).options
    # It has the mouse and the keyboard as a popup does. Something else may
    # have closed the popup, as locking the mouse does: it opens again.
    gui.popup == id || _open_popup!(gui, id, FilePickerPopup(); focused = false)
    gui.popup_seen = true
    # The keyboard starts in the field, and comes back to it from the picker
    # itself, where the focus is sent if it was elsewhere (see `_fold_keyboard!`).
    (opening || gui.focus == id) && !window.mouse_locked && _set_focus!(gui, _FILE_PICKER_FIELD)

    # Where everything goes, in pixels: a heading, the room to drop on, a
    # line for what it has to say, and a row with the field and the buttons.
    style = gui.style
    panel = pixel_rect(window, rect)
    font_size = _font_px(window)
    line = ceil(font_metrics(gui.font, font_size).line_height)
    padding = _px(window, style.padding)
    row = line + 2 * padding
    gap = _px(window, 8)
    accept_label = options.save ? "Save" : "Open"
    button = ceil(max(measure_text(gui.font, accept_label; size = font_size)[1],
                      measure_text(gui.font, "Cancel"; size = font_size)[1])) + 4 * padding
    inner = inset(panel, min(_px(window, 14), panel.width / 2, panel.height / 2))
    heading, rest = cut_top(inner, min(line, inner.height); gap)
    bottom, rest = cut_bottom(rest, min(row, rest.height); gap)
    message_line, zone = cut_bottom(rest, min(line, rest.height); gap)
    cancel_rect, bottom = cut_right(bottom, min(button, bottom.width / 3); gap)
    accept_rect, field = cut_right(bottom, min(button, bottom.width / 2); gap)
    field_inner = inset(field, min(padding, field.width / 2), 0)

    # Everything of this frame is taken in before anything is drawn, as a
    # picker that closes leaves nothing in the frame: what it would leave
    # would keep the mouse, and what is dropped, from what is under it for one
    # more frame (see "Popups" in `widgets.jl`). So its parts take their
    # input here, in the overlay they are drawn in, and are taken out again
    # if it closes.
    regions, focusable = length(gui.mouse_taking_regions), length(gui.focusable)
    drop_targets = length(gui.drop_targets)
    cursor = gui.cursor
    push_overlay!(window)
    result = FilePickerResult(String[], false, false, true)
    hovering = field_hovered = field_focused = false
    accept_hovered = accept_held = cancel_hovered = cancel_held = false
    try
        # Nothing under it takes the mouse, or what is dragged from other
        # programs; the panel takes that.
        _add_region!(gui, NO_ID, PixelRect(0, 0, window.size[1], window.size[2]))
        _add_region!(gui, id, panel)
        drop_target!(window, _FILE_PICKER_COVER, Rect(0, 0, 1, 1))
        target = drop_target!(window, id, rect; text = true, paths = true)
        hovering = target.hovering

        field_hovered, field_held, _ = _interact!(window, _FILE_PICKER_FIELD, field; focus_on_click = true)
        before = gui.file_picker_text
        typed, field_focused = _line_input!(window, _FILE_PICKER_FIELD, field_inner, before, field_hovered,
                                            field_held; editable = true)
        if typed != before
            gui.file_picker_text = typed
            gui.file_picker_message = gui.file_picker_replacing = ""
        elseif opening && options.save && !isempty(options.name) && gui.caret_owner == _FILE_PICKER_FIELD
            # Typing replaces the name, and leaves the folder.
            gui.caret = length(typed)
            gui.anchor = max(0, gui.caret - length(options.name))
        end
        accept_hovered, accept_held, accept = _interact!(window, _FILE_PICKER_ACCEPT, accept_rect)
        cancel_hovered, cancel_held, cancel = _interact!(window, _FILE_PICKER_CANCEL, cancel_rect)
        (accept_hovered || cancel_hovered) && (gui.cursor = Cursors.hand)

        # The keyboard is the picker's once it has been open for a frame; the
        # keys of the frame it opens in were typed before there was one.
        # Enter and Escape in the field leave it, as they do any line of
        # text, which is how they are known here.
        if !opening && gui.popup_open_at_start
            left_field = gui.focus_left_from == _FILE_PICKER_FIELD
            accept |= left_field && gui.focus_left_by !== Buttons.key_escape
            accept |= _file_picker_button_keyed(window, _FILE_PICKER_ACCEPT)
            cancel |= left_field && gui.focus_left_by === Buttons.key_escape
            cancel |= _key_presses_in_run(window, Buttons.key_escape) > 0
            cancel |= _file_picker_button_keyed(window, _FILE_PICKER_CANCEL)
        end

        # What the user did, in the order that makes most of it: what a test
        # asked for, what was dropped, the path typed, the dialog's answer,
        # and giving up.
        if use !== nothing
            result = use.flag ? FilePickerResult(copy(use.paths), true, false, false) :
                                FilePickerResult(String[], false, true, false)
        end
        for drop in target.drops
            result.open || break
            candidates = drop.tag === EventTags.drop_paths ? copy(drop.paths) :
                         _paths_in_text(drop.text, options.folder)
            result = _file_picker_take!(gui, options, candidates)
        end
        if result.open && accept
            result = _file_picker_take!(gui, options, _paths_in_text(gui.file_picker_text, options.folder))
        end
        if result.open && !opening
            # An answer that is here as the picker opens is to a dialog of before.
            for event in window.frame_events
                if event.tag === EventTags.file_dialog && event.target == id
                    result = isempty(event.paths) ? FilePickerResult(String[], false, true, false) :
                                                    FilePickerResult(copy(event.paths), true, false, false)
                    break
                end
            end
        end
        result.open && cancel && (result = FilePickerResult(String[], false, true, false))

        if result.open
            field_focused = gui.focus == _FILE_PICKER_FIELD
            _draw_file_picker!(window, options, panel, heading, zone, message_line, hovering)
            _draw_box!(window, field, style.field; focused = field_focused,
                       outline = field_hovered ? style.hover : style.border)
            _draw_line!(window, field_inner, gui.file_picker_text, field_focused; editable = true)
            _draw_box!(window, accept_rect, accept_held ? style.accent : accept_hovered ? style.hover : style.widget;
                       focused = gui.focus == _FILE_PICKER_ACCEPT)
            _draw_label!(window, accept_label, accept_rect, style.text; align = :center)
            _draw_box!(window, cancel_rect, cancel_held ? style.accent : cancel_hovered ? style.hover : style.widget;
                       focused = gui.focus == _FILE_PICKER_CANCEL)
            _draw_label!(window, "Cancel", cancel_rect, style.text; align = :center)
        end
    finally
        pop_overlay!(window)
    end
    if !result.open
        resize!(gui.mouse_taking_regions, regions)
        resize!(gui.mouse_taking_region_layers, regions)
        resize!(gui.focusable, focusable)
        resize!(gui.drop_targets, drop_targets)
        resize!(gui.drop_layers, drop_targets)
        # Another picker may open in this frame, with the same parts.
        delete!(gui.drawn, _FILE_PICKER_FIELD)
        delete!(gui.drawn, _FILE_PICKER_ACCEPT)
        delete!(gui.drawn, _FILE_PICKER_CANCEL)
        gui.cursor = cursor
        _end_file_picker!(window)
    end
    return result
end

"""
    use_file_picker!(window, id::ID, paths::Vector{String})
    use_file_picker!(window, id::ID, path::String)
    use_file_picker!(window, id::ID, nothing)

Use the open file picker `id` as a user would: in the next frame,
[`file_picker!`](@ref) returns `paths`, or the one `path`, as chosen, or with
`nothing`, returns that it was canceled; either closes it. The paths are
returned as they are given, whatever the picker asks for: it is the test's to
give what a user could have chosen. See [`use_button!`](@ref) for what the
`use_*!` functions have in common: as for them, the picker must have been
open in the last frame drawn.

```julia
use_button!(window, OPEN)                   # the application opens its file picker
step!(app)
use_file_picker!(window, FILES, joinpath(dir, "scene.json"))
step!(app)
@test app.state.scene !== nothing
```

To go through the system's file dialog, as far as a test can, see
[`feed_file_dialog!`](@ref).
"""
use_file_picker!(window::Window, id::ID, paths::Vector{String}) =
    _use!(window, id, Use(:file_picker; flag = true, paths = copy(paths)))
use_file_picker!(window::Window, id::ID, path::String) = use_file_picker!(window, id, String[path])
use_file_picker!(window::Window, id::ID, ::Nothing) = _use!(window, id, Use(:file_picker))

# Whether a key that clicks a button was typed on the picker's button `id`:
# Enter, on the keypad too, as that is what takes the path in the field, or
# Space.
_file_picker_button_keyed(window::Window, id::ID) =
    _key_presses_for(window, id, Buttons.key_enter) + _key_presses_for(window, id, Buttons.key_kp_enter) +
    _key_presses_for(window, id, Buttons.key_space) > 0

# Close the open file picker: it is no longer the window's, has no popup, and
# its dialog is closed. Whoever calls it in a frame it was drawn in takes its
# parts out of the frame.
function _end_file_picker!(window::Window)
    gui = window.gui
    id = gui.file_picker
    gui.file_picker = NO_ID
    gui.file_picker_text = gui.file_picker_message = gui.file_picker_replacing = ""
    gui.popup == id && _close_popup!(gui, id; restore = false)
    _in_file_picker(gui.focus) && _set_focus!(gui, NO_ID)
    _in_file_picker(gui.active) && (gui.active = NO_ID)
    _close_file_dialog!(window)
    return
end

# Put `text` in the picker's field, with the caret after it, ready to be
# typed on.
function _set_file_picker_text!(gui::Gui, text::String)
    gui.file_picker_text = text
    _set_focus!(gui, _FILE_PICKER_FIELD)
    gui.seen_focus = true
    gui.caret_owner = _FILE_PICKER_FIELD
    gui.caret = gui.anchor = length(text)
    gui.composing = ""
    return
end

# The path that `text` names, as it is typed or dropped: with spaces around
# it or quotes, starting with `~` for the home folder, or a `file://` URL. A
# path that is not absolute is taken from `folder`, or from the current
# directory if that is empty. "" if it names none.
function _path_in_text(text::AbstractString, folder::String)
    text = strip(text)
    if length(text) >= 2 && first(text) == last(text) && first(text) in ('"', '\'')
        text = strip(chop(text; head = 1, tail = 1))
    end
    (isempty(text) || '\0' in text) && return ""
    if startswith(lowercase(first(text, 7)), "file://")
        path = _path_from_file_uri(text)
        return path === nothing ? "" : path
    end
    path = String(text)
    if path == "~" || startswith(path, "~/") || (Sys.iswindows() && startswith(path, "~\\"))
        path = homedir() * chop(path; head = 1, tail = 0)
    end
    return abspath(isempty(folder) ? path : joinpath(folder, path))
end

# The paths that `text` names, one on each line.
function _paths_in_text(text::String, folder::String)
    paths = String[]
    for line in eachsplit(text, ('\n', '\r'))
        path = _path_in_text(line, folder)
        isempty(path) || push!(paths, path)
    end
    return paths
end

# Whether `path` is a folder, a file, or there at all. What cannot be told,
# as for a path too long to be one, is not there.
_is_folder(path::String) = try isdir(path) catch; false end
_is_file(path::String) = try isfile(path) catch; false end
_exists(path::String) = try ispath(path) catch; false end

# `path` as a folder is named: without a separator at its end, unless it is
# a root.
_folder_path(path::String) = dirname(joinpath(path, "x"))

# Take `candidates`, the paths that were typed or dropped, if they are what
# the picker asks for: then they are chosen. If not, the picker says why and
# stays open.
function _file_picker_take!(gui::Gui, options::FileDialogOptions, candidates::Vector{String})
    replacing = gui.file_picker_replacing
    gui.file_picker_replacing = ""
    message = ""
    if isempty(candidates)
        message = options.save ? "Type where to save the file, or drop a folder here." :
                  options.folders ? "Type the path of a folder, or drop one here." :
                  "Type the path of a file, or drop one here."
    elseif options.save
        path = candidates[1]
        if length(candidates) > 1
            message = "One file is saved: $(length(candidates)) were given."
        elseif _is_folder(path)
            # A folder to save in: the name is still to come.
            _set_file_picker_text!(gui, joinpath(path, options.name))
            message = isempty(options.name) ? "That is a folder: add a file name." :
                      "Save in this folder as $(options.name)?"
        elseif !_is_folder(dirname(path))
            message = "There is no folder $(dirname(path))."
        elseif _exists(path) && path != replacing
            # Asked once; taking the same path again is the answer.
            _set_file_picker_text!(gui, path)
            gui.file_picker_replacing = path
            message = "$(basename(path)) exists already. Save again to replace it."
        end
    else
        what = options.folders ? "folder" : "file"
        for path in candidates
            if options.folders ? _is_folder(path) : _is_file(path)
                continue
            elseif _exists(path)
                message = options.folders ? "$path is not a folder." : "$path is a folder, not a file."
            else
                message = "There is no $what $path."
            end
            break
        end
        if isempty(message) && length(candidates) > 1 && !options.multiple
            message = "One $what is asked for: $(length(candidates)) were given."
        end
        options.folders && isempty(message) && (candidates = String[_folder_path(path) for path in candidates])
    end
    isempty(message) && return FilePickerResult(candidates, true, false, false)
    gui.file_picker_message = message
    # The field has the keyboard again, to put right what is in it.
    gui.focus == _FILE_PICKER_FIELD || _set_file_picker_text!(gui, gui.file_picker_text)
    return FilePickerResult(String[], false, false, true)
end

# Draw the picker's panel, without its field and buttons: everything else
# dimmed, the heading, the room to drop on, with what to do there, and what
# the picker has to say about a path it did not take.
function _draw_file_picker!(window::Window, options::FileDialogOptions, panel::PixelRect, heading::PixelRect,
                            zone::PixelRect, message_line::PixelRect, hovering::Bool)
    gui = window.gui
    style = gui.style
    edge = max(1.0, _px(window, 1))
    draw_rect!(window, PixelRect(0, 0, window.size[1], window.size[2]), RGBA{Float32}(0, 0, 0, 0.5))
    draw_rect!(window, panel, style.border)
    draw_rect!(window, inset(panel, edge), RGBA{Float32}(style.panel.r, style.panel.g, style.panel.b, 1))
    _draw_label!(window, options.title, heading, style.text)

    # The room to drop on, outlined in the accent color while something that
    # can be dropped is over the picker.
    draw_rect!(window, zone, hovering ? style.accent : style.border)
    draw_rect!(window, inset(zone, hovering ? max(2.0, _px(window, 2)) : edge), hovering ? style.widget : style.field)
    what = options.save ? "Drop a folder here to save in it" :
           options.folders ? (options.multiple ? "Drop folders here" : "Drop a folder here") :
           options.multiple ? "Drop files here" : "Drop a file here"
    how = options.save ? "or type where to save below" : "or type a path below"
    kinds = options.folders ? "" : join((kind.first for kind in options.filters if !isempty(kind.first)), ", ")
    line = message_line.height
    count = isempty(kinds) ? 2 : 3
    top = zone.y + max(0.0, (zone.height - count * line) / 2)
    text = inset(zone, _px(window, style.padding), 0)
    push_clip!(window, zone)
    _draw_label!(window, what, PixelRect(text.x, top, text.width, line), style.text; align = :center)
    _draw_label!(window, how, PixelRect(text.x, top + line, text.width, line), style.dim_text; align = :center)
    isempty(kinds) ||
        _draw_label!(window, kinds, PixelRect(text.x, top + 2 * line, text.width, line), style.dim_text; align = :center)
    pop_clip!(window)
    _draw_label!(window, gui.file_picker_message, message_line, _FILE_PICKER_NOTICE)
    return
end
