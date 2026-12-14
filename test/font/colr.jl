# Color glyphs of 'COLR' version 1: Google's fonts of test glyphs, which have
# every kind of paint, and Noto Color Emoji.

using FrontPane: GlyphBitmaps, render_glyphs!

const COLR1_DATA = read(colr1_path("test_glyphs-glyf_colr_1.ttf"))
const COLR1 = Font(COLR1_DATA).faces[1]
const COLR1_NO_CLIPS_DATA = read(colr1_path("test_glyphs-glyf_colr_1_no_cliplist.ttf"))
const COLR1_NO_CLIPS = Font(COLR1_NO_CLIPS_DATA).faces[1]
const NOTO_COLR1 = Font(noto_colr1_path()).faces[1]

# The glyphs of the font file `data` by name, from its 'post' table, of
# version 2.
function glyph_numbers(data::Vector{UInt8})
    u16(at) = Int(data[at + 1]) << 8 | Int(data[at + 2])           # `at` counts from 0
    u32(at) = u16(at) << 16 | u16(at + 2)
    post = only(u32(12 + 16i + 8) for i in 0:u16(4) - 1 if data[12 + 16i + 1:12 + 16i + 4] == codeunits("post"))
    @assert u32(post) == 0x00020000
    count = u16(post + 32)
    indices = [u16(post + 34 + 2g) for g in 0:count - 1]
    names = String[]
    at = post + 34 + 2count
    for _ in 1:maximum(indices) - 257
        n = data[at + 1]
        push!(names, String(data[at + 2:at + 1 + n]))
        at += 1 + n
    end
    return Dict(names[i - 257] => UInt32(g) for (g, i) in zip(0:count - 1, indices) if i >= 258)
end
const COLR1_GLYPHS = glyph_numbers(COLR1_DATA)

# The pixels of `glyph`, rendered at `size`, indexed [x, y] from the top-left
# corner, and its box.
function rendered(face, glyph, size)
    key = FrontPane.font_size_key(size)
    out = render_glyphs!(GlyphBitmaps(), face, key, [glyph])
    return reshape(out.pixels, out.widths[1], out.heights[1]), FrontPane._glyph_box(face, glyph, Int64(key))
end

# Big-endian bytes of numbers.
be16(v) = UInt8[(v >> 8) & 0xff, v & 0xff]
be24(v) = [UInt8((v >> 16) & 0xff); be16(v)]
be32(v) = [be16(v >> 16); be16(v)]

# A 'COLR' version 1 table: `paints`, the bytes of the paints, which point to
# each other by their offsets in it, and the glyphs of `roots`, pairs of a
# glyph and where its paint is in `paints`, with `layers`, where each layer
# is, and `clips`, pairs of a glyph and its clip box.
function colr1_table(roots, paints; layers = Int[], clips = [])
    list = 34
    layer_list = list + 4 + 6length(roots)
    clip_list = layer_list + (isempty(layers) ? 0 : 4 + 4length(layers))
    start = clip_list + (isempty(clips) ? 0 : 5 + 16length(clips))
    header = [be16(1); be16(0); be32(0); be32(0); be16(0); be32(list); be32(isempty(layers) ? 0 : layer_list);
              be32(isempty(clips) ? 0 : clip_list); be32(0); be32(0)]
    records = reduce(vcat, [[be16(glyph); be32(start - list + at)] for (glyph, at) in roots])
    layer_bytes = isempty(layers) ? UInt8[] : [be32(length(layers)); reduce(vcat, [be32(start - layer_list + at) for at in layers])]
    boxes = 5 + 7length(clips)
    clip_bytes = isempty(clips) ? UInt8[] :
                 [0x01; be32(length(clips)); reduce(vcat, [[be16(glyph); be16(glyph); be24(boxes + 9(k - 1))] for (k, (glyph, _)) in enumerate(clips)]);
                  reduce(vcat, [[0x01; reduce(vcat, be16.(box .& 0xffff))] for (_, box) in clips])]
    return [header; be32(length(roots)); records; layer_bytes; clip_bytes; paints]
end

# The font file `data` with `colr` as its 'COLR' table, after the rest.
function with_colr(data, colr)
    u16(at) = Int(data[at + 1]) << 8 | Int(data[at + 2])
    record = 12 + 16 * only(i for i in 0:u16(4) - 1 if data[12 + 16i + 1:12 + 16i + 4] == codeunits("COLR"))
    out = [data; zeros(UInt8, -length(data) & 3)]
    out[record + 9:record + 16] = [be32(length(out)); be32(length(colr))]
    return Font([out; colr]).faces[1]
end

# Paints: a glyph's outline filling it with the paint after it, a color of the
# palette, opaque unless said, and the glyph of another graph.
paint_glyph(glyph) = [0x0a; be24(6); be16(glyph)]
solid(index; alpha = 0x4000) = [0x02; be16(index); be16(alpha)]
colr_glyph(glyph) = [0x0b; be16(glyph)]

# What the spec says must not be drawn: sweep gradients that repeat, or
# reflect, with their angles, or all of their stops, the same.
draws_nothing(name) = occursin(r"^sweep_coincident_(angles|stops)_.*_(repeat|reflect)$", name)

