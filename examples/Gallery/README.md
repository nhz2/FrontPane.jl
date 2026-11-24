# Gallery

Everything OpenWindows does in one window, a page at a time, with a cube drawn
with Vulkan turning behind it.

```
julia --project=examples/Gallery -e 'using Pkg; Pkg.instantiate()'
julia --project=examples/Gallery -m Gallery
```

Escape or closing the window quits.

| Page | What to try |
|---|---|
| **Widgets** | Every widget: a button sized to its text, a checkbox, sliders in whole steps and for any value, a choice, two text fields (select with the mouse or Shift, double-click a word, Ctrl+C / Ctrl+V), labels aligned three ways, and a list of buttons that scrolls with the wheel or its bar. Tab moves between widgets; the font size slider changes the style while it runs. |
| **Drawing** | `draw_tri!` with a color at each corner, `draw_rect!` with rounded corners, an image added to the atlas with `append_texture!`, `draw_text!` at any size with its measured box, `draw_image!` with a picture that changes every frame, and `push_clip!`. |
| **Input** | The mouse position, held buttons, scroll amounts and typed text as the window reports them, the newest events, the pointer shapes, and the clipboard. |
| **Window** | Size, scale and frame rate; the background color; turning the 3D scene off; opening a second window; `window.visible` when you minimize it. |

Like [CubeDemo](../CubeDemo), it is a package that precompiles `main`, with
tests that run without a display:

```
julia --project=examples/Gallery -e 'using Pkg; Pkg.test()'
```

The 3D scene is CubeDemo's; this package depends on it.
