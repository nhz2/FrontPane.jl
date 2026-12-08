# `scroll!`: content of any height in a fixed area, with a bar to move through it.

# Rows one line of widget text high, with a little room between them.
_scroll_row_height(window::Window) = text_box(window, ""; padding = window.gui.style.padding).height
_scroll_row_gap(window::Window) = _px(window, 2) / max(window.size[2], 1)

# The thumb of a bar for content `content` high, `view` of which can be seen,
# scrolled `offset` of at most `limit` down: its top and length, in pixels.
function _scroll_thumb(bar::PixelRect, view::Float64, content::Float64, offset::Float64, limit::Float64)
    shortest = min(bar.height, 2 * bar.width)
    length_ = clamp(bar.height * view / max(content, view), shortest, bar.height)
    travel = bar.height - length_
    return bar.y + (limit > 0 ? travel * offset / limit : 0.0), length_
end

"""
    begin_scroll!(window, id::ID, rect, offset; height, gap, name = "") -> Rows

Begin a scroll area: content of any height in `rect`, scrolled `offset` down,
with a bar on its right edge. Draw the content in the [`Rows`](@ref) this
returns, with [`row!`](@ref), and end the area with [`end_scroll!`](@ref),
which returns the new offset. [`scroll!`](@ref) does both around a function.

The offset is the application's to keep, like a slider's value, and a
fraction of the window's height like `rect`. It can be set to anything: it
is brought within the content, so `Inf` is the bottom. Between the two calls:

- The content is clipped to the area, and the rows are already moved up by
  the offset. They are `height` high unless `row!` is given another height
  (by default one line of text, as in a button), `gap` apart, and as wide as
  the area without the bar. A row can be divided like any rectangle.
- The wheel over the area scrolls it (three lines a notch), and is not
  reported by [`scrolled`](@ref). The bar's thumb can be dragged, and a click
  on the bar above or below it moves a page. The area takes the wheel and
  shows the bar even when everything fits.
- When Tab moves to a widget in the area that is out of view, the area
  scrolls just enough to show it, from the next frame.

The content's height is what the rows took. The wheel and the bar act on the
height of the last frame, so for one frame after the content changes height,
the offset may be outside it.

Scroll areas can be nested; the wheel goes to the innermost one under the
mouse. `name` says what is in the area, as a [`label!`](@ref) above it says it
to the eye. It is for screen readers, which FrontPane does not support yet.
"""
function begin_scroll!(window::Window, id::ID, rect::Rect, offset::Real;
                       height::Real = _scroll_row_height(window), gap::Real = _scroll_row_gap(window),
                       name::String = "")
    _check_drawing(window)
    gui = window.gui
    gui.used = true
    _claim_id!(gui, id)
    window_height = max(window.size[2], 1)
    pixels = pixel_rect(window, rect)
    width = min(pixels.width, max(1.0, _px(window, gui.style.scrollbar_width)))
    bar = PixelRect(pixels.x + pixels.width - width, pixels.y, width, pixels.height)
    inner = PixelRect(pixels.x, pixels.y, max(0.0, pixels.width - width - _px(window, 2)), pixels.height)
    view = rect.height
    # The content's height in the last frame; a new area's is not known yet.
    content = get(gui.scroll_heights, id, Inf)
    limit = max(0.0, content - view)
    offset = min(Float64(offset), limit)

    line = font_metrics(gui.font, _font_px(window)).line_height
    if _wheel_owner_at(window, gui.mouse) == id
        for event in window.frame_events
            if event.tag === EventTags.scroll && !event.locked
                offset -= event.scroll[2] * 3 * line / window_height
            end
        end
    end

    # The area is the interface, and the wheel over anything in it is the area's.
    _add_region!(gui, NO_ID, _visible(window, pixels); owner = id)
    visible_bar = _visible(window, bar)
    _add_region!(gui, id, visible_bar; owner = id)
    hovered = _hovered(gui, id) && _contains(visible_bar, gui.mouse)
    top, length_ = _scroll_thumb(bar, view, content, clamp(offset, 0.0, limit), limit)
    travel = bar.height - length_
    # The left button, as `_interact!` takes it (see `_fold_left_button!`).
    # A thumb held from an earlier frame follows the mouse in the frame it is let go too.
    if gui.released_hold == id
        at = gui.mouse[2]
        if !isnan(gui.scroll_grab) && !isnan(at) && travel > 0
            offset = (at - gui.scroll_grab - bar.y) / travel * limit
        end
        gui.active == id && (gui.active = NO_ID)
    end
    if _left_pressed_on(gui, id) && !_mouse_on_widget(gui, id, visible_bar)
        gui.pressed_widget = NO_ID            # it moved away: the press landed on nothing
    elseif _left_pressed_on(gui, id)
        gui.active = id
        at = gui.mouse[2]
        if top <= at < top + length_
            gui.scroll_grab = at - top
        else                                            # above or below the thumb: a page
            offset = clamp(offset, 0.0, limit) + (at < top ? -view : view)
            gui.scroll_grab = NaN
        end
        gui.left_released_after_press && (gui.active = NO_ID)
    end
    if gui.active == id
        gui.seen_active = true
        if !isnan(gui.scroll_grab) && !isnan(gui.mouse[2]) && travel > 0
            offset = (gui.mouse[2] - gui.scroll_grab - bar.y) / travel * limit
        end
    end
    use = _take_use!(gui, id, :scroll)
    if use !== nothing      # `flag`: by that much from where it is
        offset = use.flag ? clamp(offset, 0.0, limit) + use.number : use.number
    end

    offset = max(offset, 0.0)
    drawn = clamp(offset, 0.0, limit)
    drawn = isfinite(drawn) ? round(drawn * window_height) / window_height : 0.0
    push_clip!(window, inner)
    inner = relative_rect(window, inner)
    rows = Rows(Rect(inner.x, rect.y - drawn, inner.width, Inf), height; gap)
    push!(gui.scroll_stack, ScrollFrame(id, pixels, bar, view, rect.y, last(gui.layer_stack),
                                        length(window.clips), rows, offset, drawn, hovered))
    return rows
