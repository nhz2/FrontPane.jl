# Asking for files and folders, which are chosen by dropping them on the
# window, by typing a path, or in the system's file dialog, all at once:
# `open_file_dialog!`, which is open while it is called, and `file_picker!`,
# a button that opens it.

# The parts of the panel's overlay (see `_POPUP`); only one is open at a time.
const _FILE_PICKER_FIELD = ID(1, 1, 0, _POPUP)      # the path being typed
const _FILE_PICKER_ACCEPT = ID(2, 1, 0, _POPUP)     # the button that takes it
const _FILE_PICKER_CANCEL = ID(3, 1, 0, _POPUP)
const _FILE_PICKER_COVER = ID(4, 1, 0, _POPUP)      # the drop target that keeps drops from what is under it
const _FILE_PICKER_PANEL = ID(5, 1, 0, _POPUP)      # the panel of a `file_picker!`, which is not its button

_in_file_picker(id::ID) = _in_popup(id) && id.b == 1

# An open panel is the open popup, to have all of the mouse and the keyboard;
# what it keeps is in `Gui` (`file_picker` and the fields after it), as it
# stays open while something else, such as a locked mouse, closes the popup.
struct FilePickerPopup <: PopupState end

const _NO_FILTERS = Pair{String,Vector{String}}[]

# Where the panel goes, unless `open_file_dialog!` is given a place.
const _FILE_DIALOG_PANEL = Rect(0.1, 0.1, 0.8, 0.8)

# The color of what the panel says about a path it did not take.
const _FILE_PICKER_NOTICE = RGBA{N0f8}(0.96, 0.70, 0.36, 1)

"""
    FileDialogResult

What [`open_file_dialog!`](@ref) returns. In every frame, one of `chosen`,
`canceled` and `open` is `true`:

- `paths::Vector{String}`: what was chosen, as absolute paths: one path, or
  one or more for `multiple`. Empty unless `chosen`. The vector is yours to
  change.
- `chosen::Bool`: in this frame, the user chose `paths`: dropped them, typed
  one, or chose them in the system's file dialog.
- `canceled::Bool`: in this frame, the user closed the dialog without
  choosing.
- `open::Bool`: neither yet: the dialog is still open, and is to be called
  in the next frame too.
"""
struct FileDialogResult
    paths::Vector{String}
    chosen::Bool
    canceled::Bool
    open::Bool
end

# What is asked for, with the title that goes with it if none is given. The
# filters are not copied, as this is made in every frame; they are when the
# dialog opens.
function _file_dialog_options(save::Bool, folders::Bool, multiple::Bool, title::String, folder::String,
                              name::String, filters::Vector{Pair{String,Vector{String}}})
    save && (folders || multiple) && throw(ArgumentError(
        "a file dialog with `save` chooses one file: it cannot also have `folders` or `multiple`"))
    isempty(title) && (title = save ? "Save a file" :
                               folders ? (multiple ? "Choose folders" : "Choose a folder") :
                               multiple ? "Open files" : "Open a file")
    return FileDialogOptions(save, folders, multiple, title, folder, name, filters)
end

