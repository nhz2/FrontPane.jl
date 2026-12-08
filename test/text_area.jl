# Text areas: `TextArea`, with what it knows of its text without a window,
# and the widgets `text_area!` and `selectable_text!`, driven as the other
# widgets are (see `widgets.jl`, whose helpers these tests use).

text_of(area::TextArea) = String(copy(area.bytes))
selected_of(area::TextArea) = String(area.bytes[min(area.anchor, area.caret) + 1:max(area.anchor, area.caret)])

# The text of each piece of `area`, line breaks included.
pieces_of(area::TextArea) = [String(area.bytes[FrontPane._piece_start(area, piece) + 1:FrontPane._piece_stop(area, piece)])
                             for piece in 1:FrontPane._piece_count(area)]

# The rows in view as they were last laid out, as text.
function rows_of(area::TextArea)
    rows = String[]
    for row in area.shown
        bytes, start, _, _ = FrontPane._shown_piece!(area, row.piece)
        push!(rows, String(bytes[start + row.from + 1:start + row.to]))
    end
    return rows
end

# Whether what `area` knows of its text is what going through the text
# again finds.
function knows_its_text(area::TextArea)
    fresh = TextArea(copy(area.bytes))
    return area.starts == fresh.starts && area.continues == fresh.continues && area.lines == fresh.lines &&
           area.length == length(area.bytes) && length(area.rows) == length(area.starts) &&
           area.total_rows == sum(area.rows) == sum(area.group_rows) && area.lines == sum(area.group_lines) &&
           length(area.widths) == length(area.starts) && area.longest_line == fresh.longest_line
end

@testset "text area: lines and pieces" begin
    area = TextArea()
    @test isempty(area.bytes) && area.lines == 1 && pieces_of(area) == [""]
    area = TextArea("ab\ncd\r\nef\n")
    @test area.lines == 4 && pieces_of(area) == ["ab\n", "cd\r\n", "ef\n", ""]
    # Bytes are taken as they are, not copied; every kind of line break ends a line.
    bytes = Vector{UInt8}("x\u2028y\u85z\rw\vv\fu\u2029")
    area = TextArea(bytes)
    @test area.bytes === bytes && area.lines == 7 && last(pieces_of(area)) == ""
    @test TextArea("a\n\nb").lines == 3 && TextArea("\r\n\r\n").lines == 3 && TextArea("\n\r").lines == 3

    # A line too long for a piece is cut: after a space, if it has one late
    # enough, and never inside a character.
    area = TextArea("a"^10_000 * "\n" * "word "^3000 * "\n" * "é"^5000)
    pieces = pieces_of(area)
    @test area.lines == 3 && join(pieces) == text_of(area)
    @test all(piece -> ncodeunits(piece) <= FrontPane.PIECE_BYTES + 1, pieces) && all(isvalid, pieces)
    @test length.(pieces[1:3]) == [4096, 4096, 1809]
    words = filter(piece -> startswith(piece, "word"), pieces)
    @test length(words) == 4 && all(piece -> endswith(piece, "word "), words[1:3])
    @test count(area.continues) == length(pieces) - 3
    @test FrontPane._line_number(area, length(pieces)) == 3
    @test all(isvalid, pieces_of(TextArea("日"^3000 * "\U1f600"^2000)))
    @test knows_its_text(TextArea("\xbf"^10_000))               # bytes that are not text at all

    # `set_text!` and `append_text!`.
    area = TextArea("one\ntwo")
    area.caret = area.anchor = 7
    @test set_text!(area, "é\nb") === area && text_of(area) == "é\nb" && area.lines == 2
    @test area.caret == 4 && area.anchor == 4                   # brought within the text
    area.caret = 1
    set_text!(area, "éé")
    @test area.caret == 2 || area.caret == 0                    # never inside a character
    @test append_text!(area, "\nmore") === area && text_of(area) == "éé\nmore" && area.lines == 2
    append_text!(area, Vector{UInt8}("\r"))
    append_text!(area, "\n")                                    # the two make one line break
    @test area.lines == 3 && pieces_of(area) == ["éé\n", "more\r\n", ""]
    append_text!(area, "")
    @test knows_its_text(area)
    bytes = Vector{UInt8}("mine")
    @test set_text!(area, bytes).bytes === bytes

    # Edits keep up what is known of the text: whatever is replaced with
    # whatever, it is what going through the text again finds.
    parts = ["a", " ", "\n", "\r", "\r\n", "é", "日本", "\u2028", "\t", "\xe2\x80", "\xe2", "\xa8", "\xc2", "\x85",
             "x"^3000, "y "^2500, "é"^1500, "z"^5000, "w"^2047 * " ", "q"^2049, "\xbf"^4100, "日"^1400]
    for seed in 1:40
        rng = Random.Xoshiro(seed)
        area = TextArea(join(rand(rng, parts, rand(rng, 0:30))))
        kept = true
        for _ in 1:40
            from = rand(rng, 0:length(area.bytes))
            to = min(length(area.bytes), from + rand(rng, (0, 0, 0, 1, 2, 3, 10, 3000, 9000)))
            inserted = Vector{UInt8}(join(rand(rng, parts, rand(rng, (0, 1, 1, 1, 2, 5)))))
            rand(rng) < 0.1 ? append_text!(area, inserted) : FrontPane._replace_bytes!(area, from, to, inserted)
            kept &= knows_its_text(area)
        end
        @test kept
    end

    # In a long line, only the pieces around an edit are found again.
    area = TextArea("lorem ipsum dolor sit amet "^100_000)
    pieces = FrontPane._piece_count(area)
    FrontPane._replace_bytes!(area, 1_000_000, 1_000_000, UInt8['x'])
    @test knows_its_text(area) && FrontPane._piece_count(area) == pieces
    @test length(area.found_starts) <= 3
end

@testset "text area: undo history" begin
    area = TextArea("abc")
    area.caret = area.anchor = 3
    edit!(from, to, text; kind = :other) = FrontPane._edit!(area, from, to, codeunits(text); kind)
    @test edit!(3, 3, "d"; kind = :typing) && text_of(area) == "abcd" && area.caret == 4 && area.changed
    edit!(4, 4, "e"; kind = :typing)
    edit!(5, 5, " "; kind = :typing)                # a space ends the word, and is undone with it
    edit!(6, 6, "f"; kind = :typing)
    @test text_of(area) == "abcde f" && length(area.undo) == 2
    FrontPane._undo!(area)
    @test text_of(area) == "abcde " && area.caret == 6
    FrontPane._undo!(area)
    @test text_of(area) == "abc" && area.caret == 3 && isempty(area.undo)
    FrontPane._undo!(area)                          # nothing left to undo
    @test text_of(area) == "abc"
    FrontPane._redo!(area)
    FrontPane._redo!(area)
    @test text_of(area) == "abcde f" && area.caret == 7 && isempty(area.redo)
    FrontPane._redo!(area)
    @test text_of(area) == "abcde f"
    # An edit forgets what was undone.
    FrontPane._undo!(area)
    edit!(0, 3, "X")
    @test text_of(area) == "Xde " && isempty(area.redo)
    FrontPane._undo!(area)
    @test text_of(area) == "abcde " && (area.anchor, area.caret) == (6, 6)
    # Backspaces in a row are one step, and so are deletes; not the two together.
    area = TextArea("abcdef")
    area.caret = area.anchor = 6
    edit!(5, 6, ""; kind = :backspace)
    edit!(4, 5, ""; kind = :backspace)
    edit!(0, 1, ""; kind = :delete)
    edit!(0, 1, ""; kind = :delete)
    @test text_of(area) == "cd" && length(area.undo) == 2
    FrontPane._undo!(area)
    @test text_of(area) == "abcd"
    FrontPane._undo!(area)
    @test text_of(area) == "abcdef" && area.caret == 6
    # An edit that changes nothing is not one. Text set from outside has no history.
    @test !edit!(2, 2, "") && length(area.redo) == 2 && isempty(area.undo)
    edit!(0, 0, "x")
    set_text!(area, "new")
    @test isempty(area.undo) && isempty(area.redo) && area.history_bytes == 0
    # The history is of the bytes: if they were changed under it, it is forgotten, not applied.
    edit!(0, 0, "x")
    area.bytes[1] = UInt8('y')
    FrontPane._undo!(area)
    @test text_of(area) == "ynew" && isempty(area.undo)
end

@testset "text area: wrapping" begin
    window = headless(size = (200, 100))
    font, key = window.gui.font, FrontPane.font_size_key(14)
    width_of(text) = FrontPane.layout_text(Returns(nothing), font, text, key)
    area = TextArea()
    # The rows that `text` is wrapped into, `width` wide.
    function wrap(text, width)
        set_text!(area, text)
        FrontPane._set_wrapping!(area, font, key, Float64(width), true)
        starts = copy(FrontPane._piece_rows!(area, 1))
        return [text[starts[i]:prevind(text, i < length(starts) ? starts[i + 1] : ncodeunits(text) + 1)]
                for i in eachindex(starts)]
    end
    ten = width_of("0123456789") + 0.5
    @test wrap("", ten) == [""] && wrap("abc", ten) == ["abc"] && wrap("0123456789", ten) == ["0123456789"]
    @test wrap("aaa bbb ccc ddd", ten) == ["aaa bbb ", "ccc ddd"]
    # Spaces at the end of a row hang past the width: no row starts with them.
    @test wrap("aaaaa bbbb      cc", ten) == ["aaaaa bbbb      ", "cc"]
    @test wrap("0123456789 x", ten) == ["0123456789 ", "x"]
    @test wrap("          ", ten / 2) == ["          "]
    # A word too long for a row is broken where the row is full.
    @test wrap("0123456789abcdefghijKLM", ten) == ["0123456789", "abcdefghij", "KLM"]
    @test wrap("ab 0123456789abc", ten) == ["ab ", "0123456789", "abc"]
    @test wrap("aéaéaéaéaéaé", ten) == ["aéaéaéaéaé", "aé"]
    # A row always has a character, however narrow it is; and no width, no wrapping.
    @test wrap("abc", 1) == ["a", "b", "c"] && wrap("abc def", 0) == ["abc def"]
    # A tab is room between words like a space.
    @test wrap("aaaa\tbbbbbbbb", ten) == ["aaaa\t", "bbbbbbbb"]
    # Chinese, Japanese and Korean text is broken between characters, but not
    # before a closing mark or after an opening one.
    three = width_of("日本語") + 0.5
    @test wrap("日本語日本語日", three) == ["日本語", "日本語", "日"]
    @test wrap("日本語。日本", three) == ["日本", "語。日", "本"]
    @test wrap("日本「語日本", three) == ["日本", "「語日", "本"]
    # Every row fits, its trailing spaces aside, and the rows are the text.
    text = join(rand(Random.Xoshiro(1), ["a", "bb", "cccc", " ", "  ", "é", "日本", "\t", "x"^30], 600))
    for width in (ten / 3, ten, 3.3 * ten)
        rows = wrap(text, width)
        @test join(rows) == text
        @test all(row -> width_of(String(rstrip(row, [' ', '\t']))) <= width || length(row) == 1, rows)
        @test all(row -> !startswith(row, ' '), rows[2:end])
    end
    # Another width, and what was wrapped is wrapped again.
    @test length(wrap("aaa bbb ccc ddd", ten)) == 2 && length(wrap("aaa bbb ccc ddd", 2 * ten)) == 1
    close(window)