@testset "reading 'COLR' version 1" begin
    face = COLR1
    glyph(name) = COLR1_GLYPHS[name]
    # Of its 200 graphs of paints, those that use the color of the text are
    # drawn plain, as in version 0, and so are those that have a cycle.
    refused = filter(n -> startswith(n, "foreground_color_") || startswith(n, "paintcolrglyph_cycle_"), keys(COLR1_GLYPHS))
    @test length(refused) == 10 && length(face.paints.roots) == 190
    @test !any(n -> FrontPane._is_color(face, glyph(n)), refused)
    @test FrontPane._is_color(face, glyph("no_cycle_multi_colrglyph"))
    # Its one glyph of version 0 is drawn as its layers.
    @test count(face.color_glyphs) == 191
    @test collect(keys(face.color_layers)) == [glyph("colored_circles_v0")]
    @test !haskey(face.paints.roots, glyph("colored_circles_v0"))

    # A glyph's box is its clip box, or, without one, the box around the
    # glyphs it paints, through their transforms.
    for (name, box) in (("clip_box_top_left", (0, 500, 500, 1000)), ("clip_box_center", (250, 250, 750, 750)),
                        ("solid_colorline_alpha", (0, 0, 1000, 1000)))
        @test face.boxes[glyph(name) + 1] == face.paints.clips[glyph(name)] == box
    end
    @test isempty(COLR1_NO_CLIPS.paints.clips)
    @test findall(COLR1_NO_CLIPS.color_glyphs) == findall(face.color_glyphs)
    @test COLR1_NO_CLIPS.boxes[glyph("clip_box_center") + 1] == (0, 0, 1000, 1000)     # the box of an em
    @test COLR1_NO_CLIPS.boxes[glyph("solid_colorline_alpha") + 1] == (0, 250, 1000, 950)
    @test COLR1_NO_CLIPS.boxes[glyph("cross_glyph") + 1] == (250, 250, 750, 750)       # a plain glyph's

    # Noto Color Emoji has nothing but graphs of paints, each with a clip box.
    noto = NOTO_COLR1
    @test count(noto.color_glyphs) == length(noto.paints.roots) == length(noto.paints.clips) == 4012
    @test isempty(noto.color_layers)
    @test all(noto.boxes[g + 1] == box for (g, box) in noto.paints.clips)
    @test FrontPane._is_color(noto, FrontPane._glyph_of(noto, UInt32('😀')))
    @test isempty(TWEMOJI.faces[1].paints.roots) && isempty(JULIAMONO.faces[1].paints.roots)
end

@testset "damaged graphs of paints" begin
    glyph = COLR1_GLYPHS["linear_repeat_0_1"]
    # Where, in the file, the paint at the top of `glyph`'s graph is.
    root(face) = face.paints.colr.offset + face.paints.roots[glyph]
    function changed(data, face, bytes)
        out = copy(data)
        out[root(face) .+ (1:length(bytes))] = bytes
        return Font(out).faces[1]
    end
    others = count(COLR1.color_glyphs) - 1
    # A paint that is drawn in its own graph: a cycle.
    face = changed(COLR1_DATA, COLR1, [0x0b, UInt8(glyph >> 8), UInt8(glyph & 0xff)])
    @test !FrontPane._is_color(face, glyph) && count(face.color_glyphs) == others
    # A paint past the end of the table.
    face = changed(COLR1_DATA, COLR1, [0x0a, 0xff, 0xff, 0xff, 0x00, 0x02])
    @test !FrontPane._is_color(face, glyph) && count(face.color_glyphs) == others
    # A paint of a kind that is not known draws nothing: in a clip box,
    # nothing is drawn, and without one, the glyph is drawn plain.
    face = changed(COLR1_DATA, COLR1, [0xff])
    @test FrontPane._is_color(face, glyph) && count(face.color_glyphs) == others + 1
    @test all(p -> p.alpha == 0, rendered(face, glyph, 20)[1])
    face = changed(COLR1_NO_CLIPS_DATA, COLR1_NO_CLIPS, [0xff])
    @test !FrontPane._is_color(face, glyph) && count(face.color_glyphs) == others

    # A clip box past the end of the table, or at the start of the clip
    # list, is not read, and the others are.
    colr = COLR1.paints.colr
    list = Int(FrontPane._u32(colr, 22))
    clip_list = colr.offset + list
    first_glyphs = FrontPane._u16(colr, list + 5):FrontPane._u16(colr, list + 7)
    rest = filter(((g, _),) -> g ∉ first_glyphs, COLR1.paints.clips)
    @test !isempty(rest) && length(rest) < length(COLR1.paints.clips)
    for offset in ([0xff, 0xff, 0xff], [0x00, 0x00, 0x00])
        out = copy(COLR1_DATA)
        out[clip_list .+ (10:12)] = offset
        @test filter(((g, _),) -> g ∉ first_glyphs, Font(out).faces[1].paints.clips) == rest
    end
end