"""
    open_file_dialog!(window, id::ID, rect = Rect(0.1, 0.1, 0.8, 0.8); save = false, folders = false,
                      multiple = false, title = "", folder = "", name = "", filters = []) -> FileDialogResult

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

This is for asking from a command with no button of its own, such as a
shortcut, a menu or the program itself. With a button to click, use
[`file_picker!`](@ref), which opens this and keeps it open.

Whichever the user answers first counts, and takes the other away. Nothing
waits for the dialog: frames go on being drawn while it is open, and this
returns at once in each of them, with a [`FileDialogResult`](@ref): its
`chosen` is `true` in the frame the user chose, and its `paths` are then what
was chosen; its `canceled` is `true` in the frame the user gave up; in all
other frames its `open` is `true`. Stop calling it once it is not `open`:
it is then closed, and a call in a later frame opens it anew, with the
system's dialog.

```julia
shortcut_pressed(window, Buttons.key_o; command = true) && (state.opening = true)   # Ctrl+O
if state.opening
    picked = open_file_dialog!(window, ID(FILES, 1); title = "Open an image",
                               filters = ["Images" => ["*.png", "*.jpg"]])
    picked.chosen && load_image!(state, only(picked.paths))
    state.opening = picked.open
end
```

Not calling it in a frame closes it too, with the system's dialog, as does
closing the window. Only one file dialog of a window can be open at a time,
a `file_picker!`'s included: a call with another `id` closes the one that was
open, and two in one frame are an `ArgumentError`.

- `save`: choose where to save a file, which need not exist, rather than a
  file to open, which must. The user is asked before an existing file is
  chosen, by the system's dialog or, for a typed or dropped path, by the
  panel, so that `chosen` means the file may be replaced. Not with `folders`
  or `multiple`.
- `folders`: choose folders, not files.
- `multiple`: more than one can be chosen: in the system's dialog, or by
  dropping several at once.
- `title`: what the panel and the system's dialog are headed with. By
  default it says what is asked for, such as "Open a file".
- `folder`: where the system's dialog starts, and what a typed path that is
  not absolute is taken from. By default the system chooses where its dialog
  starts, which is usually where the last one was left, and typed paths are
  taken from the current directory. `name`: the file name to start with,
  when saving.
- `filters`: the kinds of file the system's dialog offers to show, each a
  name and patterns: `["Images" => ["*.png", "*.jpg"], "All files" => ["*"]]`.
  They are a help for finding files in the dialog, not a check: a path that
  is typed or dropped is taken whatever its name, and so is what a dialog
  returns. Where the dialog takes file extensions rather than patterns (on
  macOS), only patterns of the form `*.png` count.

All of these are taken when it opens; changing them while it is open
changes nothing.

In the panel, Enter in the field or the button beside it takes the path
typed there, which may start with `~`, be quoted, or be a `file://` URL, as
may dropped text, which is one path per line. What does not fit what is
asked for (a path that does not exist, a folder where a file is wanted,
several where one is) is not taken: the panel says why, and stays open.
Escape or the Cancel button cancels, as does closing the system's dialog.

A loop that waits for events while it is open (see [`wait_events!`](@ref))
is woken by the system dialog's answer, which is an `EventTags.file_dialog`
event. To choose in a test, or on a headless window, see
[`use_file_dialog!`](@ref) and [`feed_file_dialog!`](@ref);
[`feed_drop!`](@ref) drops on the panel, whose drop target has its `id`.
"""
function open_file_dialog!(window::Window, id::ID, rect::Rect = _FILE_DIALOG_PANEL; save::Bool = false,
                           folders::Bool = false, multiple::Bool = false, title::String = "", folder::String = "",
                           name::String = "", filters::Vector{Pair{String,Vector{String}}} = _NO_FILTERS)
    _check_drawing(window)
    options = _file_dialog_options(save, folders, multiple, title, folder, name, filters)
    gui = window.gui
    _claim_id!(gui, id)
    return _file_dialog!(window, id, id, rect, options, _take_use!(gui, id, :file_dialog))
end