end

# A window with one text area in it, `rect` in pixels, and what the tests
# ask of it.
mutable struct AreaTest
    window::Window
    area::TextArea
    rect::PixelRect
    editable::Bool
    line_numbers::Bool
    indent_with_tab::Bool
    wrap::Bool
    scrollbar::Symbol
    overscroll::Bool
end

function area_test(text; size = (320, 240), rect = PixelRect(20, 20, 280, 200), editable = true,
                   line_numbers = false, indent_with_tab = false, wrap = true, scrollbar = :auto,
                   overscroll = false)
    window = headless(; size)
    window.gui.double_click_time = 0            # no double clicks unless a test asks for them
    t = AreaTest(window, TextArea(text), rect, editable, line_numbers, indent_with_tab, wrap, scrollbar,
                 overscroll)
    draw!(t)                                    # the mouse finds what the last frame drew
    return t
end

function draw!(t::AreaTest)
    window = t.window
    return gui_frame(window) do
        rect = relative_rect(window, t.rect)
        t.editable ? text_area!(window, ID(1), rect, t.area; t.line_numbers, t.wrap, t.scrollbar, t.overscroll,
                                t.indent_with_tab) :
                     selectable_text!(window, ID(1), rect, t.area; t.line_numbers, t.wrap, t.scrollbar,
                                      t.overscroll)
    end
end

parts_of(t::AreaTest) = FrontPane._text_area_layout!(t.window, t.rect, t.area; t.line_numbers, t.wrap,
                                                      t.scrollbar, t.overscroll)

# How many characters of the test font fit in a row.
columns_of(t::AreaTest) = (parts = parts_of(t); floor(Int, parts.view.width / parts.digit))

# The pixel in the middle of the character after `column` characters of the
# `row`th row in view, both from 0.
function point_at(t::AreaTest, row, column)
    parts = parts_of(t)
    return parts.view.x + (column + 0.5) * parts.digit, parts.view.y + (row + 0.5) * parts.line
end

# Click before the character at `column` of row `row`: the left half of it.
function click_at!(t::AreaTest, row, column)
    x, y = point_at(t, row, column)
    click!(t.window, x - 0.3 * parts_of(t).digit, y)
    return draw!(t)
end

function keys!(t::AreaTest, key; holding = (), times = 1)
    for _ in 1:times
        feed_key!(t.window, key; holding)
    end
    return draw!(t)
end

type!(t::AreaTest, text) = (feed_text!(t.window, text); draw!(t))

# Where the top of the view is, in rows of the text.
top_of(area::TextArea) = FrontPane._rows_before(area, area.top_piece) + area.top_row

@testset "text area: typing and the caret" begin
    t = area_test("abc\ndef")
    area, window = t.area, t.window
    result = draw!(t)
    @test result isa WidgetResult{Bool} && !result[] && !result.in_edit && !result.edit_done
    @test !wants_keyboard(window) && window.text_input === nothing
    type!(t, "ignored")                         # no focus: typing goes nowhere
    @test text_of(area) == "abc\ndef"
    feed_mouse_position!(window, point_at(t, 0, 1)...)
    draw!(t)
    @test window.cursor === Cursors.text

    result = click_at!(t, 0, 1)                 # focus, with the caret where it was clicked
    @test result.in_edit && !result[] && area.caret == 1 && area.anchor == 1 && wants_keyboard(window)
    caret = window.text_input
    @test caret isa PixelRect && caret.height == parts_of(t).line
    @test caret.x ≈ parts_of(t).view.x + parts_of(t).digit && caret.y == parts_of(t).view.y
    result = type!(t, "Xé日")
    @test result[] && result.in_edit && !result.edit_done && text_of(area) == "aXé日bc\ndef" && area.caret == 7
    @test window.text_input.x > caret.x
    @test !draw!(t)[]                           # changed in that frame, not in this one

    # A click past the end of a row is at its end, and one below the text at the end of the text.
    click_at!(t, 0, 20)
    @test area.caret == 9
    click_at!(t, 1, 20)
    @test area.caret == 13
    click_at!(t, 1, 1)
    @test area.caret == 11
    click_at!(t, 6, 1)
    @test area.caret == 13
    @test window.text_input.y == parts_of(t).view.y + parts_of(t).line

    # Enter starts a new line and keeps the focus; Backspace takes it away again.
    result = keys!(t, Buttons.key_enter)
    @test text_of(area) == "aXé日bc\ndef\n" && area.lines == 3 && area.caret == 14 && result.in_edit
    type!(t, "g")
    keys!(t, Buttons.key_kp_enter)
    @test text_of(area) == "aXé日bc\ndef\ng\n" && window.gui.focus == ID(1)
    keys!(t, Buttons.key_backspace; times = 2)
    @test text_of(area) == "aXé日bc\ndef\n"
    keys!(t, Buttons.key_backspace)
    @test text_of(area) == "aXé日bc\ndef" && area.lines == 2

    # The arrows, by characters, and over a line break as over one.
    keys!(t, Buttons.key_left; times = 4)
    @test area.caret == 9
    keys!(t, Buttons.key_left; times = 3)
    @test area.caret == 4                       # before 日, which is three bytes
    keys!(t, Buttons.key_right; times = 5)
    @test area.caret == 11
    keys!(t, Buttons.key_delete)
    @test text_of(area) == "aXé日bc\ndf"
    keys!(t, Buttons.key_left; times = 2)
    keys!(t, Buttons.key_delete)                # the line break
    @test text_of(area) == "aXé日bcdf" && area.lines == 1
    keys!(t, Buttons.key_left; times = 20)
    @test area.caret == 0
    keys!(t, Buttons.key_right; times = 20)
    @test area.caret == 11

    # Keys and text are applied in the order they came.
    set_text!(area, "aXb")
    feed_key!(window, Buttons.key_home)
    feed_text!(window, "<")
    feed_key!(window, Buttons.key_end)
    feed_text!(window, ">")
    draw!(t)
    @test text_of(area) == "<aXb>"

    # Escape leaves it, and the edit is done; so does a click elsewhere.
    result = keys!(t, Buttons.key_escape)
    @test !result.in_edit && result.edit_done && !result[] && !wants_keyboard(window)
    @test !draw!(t).edit_done
    click_at!(t, 0, 0)
    click!(window, 5, 5)
    result = draw!(t)
    @test !result.in_edit && !result.edit_done  # nothing was changed this time
    close(window)
end

@testset "text area: line breaks" begin
    # "\r\n" is one thing to the caret, to Backspace and to Delete.
    t = area_test("ab\r\ncd")
    area = t.area
    click_at!(t, 1, 0)
    @test area.caret == 4
    keys!(t, Buttons.key_left)
    @test area.caret == 2
    keys!(t, Buttons.key_right)
    @test area.caret == 4
    keys!(t, Buttons.key_backspace)
    @test text_of(area) == "abcd" && area.caret == 2
    keys!(t, Buttons.key_z; holding = COMMAND)
    @test text_of(area) == "ab\r\ncd"
    keys!(t, Buttons.key_left)
    keys!(t, Buttons.key_delete)
    @test text_of(area) == "abcd"
    keys!(t, Buttons.key_z; holding = COMMAND)

    # Enter types the kind of line break that the text has there.
    keys!(t, Buttons.key_enter)
    @test text_of(area) == "ab\r\n\r\ncd" && area.caret == 4
    keys!(t, Buttons.key_end; holding = COMMAND)
    keys!(t, Buttons.key_enter)                 # the last line has none: as the line before
    @test text_of(area) == "ab\r\n\r\ncd\r\n"
    set_text!(area, "ab\ncd")
    keys!(t, Buttons.key_home; holding = COMMAND)
    keys!(t, Buttons.key_enter)
    @test text_of(area) == "\nab\ncd"
    set_text!(area, "")
    keys!(t, Buttons.key_enter)
    @test text_of(area) == "\n"

    # A new line is indented like the one it comes from, as far as the caret.
    set_text!(area, "    if x\n\tdone")
    click_at!(t, 0, 8)
    keys!(t, Buttons.key_enter)
    type!(t, "y")
    @test text_of(area) == "    if x\n    y\n\tdone"
    click_at!(t, 2, 20)
    keys!(t, Buttons.key_enter)
    @test text_of(area) == "    if x\n    y\n\tdone\n\t"
    click_at!(t, 0, 2)                          # inside the indentation: only what is before the caret
    keys!(t, Buttons.key_enter)
    @test text_of(area) == "  \n    if x\n    y\n\tdone\n\t" && area.caret == 5

    # What is typed, pasted or dropped keeps its line breaks and tabs, and no other control characters.
    set_text!(area, "")
    type!(t, "a\0b\tc\x7f\r\nd\e")
    @test text_of(area) == "ab\tc\r\nd" && area.lines == 2
    close(t.window)
end