@testset "checking graphs of paints" begin
    function check(bytes, at; layers = 0, layer_count = 0, work = FrontPane.MAX_LOAD_WORK)
        table = FrontPane.SfntTable(bytes, 0, length(bytes), "COLR")
        checker = FrontPane.PaintChecker(table, 1, layers, layer_count, Dict{UInt32,Int}(), 10,
                                         Dict{Int,FrontPane.PaintCheck}(), Dict{Int,Int}(), Set{Int}(), Int[],
                                         Ref(work))
        return FrontPane._check_paint!(checker, at, 1), checker
    end
    solid = UInt8[0x02, 0x00, 0x00, 0x40, 0x00]         # color 0 of the palette
    translate = UInt8[0x0e, 0x00, 0x00, 0x07, 0x00, 0x10, 0x00, 0x00]   # by (16, 0), of the paint after it
    chain(n) = [repeat(translate[1:7], n); solid]
    @test check(chain(63), 0)[1] == FrontPane.PaintCheck(64, 64, 0, 0)
    @test check(chain(64), 0)[1] == FrontPane.TOO_DEEP_PAINT
    # A paint too deep under one is not too deep under another.
    deep, checker = check(chain(70), 0)
    @test deep == FrontPane.TOO_DEEP_PAINT
    @test FrontPane._check_paint!(checker, 7 * 10, 1) == FrontPane.PaintCheck(61, 61, 0, 0)
    # A color the palette does not have, or the color of the text.
    @test check(UInt8[0x02, 0x00, 0x01, 0x40, 0x00], 0)[1] == FrontPane.BROKEN_PAINT
    @test check(UInt8[0x02, 0xff, 0xff, 0x40, 0x00], 0)[1] == FrontPane.BROKEN_PAINT

    # Layers of layers, each drawing the next level twice: drawing the top
    # takes twice as much as the level under it.
    function doubling(levels)
        list = 4 + 8levels                              # where the paints start: level 0, 1, ...
        bytes = UInt8[]
        append!(bytes, reinterpret(UInt8, [hton(UInt32(2levels))]))
        for k in 0:levels - 1, _ in 1:2
            append!(bytes, reinterpret(UInt8, [hton(UInt32(list + 6(k + 1)))]))
        end
        for k in 0:levels - 1
            append!(bytes, [0x01, 0x02], reinterpret(UInt8, [hton(UInt32(2k))]))
        end
        append!(bytes, solid)
        return bytes, list
    end
    bytes, top = doubling(10)
    @test check(bytes, top; layer_count = 20)[1] == FrontPane.PaintCheck(2^11 - 1, 11, 0, 0)
    bytes, top = doubling(40)
    @test check(bytes, top; layer_count = 80)[1] == FrontPane.BROKEN_PAINT
    # Composites in composites, each keeping two bitmaps while it is drawn:
    # both of each are the next.
    composites(n) = [repeat([0x20; be24(8); FrontPane.COMPOSITE_SRC_OVER; be24(8)], n); solid]
    @test check(composites(8), 0)[1] == FrontPane.PaintCheck(2^9 - 1, 9, 8, 8)
    @test check(composites(9), 0)[1] == FrontPane.BROKEN_PAINT
    # Glyphs in glyphs, each keeping a mask while it is drawn.
    glyphs(n) = [repeat([0x0a; be24(6); be16(1)], n); solid]
    @test check(glyphs(16), 0)[1] == FrontPane.PaintCheck(17, 17, 16, 0)
    @test check(glyphs(17), 0)[1] == FrontPane.BROKEN_PAINT
    # A gradient takes as much more to draw as its color line has stops.
    gradient(n) = [0x04; be24(16); zeros(UInt8, 12); 0x00; be16(n); repeat([be16(0); be16(0); be16(0x4000)], n)]
    @test check(gradient(3), 0)[1] == FrontPane.PaintCheck(4, 1, 0, 0)
    @test check(gradient(FrontPane.MAX_PAINT_COST), 0)[1] == FrontPane.BROKEN_PAINT
    # Checking stops once it has gone through as many paints as a face can.
    @test check(chain(10), 0; work = 11)[1] == FrontPane.PaintCheck(11, 11, 0, 0)
    @test_throws ArgumentError check(chain(10), 0; work = 10)
    # A layer that is its own layers.
    @test check(UInt8[0, 0, 0, 1, 0, 0, 0, 8, 0x01, 0x01, 0, 0, 0, 0], 8; layer_count = 1)[1] == FrontPane.BROKEN_PAINT
end