end

"""
    end_scroll!(window) -> offset

End the scroll area that [`begin_scroll!`](@ref) began, and draw its bar.
Returns the new offset, for the application to keep and give to the next
frame's `begin_scroll!`: within the content, now that its height is known.
Every [`push_clip!`](@ref) and [`push_overlay!`](@ref) made in the area must
have been popped.
"""
function end_scroll!(window::Window)
    _check_drawing(window)
    gui = window.gui
    isempty(gui.scroll_stack) && throw(ArgumentError("`end_scroll!` without a matching `begin_scroll!`"))
    frame = last(gui.scroll_stack)
    frame.layer == last(gui.layer_stack) ||
        throw(ArgumentError("`end_scroll!` in an overlay pushed in the scroll area; pop it first"))
    open_clips = length(window.clips) - frame.clips
    open_clips == 0 || throw(ArgumentError(
        "`end_scroll!` with $open_clips `push_clip!` not yet popped in the scroll area"))
    pop!(gui.scroll_stack)
    pop_clip!(window)
    window_height = max(window.size[2], 1)
    rows = frame.rows
    content = max(0.0, rows.area.y - (frame.top - frame.drawn) - rows.gap)
    offset = frame.offset

    # Tab moved to a widget in the area that is out of view: just enough to show it.
    if gui.tabbed && gui.scroll_focus_owner == frame.id
        focus, area = gui.scroll_focus, frame.area
        if focus.y < area.y
            offset = frame.drawn - (area.y - focus.y) / window_height
        elseif focus.y + focus.height > area.y + area.height
            below = min(focus.y + focus.height - (area.y + area.height), focus.y - area.y)
            offset = frame.drawn + below / window_height
        end
    end
    limit = max(0.0, content - frame.view_height)
    offset = round(clamp(offset, 0.0, limit) * window_height) / window_height
    gui.scroll_heights[frame.id] = content

    # The bar shows what is drawn.
    style = gui.style
    bar = frame.bar
    draw_rect!(window, bar, style.field)
    top, length_ = _scroll_thumb(bar, frame.view_height, content, min(frame.drawn, limit), limit)
    color = gui.active == frame.id ? style.accent : frame.hovered ? style.hover : style.widget
    margin = min(_px(window, 2), floor(bar.width / 4))
    draw_rect!(window, inset(PixelRect(bar.x, top, bar.width, length_), margin), color)
    return offset
end

"""
    scroll!(body, window, id::ID, rect, offset; height, gap, name = "") -> offset

A scroll area around `body`, which is given the [`Rows`](@ref) to draw the
content in: [`begin_scroll!`](@ref), then `body(rows)`, then
[`end_scroll!`](@ref), whose new offset this returns. See `begin_scroll!`
for what the arguments are and what the area does.

```julia
state.offset = scroll!(window, ID(LIST), rect, state.offset; name = "Files") do rows
    for (i, file) in enumerate(files)
        button!(window, ID(LIST, i), row!(rows), file) && open_file(file)
    end
end
```
"""
function scroll!(body, window::Window, id::ID, rect::Rect, offset::Real;
                 height::Real = _scroll_row_height(window), gap::Real = _scroll_row_gap(window),
                 name::String = "")
    rows = begin_scroll!(window, id, rect, offset; height, gap, name)
    body(rows)
    return end_scroll!(window)
end

"""
    use_scroll!(window, id::ID, offset::Real)
    use_scroll!(window, id::ID; by::Real)

Use the scroll area `id` as a user would: in the next frame,
[`begin_scroll!`](@ref) draws its content at `offset`, or `by` further down
than it is (up if `by` is negative), or as near to that as the content
allows, and [`end_scroll!`](@ref) returns that. Both are fractions of the
window's height, like the offset. See [`use_button!`](@ref) for what the
`use_*!` functions have in common.

```julia
use_scroll!(window, LIST, 0)            # to the top
use_scroll!(window, LIST; by = 0.05)    # down a little from where it is
```
"""
use_scroll!(window::Window, id::ID, offset::Real) =
    _use!(window, id, Use(:scroll; number = offset))
use_scroll!(window::Window, id::ID; by::Real) =
    _use!(window, id, Use(:scroll; number = by, flag = true))