@testset "text area: rows" begin
    # Rows of ten characters: the view is made to fit them.
    t = area_test("")
    parts = parts_of(t)
    t.rect = PixelRect(20, 20, t.rect.width - parts.view.width + 10.5 * parts.digit, 200)
    @test columns_of(t) == 10
    area, window = t.area, t.window
    set_text!(area, "aaaa bbbb cccc dddd\n0123456789abcde\n\nzz")
    draw!(t)
    @test rows_of(area) == ["aaaa bbbb ", "cccc dddd", "0123456789", "abcde", "", "zz"]
    @test area.total_rows == 6 && area.lines == 4

    # Where a line is wrapped, the end of one row and the start of the next
    # are the same place in the text: a click, Home and End tell them apart.
    click_at!(t, 2, 10)
    @test area.caret == 30 && area.caret_ends_row
    @test window.text_input.y == parts.view.y + 2 * parts.line
    click_at!(t, 3, 0)
    @test area.caret == 30 && !area.caret_ends_row
    @test window.text_input.y == parts.view.y + 3 * parts.line && window.text_input.x ≈ parts_of(t).view.x
    keys!(t, Buttons.key_end)
    @test area.caret == 35
    keys!(t, Buttons.key_home)
    @test area.caret == 30 && !area.caret_ends_row
    keys!(t, Buttons.key_up)
    @test area.caret == 20
    keys!(t, Buttons.key_end)
    @test area.caret == 30 && area.caret_ends_row && window.text_input.y == parts.view.y + 2 * parts.line
    keys!(t, Buttons.key_right)                 # on from the end of the row: into the next
    @test area.caret == 31
    # The end of a row that ends with spaces is after them, where the caret stays in sight.
    click_at!(t, 0, 2)
    keys!(t, Buttons.key_end)
    @test area.caret == 10 && area.caret_ends_row
    @test window.text_input.x <= parts_of(t).view.x + parts_of(t).view.width
    keys!(t, Buttons.key_home)
    @test area.caret == 0

    # Up and Down keep to the column they started from, over shorter rows.
    click_at!(t, 0, 7)
    @test area.caret == 7
    keys!(t, Buttons.key_down)
    @test area.caret == 17
    keys!(t, Buttons.key_down)
    @test area.caret == 27
    keys!(t, Buttons.key_down)
    @test area.caret == 35                      # "abcde" is shorter
    keys!(t, Buttons.key_down)
    @test area.caret == 36                      # the empty line
    keys!(t, Buttons.key_down)
    @test area.caret == 39
    keys!(t, Buttons.key_down)                  # the last row: no further
    @test area.caret == 39
    keys!(t, Buttons.key_up; times = 3)
    @test area.caret == 27                      # back in the column
    keys!(t, Buttons.key_up; times = 5)         # up from the first row: to the start of the text
    @test area.caret == 0
    keys!(t, Buttons.key_down)
    @test area.caret == 17                      # and still in the column
    keys!(t, Buttons.key_left)                  # another key, another column
    keys!(t, Buttons.key_down)
    @test area.caret == 26

    # The ends of the text.
    keys!(t, Buttons.key_end; holding = COMMAND)
    @test area.caret == 39
    keys!(t, Buttons.key_home; holding = (COMMAND, Buttons.key_left_shift))
    @test area.caret == 0 && area.anchor == 39
    close(window)
end

@testset "text area: selection and the clipboard" begin
    t = area_test("one two  three\nfour five\n\nsix")
    area, window = t.area, t.window
    shift = Buttons.key_left_shift
    click_at!(t, 0, 4)
    keys!(t, Buttons.key_right; holding = shift, times = 3)
    @test selected_of(area) == "two" && area.anchor == 4 && area.caret == 7
    # Without Shift, an arrow goes to the end of the selection it points at.
    keys!(t, Buttons.key_left)
    @test area.caret == 4 && area.anchor == 4
    keys!(t, Buttons.key_right; holding = shift, times = 3)
    keys!(t, Buttons.key_right)
    @test area.caret == 7 && area.anchor == 7
    # By words.
    keys!(t, Buttons.key_right; holding = WORDS)
    @test area.caret == 14
    keys!(t, Buttons.key_left; holding = (WORDS, shift), times = 2)
    @test selected_of(area) == "two  three"
    keys!(t, Buttons.key_right; holding = WORDS)
    keys!(t, Buttons.key_right; holding = WORDS)    # over the line break
    @test area.caret == 19
    keys!(t, Buttons.key_backspace; holding = WORDS)
    @test text_of(area) == "one two  three\n five\n\nsix"
    keys!(t, Buttons.key_delete; holding = WORDS)
    @test text_of(area) == "one two  three\n\n\nsix"
    keys!(t, Buttons.key_z; holding = COMMAND, times = 2)
    @test text_of(area) == "one two  three\nfour five\n\nsix"

    # Lines, with Shift and Down; typing replaces what is selected.
    click_at!(t, 0, 4)
    keys!(t, Buttons.key_down; holding = shift)
    @test selected_of(area) == "two  three\nfour"
    type!(t, "X")
    @test text_of(area) == "one X five\n\nsix" && area.caret == 5 && area.anchor == 5

    # Select all, copy, cut and paste.
    keys!(t, Buttons.key_a; holding = COMMAND)
    @test (area.anchor, area.caret) == (0, 15)
    set_clipboard!(window, "")
    keys!(t, Buttons.key_c; holding = COMMAND)
    @test get_clipboard(window) == "one X five\n\nsix" && text_of(area) == "one X five\n\nsix"
    click_at!(t, 0, 0)
    keys!(t, Buttons.key_right; holding = shift, times = 4)
    result = keys!(t, Buttons.key_x; holding = COMMAND)
    @test get_clipboard(window) == "one " && text_of(area) == "X five\n\nsix" && result[]
    keys!(t, Buttons.key_end; holding = COMMAND)
    keys!(t, Buttons.key_v; holding = COMMAND, times = 2)
    @test text_of(area) == "X five\n\nsixone one " && area.caret == 19
    keys!(t, Buttons.key_c; holding = COMMAND)  # nothing selected: the clipboard is left alone
    @test get_clipboard(window) == "one "
    set_clipboard!(window, "a\r\nb\0\tc")
    keys!(t, Buttons.key_a; holding = COMMAND)
    keys!(t, Buttons.key_v; holding = COMMAND)
    @test text_of(area) == "a\r\nb\tc" && area.lines == 2

    # Shift and a click select from where the caret was.
    set_text!(area, "one two  three\nfour five\n\nsix")
    click_at!(t, 0, 4)
    x, y = point_at(t, 1, 4)
    feed_button!(window, shift, true)
    click!(window, x - 1, y)
    feed_button!(window, shift, false)
    draw!(t)
    @test selected_of(area) == "two  three\nfour"

    # Dragging selects, and goes on outside the text area.
    press!(window, (point_at(t, 0, 4) .- (2, 0))...)
    draw!(t)
    feed_mouse_position!(window, (point_at(t, 1, 9) .- (2, 0))...)
    draw!(t)
    @test selected_of(area) == "two  three\nfour five" && area.anchor == 4
    feed_mouse_position!(window, 2, point_at(t, 1, 0)[2])
    draw!(t)
    @test selected_of(area) == "two  three\n" && area.caret == 15
    release!(window)
    draw!(t)
    feed_mouse_position!(window, point_at(t, 3, 2)...)     # released: the mouse only moves
    draw!(t)
    @test selected_of(area) == "two  three\n"

    # A double click selects a word, a triple click the line with its line break.
    window.gui.double_click_time = 400_000_000
    feed_time!(window, 1_000_000_000)
    x, y = point_at(t, 1, 6)
    click!(window, x, y)
    click!(window, x, y)
    draw!(t)
    @test selected_of(area) == "five"
    click!(window, x, y)
    draw!(t)
    @test selected_of(area) == "four five\n"
    feed_time!(window, 1_000_000_000)
    x, y = point_at(t, 3, 1)
    for _ in 1:3
        click!(window, x, y)
    end
    draw!(t)
    @test selected_of(area) == "six"            # the last line has no line break
    close(window)
end

@testset "text area: undo and the application's shortcuts" begin
    t = area_test("")
    area, window = t.area, t.window
    shortcuts = 0
    frame!() = gui_frame(window) do
        shortcuts += shortcut_pressed(window, Buttons.key_z; command = true) +
                     shortcut_pressed(window, Buttons.key_y; command = true) +
                     shortcut_pressed(window, Buttons.key_z; command = true, shift = true)
        text_area!(window, ID(1), relative_rect(window, t.rect), area)
        text_field!(window, ID(2), placed(window, 20, 225, 100, 14), "")
    end
    undo!() = (feed_key!(window, Buttons.key_z; holding = COMMAND); frame!())
    redo!() = (feed_key!(window, Buttons.key_z; holding = (COMMAND, Buttons.key_left_shift)); frame!())
    frame!()
    # Without the focus on a text area, undo is the application's to do.
    undo!()
    @test shortcuts == 1
    click!(window, point_at(t, 0, 0)...)
    frame!()
    for character in "one two"
        feed_text!(window, string(character))
        frame!()
    end
    feed_key!(window, Buttons.key_enter)
    frame!()
    feed_text!(window, "three")
    frame!()
    @test text_of(area) == "one two\nthree"
    undo!()
    @test text_of(area) == "one two\n"
    undo!()
    @test text_of(area) == "one two"
    undo!()
    @test text_of(area) == "one "               # a word at a time
    redo!()
    @test text_of(area) == "one two"
    feed_key!(window, Buttons.key_y; holding = COMMAND)
    frame!()
    @test text_of(area) == "one two\n"
    undo!(); undo!(); undo!()
    @test text_of(area) == ""
    undo!()                                     # nothing left: still not the application's
    @test text_of(area) == "" && shortcuts == 1
    redo!(); redo!(); redo!(); redo!(); redo!()
    @test text_of(area) == "one two\nthree" && shortcuts == 1
    # Moving the caret ends the word that is being typed.
    feed_text!(window, "a")
    feed_key!(window, Buttons.key_left)
    feed_key!(window, Buttons.key_right)
    feed_text!(window, "b")
    frame!()
    undo!()
    @test text_of(area) == "one two\nthreea"
    # A text field has no undo: with the focus there, it is the application's again.
    click!(window, 60, 232)
    frame!()
    @test window.gui.focus == ID(2)
    undo!()
    @test text_of(area) == "one two\nthreea" && shortcuts == 2
    redo!()
    @test shortcuts == 3
    close(window)

    # Text that is only read has no undo either, and leaves it to the application.
    t = area_test("abc"; editable = false)
    shortcuts = 0
    read_frame!() = gui_frame(t.window) do
        shortcuts += shortcut_pressed(t.window, Buttons.key_z; command = true)
        selectable_text!(t.window, ID(1), relative_rect(t.window, t.rect), t.area)
    end
    read_frame!()
    click!(t.window, point_at(t, 0, 0)...)
    read_frame!()
    feed_key!(t.window, Buttons.key_z; holding = COMMAND)
    read_frame!()
    @test shortcuts == 1 && t.window.gui.focus == ID(1)
    close(t.window)
end

