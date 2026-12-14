# `color_picker!`: a color, chosen in a popup with a color wheel.

# The parts of a popup have IDs of FrontPane's own (see `ID`). Only one
# popup is open at a time, so they need not say whose they are.
const _PICKER_SV = ID(1, 0, 0, _POPUP)          # the square of saturation and value
const _PICKER_HUE = ID(2, 0, 0, _POPUP)         # the ring of hues around it
const _PICKER_HEX = ID(3, 0, 0, _POPUP)         # the field for the hex code
const _PICKER_ORIGINAL = ID(4, 0, 0, _POPUP)    # the color it had when opened, to go back to
const _PICKER_COVER = ID(5, 0, 0, _POPUP)       # the drop target that keeps drops from what is under it
const _PICKER_ALPHA = ID(6, 0, 0, _POPUP)       # the bar for alpha

_with_alpha(color::RGBA{N0f8}, alpha::Real) = RGBA{N0f8}(color.r, color.g, color.b, _level(alpha))
_opaque(color::RGBA{N0f8}) = RGB{Float32}(color.r, color.g, color.b)

# Six digits, as `hex` writes an opaque color, or eight with alpha last if
# `alpha` and the color is not opaque. Written out rather than with
# `Colors.hex`, whose formats are chosen by types passed as values: that
# cannot be compiled ahead of time either.
function _hex(color::RGBA{N0f8}, alpha::Bool)
    byte(x::N0f8) = UInt32(reinterpret(x))
    value = byte(color.r) << 16 | byte(color.g) << 8 | byte(color.b)
    alpha && color.alpha != 1 &&
        return "#" * uppercase(string(value << 8 | byte(color.alpha); base = 16, pad = 8))
    return "#" * uppercase(string(value; base = 16, pad = 6))
end

# The color written as `#RRGGBB` or `#RGB`, or, if `alpha`, also as
# `#RRGGBBAA` or `#RGBA`, with or without the `#`; or `nothing` if that is
# not what the text is. Without alpha digits it is opaque.
function _parse_hex(text::AbstractString, alpha::Bool)
    digits = strip(text)
    startswith(digits, '#') && (digits = chop(digits; head = 1, tail = 0))
    n = length(digits)
    ((n == 3 || n == 6 || alpha && (n == 4 || n == 8)) && all(isxdigit, digits)) || return nothing
    value = parse(UInt32, digits; base = 16)
    # `#RGB` is `#RRGGBB` with each digit twice.
    if n <= 4
        wide = UInt32(0)
        for k in n - 1:-1:0
            wide = wide << 8 | ((value >> 4k) & 0xf) * 0x11
        end
        value, n = wide, 2n
    end
    n == 6 && (value = value << 8 | 0xff)
    return RGBA{N0f8}(_byte(value, 3), _byte(value, 2), _byte(value, 1), _byte(value, 0))
end

# Byte `k` of `value`, counted from the lowest, as a channel. Not a closure
# over `value` in `_parse_hex`, which is assigned more than once there: the
# closure would box it.
_byte(value::UInt32, k::Int) = reinterpret(N0f8, UInt8((value >> 8k) & 0xff))

_from_hsv(h, s, v) = convert(RGB{Float32}, HSV{Float32}(h, s, v))
_from_hsv(h, s, v, alpha) = _rgba8(RGBA{Float32}(_from_hsv(h, s, v), alpha))

# What the picker keeps while its popup is open (see `PopupState`).
mutable struct PickerPopup <: PopupState
    hsv::NTuple{3,Float32}      # hue (degrees), saturation, value being edited
    alpha::Float32              # alpha being edited
    color::RGBA{N0f8}           # the color it last returned
    original::RGBA{N0f8}        # the color when the popup opened
    text::String                # the hex code while it is being typed
end

# The hue, saturation and value of `color`. A gray has no hue, and black no
# saturation either: those of `like` are kept, so that the marks do not jump
# when the color passes through them.
function _to_hsv(color::RGBA{N0f8}, like::NTuple{3,Float32})
    hsv = convert(HSV{Float32}, _opaque(color))
    h = isfinite(hsv.h) && hsv.s > 0 && hsv.v > 0 ? hsv.h : like[1]
    s = hsv.v > 0 ? hsv.s : like[2]
    return (Float32(h), Float32(s), Float32(hsv.v))
