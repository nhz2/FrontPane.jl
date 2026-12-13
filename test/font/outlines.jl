# Reading the outlines of glyphs and rasterizing them, checked against
# FreeType: the same control boxes in font units, and the same coverage
# within two levels of 255.

using FrontPane: GlyphBitmaps, render_glyphs!

# The control box of `glyph` as FreeType reads it, unscaled; empty if
# FreeType cannot read it or it has no points.
function freetype_box(handle, glyph)
    FT.FT_Load_Glyph(handle, glyph, Int32(FT.FT_LOAD_NO_SCALE)) == 0 || return (0, 0, 0, 0)
    slot = unsafe_load(unsafe_load(handle).glyph)
    (slot.format == FT.FT_GLYPH_FORMAT_OUTLINE && slot.outline.n_points > 0) || return (0, 0, 0, 0)
    box = Ref{FT.FT_BBox}()
    FT.FT_Outline_Get_CBox(Ref(slot.outline), box)
    b = box[]
    return (Int(b.xMin), Int(b.yMin), Int(b.xMax), Int(b.yMax))
end

# FreeType's coverage of `glyph` in the box FrontPane gives it at `key`,
# from the unscaled outline scaled as FrontPane scales it.
function freetype_coverage!(coverage, handle, face, glyph, key)
    left, top, w, h = FrontPane._glyph_box(face, glyph, key)
    resize!(coverage, w * h)
    fill!(coverage, 0x00)
    @assert FT.FT_Load_Glyph(handle, glyph, Int32(FT.FT_LOAD_NO_SCALE)) == 0
    slot = unsafe_load(unsafe_load(handle).glyph)
    outline = slot.outline
    x0, y0 = 64 * Int64(left), 64 * Int64(top - h)
    for i in 1:Int(outline.n_points)
        p = unsafe_load(outline.points, i)
        unsafe_store!(outline.points, FT.FT_Vector(FrontPane._scale_units(p.x, key, face) - x0,
                                                   FrontPane._scale_units(p.y, key, face) - y0), i)
    end
    GC.@preserve coverage begin
        bitmap = Ref(FT.FT_Bitmap(h, w, w, pointer(coverage), 256, FT.FT_PIXEL_MODE_GRAY, 0, C_NULL))
        @assert FT.FT_Outline_Get_Bitmap(slot.library, Ref(outline), bitmap) == 0
    end
    return coverage
end

struct Agreement
    glyphs::Int
    boxes_differ::Int       # glyphs whose control boxes are not FreeType's
    bitmaps::Int
    worst::Int              # the most that a pixel's coverage differs from FreeType's
end

# How `face` agrees with FreeType: the control box of every glyph, and the
# coverage at each of `sizes` of every `every`th glyph.
function agreement(face; sizes = (9, 16, 37.5), every = 1)
    boxes_differ = bitmaps = worst = 0
    with_freetype_face(face) do handle
        scratch = FrontPane.RenderScratch()
        ours, theirs = UInt8[], UInt8[]
        outline = FrontPane.Outline()
        for glyph in UInt32(0):UInt32(face.glyph_count - 1)
            FrontPane._load_outline!(outline, face.outlines, Int(glyph))
            box = freetype_box(handle, glyph)
            if Tuple(Int.(FrontPane._control_box(outline))) != box
                boxes_differ += 1
                continue
            end
            (box == (0, 0, 0, 0) || glyph % every != 0) && continue
            for size in sizes
                key = Int64(FrontPane.font_size_key(size))
                left, top, w, h = FrontPane._glyph_box(face, glyph, key)
                w == 0 && continue
                freetype_coverage!(theirs, handle, face, glyph, key)
                resize!(ours, w * h)
                FrontPane._render_outline!(ours, 0, scratch, face, glyph, key, left, top, w, h)
                bitmaps += 1
                worst = max(worst, maximum(abs.(Int.(ours) .- Int.(theirs))))
            end
        end
    end
    return Agreement(face.glyph_count, boxes_differ, bitmaps, worst)
end