@testset "text area: indenting with Tab" begin
    t = area_test("a\nbb\n\n  c"; indent_with_tab = true)
    area, window = t.area, t.window
    shift = Buttons.key_left_shift
    click_at!(t, 0, 1)
    keys!(t, Buttons.key_tab)                   # at the caret: spaces up to the next stop
    @test text_of(area) == "a   \nbb\n\n  c" && area.caret == 4 && window.gui.focus == ID(1)
    keys!(t, Buttons.key_tab)
    @test text_of(area) == "a       \nbb\n\n  c"
    keys!(t, Buttons.key_z; holding = COMMAND, times = 2)
    @test text_of(area) == "a\nbb\n\n  c"
    # Shift+Tab takes the indentation of the caret's line away.
    click_at!(t, 3, 3)
    keys!(t, Buttons.key_tab; holding = shift)
    @test text_of(area) == "a\nbb\n\nc" && area.caret == 7
    keys!(t, Buttons.key_tab; holding = shift)  # none left
    @test text_of(area) == "a\nbb\n\nc"
    keys!(t, Buttons.key_z; holding = COMMAND)
    @test text_of(area) == "a\nbb\n\n  c" && area.caret == 9

    # With lines selected, each that is not empty is indented, in one step.
    click_at!(t, 0, 1)
    keys!(t, Buttons.key_down; holding = shift, times = 3)
    @test selected_of(area) == "\nbb\n\n "
    keys!(t, Buttons.key_tab)
    @test text_of(area) == "    a\n    bb\n\n      c" && selected_of(area) == "\n    bb\n\n     "
    keys!(t, Buttons.key_tab; holding = shift)
    @test text_of(area) == "a\nbb\n\n  c" && selected_of(area) == "\nbb\n\n "
    keys!(t, Buttons.key_tab; holding = shift)
    @test text_of(area) == "a\nbb\n\nc" && selected_of(area) == "\nbb\n\n"
    keys!(t, Buttons.key_z; holding = COMMAND, times = 3)
    @test text_of(area) == "a\nbb\n\n  c"
    # A selection that ends at the start of a line does not take that line in. A tab is taken as a whole.
    set_text!(area, "a\n\tb\nc")
    keys!(t, Buttons.key_home; holding = COMMAND)
    keys!(t, Buttons.key_down; holding = shift, times = 2)
    keys!(t, Buttons.key_tab)
    @test text_of(area) == "    a\n    \tb\nc"
    keys!(t, Buttons.key_tab; holding = shift, times = 2)
    @test text_of(area) == "a\nb\nc" && selected_of(area) == "a\nb\n"
    # Ctrl+Tab moves the focus on, which Tab no longer does.
    with_button!() = gui_frame(window) do
        result = text_area!(window, ID(1), relative_rect(window, t.rect), t.area; t.indent_with_tab)
        button!(window, ID(2), placed(window, 20, 225, 60, 14), "Go")
        return result
    end
    with_button!()
    feed_key!(window, Buttons.key_tab; holding = Buttons.key_left_control)
    @test !with_button!().in_edit && window.gui.focus == ID(2)

    # Without it, Tab is for moving the focus, as everywhere.
    t.indent_with_tab = false
    set_text!(area, "a")
    click_at!(t, 0, 0)
    with_button!()
    feed_key!(window, Buttons.key_tab)
    @test !with_button!().in_edit && window.gui.focus == ID(2) && text_of(area) == "a"
    close(window)
end

@testset "text area: scrolling" begin
    t = area_test(join(("line $i" for i in 1:200), "\n"))
    area, window = t.area, t.window
    parts = parts_of(t)
    rows = parts.view.height / parts.line
    draw!(t)
    @test rows_of(area)[1:2] == ["line 1", "line 2"] && length(area.shown) == ceil(Int, rows) && !area.at_end
    @test top_of(area) == 0

    # The wheel, three rows a notch, while the mouse is over it; it is not the application's then.
    scroll = (0.0, 0.0)
    wheel!(notches) = (feed_scroll!(window, 0, notches); gui_frame(window) do
        scroll = scrolled(window)
        text_area!(window, ID(1), relative_rect(window, t.rect), area)
    end)
    feed_mouse_position!(window, 5, 5)
    wheel!(-2)
    @test top_of(area) == 0 && scroll == (0.0, -2.0)
    feed_mouse_position!(window, point_at(t, 2, 2)...)
    wheel!(-2)
    @test top_of(area) == 6 && rows_of(area)[1] == "line 7" && scroll == (0.0, 0.0)
    wheel!(0.5)
    @test top_of(area) == 4.5 && rows_of(area)[1] == "line 5"
    wheel!(100)                                 # not past the top
    @test top_of(area) == 0
    wheel!(-1000)                               # nor past the end
    @test top_of(area) == 200 - rows && area.at_end && last(rows_of(area)) == "line 200"
    wheel!(1000)

    # The scroll bar: dragging its thumb to the bottom shows the end; a press below it scrolls a page.
    bar = parts.bar
    x = bar.x + bar.width / 2
    press!(window, x, bar.y + 3)
    draw!(t)
    @test area.caret == 0 && window.gui.focus == ID(1)      # it takes the focus, not the caret
    feed_mouse_position!(window, x, bar.y + bar.height + 50)
    draw!(t)
    @test area.at_end && last(rows_of(area)) == "line 200" && area.caret == 0
    feed_mouse_position!(window, x, bar.y - 50)
    draw!(t)
    @test top_of(area) == 0
    release!(window)
    draw!(t)
    click!(window, x, bar.y + bar.height - 3)
    draw!(t)
    @test top_of(area) ≈ rows
    click!(window, x, bar.y + 3)
    draw!(t)
    @test top_of(area) == 0

    # Keys that move the caret bring it into view; scrolling leaves it where it is.
    click_at!(t, 0, 0)
    keys!(t, Buttons.key_page_down)
    page = floor(Int, rows) - 1
    @test FrontPane._line_number(area, FrontPane._piece_at(area, area.caret)) == 1 + page
    keys!(t, Buttons.key_page_down)
    @test FrontPane._line_number(area, FrontPane._piece_at(area, area.caret)) == 1 + 2 * page
    index, _ = FrontPane._caret_in_view(area)
    @test index > 0 && area.shown[index].y + 1 <= rows + 1.0e-9    # the whole row of the caret is in view
    keys!(t, Buttons.key_page_up; times = 2)
    @test area.caret == 0 && top_of(area) == 0
    keys!(t, Buttons.key_end; holding = COMMAND)
    @test area.caret == area.length && area.at_end
    wheel!(1000)
    @test area.caret == area.length && top_of(area) == 0 && FrontPane._caret_in_view(area)[1] == 0
    type!(t, "!")                               # typing brings it back
    @test area.at_end && endswith(text_of(area), "line 200!")
    keys!(t, Buttons.key_home; holding = COMMAND)
    @test top_of(area) == 0
    keys!(t, Buttons.key_down; times = 30)
    @test FrontPane._caret_in_view(area)[1] > 0 && top_of(area) > 0

    # Dragging past the bottom scrolls, and selects as it goes.
    wheel!(1000)
    press!(window, point_at(t, 1, 0)...)
    draw!(t)
    feed_mouse_position!(window, point_at(t, 1, 3)[1], t.rect.y + t.rect.height + 40)
    for _ in 1:5
        feed_time!(window, 100_000_000)
        draw!(t)
    end
    release!(window)
    draw!(t)
    @test top_of(area) > 3 && area.anchor < 10 && area.caret > 100

    # A text that fits does not scroll, and one that shrinks is brought back into view.
    set_text!(area, "a\nb")
    wheel!(-5)
    @test top_of(area) == 0 && area.at_end && rows_of(area) == ["a", "b"]
    close(window)
end

@testset "text area: scroll bars" begin
    # While the text fits there is no bar, and the rows are as wide as that leaves them.
    t = area_test("one\ntwo")
    area, window = t.area, t.window
    parts = parts_of(t)
    with_bar = FrontPane._text_area_parts(window, t.rect, area, false; down = true, across = false)
    rows = floor(Int, parts.view.height / parts.line)
    @test parts.bar.width == 0 && with_bar.bar.width > 0
    @test parts.view.width == with_bar.view.width + with_bar.bar.width == area.view_width
    @test parts.column.x + parts.column.width == with_bar.bar.x + with_bar.bar.width
    # The wheel is not its own then: it is the application's.
    scroll = (0.0, 0.0)
    wheel!(notches) = (feed_scroll!(window, 0, notches); gui_frame(window) do
        scroll = scrolled(window)
        text_area!(window, ID(1), relative_rect(window, t.rect), area; t.scrollbar)
    end)
    feed_mouse_position!(window, point_at(t, 1, 1)...)
    wheel!(-2)
    @test scroll == (0.0, -2.0) && top_of(area) == 0
    # As many rows as fit, and it has none; one more, and it has the bar; one fewer again, and it has not.
    set_text!(area, join(("line $i" for i in 1:rows), "\n"))
    draw!(t)
    @test parts_of(t).bar.width == 0 && area.at_end && top_of(area) == 0 && length(area.shown) == rows
    click_at!(t, 0, 0)
    keys!(t, Buttons.key_end; holding = COMMAND)
    keys!(t, Buttons.key_enter)
    draw!(t)
    @test area.view_width == with_bar.view.width && parts_of(t).bar.width > 0 && area.at_end
    wheel!(-2)
    @test scroll == (0.0, 0.0)                  # its own again
    keys!(t, Buttons.key_backspace)
    draw!(t)
    @test area.view_width == parts.view.width && parts_of(t).bar.width == 0 && top_of(area) == 0

    # Whether it has the bar goes by the rows of the whole width, not by whether it had the bar: text
    # that fits without the bar, and would not beside it, has none, whatever was there before.
    wide = floor(Int, parts.view.width / parts.digit)
    @test floor(Int, with_bar.view.width / parts.digit) < wide
    fitting = join(fill("x"^wide, rows), "\n")
    set_text!(area, fitting)
    draw!(t)
    @test parts_of(t).bar.width == 0 && length(area.shown) == area.total_rows == rows
    set_text!(area, fitting * "\nmore")
    draw!(t)
    @test parts_of(t).bar.width > 0 && area.total_rows == 2 * rows + 1
    set_text!(area, fitting)
    draw!(t)
    @test parts_of(t).bar.width == 0 && length(area.shown) == area.total_rows == rows
    # With the bar, the rows of the whole width are counted once, not in every frame.
    set_text!(area, "x"^(2 * wide) * "\n" * join(fill("x"^wide, rows - 1), "\n"))
    draw!(t)
    @test parts_of(t).bar.width > 0 && area.counted_rows == rows + 1 && area.total_rows > rows
    @test area.counted_for == (area.revision, area.size_key, parts.view.width, rows)
    draw!(t)
    begin_drawing!(window)
    rect = relative_rect(window, t.rect)
    allocated = @allocated text_area!(window, ID(1), rect, area)
    end_drawing!(window)
    @test allocated == 0

    # Always, and never: the wheel and the keys scroll without one.
    t.scrollbar = :always
    set_text!(area, "one\ntwo")
    draw!(t)
    @test parts_of(t).bar == with_bar.bar && area.view_width == with_bar.view.width
    t.scrollbar = :never
    set_text!(area, join(("line $i" for i in 1:200), "\n"))
    draw!(t)
    @test parts_of(t).bar.width == 0 && area.view_width == parts.view.width && !area.at_end
    wheel!(-2)
    @test top_of(area) == 6 && scroll == (0.0, 0.0)
    keys!(t, Buttons.key_end; holding = COMMAND)
    @test area.at_end && last(rows_of(area)) == "line 200"
    close(window)

    # Rows that are not wrapped have each bar when they go past the view that way.
    t = area_test("short\nlines"; wrap = false)
    area, window = t.area, t.window
    parts = parts_of(t)
    rows = floor(Int, parts.view.height / parts.line)
    @test parts.bar.width == 0 && parts.bottom_bar.height == 0
    set_text!(area, "x"^200 * "\nshort")
    draw!(t)
    across = parts_of(t)
    @test across.bar.width == 0 && across.bottom_bar.height > 0 && across.bottom_bar.width == parts.column.width
    set_text!(area, join(("line $i" for i in 1:200), "\n"))
    draw!(t)
    @test parts_of(t).bar.width > 0 && parts_of(t).bottom_bar.height == 0
    # The bar at the bottom takes a row from the lines, which then need the one on the right.
    t.rect = PixelRect(20, 20, 280, t.rect.height - parts.view.height + rows * parts.line + 3)
    set_text!(area, join(("line $i" for i in 1:rows), "\n"))
    draw!(t)
    @test parts_of(t).bar.width == 0 && parts_of(t).bottom_bar.height == 0 && area.at_end
    set_text!(area, "x"^200 * "\n" * join(("line $i" for i in 2:rows), "\n"))
    draw!(t)
    @test parts_of(t).bar.width > 0 && parts_of(t).bottom_bar.height > 0 && !area.at_end
    t.scrollbar = :never
    draw!(t)
    @test parts_of(t).bar.width == 0 && parts_of(t).bottom_bar.height == 0 && area.at_end
    t.scrollbar = :always
    set_text!(area, "short")
    draw!(t)
    @test parts_of(t).bar.width > 0 && parts_of(t).bottom_bar.height > 0
    close(window)

    # In a scroll area, the wheel over text that fits scrolls the area.
    window = headless(size = (320, 240))
    area = TextArea("one\ntwo")
    offset = 0.0
    frame!() = gui_frame(window) do
        offset = scroll!(window, ID(2), Rect(0, 0, 1, 1), offset) do rows
            selectable_text!(window, ID(1), row!(rows, 0.5), area)
            label!(window, row!(rows, 2.0), "below")
        end
    end
    frame!()
    feed_mouse_position!(window, 100, 60)
    frame!()
    feed_scroll!(window, 0, -1)
    frame!()
    @test offset > 0 && top_of(area) == 0
    set_text!(area, join(("line $i" for i in 1:200), "\n"))
    offset = 0.0
    frame!()
    frame!()
    feed_scroll!(window, 0, -1)
    frame!()
    @test offset == 0 && top_of(area) == 3
    @test_throws ArgumentError selectable_text!(window, ID(3), Rect(0, 0, 1, 1), area; scrollbar = :sometimes)
    close(window)
