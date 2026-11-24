# `scroll!`: an area that scrolls with the mouse wheel.

"""
    scroll!(window, id::ID, rect, content_height; name = "") -> offset

Make `rect` a place that scrolls with the mouse wheel, and return how far its
content, `content_height` tall, is currently scrolled down: a number between 0
and `content_height - rect.height`. Like `rect`, both heights and the offset
are fractions of the window's height.

This only keeps track of the scrolling and draws a thin bar on the right edge
when there is more than fits. Showing the content is up to the caller: clip to
the rectangle and draw everything `offset` higher.

`name` says what is in the area, as a [`label!`](@ref) above it says it to
the eye. It is for screen readers, which OpenWindows does not support yet.

```julia
row = 0.04
offset = scroll!(window, ID(LOG, 1), area, row * length(lines); name = "Log")
push_clip!(window, pixel_rect(window, area))
for (i, line) in enumerate(lines)
    label!(window, Rect(area.x, area.y + row * (i - 1) - offset, area.width, row), line)
end
pop_clip!(window)
```
"""
function scroll!(window::Window, id::ID, rect::Rect, content_height::Real; name::String = "")
    _check_drawing(window)
    gui = window.gui
    gui.used = true
    area = _claim_id!(gui, id)
    limit = max(0.0f0, Float32(content_height) - rect.height)
    offset = get(gui.scrolls, area, 0.0f0)
    pixels = pixel_rect(window, rect)
    _add_region!(gui, area, _visible(window, pixels))     # its scrolling is not the application's
    window_height = max(window.size[2], 1)
    if gui.scroll != 0 && limit > 0 && _contains(_visible(window, pixels), gui.mouse)
        # One notch of the wheel moves three lines of text.
        offset -= gui.scroll * 3 * font_metrics(gui.font, _font_px(window)).line_height / window_height
        gui.scroll = 0.0f0          # used up: an area underneath does not scroll as well
    end
    use = _take_use!(gui, area, :scroll)
    use === nothing || (offset = Float32(use.number))
    # Content moves by whole pixels, so that text in it stays sharp.
    offset = clamp(round(offset * window_height) / window_height, 0.0f0, limit)
    gui.scrolls[area] = offset
    if limit > 0 && pixels.height > 0
        bar = max(2.0f0, _px(window, 3))
        length_ = max(2bar, pixels.height * rect.height / Float32(content_height))
        travel = (pixels.height - length_) * offset / limit
        draw_rect!(window, Rect(pixels.x + pixels.width - bar, pixels.y + travel, bar, length_),
                   gui.style.border)
    end
    return offset
end

"""
    use_scroll!(window, id::ID, offset::Real)

Use the scroll area `id` as a user would: in the next frame, [`scroll!`](@ref)
returns `offset`, as if the user had scrolled there, or as near to it as its
content allows. Like the offset, it is a fraction of the window's height. See
[`use_button!`](@ref) for what the `use_*!` functions have in common.
"""
use_scroll!(window::Window, id::ID, offset::Real) =
    _use!(window, id, Use(:scroll; number = offset))