@testset "outlines agree with FreeType: $(basename(path))" for (path, every) in [
        (JULIAMONO_PATH, 5),
        [(dejavu(name), 5) for name in ("DejaVuSans", "DejaVuSerif-Italic", "DejaVuSansMono-Bold", "DejaVuSans-ExtraLight")]...,
        (twemoji_path(), 20),
        [(cff_path(name), 1) for (name, _) in CFF_FONTS]...]
    face = only(Font(path).faces)
    a = agreement(face; every)
    @test a.boxes_differ == 0
    # The glyphs of the font with an expert charset have no outlines.
    @test (a.bitmaps > 0) == (basename(path) != "cff1_expert.otf")
    @test a.worst <= 2
end

@testset "big glyphs agree with FreeType: $(basename(path))" for (path, every) in [
        (JULIAMONO_PATH, 97), (cff_path("SourceSansPro-Regular.otf"), 37), (cff_path("SourceHanSans-Regular.41,3041,4C2E.otf"), 1)]
    a = agreement(only(Font(path).faces); sizes = (200, 517.25), every)
    @test a.boxes_differ == 0
    @test a.bitmaps > 0
    @test a.worst <= 2
end

@testset "damaged outlines" begin
    # Random bytes in the outlines make a face that cannot be read
    # (ArgumentError) or glyphs that have none; reading and rendering never
    # fails otherwise. Damaged glyphs are almost always read as FreeType
    # reads them, which is to say mostly given up on.
    rng = Xoshiro(17)
    glyphs = differ = 0
    for path in (dejavu("DejaVuSans"), cff_path("SourceSansPro-Regular.otf"),
                 cff_path("SourceHanSans-Regular.41,3041,4C2E.otf"), cff_path("AdobeVFPrototype.abc.otf"),
                 cff_path("cff1_seac.otf")), trial in 1:40
        data = read(path)
        tables = FrontPane._sfnt_tables(data, 0)
        table = get(tables, "glyf", get(tables, "CFF ", get(tables, "CFF2", nothing)))
        for _ in 1:rand(rng, 1:20)
            data[table.offset + rand(rng, 0:table.length - 1) + 1] = rand(rng, UInt8)
        end
        face = try
            only(Font(data).faces)
        catch e
            @test e isa ArgumentError
            continue
        end
        n = min(face.glyph_count, 500)
        out = render_glyphs!(GlyphBitmaps(), face, Int32(16 * 64), UInt32.(0:n - 1))
        @test length(out.widths) == n
        with_freetype_face(face; required = false) do handle
            for glyph in 0:n - 1
                glyphs += 1
                differ += Tuple(Int.(face.boxes[glyph + 1])) != freetype_box(handle, glyph)
            end
        end
    end
    @test glyphs > 10_000
    @test differ <= glyphs ÷ 1000
end

# `font`, with its 'glyf' and 'loca' tables replaced by ones of `glyphs`, each
# a glyph's bytes, from glyph 0; the glyphs after those are empty.
function with_glyphs(font::Vector{UInt8}, glyphs::Vector{Vector{UInt8}})
    u16(x) = reinterpret(UInt8, [hton(UInt16(x))])
    u32(x) = reinterpret(UInt8, [hton(UInt32(x))])
    data = copy(font)
    tables = FrontPane._sfnt_tables(data, 0)
    glyph_count = Int(ntoh(reinterpret(UInt16, data[tables["maxp"].offset .+ (5:6)])[1]))
    glyf, loca = UInt8[], UInt8[]
    for i in 0:glyph_count
        append!(loca, u32(length(glyf)))
        i < length(glyphs) && append!(glyf, glyphs[i + 1], zeros(UInt8, mod(-length(glyphs[i + 1]), 4)))
    end
    data[tables["head"].offset .+ (51:52)] = u16(1)                # 'loca' of 32-bit offsets
    for (tag, bytes) in (("glyf", glyf), ("loca", loca))
        append!(data, zeros(UInt8, mod(-length(data), 4)))
        for i in 0:Int(ntoh(reinterpret(UInt16, data[5:6])[1])) - 1
            entry = 12 + 16i
            String(data[entry .+ (1:4)]) == tag || continue
            data[entry .+ (9:16)] = vcat(u32(length(data)), u32(length(bytes)))
        end
        append!(data, bytes)
    end
    return data