# The file dialog `id`, open in this frame, with its panel at `rect`: that of
# `open_file_dialog!`, or of the `file_picker!` `id`, which has claimed `id`
# for its button, and whose panel takes the mouse as `panel_id`. `use` is what
# a `use_*!` function asked of it, taken out already.
function _file_dialog!(window::Window, id::ID, panel_id::ID, rect::Rect, options::FileDialogOptions,
                       use::Union{Nothing,Use})
    gui = window.gui
    gui.file_picker != NO_ID && gui.file_picker != id && gui.file_picker_seen && throw(ArgumentError(
        "the file dialogs $(gui.file_picker) and $id were both open in the same frame; a window has one at a time"))
    gui.used = true

    opening = gui.file_picker != id
    if opening
        gui.file_picker == NO_ID || _end_file_picker!(window)   # another's
        options = FileDialogOptions(options.save, options.folders, options.multiple, options.title,
                                    options.folder, options.name, copy(options.filters))
        gui.file_picker = id
        gui.file_picker_text = options.save ? (isempty(options.folder) ? options.name :
                                                                         joinpath(options.folder, options.name)) :
                               isempty(options.folder) ? "" : joinpath(options.folder, "")
        gui.file_picker_message = gui.file_picker_replacing = ""
        _open_system_dialog!(window, id, options)
    end
    gui.file_picker_seen = true
    options = (gui.file_dialog::FileDialog).options
    # It has the mouse and the keyboard as a popup does. Something else may
    # have closed the popup, as locking the mouse does: it opens again. Opened
    # from the keyboard, from a `file_picker!`'s button that has the focus, it
    # gives the focus back to the button when it closes.
    gui.popup == id || _open_popup!(gui, id, FilePickerPopup(); focused = opening && gui.focus == id)
    gui.popup_seen = true
    # The keyboard starts in the field, and comes back to it from the panel
    # itself, where the focus is sent if it was elsewhere (see `_fold_keyboard!`).
    (opening || gui.focus == id) && !window.mouse_locked && _set_focus!(gui, _FILE_PICKER_FIELD)

    # Where everything goes, in pixels: a heading, the room to drop on, a
    # line for what it has to say, and a row with the field and the buttons.
    style = gui.style
    panel = pixel_rect(window, rect)
    font_size = font_px(window)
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
    # panel that closes leaves nothing in the frame: what it would leave
    # would keep the mouse, and what is dropped, from what is under it for one
    # more frame (see "Popups" in `widgets.jl`). So its parts take their
    # input here, in the overlay they are drawn in, and are taken out again
    # if it closes.
    regions, focusable = length(gui.mouse_taking_regions), length(gui.focusable)
    drop_targets = length(gui.drop_targets)
    cursor = gui.cursor
    push_overlay!(window)
    result = FileDialogResult(String[], false, false, true)
    hovering = field_hovered = field_focused = false
    accept_hovered = accept_held = cancel_hovered = cancel_held = false
    try
        # Nothing under it takes the mouse, or what is dragged from other
        # programs; the panel takes that.
        _add_region!(gui, NO_ID, PixelRect(0, 0, window.size[1], window.size[2]))
        _add_region!(gui, panel_id, panel)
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

        # The keyboard is the panel's once it has been open for a frame; the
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
        # asked for, what was dropped, the path typed, the system dialog's
        # answer, and giving up.
        if use !== nothing
            result = use.flag ? FileDialogResult(copy(use.paths), true, false, false) :
                                FileDialogResult(String[], false, true, false)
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
            # An answer that is here as it opens is to a dialog of before.
            for event in window.frame_events
                if event.tag === EventTags.file_dialog && event.target == id
                    result = isempty(event.paths) ? FileDialogResult(String[], false, true, false) :
                                                    FileDialogResult(copy(event.paths), true, false, false)
                    break
                end
            end
        end
        result.open && cancel && (result = FileDialogResult(String[], false, true, false))

        if result.open
            field_focused = gui.focus == _FILE_PICKER_FIELD
            _draw_file_picker!(window, options, panel, heading, zone, message_line, hovering)
            _draw_box!(window, field, style.field; focused = field_focused,
                       hovered = field_hovered)
            _draw_line!(window, field_inner, gui.file_picker_text, field_focused; editable = true)
            _draw_box!(window, accept_rect, accept_held ? style.accent : accept_hovered ? style.hover : style.widget;
                       focused = gui.focus == _FILE_PICKER_ACCEPT, hovered = accept_held || accept_hovered,
                       radius = _button_radius(window))
            _draw_label!(window, accept_label, accept_rect, style.text; align = :center)
            _draw_box!(window, cancel_rect, cancel_held ? style.accent : cancel_hovered ? style.hover : style.widget;
                       focused = gui.focus == _FILE_PICKER_CANCEL, hovered = cancel_held || cancel_hovered,
                       radius = _button_radius(window))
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
        # Another may open in this frame, with the same parts.
        delete!(gui.drawn, _FILE_PICKER_FIELD)
        delete!(gui.drawn, _FILE_PICKER_ACCEPT)
        delete!(gui.drawn, _FILE_PICKER_CANCEL)
        gui.cursor = cursor
        _end_file_picker!(window; restore = true)
    end
    return result