end

# A checkerboard, under colors that are not opaque, to show how much of what
# is under them shows through: of `_CHECKS`, whose average is `_CHECKERED`.
const _CHECKS = (RGBA{Float32}(0.8, 0.8, 0.8, 1), RGBA{Float32}(0.55, 0.55, 0.55, 1))
const _CHECKERED = 0.675f0

# The squares are counted from `origin`, so that they stay where they are when
# `rect` changes around them. With corners rounded to `radius`, they stay out
# of the corners, whose curve they would cover.
function _draw_checkers!(window::Window, rect::PixelRect; radius::Real = 0,
                         origin::Tuple{Float64,Float64} = (rect.x, rect.y))
    draw_rect!(window, rect, _CHECKS[1]; radius)
    cell = max(2.0, round(_px(window, 5)))
    shape = empty!(window.gui.shape)
    ox, oy = origin
    right, bottom = rect.x + rect.width, rect.y + rect.height
    for i in floor(Int, (rect.x - ox) / cell):ceil(Int, (right - ox) / cell) - 1,
        j in floor(Int, (rect.y - oy) / cell):ceil(Int, (bottom - oy) / cell) - 1
        isodd(i + j) || continue
        x0, y0 = max(ox + i * cell, rect.x), max(oy + j * cell, rect.y)
        x1, y1 = min(ox + (i + 1) * cell, right), min(oy + (j + 1) * cell, bottom)
        (x1 > x0 && y1 > y0) || continue
        a, b = Vertex(x0, y0, 0, 0, _CHECKS[2]), Vertex(x1, y0, 0, 0, _CHECKS[2])
        c, d = Vertex(x1, y1, 0, 0, _CHECKS[2]), Vertex(x0, y1, 0, 0, _CHECKS[2])
        push!(shape, a, b, c, a, c, d)
    end
    isempty(shape) && return
    if radius > 0
        # Everything but the corners: the rectangle less its sides, then less its top and bottom.
        for clip in (inset(rect, radius, 0), inset(rect, 0, radius))
            push_clip!(window, clip)
            draw_tri!(window, shape)
            pop_clip!(window)
        end
    else
        draw_tri!(window, shape)
    end
    return
end

# `color` filling `rect`, over a checkerboard from `origin` if it is not
# opaque, with corners rounded to `radius`.
function _draw_color!(window::Window, rect::PixelRect, color::RGBA{N0f8}; radius::Real = 0,
                      origin::Tuple{Float64,Float64} = (rect.x, rect.y))
    color.alpha < 1 && _draw_checkers!(window, rect; radius, origin)
    draw_rect!(window, rect, color; radius)
    return
end

# `color` as it looks over a checkerboard from afar: over its average gray.
function _seen(color::RGBA{N0f8})
    c, a = _opaque(color), Float32(color.alpha)
    return RGB{Float32}(a * c.r + (1 - a) * _CHECKERED, a * c.g + (1 - a) * _CHECKERED,
                        a * c.b + (1 - a) * _CHECKERED)
end

# Text that can be read on `color`, as it looks over a checkerboard: dark on
# light colors, white on dark ones.
_text_on(color::RGBA{N0f8}) =
    gray(convert(Gray{Float32}, _seen(color))) > 0.6f0 ? RGBA{N0f8}(0.08, 0.08, 0.1, 1) : RGBA{N0f8}(1, 1, 1, 1)

# The color halfway between `color` and `other`, with the alpha of `color`.
_halfway(color::RGBA{N0f8}, other::RGBA{N0f8}) =
    _rgba8(RGBA{Float32}((Float32(color.r) + Float32(other.r)) / 2, (Float32(color.g) + Float32(other.g)) / 2,
                         (Float32(color.b) + Float32(other.b)) / 2, color.alpha))

# How far the arrow keys `plus` and `minus` moved the part `id` in its
# keyboard input of this frame: one step per press, and per repeat while
# held; ten with Shift.
function _arrow_steps(window::Window, id::ID, plus::Button, minus::Button)
    steps = 0
    for index in _key_event_indices_for(window, id)
        event = window.frame_events[index]
        if event.tag === EventTags.button && event.pressed && (event.button === plus || event.button === minus)
            steps += (event.button === plus ? 1 : -1) * (_shift_held(event.buttons) ? 10 : 1)
        end
    end
    return steps