@testset "the arithmetic of paints" begin
    # Color lines: colors in linear light with alpha multiplied in.
    red, blue = (1.0, 0.0, 0.0, 1.0), (0.0, 0.0, 0.5, 0.5)
    stops = [(0.0, red...), (1.0, blue...)]
    at(t, extend = FrontPane.EXTEND_PAD) = FrontPane._color_at(stops, extend, t)
    @test all(at(0.5) .≈ (0.5, 0.0, 0.25, 0.75))
    @test at(-1.0) == at(-0.0) == red && at(2.0) == at(1.0) == blue
    @test all(at(1.25, FrontPane.EXTEND_REPEAT) .≈ at(0.25)) && all(at(-0.75, FrontPane.EXTEND_REPEAT) .≈ at(0.25))
    @test all(at(1.25, FrontPane.EXTEND_REFLECT) .≈ at(0.75)) && all(at(-0.25, FrontPane.EXTEND_REFLECT) .≈ at(0.25))
    # Infinitely far, where a repeating line has no color, the end's.
    @test at(Inf, FrontPane.EXTEND_REPEAT) == blue && at(-Inf, FrontPane.EXTEND_REFLECT) == red
    # A repetition after the line ends with its end, and one before it
    # starts with its start.
    @test at(1.0, FrontPane.EXTEND_REPEAT) == at(2.0, FrontPane.EXTEND_REPEAT) == blue
    @test at(0.0, FrontPane.EXTEND_REPEAT) == at(-1.0, FrontPane.EXTEND_REPEAT) == red
    # Of stops at one offset, the first is the color up to it, the last from it on.
    green, white = (0.0, 1.0, 0.0, 1.0), (1.0, 1.0, 1.0, 1.0)
    stops = [(0.0, red...), (0.5, green...), (0.5, blue...), (0.5, white...), (1.0, red...)]
    @test all(at(0.4999) .≈ green .* 0.9998 .+ red .* 0.0002) && at(0.5) == white

    # Linear gradients: lines of a color are parallel to p0 p2.
    g = FrontPane._linear_gradient(0.0, 0.0, 100.0, 0.0, 0.0, 100.0)
    @test FrontPane._linear_offset(g, 50.0, 77.0) ≈ 0.5 && FrontPane._linear_offset(g, -100.0, 0.0) ≈ -1
    g = FrontPane._linear_gradient(0.0, 0.0, 100.0, 0.0, 100.0, 100.0)
    @test FrontPane._linear_offset(g, 50.0, 50.0) ≈ 0 && FrontPane._linear_offset(g, 150.0, 50.0) ≈ 1
    @test FrontPane._linear_gradient(0.0, 0.0, 100.0, 0.0, 50.0, 0.0) === nothing
    @test FrontPane._linear_gradient(0.0, 0.0, 0.0, 0.0, 50.0, 10.0) === nothing

    # Radial gradients: the greatest offset at whose circle a point is.
    @test FrontPane._radial_offset((0.0, 0.0, 0.0, 0.0, 0.0, 100.0), 30.0, 40.0) ≈ 0.5
    @test FrontPane._radial_offset((0.0, 0.0, 0.0, 0.0, 0.0, 100.0), 0.0, -200.0) ≈ 2
    @test FrontPane._radial_offset((0.0, 0.0, 10.0, 100.0, 0.0, 10.0), 50.0, 5.0) ≈ 0.5 + sqrt(75) / 100
    @test isnan(FrontPane._radial_offset((0.0, 0.0, 10.0, 100.0, 0.0, 10.0), 50.0, 20.0))
    # Behind the tip of a cone, the circles have radii less than 0.
    @test isnan(FrontPane._radial_offset((0.0, 0.0, 0.0, 100.0, 0.0, 50.0), -50.0, 0.0))

    # Sweep gradients: counterclockwise, y up, from 0° up to 360°.
    @test FrontPane._sweep_offset((0.0, 0.0, 0.0, 90.0, 0.0, 0.0), 1.0, 1.0) ≈ 0.5
    @test FrontPane._sweep_offset((0.0, 0.0, 0.0, 90.0, 0.0, 0.0), 0.0, -1.0) ≈ 3
    @test FrontPane._sweep_offset((10.0, 10.0, 90.0, 0.0, 0.0, 0.0), 11.0, 10.0) ≈ 1
    @test FrontPane._sweep_offset((0.0, 0.0, 90.0, 90.0, 0.0, 0.0), 1.0, 0.0) == -Inf

    # Transforms, of the paint after the format and the offset: counterclockwise.
    transform(bytes) = FrontPane._paint_transform(FrontPane.SfntTable(bytes, 0, length(bytes), "COLR"), 0,
                                                  FrontPane._paint_kind(bytes[1]))
    apply(m, x, y) = FrontPane._apply(m, x, y)
    @test all(apply(transform(UInt8[0x18, 0, 0, 0, 0x20, 0x00]), 1, 0) .≈ (0, 1))           # a quarter turn
    @test all(apply(transform(UInt8[0x19, 0, 0, 0, 0x20, 0x00, 0, 0, 0, 0]), 1, 0) .≈ (0, 1))     # variable
    @test all(apply(transform(UInt8[0x1a, 0, 0, 0, 0x40, 0x00, 0, 100, 0, 0]), 0, 0) .≈ (200, 0))  # a half turn about (100, 0)
    @test all(apply(transform(UInt8[0x1c, 0, 0, 0, 0x10, 0x00, 0, 0]), 0, 1) .≈ (-1, 1))    # x skewed 45°
    @test all(apply(transform(UInt8[0x1c, 0, 0, 0, 0, 0, 0x10, 0x00]), 1, 0) .≈ (1, 1))     # y skewed 45°
    m = transform(UInt8[0x12, 0, 0, 0, 0x20, 0x00, 0x60, 0x00, 0, 100, 0, 100])         # by 0.5 and 1.5 about (100, 100)
    @test all(apply(m, 100, 100) .≈ (100, 100)) && all(apply(m, 0, 0) .≈ (50, -50))
    fixed(v) = reinterpret(UInt8, [hton(round(Int32, v * 65536))])
    m = transform([UInt8[0x0c, 0, 0, 0, 0, 0, 7]; fixed.((1, 2, 3, 4, 5, 6))...])
    @test m == (1, 2, 3, 4, 5, 6) && apply(m, 1, 0) == (6, 8) && apply(m, 0, 1) == (8, 10)
    @test all(FrontPane._compose(FrontPane._inverse(m), m) .≈ FrontPane.IDENTITY)
    @test FrontPane._inverse((1.0, 2.0, 2.0, 4.0, 0.0, 0.0)) === nothing
    @test FrontPane._inverse((1.0, 0.0, 0.0, 1e-310, 0.0, 0.0)) === nothing        # not finite

    # Compositing, of colors with alpha multiplied in.
    s, b = (0.5f0, 0.0f0, 0.0f0, 0.5f0), (0.0f0, 0.0f0, 0.25f0, 0.25f0)
    composite(mode) = FrontPane._composite(mode, s, b)
    @test composite(FrontPane.COMPOSITE_CLEAR) == composite(0xff) == (0, 0, 0, 0)
    @test composite(FrontPane.COMPOSITE_SRC) == s && composite(FrontPane.COMPOSITE_DEST) == b
    @test all(composite(FrontPane.COMPOSITE_SRC_OVER) .≈ s .+ b .* 0.5f0)
    @test all(composite(FrontPane.COMPOSITE_DEST_OVER) .≈ b .+ s .* 0.75f0)
    @test all(composite(FrontPane.COMPOSITE_SRC_IN) .≈ s .* 0.25f0) && all(composite(FrontPane.COMPOSITE_DEST_IN) .≈ b .* 0.5f0)
    @test all(composite(FrontPane.COMPOSITE_SRC_ATOP) .≈ s .* 0.25f0 .+ b .* 0.5f0)
    @test all(composite(FrontPane.COMPOSITE_XOR) .≈ s .* 0.75f0 .+ b .* 0.5f0)
    @test composite(FrontPane.COMPOSITE_PLUS) == min.(s .+ b, 1)
    # Blend modes, where both are opaque, are of the colors alone.
    s, b = (0.5f0, 0.5f0, 0.5f0, 1.0f0), (0.4f0, 0.2f0, 1.0f0, 1.0f0)
    @test all(composite(FrontPane.COMPOSITE_MULTIPLY) .≈ (0.2f0, 0.1f0, 0.5f0, 1))
    @test all(composite(FrontPane.COMPOSITE_SCREEN) .≈ (0.7f0, 0.6f0, 1, 1))
    @test all(composite(FrontPane.COMPOSITE_DIFFERENCE) .≈ (0.1f0, 0.3f0, 0.5f0, 1))
    @test all(composite(FrontPane.COMPOSITE_SOFT_LIGHT) .≈ b)                # a gray of 0.5 changes nothing
    luminosity(c) = FrontPane._luminosity((c[1], c[2], c[3]))
    @test luminosity(composite(FrontPane.COMPOSITE_LUMINOSITY)) ≈ luminosity(s)
    for mode in (FrontPane.COMPOSITE_HUE, FrontPane.COMPOSITE_SATURATION, FrontPane.COMPOSITE_COLOR)
        @test luminosity(composite(mode)) ≈ luminosity(b)
    end
    # Where only one is, it is as it is.
    for mode in FrontPane.COMPOSITE_SCREEN:FrontPane.COMPOSITE_LUMINOSITY
        @test FrontPane._composite(mode, s, (0.0f0, 0.0f0, 0.0f0, 0.0f0)) == s
    end