end

@testset "text area: scrolling past the ends" begin
    t = area_test(join(("line $i" for i in 1:200), "\n"); overscroll = true)
    area, window = t.area, t.window
    parts = parts_of(t)
    rows = parts.view.height / parts.line
    room = rows - 1
    wheel!(notches) = (feed_scroll!(window, 0, notches); draw!(t))
    # It starts at the top, as any text area does.
    @test top_of(area) == 0 && rows_of(area)[1:2] == ["line 1", "line 2"] && parts.bar.width > 0
    # Down, until the first row is at the bottom of the view; and up, until the last is at the top.
    feed_mouse_position!(window, point_at(t, 2, 2)...)
    wheel!(1)
    @test top_of(area) == -3 && area.shown[1].y == 3 && rows_of(area)[1] == "line 1" && !area.at_end
    wheel!(1000)
    @test top_of(area) ≈ -room && rows_of(area) == ["line 1"] && area.shown[1].y ≈ room
    wheel!(-1)
    @test top_of(area) ≈ 3 - room && rows_of(area)[1] == "line 1"
    wheel!(-1000)
    @test top_of(area) == 199 && rows_of(area) == ["line 200"] && area.shown[1].y == 0 && area.at_end
    wheel!(0.5)
    @test top_of(area) == 197.5 && area.at_end

    # The bar goes all the way: its thumb at the bottom is the last row at the top.
    wheel!(-1000)
    bar = parts.bar
    x = bar.x + bar.width / 2
    press!(window, x, bar.y + bar.height - 3)
    draw!(t)
    @test top_of(area) == 199
    feed_mouse_position!(window, x, bar.y - 50)
    draw!(t)
    @test top_of(area) ≈ -room && rows_of(area) == ["line 1"]
    feed_mouse_position!(window, x, bar.y + bar.height + 50)
    draw!(t)
    @test top_of(area) ≈ 199 && rows_of(area) == ["line 200"]
    release!(window)
    draw!(t)
    feed_mouse_position!(window, point_at(t, 2, 2)...)
    draw!(t)

    # The caret is brought into view, and no farther: to the top of the text at the top of the
    # view, and its end at the bottom.
    keys!(t, Buttons.key_home; holding = COMMAND)
    @test area.caret == 0 && top_of(area) == 0
    keys!(t, Buttons.key_end; holding = COMMAND)
    @test area.caret == area.length && top_of(area) ≈ 200 - rows && area.at_end
    # One that is in view moves nothing.
    wheel!(-1)
    keys!(t, Buttons.key_left)
    @test top_of(area) ≈ 203 - rows
    type!(t, "!")
    @test top_of(area) ≈ 203 - rows && endswith(text_of(area), "line 20!0")

    # Dragging a selection past an edge scrolls as far as the end of the text there, and not past it.
    keys!(t, Buttons.key_home; holding = COMMAND)
    feed_mouse_position!(window, point_at(t, 2, 2)...)
    wheel!(-2)
    @test top_of(area) == 6
    press!(window, point_at(t, 1, 0)...)
    draw!(t)
    feed_mouse_position!(window, point_at(t, 1, 3)[1], t.rect.y - 40)
    for _ in 1:8
        feed_time!(window, 100_000_000)
        draw!(t)
    end
    @test top_of(area) == 0 && area.caret == 0
    release!(window)
    draw!(t)
    keys!(t, Buttons.key_end; holding = COMMAND)
    press!(window, point_at(t, 1, 0)...)
    draw!(t)
    feed_mouse_position!(window, point_at(t, 1, 3)[1], t.rect.y + t.rect.height + 40)
    for _ in 1:8
        feed_time!(window, 100_000_000)
        draw!(t)
    end
    @test top_of(area) ≈ 200 - rows && area.caret == area.length
    release!(window)
    draw!(t)
    # ... and scrolled past an end already, it is left there.
    feed_mouse_position!(window, point_at(t, 2, 2)...)
    draw!(t)
    wheel!(1000)
    @test top_of(area) ≈ -room
    press!(window, point_at(t, floor(Int, room), 0)...)
    draw!(t)
    feed_mouse_position!(window, point_at(t, 1, 3)[1], t.rect.y - 40)
    for _ in 1:3
        feed_time!(window, 100_000_000)
        draw!(t)
    end
    release!(window)
    draw!(t)
    @test top_of(area) ≈ -room && area.caret == 0

    # A text that fits scrolls too, and has the bar for it. The wheel is its own.
    set_text!(area, "a\nb")
    feed_mouse_position!(window, point_at(t, 2, 2)...)
    draw!(t)
    draw!(t)
    @test parts_of(t).bar.width > 0
    scroll = (0.0, 0.0)
    feed_scroll!(window, 0, -1000)
    gui_frame(window) do
        scroll = scrolled(window)
        text_area!(window, ID(1), relative_rect(window, t.rect), area; overscroll = true)
    end
    @test scroll == (0.0, 0.0) && top_of(area) == 1 && rows_of(area) == ["b"]
    wheel!(1000)
    @test top_of(area) ≈ -room && rows_of(area) == ["a"]
    # Without it again, the text is brought back within the view.
    t.overscroll = false
    draw!(t)
    @test top_of(area) == 0 && rows_of(area) == ["a", "b"]
    draw!(t)
    @test parts_of(t).bar.width == 0
    # A view one row high has nowhere to scroll a text of one row to.
    t.overscroll = true
    t.rect = PixelRect(20, 20, 280, t.rect.height - parts.view.height + parts.line)
    set_text!(area, "a")
    draw!(t)
    @test parts_of(t).bar.width == 0 && parts_of(t).view.height == parts.line
    wheel!(-5)
    @test top_of(area) == 0 && rows_of(area) == ["a"]
    close(window)

    # While its end is in view, what is added stays in view: at the bottom, once it no longer fits.
    t = area_test(""; editable = false, overscroll = true)
    area, window = t.area, t.window
    rows = parts_of(t).view.height / parts_of(t).line
    for i in 1:50
        append_text!(area, "entry $i\n")
        draw!(t)
    end
    @test area.at_end && rows_of(area)[end - 1] == "entry 50" && top_of(area) ≈ 51 - rows
    # With room under the end for what is added, nothing moves.
    feed_mouse_position!(window, point_at(t, 2, 2)...)
    feed_scroll!(window, 0, -1)
    draw!(t)
    @test top_of(area) ≈ 54 - rows && area.at_end
    append_text!(area, "entry 51\n")
    draw!(t)
    @test top_of(area) ≈ 54 - rows && area.at_end && "entry 51" in rows_of(area)
    for i in 52:60
        append_text!(area, "entry $i\n")
    end
    draw!(t)
    @test top_of(area) ≈ 61 - rows && area.at_end && rows_of(area)[end - 1] == "entry 60"
    close(window)
end