end

"""
    color_picker!(window, id::ID, rect, color; name = "", enabled = true, alpha = true) -> WidgetResult

A swatch of `color` filling `rect`, with its hex code on it. Clicking it, or
pressing Enter or Space while it has keyboard focus, opens a popup under it
(or above it, where there is no room under it) in which the color is
chosen:

- a wheel: a ring of hues, around a square in which to pick saturation
  (across) and value (up) for that hue,
- a bar for alpha, from transparent on the left to opaque on the right,
  over a checkerboard,
- a field for the hex code, which takes `#RRGGBB` or `#RGB`, and
  `#RRGGBBAA` or `#RGBA` with alpha (the `#` may be left out; without alpha
  digits the color is opaque),
- and the color as it was when the popup opened, beside the new one: click it
  to go back.

`color` is any `Colors.jl` color. Returns a [`WidgetResult`](@ref) whose
value is the new color, as an `RGBA{N0f8}`: sRGB, 8 bits a channel, straight
alpha (not multiplied in), as hex codes, PNG files and
[`screenshot`](@ref) have colors. It is `color`, or what the user made of it
in this frame. It is in an edit while the popup is open, done when the
popup closes after a color was chosen in it.

With `alpha = false` there is no bar for alpha, and the hex field takes no
alpha digits: the alpha of `color` is kept as it is. Use it for colors that
are meant to be opaque. Storing the color as an `RGB` would drop its alpha.

The popup is an overlay (see [`push_overlay!`](@ref)), drawn over everything
else, and while it is open the rest of the interface and the application do
not see the mouse or the keyboard (see [`wants_mouse`](@ref) and
[`wants_keyboard`](@ref)). A click outside it, or Escape, closes it. Tab
moves through its parts; the arrow keys turn the ring (Up and Right go
counterclockwise), move the mark in the square (Up and Down for value, Left
and Right for saturation) or along the alpha bar (Right and Up for more), ten
times as far with Shift.

`name` says what the color is for, as a [`label!`](@ref) beside the swatch
says it to the eye. It is for screen readers, which FrontPane does not
support yet. With `enabled = false` it is grayed out, and does not open (see
[`button!`](@ref)).

```julia
state.color = color_picker!(window, ID(LOOK, 1), rect, state.color; name = "Fill")[]
```

To choose a color in a test, use [`use_color_picker!`](@ref).
"""
function color_picker!(window::Window, id::ID, rect::Rect, color::Colorant; name::String = "",
                       enabled::Bool = true, alpha::Bool = true)
    _check_drawing(window)
    rect = pixel_rect(window, rect)
    gui = window.gui
    style = gui.style
    current = given = _rgba8(color)
    if enabled
        use = _take_use!(gui, id, :color_picker)
        use === nothing || (current = alpha ? use.color : _with_alpha(use.color, given.alpha))
        was_open = gui.popup == id
        hovered, held, clicked = _interact!(window, id, rect)
        focused = gui.focus == id
        by_key = _key_presses_for(window, id, Buttons.key_enter) + _key_presses_for(window, id, Buttons.key_space) > 0
        clicked |= by_key
        if clicked
            if was_open
                _close_popup!(gui, id; restore = by_key)
            else
                # Opening a popup closes any other.
                _open_popup!(gui, id, PickerPopup(_to_hsv(current, (0.0f0, 0.0f0, 0.0f0)), Float32(current.alpha),
                                                  current, current, ""); focused)
            end
        end
        open = gui.popup == id
        hovered && (gui.cursor = Cursors.hand)
    else
        # Its popup is not drawn, so it closes at the end of the frame.
        _disabled!(window, id, rect)
        was_open = hovered = held = focused = open = false
    end

    # Its outline lights up under the mouse and while it is open, as a checkbox's does.
    lit = held || hovered || open
    radius = _button_radius(window)
    _draw_box!(window, rect, style.widget; focused, hovered = lit, radius)
    # The color fills the box, inside its outline.
    edge = _box_edge(window, focused, lit)
    # Not enabled, the color is shown halfway to the color of the box, grayed out.
    shown = enabled ? current : _halfway(current, style.widget)
    filled = inset(rect, edge)
    # Its checkerboard is counted from the box's corner, so that it stays put
    # as the outline widens over it.
    _draw_color!(window, filled, shown; radius = max(0, radius - edge), origin = (rect.x, rect.y))
    code = _hex(current, alpha)
    if shown.alpha < 1
        # The checkerboard would make the code hard to read: it is on a
        # plate of the color as it looks over the checkerboard from afar.
        size = font_px(window)
        plate_width = min(filled.width, measure_text(gui.font, code; size)[1] + 2 * _px(window, style.padding))
        plate_height = min(filled.height, font_metrics(gui.font, size).line_height + _px(window, 2))
        draw_rect!(window, PixelRect(round(filled.x + (filled.width - plate_width) / 2),
                                     round(filled.y + (filled.height - plate_height) / 2), plate_width, plate_height),
                   _seen(shown); radius = _px(window, 3))
    end
    _draw_label!(window, code, rect, _text_on(shown); align = :center)

    if open
        gui.popup_seen = true
        current = _color_popup!(window, id, rect, current, was_open, alpha)
    end
    # It is in an edit while its popup is open, which may have closed by now.
    in_edit = open && gui.popup == id
    edit_done = _edit_done!(gui, id; value_changed = current != given, in_edit)
    return WidgetResult(current, edit_done, in_edit)