end

@testset "rendering 'COLR' version 1" begin
    names = Dict(g => n for (n, g) in COLR1_GLYPHS)
    # Every color glyph of the test fonts, at small, odd and larger sizes,
    # renders into the box layout gives it, premultiplied, with something
    # drawn unless nothing is to be.
    for face in (COLR1, COLR1_NO_CLIPS), size in (7, 13.5, 40)
        glyphs = UInt32.(findall(face.color_glyphs) .- 1)
        key = FrontPane.font_size_key(size)
        out = render_glyphs!(GlyphBitmaps(), face, key, glyphs)
        @test [(w, h) for (w, h) in zip(out.widths, out.heights)] ==
              [FrontPane._glyph_box(face, g, Int64(key))[3:4] for g in glyphs]
        @test all(is_premultiplied, out.pixels)
        drawn(i) = any(p -> p.alpha != 0, out.pixels[out.offsets[i]:out.offsets[i] + out.widths[i] * out.heights[i] - 1])
        @test [!drawn(i) for i in eachindex(glyphs)] == [draws_nothing(names[g]) for g in glyphs]
    end

    # The variable font, as its default instance, is the same.
    variable = Font(colr1_path("test_glyphs-glyf_colr_1_variable.ttf")).faces[1]
    glyphs = UInt32.(findall(COLR1.color_glyphs) .- 1)
    @test findall(variable.color_glyphs) == findall(COLR1.color_glyphs)
    key = FrontPane.font_size_key(32)
    @test render_glyphs!(GlyphBitmaps(), variable, key, glyphs).pixels == render_glyphs!(GlyphBitmaps(), COLR1, key, glyphs).pixels

    # A clip box cuts what is drawn, and the rest is as without it: as in
    # the font with its clip list taken out. These glyphs are a gray shade
    # over the glyph of a gradient (a `PAINT_COLR_GLYPH`), whose own clip
    # box is 100 units in from the em's: outside it, there is only the shade.
    # At 40 pixels, 1000 units to the em, the boxes' edges are those of
    # pixels.
    data = copy(COLR1_DATA)
    data[COLR1.paints.colr.offset .+ (23:26)] .= 0
    unclipped = Font(data).faces[1]
    @test isempty(unclipped.paints.clips) && length(unclipped.paints.roots) == length(COLR1.paints.roots)
    shade = RGBA(reinterpret.(N0f8, (0x53, 0x53, 0x53, 0x66))...)        # #808080 at 0.4
    for name in ("clip_box_top_left", "clip_box_bottom_right", "clip_box_center")
        clipped, (left, top, w, h) = rendered(COLR1, COLR1_GLYPHS[name], 40)
        whole, (whole_left, whole_top, _, _) = rendered(unclipped, COLR1_GLYPHS[name], 40)
        @test size(clipped) == (20, 20) && size(whole) == (40, 40)
        for x in 1:w, y in 1:h
            if 4 <= left + x - 1 < 36 && 4 <= top - y < 36
                @test close_to(clipped[x, y], whole[x + left - whole_left, y + whole_top - top]; tolerance = 1 / 255)
            else
                @test close_to(clipped[x, y], shade; tolerance = 1 / 255)
            end
        end
        @test sum(p -> Float64(p.alpha), whole) > sum(p -> Float64(p.alpha), clipped) + 10
    end

    # A solid color: in Noto's heart, its red, #F44336, in the middle.
    heart, (_, _, w, h) = rendered(NOTO_COLR1, FrontPane._glyph_of(NOTO_COLR1, UInt32('❤')), 64)
    @test close_to(heart[w ÷ 2, h ÷ 2], RGBA(reinterpret.(N0f8, (0xf4, 0x43, 0x36, 0xff))...); tolerance = 2 / 255)
    # Every emoji of Noto, at small and larger sizes, renders into its box,
    # premultiplied, with something drawn.
    glyphs = UInt32.(findall(NOTO_COLR1.color_glyphs) .- 1)
    for size in (9, 32)
        out = render_glyphs!(GlyphBitmaps(), NOTO_COLR1, FrontPane.font_size_key(size), glyphs)
        @test all(is_premultiplied, out.pixels)
        @test all(i -> any(p -> p.alpha != 0, out.pixels[out.offsets[i]:out.offsets[i] + out.widths[i] * out.heights[i] - 1]),
                  eachindex(glyphs))
    end