end

"""
    use_file_dialog!(window, id::ID, paths::Vector{String})
    use_file_dialog!(window, id::ID, path::String)
    use_file_dialog!(window, id::ID, nothing)

Use the open file dialog `id` (see [`open_file_dialog!`](@ref)) as a user
would: in the next frame, `open_file_dialog!` returns `paths`, or the one
`path`, as chosen, or with `nothing`, returns that it was canceled; either
closes it. The paths are returned as they are given, whatever the dialog
asks for: it is the test's to give what a user could have chosen. See
[`use_button!`](@ref) for what the `use_*!` functions have in common: as for
them, the dialog must have been open in the last frame drawn.

```julia
feed_key!(window, Buttons.key_o; holding = Buttons.key_left_control)    # Ctrl+O opens it
step!(app)
use_file_dialog!(window, FILES, joinpath(dir, "scene.json"))
step!(app)
@test app.state.scene !== nothing
```

For the file dialog of a [`file_picker!`](@ref), use
[`use_file_picker!`](@ref). To go through the system's file dialog, as far as
a test can, see [`feed_file_dialog!`](@ref).
"""
use_file_dialog!(window::Window, id::ID, paths::Vector{String}) =
    _use!(window, id, Use(:file_dialog; flag = true, paths = copy(paths)))
use_file_dialog!(window::Window, id::ID, path::String) = use_file_dialog!(window, id, String[path])
use_file_dialog!(window::Window, id::ID, ::Nothing) = _use!(window, id, Use(:file_dialog))

