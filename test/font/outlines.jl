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