end

# Two opaque colors of the test font's palette, by index, and the texel of
# the color `t` of the way from the first to the second, in linear light.
const OPAQUE = Tuple(findall(c -> c[4] == 0xff, COLR1.paints.palette)[1:2] .- 1)
function between(t)
    a, b = (FrontPane._palette_color(COLR1.paints, UInt16(i), 1.0) for i in OPAQUE)
    t = clamp(t, 0, 1)
    return FrontPane._texel(Float32.(a .+ t .* (b .- a))...)
end
# Some glyphs of the test font, whose graphs the tests replace.
const SPARE = [COLR1_GLYPHS["linear_repeat_$n"] for n in ("0_1", "0.2_0.8", "0_1.5", "0.5_1.5")]

@testset "graphs drawn only in others' graphs" begin
    g, h, g2, h2 = SPARE
    cross = COLR1_GLYPHS["cross_glyph"]
    # `h` is a color everywhere, and `h2` nothing: neither can be drawn by
    # itself. `g` is `h` in a cross, and `g2` `h2` over a cross.
    paints = [solid(OPAQUE[1]);                                                     # 0: h
              paint_glyph(cross); colr_glyph(h);                                    # 5: g
              0x01; 0x00; be32(0);                                                  # 14: h2
              0x20; be24(8); FrontPane.COMPOSITE_SRC_OVER; be24(11);                # 20: g2
              colr_glyph(h2); paint_glyph(cross); solid(OPAQUE[1])]
    face = with_colr(COLR1_DATA, colr1_table([(h, 0), (g, 5), (h2, 14), (g2, 20)], paints))
    @test !FrontPane._is_color(face, h) && !FrontPane._is_color(face, h2)
    @test FrontPane._is_color(face, g) && FrontPane._is_color(face, g2)
    @test haskey(face.paints.roots, h) && haskey(face.paints.roots, h2)
    @test face.boxes[g + 1] == face.boxes[g2 + 1] == (250, 250, 750, 750)
    image, (_, _, w, h) = rendered(face, g, 40)
    @test close_to(image[w ÷ 2, h ÷ 2], between(0); tolerance = 1 / 255)
    @test rendered(face, g2, 40)[1] == image
end

@testset "the colors of gradients where they are" begin
    glyph = SPARE[1]
    # Colors from the first opaque one at offset 0 to the second at 1.
    line(extend = FrontPane.EXTEND_PAD) =
        [extend; be16(2); be16(0); be16(OPAQUE[1]); be16(0x4000); be16(0x4000); be16(OPAQUE[2]); be16(0x4000)]
    # A gradient filling the em, rendered at 100 pixels: a tenth of a pixel
    # a unit. Pixel (x, y) is about (10x, 1000 - 10y) in the em.
    function check(gradient, offset; points = ((25, 50), (70, 10), (50, 90), (5, 5), (96, 60)))
        face = with_colr(COLR1_DATA, colr1_table([(glyph, 0)], [paint_glyph(COLR1_GLYPHS["upem_box_glyph"]); gradient]))
        image, box = rendered(face, glyph, 100)
        @test box == (0, 100, 100, 100)
        for (x, y) in points
            @test close_to(image[x, y], between(offset(10(x - 0.5), 1000 - 10(y - 0.5))); tolerance = 2 / 255)
        end
    end
    # Linear, from (0, 500) to (1000, 500), with lines of a color upright,
    # and then slanted, along (0, 500) to (1000, 1000).
    check([0x04; be24(16); be16.((0, 500, 1000, 500, 0, 1000))...; line()], (x, y) -> x / 1000)
    check([0x04; be24(16); be16.((0, 500, 1000, 500, 1000, 1000))...; line()], (x, y) -> (500x - 1000(y - 500)) / 500000)
    # Radial, from a point in the middle out to a circle that touches the
    # em's sides.
    check([0x06; be24(16); be16.((500, 500, 0, 500, 500, 500))...; line()], (x, y) -> hypot(x - 500, y - 500) / 500)
    # Sweep, about the middle, from 0° to 90° counterclockwise; the angles
    # are in half turns, after -1: 0xc000 is -1.
    check([0x08; be24(12); be16.((500, 500, 0xc000, 0xe000))...; line()],
          (x, y) -> mod(atand(y - 500, x - 500), 360) / 90; points = ((80, 20), (60, 49), (51, 10), (20, 50), (50, 90)))
end