"""
    file_picker!(window, id::ID, rect, label, paths::Vector{String}; save = false, folders = false,
                 multiple = false, title = "", folder = "", name = "", filters = [],
                 enabled = true) -> WidgetResult

A button filling `rect`, with `label` on it, that asks the user for files.
Clicking it, or pressing Enter or Space while it has keyboard focus, opens a
file dialog: a panel over the window, and the system's own file dialog
beside it, as [`open_file_dialog!`](@ref) has them, with the keywords as
there. It stays open, frame after frame, until the user chooses or cancels.
Unless it is for saving, files and folders can also be dropped on the button
itself, from other programs: if they are what is asked for, they are chosen
at once; if not, the dialog opens, and its panel says why. Where to save is
chosen in the dialog, whose panel takes a dropped folder to save in.

Returns a [`WidgetResult`](@ref) whose value is `paths`, or in the frame the
user chose, what was chosen: absolute paths, one unless `multiple`, in a
vector of their own. Its `edit_done` is `true` in that frame, even if the
same paths were chosen again, as choosing a file is often a command. It is
`in_edit` while the dialog is open. Canceling leaves `paths` as they are.

```julia
label = isempty(state.image) ? "Choose an image…" : basename(only(state.image))
state.image = file_picker!(window, ID(FILES, 1), rect, label, state.image;
                           filters = ["Images" => ["*.png", "*.jpg"]])[]
```

For a command, such as Open, whose paths are not kept, give no paths, and do
what the command does in the frame something was chosen:

```julia
opened = file_picker!(window, ID(FILES, 2), rect, "Open…", String[])
opened.edit_done && load_scene!(state, only(opened[]))
```

Like a popup, the dialog is open only while the button is drawn: not drawing
it closes the dialog. Only one file dialog of a window is open at a time.
To choose in a test, use [`use_file_picker!`](@ref); [`feed_drop!`](@ref)
drops on the button, or on the panel while it is open, both by its `id`.
With `enabled = false` it is grayed out, does not open, and takes no drops
(see [`button!`](@ref)).
"""
function file_picker!(window::Window, id::ID, rect::Rect, label::String, paths::Vector{String};
                      save::Bool = false, folders::Bool = false, multiple::Bool = false, title::String = "",
                      folder::String = "", name::String = "",
                      filters::Vector{Pair{String,Vector{String}}} = _NO_FILTERS, enabled::Bool = true)
    _check_drawing(window)
    options = _file_dialog_options(save, folders, multiple, title, folder, name, filters)
    gui = window.gui
    style = gui.style
    button = pixel_rect(window, rect)
    if !enabled
        # A button that takes no drops, but keeps them from what it covers. Its
        # dialog is not drawn, so it closes at the end of the frame.
        _disabled!(window, id, button)
        save || drop_target!(window, id, rect)
        _draw_box!(window, button, style.widget; radius = _button_radius(window))
        _draw_label!(window, label, button, style.dim_text; align = :center)
        edit_done = _edit_done!(gui, id; value_changed = false, in_edit = false)
        return WidgetResult(paths, edit_done, false)
    end
    use = _take_use!(gui, id, :file_picker)
    was_open = gui.file_picker == id
    hovered, held, clicked = _interact!(window, id, button)
    focused = gui.focus == id
    clicked |= _key_presses_for(window, id, Buttons.key_enter) + _key_presses_for(window, id, Buttons.key_space) > 0

    chosen = nothing            # what was chosen in this frame, if anything
    opening = drop_hovering = false
    if !was_open
        # Files dropped on the button are chosen if they are what is asked
        # for. If not, the dialog opens with them, to say why. A button for
        # saving takes none: a file dropped on it would be one to replace.
        target = save ? (hovering = false, drops = _NO_DROPS) : drop_target!(window, id, rect; paths = true)
        drop_hovering = target.hovering
        refused = false
        for drop in target.drops
            checked = _file_picker_check(options, copy(drop.paths), "")
            if isempty(checked.message)
                chosen = checked.paths
                break
            end
            refused = true
        end
        # A test's choice is made as a user's would be; canceling a dialog
        # that is not open does nothing.
        use !== nothing && use.flag && chosen === nothing && (chosen = copy(use.paths))
        use = nothing
        opening = chosen === nothing && (clicked || refused)
        if opening
            # The panel covers the button, and its drop target has the
            # button's ID: this one, given last, goes.
            if !save
                pop!(gui.drop_targets)
                pop!(gui.drop_layers)
            end
            # Its drop target takes what was dropped on the button, as it has
            # the same ID, and says why it is not what is asked for.
            _file_dialog!(window, id, _FILE_PICKER_PANEL, _FILE_DIALOG_PANEL, options, nothing)
        end
    else
        result = _file_dialog!(window, id, _FILE_PICKER_PANEL, _FILE_DIALOG_PANEL, options, use)
        result.chosen && (chosen = result.paths)
        # Closed, it takes drops on the button again from the next frame on;
        # those of this frame were the panel's, which has the same ID.
        save || gui.file_picker == id || drop_target!(window, id, rect; paths = true)
    end
    open = gui.file_picker == id

    # The panel is over it while it is open, and has the mouse.
    hovered &= !open
    hovered && (gui.cursor = Cursors.hand)
    fill = held && !open ? style.accent : hovered || open || drop_hovering ? style.hover : style.widget
    # Something that can be dropped on it is outlined as with focus, as on a text field.
    _draw_box!(window, button, fill; focused = focused || drop_hovering, hovered = held || hovered,
               radius = _button_radius(window))
    _draw_label!(window, label, button, style.text; align = :center)

    changed = chosen !== nothing
    edit_done = _edit_done!(gui, id; value_changed = changed, in_edit = open)
    return WidgetResult(changed ? chosen : paths, edit_done, open)
end

