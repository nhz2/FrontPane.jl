# Gallery

Everything FrontPane does in one window, a page at a time, with a cube drawn
with Vulkan turning behind it.

```
pkg> app add https://github.com/nhz2/FrontPane.jl:examples/Gallery
$ gallery
```

or, from a checkout of FrontPane, with that checkout:

```
julia --project=examples -e 'using Pkg; Pkg.instantiate()'
julia --project=examples -m Gallery
```

Escape or closing the window quits.

| Page | What to try |
|---|---|
| **Widgets** | Every widget: a button sized to its text, a checkbox, sliders in whole steps and for any value, a choice, two text fields (select with the mouse or Shift, double-click a word, Ctrl+C / Ctrl+V), two color pickers (one with alpha, one opaque), labels aligned three ways, and a list of buttons that scrolls with the wheel or its bar. Tab moves between widgets; the font size slider changes the style while it runs. On the right, a checkbox disables the widgets on the left, and Reset is enabled only once something has changed. |
| **Text** | `text_area!`: text of many lines to edit, wrapped to its width, with line numbers, a slider for the line spacing, a checkbox to turn the wrapping off and scroll sideways instead, and one to disable editing, which leaves it selectable; Tab and Shift+Tab indent the selected lines, Enter keeps the indentation, Ctrl+Z and Ctrl+Shift+Z undo and redo. Beside it `selectable_text!` with a text of megabytes to scroll through, select and copy, which costs no more than a page of it; add lines at its end and it follows them while the end is in view, and scroll it past its ends with `overscroll`. Above the editor, a note in a `selectable_text!` as high as its text (`text_area_height`), which has no scroll bar. |
| **Drawing** | `draw_tri!` with a color at each corner, `draw_rect!` with rounded corners, an image added to the atlas with `add_to_atlas!`, `draw_text!` at any size with its measured box, `draw_image!` with a picture that changes every frame, `push_clip!`, and the cube drawn to a texture and shown in a panel with `draw_texture!`. |
| **Input** | The mouse position, held buttons, scroll amounts and typed text as the window reports them, the newest events, the pointer shapes, and the clipboard. |
| **Drop** | Drag and drop from other programs: drag files from a file manager, or text or a link from a browser or editor, over the window. Each place lights up only for what it takes: files only, text only (files arrive as their paths), either, and a text-only place drawn on top of the third, to check that the topmost target wins. The text field puts dropped text where it is let go. The right side lists what was dropped (each path says whether it is a file, a folder, or missing), marks where it landed, logs the drag and drop events, and copies the dropped files to the clipboard or pastes files from it (try pasting in a file manager). |
| **Files** | `file_picker!`: a button that asks for a file, several, a folder, or where to save, with a title, a folder to start in, a name and kinds of file to offer. Clicking it opens a panel over the window, to drop files on or type a path into, and with it the system's file dialog, where there is one; whichever is answered first counts. Files dropped on the button itself are chosen without either, except for Save, whose button takes no drops. Ctrl+O (Cmd+O on macOS) asks for one file to open with `open_file_dialog!`, which has no button, whatever the button asks for. The cube keeps turning meanwhile, since nothing waits for the dialog. The page lists what was chosen last. Escape, or closing the dialog, cancels. |
| **Window** | Size, scale and frame rate; the background color; turning the 3D scene off; opening a second window; `window.visible` when you minimize it. The window's icon, in the taskbar, is a red disc, drawn at three sizes in `src/Gallery.jl` and given to `open_window` as `icon`. |

Like [TriangleDemo](../TriangleDemo), it is a package that precompiles `main`, with
tests that run without a display:

```
julia --project=examples -e 'using Pkg; Pkg.test("Gallery")'
```

The 3D scene, the cube, is in `src/cube.jl`.