end

"""
    use_color_picker!(window, id::ID, color)

Use the color picker `id` as a user would: in the next frame,
[`color_picker!`](@ref) returns `color`, as an `RGBA{N0f8}`, as if the user
had picked it in its popup. A picker made with `alpha = false` keeps its own
alpha instead of that of `color`. See [`use_button!`](@ref) for what the
`use_*!` functions have in common.

```julia
use_color_picker!(window, ID(LOOK, 1), colorant"teal")
step!(app)
@test app.state.color == colorant"teal"
```
"""
use_color_picker!(window::Window, id::ID, color::Colorant) =
    _use!(window, id, Use(:color_picker; color = _rgba8(color)))

# The popup of the color picker `id`, whose swatch is at `anchor`, in pixels,
# with a bar for alpha if `alpha`. Returns the new color.
function _color_popup!(window::Window, id::ID, anchor::PixelRect, current::RGBA{N0f8}, was_open::Bool,
                       alpha::Bool)
    gui = window.gui
    style = gui.style
    # What is being edited, unless the application changed the color meanwhile.
    state = gui.popup_state::PickerPopup
    h, s, v = state.hsv
    a = state.alpha
    if current != state.color
        (h, s, v) = _to_hsv(current, state.hsv)
        a = Float32(current.alpha)
    end
    # The color chosen in this frame, if any. A color typed or taken back is
    # returned as it is, not as it comes back from hue, saturation and value.
    chosen = nothing

    # Where everything goes, in pixels: the wheel, the bar for alpha, and a
    # row under them.
    pad, gap = _px(window, 10), _px(window, 8)
    diameter, thickness = _px(window, 220), _px(window, 22)
    row = ceil(font_metrics(gui.font, font_px(window)).line_height) + 2 * _px(window, style.padding)
    bar_height = alpha ? _px(window, 16) : 0.0
    under = pad + diameter + gap + (alpha ? bar_height + gap : 0.0)     # from the top to the row
    width, height = pad + diameter + pad, under + row + pad
    window_width, window_height = window.size
    x = clamp(anchor.x, 0.0, max(0.0, window_width - width))
    y = anchor.y + anchor.height + _px(window, 4)
    if y + height > window_height
        above = anchor.y - _px(window, 4) - height
        y = above >= 0 ? above : max(0.0, window_height - height)
    end
    panel = PixelRect(x, y, width, height)
    wheel = PixelRect(x + pad, y + pad, diameter, diameter)
    cx, cy = wheel.x + diameter / 2, wheel.y + diameter / 2
    outer = diameter / 2
    inner = outer - thickness
    side = floor(sqrt(2.0) * (inner - _px(window, 6)))       # the square, inside the ring
    square = PixelRect(round(cx - side / 2), round(cy - side / 2), side, side)
    bar = PixelRect(x + pad, y + pad + diameter + gap, diameter, bar_height)
    preview, field = cut_left(PixelRect(x + pad, y + under, diameter, row), _px(window, 64); gap = gap)
    background = _with_alpha(style.panel, 1)

    # A press outside the popup, or Escape, closes it, and then it is not
    # drawn, so that the next frame's input is not kept from what is under
    # it; but what its parts were given in the frame before that still counts,
    # as if they were drawn: the end of a drag, keys typed in the hex field.
    # Escape in the hex field only leaves the field (see `_fold_keyboard!`).
    by_click = was_open && gui.left_pressed && !_contains(panel, gui.mouse)
    by_key = gui.key_widget != _PICKER_HEX && _key_presses_in_run(window, Buttons.key_escape) > 0
    closing = by_click || by_key

    if !closing
        push_overlay!(window)
        # Nothing under the popup takes the mouse while it is open: a click
        # anywhere else only closes it.
        _add_region!(gui, NO_ID, PixelRect(0, 0, window_width, window_height))
        # Nor does it take what is dragged from other programs.
        drop_target!(window, _PICKER_COVER, Rect(0, 0, 1, 1))

        # A soft shadow, and the panel in its box.
        for i in 1:4
            spread = _px(window, i)
            draw_rect!(window, PixelRect(x - spread, y - spread + _px(window, 3), width + 2spread, height + 2spread),
                       RGBA{Float32}(0, 0, 0, 0.07))
        end
        _draw_box!(window, panel, background)
    end
    try
        # The ring: the hue is the angle around the middle, red to the right
        # and counterclockwise from there, as on a color wheel. The whole
        # wheel takes the mouse, except for the square, which is drawn over it.
        over = pressing = false
        closing || ((over, pressing, _) = _interact!(window, _PICKER_HUE, wheel))
        if _left_down_on_during_frame(gui, _PICKER_HUE) && !isnan(gui.mouse[1])
            h = Float32(mod(rad2deg(atan(cy - gui.mouse[2], gui.mouse[1] - cx)), 360))
            chosen = _from_hsv(h, s, v, a)
        else
            steps = _arrow_steps(window, _PICKER_HUE, Buttons.key_up, Buttons.key_down) +
                    _arrow_steps(window, _PICKER_HUE, Buttons.key_right, Buttons.key_left)
            if steps != 0
                h = mod(h + steps, 360.0f0)
                chosen = _from_hsv(h, s, v, a)
            end
        end
        (over || pressing) && (gui.cursor = Cursors.hand)

        # The square: saturation across, value up, for the hue on the ring.
        over = pressing = false
        closing || ((over, pressing, _) = _interact!(window, _PICKER_SV, square))
        if _left_down_on_during_frame(gui, _PICKER_SV) && !isnan(gui.mouse[1]) && side > 0
            s = Float32(clamp((gui.mouse[1] - square.x) / side, 0, 1))
            v = Float32(1 - clamp((gui.mouse[2] - square.y) / side, 0, 1))
            chosen = _from_hsv(h, s, v, a)
        else
            across = _arrow_steps(window, _PICKER_SV, Buttons.key_right, Buttons.key_left)
            up = _arrow_steps(window, _PICKER_SV, Buttons.key_up, Buttons.key_down)
            if across != 0 || up != 0
                s = clamp(s + 0.01f0 * across, 0.0f0, 1.0f0)
                v = clamp(v + 0.01f0 * up, 0.0f0, 1.0f0)
                chosen = _from_hsv(h, s, v, a)
            end
        end
        (over || pressing) && (gui.cursor = Cursors.crosshair)

        # The bar for alpha: transparent on the left, opaque on the right. It
        # changes only the alpha of the color.
        if alpha
            over = pressing = false
            closing || ((over, pressing, _) = _interact!(window, _PICKER_ALPHA, bar))
            if _left_down_on_during_frame(gui, _PICKER_ALPHA) && !isnan(gui.mouse[1]) && bar.width > 0
                a = Float32(clamp((gui.mouse[1] - bar.x) / bar.width, 0, 1))
                chosen = _with_alpha(something(chosen, current), a)
            else
                steps = _arrow_steps(window, _PICKER_ALPHA, Buttons.key_right, Buttons.key_left) +
                        _arrow_steps(window, _PICKER_ALPHA, Buttons.key_up, Buttons.key_down)
                if steps != 0
                    a = clamp(a + 0.01f0 * steps, 0.0f0, 1.0f0)
                    chosen = _with_alpha(something(chosen, current), a)
                end
            end
            (over || pressing) && (gui.cursor = Cursors.resize_horizontal)
        end

        # The new color beside the original, which takes the color back.
        over = back = false
        closing || ((over, _, back) = _interact!(window, _PICKER_ORIGINAL,
                                                 PixelRect(preview.x + preview.width / 2, preview.y,
                                                           preview.width / 2, preview.height)))
        if back || _key_presses_for(window, _PICKER_ORIGINAL, Buttons.key_enter) +
                   _key_presses_for(window, _PICKER_ORIGINAL, Buttons.key_space) > 0
            (h, s, v) = _to_hsv(state.original, (h, s, v))
            alpha && (a = Float32(state.original.alpha))
            chosen = _with_alpha(state.original, a)
        end
        over && (gui.cursor = Cursors.hand)

        # The hex code. While it is typed, the text is kept as typed, and the
        # color follows whenever it is a whole code. It is being typed if the
        # field had the keyboard as the frame began; otherwise it starts from
        # the color, also when the field gets the focus in this frame. A press
        # on the ring, the square or the bar comes after what was typed: it
        # moves the focus away from the field.
        shown = gui.focus_before == _PICKER_HEX ? state.text : _hex(something(chosen, current), alpha)
        typed = closing ?
            first(_line_input!(window, _PICKER_HEX, inset(field, _px(window, style.padding), 0), shown,
                               false, false; editable = true)) :
            text_field!(window, _PICKER_HEX, relative_rect(window, field), shown)[]
        if typed != shown &&            # typed, before or after the focus moved, or dropped
           !(_left_down_on_during_frame(gui, _PICKER_HUE) || _left_down_on_during_frame(gui, _PICKER_SV) ||
             alpha && _left_down_on_during_frame(gui, _PICKER_ALPHA))
            parsed = _parse_hex(typed, alpha)
            if parsed !== nothing
                (h, s, v) = _to_hsv(parsed, (h, s, v))
                alpha && (a = Float32(parsed.alpha))
                chosen = _with_alpha(parsed, a)
            end
        end
        gui.focus == _PICKER_HEX && (state.text = typed)

        closing || _draw_picker!(window, cx, cy, inner, outer, square, alpha ? bar : nothing, preview,
                                 h, s, v, a, something(chosen, current), state.original)
    finally
        closing || pop_overlay!(window)
    end
    if closing
        # From the keyboard, the focus goes back to the swatch if it was there.
        _close_popup!(gui, id; restore = by_key)
        return something(chosen, current)
    end
    state.hsv = (h, s, v)
    state.alpha = a
    state.color = something(chosen, current)
    return state.color