@testset "text area: as high as its text" begin
    text = "one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen"
    t = area_test(text)
    area, window = t.area, t.window
    box = relative_rect(window, PixelRect(20, 20, 150, 0))
    # Draw it as high as it is told to be, with `given` for both.
    function fit!(; given...)
        height = text_area_height(window, area, box; given...)
        t.rect = pixel_rect(window, Rect(box.x, box.y, box.width, height))
        draw!(t)
        return parts_of(t)
    end
    parts = fit!()
    line = parts.line
    count = area.total_rows
    # All of it is in view, with a pixel to spare, and nothing to scroll.
    @test count == length(area.shown) > 2 && area.at_end && top_of(area) == 0 && parts.bar.width == 0
    @test parts.view.height == count * line + 1
    @test join(rows_of(area)) == text
    # It is what a text area that has not been drawn yet is told too.
    @test text_area_height(window, TextArea(text), box) == relative_rect(window, t.rect).height
    # Any lower, and it does not fit.
    t.rect = PixelRect(t.rect.x, t.rect.y, t.rect.width, t.rect.height - 2)
    draw!(t)
    @test parts_of(t).bar.width > 0
    # Wherever its edges fall between pixels.
    for y in (20.5, 21.5, 22.5, 23.25), x in (20.5, 21.5)
        box = relative_rect(window, PixelRect(x, y, 151, 0))
        fitted = fit!()
        @test area.at_end && top_of(area) == 0 && fitted.bar.width == 0 && length(area.shown) == area.total_rows
    end
    box = relative_rect(window, PixelRect(20, 20, 150, 0))

    # At least `min_rows`, and at most `max_rows`, past which it scrolls.
    @test fit!(min_rows = count + 3).view.height == (count + 3) * line + 1 && area.at_end && parts_of(t).bar.width == 0
    scrolled_parts = fit!(max_rows = count - 1)
    @test scrolled_parts.view.height == (count - 1) * line + 1 && scrolled_parts.bar.width > 0 && !area.at_end
    @test fit!(min_rows = 2, max_rows = count + 3).view.height == count * line + 1
    @test fit!(min_rows = count + 1, max_rows = 1).view.height == (count + 1) * line + 1
    t.scrollbar = :never
    @test fit!(max_rows = count - 1, scrollbar = :never).bar.width == 0 && !area.at_end
    # With the bar always there, the rows are those of the width beside it.
    t.scrollbar = :always
    fitted = fit!(scrollbar = :always)
    @test fitted.bar.width > 0 && area.at_end && top_of(area) == 0 && length(area.shown) == area.total_rows
    @test fitted.view.height == area.total_rows * line + 1
    t.scrollbar = :auto
    # Line numbers take width, and so rows.
    t.line_numbers = true
    fitted = fit!(line_numbers = true)
    @test fitted.gutter.width > 0 && fitted.bar.width == 0 && area.at_end && top_of(area) == 0
    @test fitted.view.height == area.total_rows * line + 1 && area.total_rows > count
    t.line_numbers = false

    # It grows with what is typed.
    set_text!(area, "")
    @test fit!(max_rows = 4).view.height == line + 1
    click_at!(t, 0, 0)
    for typed in 2:4
        keys!(t, Buttons.key_enter)
        @test fit!(max_rows = 4).view.height == typed * line + 1 && area.at_end && top_of(area) == 0
        @test parts_of(t).bar.width == 0
    end
    keys!(t, Buttons.key_enter)
    @test fit!(max_rows = 4).view.height == 4 * line + 1 && parts_of(t).bar.width > 0

    # Not wrapped, its rows are its lines, with the bar at the bottom if they are wider than it.
    t.wrap = false
    set_text!(area, "a\nb\nc")
    fitted = fit!(wrap = false)
    @test fitted.view.height == 3 * line + 1 && fitted.bar.width == 0 && fitted.bottom_bar.height == 0
    set_text!(area, text)
    fitted = fit!(wrap = false)
    @test fitted.view.height == line + 1 && fitted.bar.width == 0 && fitted.bottom_bar.height > 0 && area.at_end
    high = t.rect.height
    t.scrollbar = :never
    @test fit!(wrap = false, scrollbar = :never).view.height == line + 1
    @test t.rect.height == high - fitted.bottom_bar.height
    t.scrollbar = :auto
    t.wrap = true

    # A long text is counted as far as `max_rows`, and no farther.
    set_text!(area, join(("line $i of a text that is long" for i in 1:200_000), "\n"))
    height = text_area_height(window, area, box; max_rows = 5)
    @test height == text_area_height(window, TextArea("a\nb\nc\nd\ne"), box)
    @test length(area.wrapped) <= 5

    @test_throws ArgumentError text_area_height(window, area, box; scrollbar = :sometimes)
    @test_throws ArgumentError text_area_height(window, area, box; min_rows = -1)
    @test_throws ArgumentError text_area_height(window, area, box; max_rows = NaN)
    close(window)
end

@testset "text area: a long text" begin
    # Only what is in view is wrapped, wherever it is in the text.
    t = area_test(join(("line $i " * "and more words "^(i % 9) for i in 1:200_000), "\n"); line_numbers = true)
    area, window = t.area, t.window
    draw!(t)
    @test area.lines == 200_000 && 0 < length(area.wrapped) <= 20
    click_at!(t, 0, 0)
    keys!(t, Buttons.key_end; holding = COMMAND)
    @test area.at_end && area.caret == area.length && length(area.wrapped) <= 60
    @test occursin("line 200000 and", join(rows_of(area)))
    type!(t, "\nx")
    @test area.lines == 200_001 && last(rows_of(area)) == "x"
    # The scroll bar goes by an estimate of the rows, which is of the right size.
    @test 0.5 < area.total_rows / 620_000 < 2
    parts = parts_of(t)
    press!(window, parts.bar.x + 2, parts.bar.y + parts.bar.height - 3)
    draw!(t)
    feed_mouse_position!(window, parts.bar.x + 2, parts.bar.y + parts.bar.height / 2)
    draw!(t)
    release!(window)
    draw!(t)
    @test 80_000 < FrontPane._line_number(area, area.top_piece) < 120_000
    # A frame in which nothing happens allocates nothing.
    draw!(t)
    begin_drawing!(window)
    rect = relative_rect(window, t.rect)
    allocated = @allocated text_area!(window, ID(1), rect, area; line_numbers = true)
    end_drawing!(window)
    @test allocated == 0
    close(window)

    # One line of megabytes is like any other text.
    t = area_test("lorem ipsum dolor sit amet "^100_000)
    area, window = t.area, t.window
    draw!(t)
    @test area.lines == 1 && length(area.wrapped) <= 3 && FrontPane._piece_count(area) > 600
    click_at!(t, 1, 0)
    @test 0 < area.caret < 100
    keys!(t, Buttons.key_end; holding = COMMAND)
    type!(t, "END")
    @test area.at_end && endswith(last(rows_of(area)), "END") && length(area.wrapped) <= 12
    keys!(t, Buttons.key_up; times = 3)
    keys!(t, Buttons.key_home; holding = (COMMAND, Buttons.key_left_shift))
    @test area.caret == 0 && top_of(area) == 0
    type!(t, "x")
    @test area.length < 200 && knows_its_text(area)
    keys!(t, Buttons.key_z; holding = COMMAND)
    @test area.length == 2_700_003 && knows_its_text(area)
    close(window)
end

@testset "text area: line numbers" begin
    t = area_test("one\ntwo"; line_numbers = true)
    area, window = t.area, t.window
    plain = area_test("one\ntwo")
    @test parts_of(t).gutter.width > 0 && parts_of(plain).gutter.width == 0
    @test parts_of(t).view.x > parts_of(plain).view.x
    @test parts_of(t).view.width + parts_of(t).gutter.width ≈ parts_of(plain).view.width
    # There is room for two digits from the start, and for more when they are needed.
    narrow = parts_of(t).gutter.width
    set_text!(area, "x\n"^98)
    @test parts_of(t).gutter.width == narrow
    set_text!(area, "x\n"^99)
    @test parts_of(t).gutter.width ≈ narrow + parts_of(t).digit
    # The numbers are drawn left of the text, beside the first row of each line only.
    set_text!(area, "one\n" * "long "^12 * "\nthree")
    draw!(t)
    @test length(rows_of(area)) == 5 && startswith(rows_of(area)[4], "long")
    parts = parts_of(t)
    image = screenshot(window)
    background = image[round(Int, parts.view.y + 7 * parts.line), round(Int, parts.gutter.x + 3)]
    in_gutter(row) = image[round(Int, parts.view.y + row * parts.line) + 1:round(Int, parts.view.y + (row + 1) * parts.line),
                           round(Int, parts.gutter.x) + 1:round(Int, parts.gutter.x + parts.gutter.width) - 2]
    @test any(!=(background), in_gutter(0)) && any(!=(background), in_gutter(1))
    @test all(==(background), in_gutter(2)) && all(==(background), in_gutter(3))
    @test rows_of(area)[end] == "three" && any(!=(background), in_gutter(4)) && all(==(background), in_gutter(5))
    close(window)
    close(plain.window)
end

@testset "text area: line spacing" begin
    t = area_test(join(("line $i" for i in 1:100), "\n"))
    area, window = t.area, t.window
    style = window.gui.style
    font_line = font_metrics(window.gui.font, font_px(window)).line_height
    # Unless it is assigned, a fifth more than the font's line height.
    @test style.line_spacing == 1.2 && parts_of(t).line == round(1.2 * font_line) > font_line
    @test Style().line_spacing == 1.2
    # At 1, rows are as high as the font's lines, with the text at their top.
    style.line_spacing = 1
    @test parts_of(t).line == font_line && parts_of(t).text_top == 0
    draw!(t)
    rows = length(area.shown)
    image = screenshot(window)

    # Rows are that many times as high, a whole number of pixels, with the text in the middle.
    style.line_spacing = 1.5
    parts = parts_of(t)
    @test parts.line == round(1.5 * font_line) && parts.text_top == round((parts.line - font_line) / 2)
    draw!(t)
    @test length(area.shown) == ceil(Int, parts.view.height / parts.line) < rows
    spaced = screenshot(window)
    row(image, top) = image[round(Int, top) + 1:round(Int, top + font_line),
                            round(Int, parts.view.x) + 1:round(Int, parts.view.x + 7 * parts.digit)]
    @test row(spaced, parts.view.y + parts.text_top) == row(image, parts.view.y)       # "line 1", lower
    @test row(spaced, parts.view.y + parts.line + parts.text_top) == row(image, parts.view.y + font_line)
    # The mouse, the caret and the keys go by the rows as they are drawn.
    click_at!(t, 2, 3)
    @test area.caret == 17 && window.text_input.y == parts.view.y + 2 * parts.line
    @test window.text_input.height == parts.line
    keys!(t, Buttons.key_down)
    @test area.caret == 24 && window.text_input.y == parts.view.y + 3 * parts.line
    keys!(t, Buttons.key_page_down)
    @test FrontPane._line_number(area, FrontPane._piece_at(area, area.caret)) == 4 + floor(Int, parts.view.height / parts.line) - 1
    feed_mouse_position!(window, point_at(t, 1, 1)...)
    feed_scroll!(window, 0, -1)
    top = top_of(area)
    draw!(t)
    @test top_of(area) == top + 3

    # Less than a line apart, and what is not a spacing at all.
    style.line_spacing = 0.8
    @test parts_of(t).line == round(0.8 * font_line) && parts_of(t).text_top < 0
    draw!(t)
    for spacing in (0.0, -2.0, NaN, Inf)
        style.line_spacing = spacing
        @test parts_of(t).line >= 1 && isfinite(parts_of(t).line)
        draw!(t)
    end
    close(window)
end