@testset "a composite in a glyph's outline" begin
    g, g2 = SPARE
    triangle = COLR1_GLYPHS["triangle"]
    # The first color in the second, which is opaque, is the first: the
    # composite is clipped to the outline once, as the first alone is.
    paints = [paint_glyph(triangle); 0x20; be24(8); FrontPane.COMPOSITE_SRC_IN; be24(13); solid(OPAQUE[1]); solid(OPAQUE[2]);
              paint_glyph(triangle); solid(OPAQUE[1])]
    face = with_colr(COLR1_DATA, colr1_table([(g, 0), (g2, 24)], paints))
    composited, alone = rendered(face, g, 37)[1], rendered(face, g2, 37)[1]
    @test any(p -> 0 < p.alpha < 1, alone)
    @test size(composited) == size(alone) && all(close_to.(composited, alone; tolerance = 1 / 255))
end

@testset "graphs past what can be drawn" begin
    # Gradients so small that where a pixel is in them is infinitely far.
    glyph = SPARE[1]
    for extend in (FrontPane.EXTEND_REPEAT, FrontPane.EXTEND_REFLECT)
        tiny = [0x14; be24(6); be16(1)]                                     # scaled by 1/16384
        paints = [paint_glyph(COLR1_GLYPHS["upem_box_glyph"]); repeat(tiny, 37);
                  0x06; be24(16); be16.((500, 500, 0, 500, 500, 100))...;
                  extend; be16(2); be16(0); be16(OPAQUE[1]); be16(0x4000); be16(0x4000); be16(OPAQUE[2]); be16(0x4000)]
        face = with_colr(COLR1_DATA, colr1_table([(glyph, 0)], paints))
        @test FrontPane._is_color(face, glyph)
        @test all(is_premultiplied, rendered(face, glyph, 40)[1])
    end

    # Glyphs without clip boxes, all of the same big graph: their boxes are
    # found until they have taken `MAX_LOAD_WORK`, with what checking the
    # graph took, in the order of the glyphs, and the rest are drawn plain.
    data = read(noto_colr1_path())
    outline = UInt32(findfirst(g -> NOTO_COLR1.boxes[g + 1] != (0, 0, 0, 0) && !FrontPane._is_color(NOTO_COLR1, UInt32(g)),
                               2000:5000) + 1999)
    levels = 12                     # each with two layers, of the next
    paints = [reduce(vcat, [[0x01; 0x02; be32(2k)] for k in 0:levels - 1]); paint_glyph(outline); solid(0)]
    layers = [6(k + 1) for k in 0:levels - 1 for _ in 1:2]
    face = with_colr(data, colr1_table([(glyph, 0) for glyph in 1:1000], paints; layers))
    cost = 3 * 2^levels - 1
    # Checking the first glyph goes through its paints, each level's twice,
    # and each other only through its top, found checked.
    checked = 2levels + 2
    @test findall(face.color_glyphs) == 2:(FrontPane.MAX_LOAD_WORK - checked + 1) ÷ (cost + 1) + 1
    @test all(g -> haskey(face.paints.roots, UInt32(g - 1)), findall(face.color_glyphs))

    # A glyph checked in the graph of one before it, and not by itself, as
    # the others between take all that can be: it is drawn in the first.
    big, last = 34, 36
    paints = [paint_glyph(COLR1_GLYPHS["upem_box_glyph"]); colr_glyph(last); solid(OPAQUE[1])]
    tops = length(paints)                       # each of the big ones: 255 layers of 255 layers
    append!(paints, reduce(vcat, [[0x01; 0xff; be32(255x)] for x in 1:big]))
    under = length(paints)
    append!(paints, repeat([0x01; 0xff; be32(0)], 255big))
    layers = [fill(9, 255); [under + 6k for k in 0:255big - 1]]
    roots = [(1, 0); [(1 + x, tops + 6(x - 1)) for x in 1:big]; (last, 9)]
    face = with_colr(COLR1_DATA, colr1_table(roots, paints; layers))
    @test FrontPane._is_color(face, UInt32(1)) && !FrontPane._is_color(face, UInt32(big + 1))
    @test !FrontPane._is_color(face, UInt32(last)) && haskey(face.paints.roots, UInt32(last))
    image, (_, _, w, h) = rendered(face, UInt32(1), 20)
    @test close_to(image[w ÷ 2, h ÷ 2], between(0); tolerance = 1 / 255)

    # A box too big, of a glyph made bigger by a transform, makes a glyph
    # plain: what it would take to draw it is as big as it is.
    fixed(v) = be32(reinterpret(UInt32, round(Int32, v * 65536)))
    for (wide, drawn) in ((3.9, true), (4.1, false))
        paints = [0x0c; be24(31); be24(7); reduce(vcat, fixed.((wide, 0, 0, 1, 0, 0)));
                  paint_glyph(COLR1_GLYPHS["upem_box_glyph"]); solid(OPAQUE[1])]
        face = with_colr(COLR1_DATA, colr1_table([(SPARE[1], 0)], paints))
        @test FrontPane._is_color(face, SPARE[1]) == drawn
    end
end