end

# A glyph of one triangle, and one made of `count` of glyph `of`, each moved.
triangle_glyph() = UInt8[0x00, 0x01, zeros(UInt8, 8)..., 0x00, 0x02, 0x00, 0x00, 0x01, 0x01, 0x01,
                         0x00, 0x00, 0x00, 0x64, 0x00, 0x64, 0x00, 0x00, 0x00, 0x64, 0xff, 0x9c]
function composite_glyph(of::Int, count::Int)
    bytes = UInt8[0xff, 0xff, zeros(UInt8, 8)...]
    for k in 1:count
        flags = 0x0002 | (k < count ? 0x0020 : 0x0000)              # x and y bytes; more after
        append!(bytes, reinterpret(UInt8, hton.(UInt16[flags, of])), UInt8[k % 7, 0x00])
    end
    return bytes
end

@testset "glyphs made of too many components" begin
    # Each glyph is 100 of the one before. An outline has at most 65535
    # points, as in FreeType: glyph 2 has 30000, glyph 3 would have 3000000.
    glyphs = [triangle_glyph(), [composite_glyph(i - 1, 100) for i in 1:5]...]
    face = only(Font(with_glyphs(read(dejavu("DejaVuSans")), glyphs)).faces)
    outline = FrontPane.Outline()
    @test [FrontPane._load_outline!(outline, face.outlines, g) for g in 0:5] == [true, true, true, false, false, false]
    with_freetype_face(face) do handle
        @test all(Tuple(Int.(face.boxes[g + 1])) == freetype_box(handle, g) for g in 0:5)
    end
    # Of glyphs with nothing to draw, a glyph can be made of at most 65535,
    # counting those its components are made of, so that reading one ends
    # soon: 10000 for glyph 2, 1000000 for glyph 3.
    glyphs = [UInt8[], [composite_glyph(i - 1, 100) for i in 1:5]...]
    face = only(Font(with_glyphs(read(dejavu("DejaVuSans")), glyphs)).faces)
    @test [FrontPane._load_outline!(outline, face.outlines, g) for g in 0:5] == [true, true, true, false, false, false]
end

@testset "each charstring has its own transient array" begin
    # What a glyph puts there (with `put`) is not there for the next one.
    face = only(Font(cff_path("SourceSansPro-Regular.otf")).faces)
    outline = FrontPane.Outline()
    fill!(outline.transient, Int32(7) << 16)
    @test FrontPane._load_outline!(outline, face.outlines, 5)
    @test all(iszero, outline.transient)
end

# The files of the system's fonts that fontconfig lists, but for Type 1 and
# bitmap fonts, which FrontPane does not read.
function system_font_files()
    Sys.which("fc-list") === nothing && return String[]
    files = unique(readlines(`fc-list --format='%{file}\n'`))
    return sort(filter(f -> isfile(f) && !occursin(r"\.(t1|pfb|pfa|pcf|pcf\.gz|bdf)$"i, f), files))
end

if get(ENV, "FRONTPANE_TEST_SYSTEM_FONTS", "false") == "true"
    @testset "the system's fonts agree with FreeType" begin
        files = system_font_files()
        @test !isempty(files)
        results = Vector{Any}(undef, length(files))
        Threads.@threads for i in eachindex(files)
            data = read(files[i])
            count = length(data) >= 12 && data[1:4] == b"ttcf" ? Int(ntoh(reinterpret(UInt32, data[9:12])[1])) : 1
            faces = try
                [only(Font(data; index).faces) for index in 0:count - 1]
            catch e
                e
            end
            results[i] = faces isa Exception ? faces : map(agreement, faces)
        end
        for (file, result) in zip(files, results)
            if result isa Exception
                @test result isa ArgumentError
                @info "FrontPane does not read $file" exception = result
                continue
            end
            for a in result
                @test a.boxes_differ == 0
                @test a.worst <= 2
            end
        end
        total = sum(sum(a.glyphs for a in r) for r in results if !(r isa Exception))
        @info "compared $total glyphs of $(length(files)) files with FreeType"
    end
end