@testset "text area: without wrapping" begin
    digits = "0123456789"^12
    t = area_test("short\n" * digits * "\nend\n" * join(("line $i" for i in 4:60), "\n"); wrap = false)
    area, window = t.area, t.window
    parts = parts_of(t)
    view, digit, line = parts.view, parts.digit, parts.line
    wrapped = FrontPane._text_area_parts(window, t.rect, area, false; down = true, across = false)
    # A second bar, under the rows, as high as the other is wide; with wrapping there is none.
    @test wrapped.bottom_bar.height == 0 && parts.bottom_bar.height == parts.bar.width > 0
    @test parts.bottom_bar.width == parts.column.width && view.height == wrapped.view.height - parts.bottom_bar.height
    @test parts.bar.height == wrapped.bar.height - parts.bottom_bar.height
    # Every line is a row, however long.
    @test rows_of(area)[1:3] == ["short", digits, "end"] && area.total_rows == area.lines == 60
    @test area.scroll_x == 0 && FrontPane._rows_width(area, digit) == 122 * digit
    limit = 122 * digit - view.width
    unscrolled = screenshot(window)

    # The caret is kept in view, with a little of the row beyond it.
    click_at!(t, 1, 3)
    @test area.caret == 9 && area.scroll_x == 0
    keys!(t, Buttons.key_end)
    @test area.caret == 126 && area.scroll_x == limit
    @test window.text_input.x == view.x + 120 * digit - round(limit) < view.x + view.width
    keys!(t, Buttons.key_left; times = 100)
    @test area.caret == 26 && area.scroll_x == 18 * digit      # two characters are left of it
    keys!(t, Buttons.key_right; times = 50)
    @test area.scroll_x == 72 * digit - view.width             # and two right of it
    # A click is at the character under it, scrolled as the rows are.
    click_at!(t, 1, 5)
    @test area.caret == 6 + round(Int, (area.scroll_x + 5.2 * digit) / digit)
    keys!(t, Buttons.key_home)
    @test area.caret == 6 && area.scroll_x == 0
    keys!(t, Buttons.key_down)                  # a shorter row: back to where it can be seen
    keys!(t, Buttons.key_end)
    @test area.caret == 130 && area.scroll_x == 0

    # What is drawn is the rows, that far to the left: these repeat every ten characters.
    row(image) = image[round(Int, view.y + line) + 1:round(Int, view.y + 2 * line),
                       round(Int, view.x) + 1:round(Int, view.x + 20 * digit)]
    area.scroll_x = 10 * digit
    draw!(t)
    @test row(screenshot(window)) == row(unscrolled)
    area.scroll_x = 3 * digit
    draw!(t)
    @test row(screenshot(window)) != row(unscrolled)

    # The wheel sideways, and the wheel with Shift, as far as three rows are high; not past the ends.
    area.scroll_x = 0
    feed_mouse_position!(window, point_at(t, 2, 2)...)
    feed_scroll!(window, 1, 0)
    draw!(t)
    @test area.scroll_x == 3 * line && top_of(area) == 0
    feed_scroll!(window, -10, 0)
    draw!(t)
    @test area.scroll_x == 0
    feed_button!(window, Buttons.key_left_shift, true)
    feed_scroll!(window, 0, -2)
    feed_button!(window, Buttons.key_left_shift, false)
    draw!(t)
    @test area.scroll_x == 6 * line && top_of(area) == 0
    feed_scroll!(window, 1000, -1)
    draw!(t)
    @test area.scroll_x == limit && top_of(area) == 3
    feed_scroll!(window, 0, 1)
    draw!(t)
    @test area.scroll_x == limit && top_of(area) == 0

    # The bar at the bottom: its thumb is dragged, and a press beside it scrolls a page.
    bar = parts.bottom_bar
    y = bar.y + bar.height / 2
    feed_mouse_position!(window, bar.x + bar.width - 3, y)
    draw!(t)
    @test window.cursor !== Cursors.text
    caret = area.caret
    press!(window, bar.x + bar.width - 3, y)
    draw!(t)
    @test area.held_bar === :across && area.caret == caret
    feed_mouse_position!(window, bar.x - 50, y)
    draw!(t)
    @test area.scroll_x == 0
    feed_mouse_position!(window, bar.x + bar.width + 50, y)
    draw!(t)
    @test area.scroll_x == limit
    feed_mouse_position!(window, bar.x - 50, y)
    release!(window)
    draw!(t)
    @test area.scroll_x == 0
    click!(window, bar.x + bar.width - 3, y)
    draw!(t)
    @test area.scroll_x == view.width
    click!(window, bar.x + 3, y)
    draw!(t)
    @test area.scroll_x == 0
    # The other bar is still for the rows.
    press!(window, parts.bar.x + 3, parts.bar.y + 3)
    draw!(t)
    feed_mouse_position!(window, parts.bar.x + 3, parts.bar.y + parts.bar.height + 50)
    draw!(t)
    release!(window)
    draw!(t)
    @test area.at_end && area.scroll_x == 0 && area.held_bar === :down
    feed_scroll!(window, 0, 1000)
    feed_mouse_position!(window, point_at(t, 2, 2)...)
    draw!(t)

    # Dragging past the right edge scrolls that way, and selects as it goes; and back.
    press!(window, (point_at(t, 1, 2) .- (2, 0))...)
    draw!(t)
    feed_mouse_position!(window, t.rect.x + t.rect.width + 30, point_at(t, 1, 0)[2])
    for _ in 1:5
        feed_time!(window, 100_000_000)
        draw!(t)
    end
    @test area.scroll_x > 10 * digit && area.anchor == 8 && area.caret > 8 + columns_of(t)
    feed_mouse_position!(window, t.rect.x - 200, point_at(t, 1, 0)[2])
    for _ in 1:20
        feed_time!(window, 100_000_000)
        draw!(t)
    end
    release!(window)
    draw!(t)
    @test area.scroll_x == 0 && area.caret == 6 && selected_of(area) == "01"

    # A row that is wider than its bytes let on, as one of tabs is, can be scrolled to its end too.
    set_text!(area, "\t"^40 * "x\nshort")
    draw!(t)
    view = parts_of(t).view                     # wider: two lines need no bar on the right
    @test parts_of(t).bar.width == 0 && view.width == parts.view.width + parts.bar.width
    @test area.scroll_x == 0 && FrontPane._rows_width(area, digit) == 162 * digit
    click_at!(t, 0, 1)
    keys!(t, Buttons.key_end)
    @test area.caret == 41 && area.scroll_x == 162 * digit - view.width

    # A line of many pieces is one row all the same: they are side by side, and only
    # those in view are laid out, or even measured.
    long = "a"^5000 * "b"^5000 * "c"^3000
    set_text!(area, "first\n" * long * "\nlast")
    draw!(t)
    @test area.total_rows == area.lines == 3 && FrontPane._piece_count(area) == 6
    @test length.(rows_of(area)) == [5, 4096, 4] && area.widths == [5 * digit, 4096 * digit, -1, -1, -1, 4 * digit]
    @test FrontPane._rows_width(area, digit) == 13_002 * digit
    keys!(t, Buttons.key_home; holding = COMMAND)
    keys!(t, Buttons.key_down)
    @test area.caret == 6
    keys!(t, Buttons.key_end)                   # of the line, which is of the row
    @test area.caret == 13_006 && !area.caret_ends_row && area.scroll_x == 13_002 * digit - view.width
    @test area.widths[2:5] == [4096, 4096, 4096, 712] .* digit
    @test window.text_input.x == view.x + 13_000 * digit - round(area.scroll_x)
    @test [(row.piece, row.x) for row in area.shown] == [(1, 0.0), (5, 12_288 * digit), (6, 0.0)]
    @test rows_of(area) == ["first", "c"^712, "last"]
    # Up and Down keep the caret as far right as it was, across lines that end before that.
    keys!(t, Buttons.key_up)
    @test area.caret == 5
    keys!(t, Buttons.key_down)
    @test area.caret == 13_006
    keys!(t, Buttons.key_down)
    @test area.caret == length(area.bytes)
    # Where two pieces meet, both are in view, and the text goes on across them.
    keys!(t, Buttons.key_up)
    keys!(t, Buttons.key_left; times = 4808)
    @test area.caret == 8198 == FrontPane._piece_start(area, 4) && area.scroll_x == 8190 * digit
    @test [(row.piece, row.x) for row in area.shown] == [(1, 0.0), (3, 4096 * digit), (4, 8192 * digit), (6, 0.0)]
    @test window.text_input.x == view.x + 2 * digit
    before = screenshot(window)
    click_at!(t, 1, 0)                          # in the piece before
    @test area.caret == 8196 && area.scroll_x == 8190 * digit
    keys!(t, Buttons.key_right; holding = (Buttons.key_left_shift,), times = 8)
    @test area.caret == 8204 && selected_of(area) == "b"^8 && screenshot(window) != before
    # The selection is drawn across the two: eight characters wide, with nothing between.
    top_of_row = round(Int, view.y + line) + 1
    selected = findall(before[top_of_row, :] .!= screenshot(window)[top_of_row, :])
    @test first(selected) == round(Int, view.x) + 1 && selected == first(selected):last(selected) &&
          8 * digit <= length(selected) <= 8 * digit + 1        # with the caret after it
    # Typing in it leaves the pieces before as they were, measured.
    measured = copy(area.widths)
    type!(t, "é")
    @test knows_its_text(area) && area.changed && area.total_rows == 3 && area.caret == 8198
    @test area.widths[1:2] == measured[1:2] && area.widths[3] == 4095 * digit
    # The line numbers are of the lines, whichever of their pieces is in view.
    close(window)
    t = area_test(join((long for _ in 1:40), "\n"); wrap = false, line_numbers = true)
    area, window = t.area, t.window
    @test area.lines == area.total_rows == 40 && FrontPane._piece_count(area) == 160
    click_at!(t, 1, 1)
    keys!(t, Buttons.key_end)
    in_view = length(area.shown)
    @test in_view >= 5 && [row.piece for row in area.shown] == 4 .* (1:in_view)
    gutter(row) = (parts = parts_of(t); screenshot(window)[
        round(Int, parts.view.y + row * parts.line) + 1:round(Int, parts.view.y + (row + 1) * parts.line),
        round(Int, parts.gutter.x) + 1:round(Int, parts.gutter.x + parts.gutter.width - 2)])
    @test all(row -> any(!=(gutter(row)[1, 1]), gutter(row)), 0:3)
    @test gutter(0) != gutter(1) && gutter(1) != gutter(2)
    # Scrolling down goes by lines, over the pieces of each.
    feed_mouse_position!(window, point_at(t, 1, 1)...)
    feed_scroll!(window, 0, -1)
    draw!(t)
    @test area.top_piece == 13 && top_of(area) == 3 && [row.piece for row in area.shown] == 4 .* (4:in_view + 3)
    keys!(t, Buttons.key_page_down)                 # a row less than the view is high
    whole_rows = floor(Int, parts_of(t).view.height / parts_of(t).line)
    @test area.caret == 13_001 * (whole_rows + 1) - 1
    # Through edits of every kind, what is known of the text stays right, with a row for each line.
    Random.seed!(7)
    right = true
    for step in 1:200
        from = FrontPane._caret_offset(area, rand(0:area.length))
        to = FrontPane._caret_offset(area, min(area.length, from + rand((0, 1, 5, 6000))))
        FrontPane._edit!(area, min(from, to), max(from, to),
                         codeunits(rand(("", "a", " ", "\n", "é", "x"^5000, "w w "^2000, "\r\n"))))
        right &= knows_its_text(area) && area.rows == .!area.continues && area.total_rows == area.lines
        step % 20 == 0 && draw!(t)
    end
    @test right
    t.wrap = true
    area = t.area

    # With wrapping again, nothing is scrolled sideways.
    draw!(t)
    @test area.scroll_x == 0 && length(rows_of(area)) > 3 && all(<=(columns_of(t) + 1), length.(rows_of(area)))
    feed_scroll!(window, 5, 0)
    draw!(t)
    @test area.scroll_x == 0
    close(window)

    # Text that is only read is scrolled the same way.
    t = area_test("short\n" * digits; editable = false, wrap = false, line_numbers = true)
    click_at!(t, 1, 3)
    keys!(t, Buttons.key_end)
    @test t.area.caret == 126 && t.area.scroll_x > 0 && text_of(t.area) == "short\n" * digits
    close(t.window)