@testset "the bitmaps a graph keeps while it is drawn" begin
    g1, g2 = SPARE
    triangle, cross = COLR1_GLYPHS["triangle"], COLR1_GLYPHS["cross_glyph"]
    circle, upem = COLR1_GLYPHS["circle_r350"], COLR1_GLYPHS["upem_box_glyph"]
    # Composites in composites, and glyphs in them, with a gradient: drawn
    # as the source over the backdrop, or as layers of the backdrop and the
    # source, they are the same, though the composite keeps the bitmaps of
    # what is under it at other depths.
    function under(x)
        p = [paint_glyph(triangle); 0x20; be24(8); FrontPane.COMPOSITE_SRC_IN; be24(13); solid(OPAQUE[1]; alpha = 0x2000);
             paint_glyph(cross); solid(OPAQUE[2])]
        y = x + length(p)
        append!(p, [paint_glyph(circle); 0x20; be24(8); FrontPane.COMPOSITE_MULTIPLY; be24(45); paint_glyph(cross);
                    0x06; be24(16); be16.((500, 500, 0, 500, 500, 400))...;
                    0x01; be16(2); be16(0); be16(OPAQUE[1]); be16(0x4000); be16(0x4000); be16(OPAQUE[2]); be16(0x2000);
                    solid(OPAQUE[2]; alpha = 0x3000)])
        return p, y
    end
    translate = [0x0e; be24(8); be16(0); be16(0)]
    x = 42
    bytes, y = under(x)
    paints = [paint_glyph(upem); translate; translate; 0x20; be24(x - 22); FrontPane.COMPOSITE_SRC_OVER; be24(y - 22);
              paint_glyph(upem); 0x01; 0x02; be32(0); bytes]
    face = with_colr(COLR1_DATA, colr1_table([(g1, 0), (g2, 30)], paints; layers = [y, x]))
    for size in (13, 40, 77)
        composited, layered = rendered(face, g1, size)[1], rendered(face, g2, size)[1]
        @test composited == layered && count(p -> p.alpha > 0, composited) > size^2 / 4
    end

    # A composite under many paints, at a different depth in each layer,
    # keeps two bitmaps, and the masks of the glyph and itself.
    chain = 12
    paints = [paint_glyph(upem); 0x01; UInt8(60); be32(0); repeat(translate, 60);
              0x20; be24(8); FrontPane.COMPOSITE_SRC_OVER; be24(13); solid(OPAQUE[1]); solid(OPAQUE[2])]
    face = with_colr(COLR1_DATA, colr1_table([(g1, 0)], paints; layers = [chain + 8(60 - k) for k in 1:60]))
    @test FrontPane._is_color(face, g1)
    scratch = FrontPane.RenderScratch()
    FrontPane._render_glyph!(GlyphBitmaps(), scratch, face, g1, Int64(FrontPane.font_size_key(40)))
    @test length(scratch.groups) == 2 && length(scratch.masks) == 3
end

@testset "transforms past what can be drawn" begin
    glyph, other = SPARE
    upem = COLR1_GLYPHS["upem_box_glyph"]
    fixed(v) = be32(reinterpret(UInt32, round(Int32, v * 65536)))
    # A shape scaled by `scale` about a point on its right edge, which is
    # turned a little about the middle of the em, so that all of it but that
    # edge is far left of the glyph's box: the clip box of `other`, or the
    # outline of a glyph.
    function scaled(scale, shape, size)
        paints = [paint_glyph(upem); 0x1a; be24(10); be16(round(Int, 0.1 * 0x4000)); be16(500); be16(500);
                  0x0e; be24(8); be16(500); be16(500); 0x0c; be24(31); be24(7); reduce(vcat, fixed.((scale, 0, 0, scale, 0, 0)));
                  0x0e; be24(8); be16(-1000 & 0xffff); be16(-500 & 0xffff); shape]
        top = length(paints)
        append!(paints, solid(OPAQUE[1]))
        face = with_colr(COLR1_DATA, colr1_table([(glyph, 0), (other, top)], paints; clips = [(other, (0, 0, 1000, 1000))]))
        return map(p -> Int(reinterpret(p.alpha)), rendered(face, glyph, size)[1])
    end
    for size in (37, 100, 400)
        near = scaled(4.0, colr_glyph(other), size)
        @test any(>(0), near) && any(==(0), near)
        # Past where the arithmetic of the rasterizer can go, the clip box is
        # cut to where it is near, which changes nothing.
        @test all(abs.(scaled(32000.0, colr_glyph(other), size) .- near) .<= 2)
        # An outline is not drawn.
        @test any(>(0), scaled(4.0, [paint_glyph(upem); solid(OPAQUE[1])], size))
        @test all(==(0), scaled(32000.0, [paint_glyph(upem); solid(OPAQUE[1])], size))
    end
end

@testset "outlines past the edges of a bitmap" begin
    # A glyph rendered into a window of its box, smaller than it, is what is
    # in that window of the glyph rendered whole: the lines are cut at the
    # window's edges, and what is left of it is as if on its left edge,
    # within the rounding of where they are cut.
    face = DEJAVU_SANS.faces[1]
    scratch = FrontPane.RenderScratch()
    for c in "g@O", size in (24, 61.5)
        glyph = FrontPane._glyph_of(face, UInt32(c))
        key = Int64(FrontPane.font_size_key(size))
        left, top, w, h = FrontPane._glyph_box(face, glyph, key)
        whole = zeros(UInt8, w * h)
        FrontPane._render_outline!(whole, 0, scratch, face, glyph, key, left, top, w, h)
        whole = reshape(whole, w, h)
        for (x0, y0, ww, wh) in ((3, 2, w - 6, h - 5), (0, h ÷ 2, w ÷ 2, h - h ÷ 2), (w ÷ 3, 0, w - w ÷ 3, 5))
            window = zeros(UInt8, ww * wh)
            FrontPane._render_outline!(window, 0, scratch, face, glyph, key, left + x0, top - y0, ww, wh)
            @test maximum(abs.(Int.(reshape(window, ww, wh)) .- Int.(whole[x0 + 1:x0 + ww, y0 + 1:y0 + wh]))) <= 2
        end
    end
end