"""
    use_file_picker!(window, id::ID, paths::Vector{String})
    use_file_picker!(window, id::ID, path::String)
    use_file_picker!(window, id::ID, nothing)

Use the file picker `id` as a user would: in the next frame,
[`file_picker!`](@ref) returns `paths`, or the one `path`, as chosen, whether
its dialog is open or not, and closes the dialog. With `nothing`, the open
dialog is canceled; a picker whose dialog is not open goes on as it was. The
paths are returned as they are given, whatever the picker asks for: it is
the test's to give what a user could have chosen. See [`use_button!`](@ref)
for what the `use_*!` functions have in common.

```julia
use_file_picker!(window, SCENE, joinpath(dir, "scene.json"))
step!(app)
@test app.state.scene !== nothing
```

To open its dialog in a test, click it with [`feed_click!`](@ref); to go
through the system's file dialog, as far as a test can, see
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

# Close the open file dialog: its panel is no longer the window's, has no
# popup, and the system's dialog is closed. Whoever calls it in a frame it
# was drawn in takes its parts out of the frame. Closed by the user's answer
# (`restore`), one opened from the keyboard on a `file_picker!`'s button
# gives the focus back to the button.
function _end_file_picker!(window::Window; restore::Bool = false)
    gui = window.gui
    id = gui.file_picker
    gui.file_picker = NO_ID
    gui.file_picker_text = gui.file_picker_message = gui.file_picker_replacing = ""
    gui.popup == id && _close_popup!(gui, id; restore)
    _in_file_picker(gui.focus) && _set_focus!(gui, NO_ID)
    _in_file_picker(gui.active) && (gui.active = NO_ID)
    _close_system_dialog!(window)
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
        path === nothing && return ""
        # On Windows, file:///C:/a/b%20c is the path C:\a\b c.
        if Sys.iswindows()
            occursin(r"^/[A-Za-z]:", path) && (path = chop(path; head = 1, tail = 0))
            path = replace(path, '/' => '\\')
        end
        return String(path)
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

# Whether `candidates`, the paths that were typed or dropped, are what is
# asked for. If so, `message` is empty, and `paths` are what is chosen. If
# not, `message` says why; `text`, if not empty, is what to put in the field
# for the user to go on from; and `replacing` is the existing file that Save
# now asks about replacing, which `replacing` was if it asked already.
function _file_picker_check(options::FileDialogOptions, candidates::Vector{String}, replacing::String)
    message = text = asked = ""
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
            text = joinpath(path, options.name)
            message = isempty(options.name) ? "That is a folder: add a file name." :
                      "Save in this folder as $(options.name)?"
        elseif !_is_folder(dirname(path))
            message = "There is no folder $(dirname(path))."
        elseif _exists(path) && path != replacing
            # Asked once; taking the same path again is the answer.
            text = asked = path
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
    return (; message, text, replacing = asked, paths = candidates)
end

# Take `candidates`, the paths that were typed or dropped, if they are what
# is asked for: then they are chosen. If not, the panel says why and stays
# open.
function _file_picker_take!(gui::Gui, options::FileDialogOptions, candidates::Vector{String})
    checked = _file_picker_check(options, candidates, gui.file_picker_replacing)
    gui.file_picker_replacing = checked.replacing
    isempty(checked.message) && return FileDialogResult(checked.paths, true, false, false)
    isempty(checked.text) || _set_file_picker_text!(gui, checked.text)
    gui.file_picker_message = checked.message
    # The field has the keyboard again, to put right what is in it.
    gui.focus == _FILE_PICKER_FIELD || _set_file_picker_text!(gui, gui.file_picker_text)
    return FileDialogResult(String[], false, false, true)
end

# Draw the picker's panel, without its field and buttons: everything else
# dimmed, the heading, the room to drop on, with what to do there, and what
# the picker has to say about a path it did not take.
function _draw_file_picker!(window::Window, options::FileDialogOptions, panel::PixelRect, heading::PixelRect,
                            zone::PixelRect, message_line::PixelRect, hovering::Bool)
    gui = window.gui
    style = gui.style
    edge = max(1.0, _px(window, 1))
    draw_rect!(window, PixelRect(0, 0, window.size[1], window.size[2]), RGBA{N0f8}(0, 0, 0, 0.5))
    _draw_box!(window, panel, _with_alpha(style.panel, 1))
    _draw_label!(window, options.title, heading, style.text)

    # The room to drop on, outlined in the focus color while something that
    # can be dropped is over the picker.
    draw_rect!(window, zone, hovering ? style.focus : style.border)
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