end

@testset "text area: composing, drops and use" begin
    t = area_test("abc def")
    area, window = t.area, t.window
    click_at!(t, 0, 3)
    caret = window.text_input
    # What an input method is composing is shown at the caret and is not in the text.
    feed_composition!(window, "にほ")
    result = draw!(t)
    @test text_of(area) == "abc def" && !result[] && rows_of(area) == ["abcにほ def"]
    @test window.text_input.x > caret.x && area.caret == 3
    feed_composition!(window, "")
    feed_text!(window, "日")
    @test draw!(t)[] && text_of(area) == "abc日 def" && rows_of(area) == ["abc日 def"]
    # It replaces what is selected, and is dropped with the focus.
    keys!(t, Buttons.key_left; holding = Buttons.key_left_shift)
    feed_composition!(window, "か")
    draw!(t)
    @test text_of(area) == "abc def" && rows_of(area) == ["abcか def"]
    keys!(t, Buttons.key_escape)
    @test text_of(area) == "abc def" && rows_of(area) == ["abc def"] && area.composing == ""

    # Dropped text goes in where it is dropped, and gives it the focus.
    @test window.gui.focus != ID(1)
    x, y = point_at(t, 0, 4)
    feed_drop!(window, "X\nY", x - 3, y)
    result = draw!(t)
    @test text_of(area) == "abc X\nYdef" && area.caret == 7 && result[] && result.in_edit
    feed_drop!(window, "!", ID(1))
    draw!(t)
    @test length(text_of(area)) == 11 && occursin('!', text_of(area))
    close(window)

    # `use_text_area!` puts a text in place of what is there, as the user might, and can be undone.
    t = area_test("old")
    area, window = t.area, t.window
    draw!(t)
    use_text_area!(window, ID(1), "new\ntext")
    result = draw!(t)
    @test text_of(area) == "new\ntext" && result[] && result.edit_done && !result.in_edit
    @test !draw!(t).edit_done
    click_at!(t, 0, 0)
    keys!(t, Buttons.key_z; holding = COMMAND)
    @test text_of(area) == "old"
    @test_throws ArgumentError use_text_area!(window, ID(7), "x")
    # Text that is only read is not used.
    t.editable = false
    draw!(t)
    use_text_area!(window, ID(1), "x")
    @test_throws ArgumentError draw!(t)
    close(window)
end

@testset "selectable text" begin
    t = area_test("one two\nthree"; editable = false)
    area, window = t.area, t.window
    @test draw!(t) === nothing
    click_at!(t, 0, 4)
    @test window.gui.focus == ID(1) && area.caret == 4
    # It is not typed in, and asks for no text input; nothing changes it.
    type!(t, "x")
    keys!(t, Buttons.key_backspace)
    keys!(t, Buttons.key_delete)
    set_clipboard!(window, "pasted")
    keys!(t, Buttons.key_v; holding = COMMAND)
    keys!(t, Buttons.key_x; holding = COMMAND)
    feed_drop!(window, "dropped", point_at(t, 0, 1)...)
    draw!(t)
    @test text_of(area) == "one two\nthree" && window.text_input === nothing && !area.changed
    @test wants_keyboard(window)
    # The caret moves and selects, and what is selected is copied.
    keys!(t, Buttons.key_right; holding = (WORDS, Buttons.key_left_shift))
    keys!(t, Buttons.key_c; holding = COMMAND)
    @test get_clipboard(window) == "two"
    keys!(t, Buttons.key_a; holding = COMMAND)
    keys!(t, Buttons.key_x; holding = COMMAND)  # cutting is not for it
    @test get_clipboard(window) == "two"
    keys!(t, Buttons.key_c; holding = COMMAND)
    @test get_clipboard(window) == "one two\nthree"
    # Enter leaves it, as it leaves a text field.
    keys!(t, Buttons.key_enter)
    @test window.gui.focus != ID(1) && text_of(area) == "one two\nthree"

    # While its end is in view, what is added to it stays in view.
    set_text!(area, "")
    draw!(t)
    rows = parts_of(t).view.height / parts_of(t).line
    for i in 1:50
        append_text!(area, "entry $i\n")
        draw!(t)
    end
    @test area.at_end && rows_of(area)[end - 1] == "entry 50" && top_of(area) == 51 - rows
    # Scrolled away from the end, it stays where it is.
    feed_mouse_position!(window, point_at(t, 2, 2)...)
    feed_scroll!(window, 0, 4)
    draw!(t)
    top = top_of(area)
    append_text!(area, "entry 51\n")
    draw!(t)
    @test top_of(area) == top == 39 - rows && !area.at_end
    feed_scroll!(window, 0, -5)
    draw!(t)
    append_text!(area, "entry 52\n")
    draw!(t)
    @test area.at_end && rows_of(area)[end - 1] == "entry 52"
    close(window)
end

@testset "text area: what is not its own" begin
    # A `TextArea` given to another widget is an error, as is another widget's ID.
    t = area_test("abc")
    window = t.window
    draw!(t)
    @test_throws ArgumentError text_area!(window, ID(1), placed(window, 0, 0, 10, 10), t.area)   # not drawing
    # Bytes changed from outside, against what `TextArea` asks, are at least gone through again.
    append!(t.area.bytes, codeunits("\ndef\nghi"))
    draw!(t)
    @test t.area.lines == 3 && rows_of(t.area) == ["abc", "def", "ghi"]
    empty!(t.area.bytes)
    t.area.caret = 5
    draw!(t)
    @test t.area.lines == 1 && rows_of(t.area) == [""] && t.area.caret == 0
    # Too small to hold anything, it is still drawn.
    t.rect = PixelRect(20, 20, 3, 2)
    set_text!(t.area, "abc def")
    draw!(t)
    t.rect = PixelRect(20, 20, 0, 0)
    t.line_numbers = true
    draw!(t)
    @test text_of(t.area) == "abc def"
    # Two views of one text, and a text that goes from one widget to another.
    t.rect = PixelRect(20, 20, 280, 200)
    gui_frame(window) do
        text_area!(window, ID(1), placed(window, 20, 20, 130, 200), t.area)
        selectable_text!(window, ID(2), placed(window, 160, 20, 130, 200), t.area; line_numbers = true)
    end
    @test text_of(t.area) == "abc def"
    close(window)
end

@testset "text area: clusters" begin
    # A letter with two combining marks on it, five bytes, is one place to the caret.
    t = area_test("aé̂b\r\nc")
    area, window = t.area, t.window
    shift = Buttons.key_left_shift
    digit = parts_of(t).digit
    click_at!(t, 0, 0)
    keys!(t, Buttons.key_right; times = 2)
    @test area.caret == 6
    keys!(t, Buttons.key_left)
    @test area.caret == 1
    keys!(t, Buttons.key_right; holding = shift)
    @test selected_of(area) == "é̂"
    @test [FrontPane._caret_offset(area, offset) for offset in 0:9] == [0, 1, 1, 1, 1, 1, 6, 7, 7, 9]

    # The mouse: a click on the right half of the letter is after its marks,
    # and dragging over the letter selects them with it.
    x, y = point_at(t, 0, 1)
    click!(window, x + 0.3 * digit, y)
    draw!(t)
    @test area.caret == 6 && area.anchor == 6
    press!(window, x - 0.3 * digit, y)
    draw!(t)
    feed_mouse_position!(window, x + 0.3 * digit, y)
    draw!(t)
    release!(window)
    draw!(t)
    @test selected_of(area) == "é̂"
    # A double click: the marks are of the word.
    window.gui.double_click_time = 400_000_000
    feed_time!(window, 1_000_000_000)
    click!(window, x, y)
    click!(window, x, y)
    draw!(t)
    @test selected_of(area) == "aé̂b"
    window.gui.double_click_time = 0
    feed_time!(window, 3_000_000_000)

    # Delete takes the letter with its marks; Backspace one mark at a time.
    click_at!(t, 0, 1)
    keys!(t, Buttons.key_delete)
    @test text_of(area) == "ab\r\nc" && area.caret == 1
    keys!(t, Buttons.key_z; holding = COMMAND)
    @test text_of(area) == "aé̂b\r\nc"
    click_at!(t, 0, 1)
    keys!(t, Buttons.key_right)
    keys!(t, Buttons.key_backspace)
    @test text_of(area) == "aéb\r\nc" && area.caret == 4
    keys!(t, Buttons.key_backspace)
    @test text_of(area) == "aeb\r\nc" && area.caret == 2

    # In a long line they are found in the piece they are in. What the
    # layout draws one after the other is not one: the two characters of a flag.
    set_text!(area, "x"^5000 * "é" * "y"^5000)
    @test FrontPane._offset_after(area, 5000) == 5003 && FrontPane._offset_before(area, 5003) == 5000
    @test FrontPane._caret_offset(area, 5001) == 5000 && FrontPane._offset_before(area, 10003) == 10002
    set_text!(area, "\U1F1EB\U1F1F7")
    @test FrontPane._offset_after(area, 0) == 4 && FrontPane._caret_offset(area, 2) == 0
    # A mark with no letter before it has a place of its own.
    set_text!(area, "\u0301a")
    @test FrontPane._offset_after(area, 0) == 2 && FrontPane._caret_offset(area, 2) == 2
    # A text area that was never drawn has no font: every character is one.
    fresh = TextArea("e\u0301\r\nx")
    @test FrontPane._offset_after(fresh, 0) == 1 && FrontPane._offset_after(fresh, 3) == 5
    @test FrontPane._caret_offset(fresh, 4) == 3 && FrontPane._caret_offset(fresh, 2) == 1
    close(window)
end