end

# Append a band of the ring between radii `r0` and `r1` and angles `a0` and
# `a1` (radians, counterclockwise), in the colors `c0` and `c1` at those
# angles, with opacities `o0` and `o1` at those radii.
function _ring_band!(shape::Vector{Vertex}, cx, cy, r0, r1, a0, a1,
                     c0::RGBA{Float32}, c1::RGBA{Float32}, o0, o1)
    point(r, a, c, o) = Vertex(cx + r * cos(a), cy - r * sin(a), 0, 0,
                               RGBA{Float32}(c.r, c.g, c.b, o))
    p, q = point(r0, a0, c0, o0), point(r1, a0, c0, o1)
    t, u = point(r1, a1, c1, o1), point(r0, a1, c1, o0)
    push!(shape, p, q, t, p, t, u)
    return
end

# Draw the wheel (the ring of hues between radii `inner` and `outer` around
# `(cx, cy)`, and the square), the bar for alpha unless it is `nothing`, and
# the preview, with their marks, for `current`, whose hue, saturation, value
# and alpha are `h`, `s`, `v` and `opacity`.
function _draw_picker!(window::Window, cx, cy, inner, outer, square::PixelRect, bar::Union{Nothing,PixelRect},
                       preview::PixelRect, h::Float32, s::Float32, v::Float32, opacity::Float32,
                       current::RGBA{N0f8}, original::RGBA{N0f8})
    gui = window.gui
    # Colors are blended in linear light across a triangle, and these change
    # in sRGB, so both are cut into pieces small enough not to show it. The
    # edges of the ring fade out over a pixel, so that they are smooth.
    shape = empty!(gui.shape)
    segments = 120
    for k in 0:segments - 1
        a0, a1 = 2π * k / segments, 2π * (k + 1) / segments
        c0 = RGBA{Float32}(_from_hsv(360.0f0 * k / segments, 1, 1))
        c1 = RGBA{Float32}(_from_hsv(360.0f0 * (k + 1) / segments, 1, 1))
        _ring_band!(shape, cx, cy, inner - 0.5, inner + 0.5, a0, a1, c0, c1, 0, 1)
        _ring_band!(shape, cx, cy, inner + 0.5, outer - 0.5, a0, a1, c0, c1, 1, 1)
        _ring_band!(shape, cx, cy, outer - 0.5, outer + 0.5, a0, a1, c0, c1, 1, 0)
    end
    draw_tri!(window, shape)

    shape = empty!(gui.shape)
    cells = 16
    for i in 0:cells - 1, j in 0:cells - 1
        x0, x1 = square.x + square.width * i / cells, square.x + square.width * (i + 1) / cells
        y0, y1 = square.y + square.height * j / cells, square.y + square.height * (j + 1) / cells
        color(a, b) = RGBA{Float32}(_from_hsv(h, a / cells, 1 - b / cells))
        a, b = Vertex(x0, y0, 0, 0, color(i, j)), Vertex(x1, y0, 0, 0, color(i + 1, j))
        c, d = Vertex(x1, y1, 0, 0, color(i + 1, j + 1)), Vertex(x0, y1, 0, 0, color(i, j + 1))
        push!(shape, a, b, c, a, c, d)
    end
    draw_tri!(window, shape)

    # The marks: rings, white with a dark edge, so that they show on any color.
    shadow, white = RGBA{Float32}(0, 0, 0, 0.45), RGBA{Float32}(1, 1, 1, 1)
    border = gui.style.border
    line = max(1.0, _px(window, 1))
    ring = _px(window, 2)
    dot(x, y, radius, color) = draw_rect!(window, PixelRect(x - radius, y - radius, 2radius, 2radius), color; radius)
    function mark(x, y, radius, color)
        x, y = round(x), round(y)
        dot(x, y, radius + line, shadow)
        dot(x, y, radius, white)
        dot(x, y, radius - ring, color)
    end
    mark(square.x + s * square.width, square.y + (1 - v) * square.height, _px(window, 7), _opaque(current))
    middle, angle = (inner + outer) / 2, deg2rad(h)
    mark(cx + middle * cos(angle), cy - middle * sin(angle), round((outer - inner) / 2),
         RGBA{Float32}(_from_hsv(h, 1, 1)))

    # The bar: the color, from transparent to opaque, over a checkerboard.
    # Alpha is not encoded as sRGB, so one quad blends it right. Its mark is
    # an upright handle.
    if bar !== nothing
        draw_rect!(window, inset(bar, -line), border)
        _draw_checkers!(window, bar)
        c = _opaque(current)
        clear, solid = RGBA{Float32}(c.r, c.g, c.b, 0), RGBA{Float32}(c.r, c.g, c.b, 1)
        left, right = bar.x, bar.x + bar.width
        top, bottom = bar.y, bar.y + bar.height
        shape = empty!(gui.shape)
        push!(shape, Vertex(left, top, 0, 0, clear), Vertex(right, top, 0, 0, solid),
              Vertex(right, bottom, 0, 0, solid), Vertex(left, top, 0, 0, clear),
              Vertex(right, bottom, 0, 0, solid), Vertex(left, bottom, 0, 0, clear))
        draw_tri!(window, shape)
        handle = max(2.0, _px(window, 4))
        over = _px(window, 3)
        at = round(bar.x + opacity * bar.width - handle / 2)
        draw_rect!(window, PixelRect(at - line, bar.y - over - line, handle + 2line, bar.height + 2over + 2line),
                   shadow; radius = line)
        draw_rect!(window, PixelRect(at, bar.y - over, handle, bar.height + 2over), white; radius = line)
    end

    # The preview: the new color on the left, the original on the right.
    draw_rect!(window, inset(preview, -line), border)
    half = round(preview.width / 2)
    _draw_color!(window, PixelRect(preview.x, preview.y, half, preview.height), current)
    _draw_color!(window, PixelRect(preview.x + half, preview.y, preview.width - half, preview.height), original)
    return
end
