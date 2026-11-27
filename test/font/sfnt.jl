# Reading font files: what layout needs, checked against FreeType's own reading
# of the same files.

const FT = OpenWindows.FT

# Open `face` in FreeType and call `f` with the FT_Face.
function with_freetype_face(f, face)
    library = Ref{FT.FT_Library}(C_NULL)
    @assert FT.FT_Init_FreeType(library) == 0
    handle = Ref{FT.FT_Face}(C_NULL)
    data = face.data
    try
        GC.@preserve data begin
            @assert FT.FT_New_Memory_Face(library[], pointer(data), length(data), face.index, handle) == 0
            try
                return f(handle[])
            finally
                FT.FT_Done_Face(handle[])
            end
        end
    finally
        FT.FT_Done_FreeType(library[])
    end
end

@testset "the default font" begin
    font = default_font()
    @test default_font() === font
    @test sprint(show, font) == "Font(JuliaMono Regular)"
    face = only(font.faces)
    @test face.family == "JuliaMono" && face.style == "Regular"
    @test face.units_per_em == 2000 && face.index == 0
    # Faces are known by their bytes and index, not by the object.
    again = Font(JULIAMONO)
    @test again == font && hash(again) == hash(font) && again.faces[1].id == face.id
    @test Font(collect(face.data)) == font
    @test Font(view(collect(face.data), :)) == font
    # The bytes are copied, so changing them afterwards changes nothing.
    bytes = read(JULIAMONO)
    copied = Font(bytes)
    fill!(bytes, 0x00)
    @test copied == font && copied.faces[1].data == face.data
    @test Font(dejavu("DejaVuSerif")) != font
end

@testset "DejaVu Sans" begin
    # The tests of layout check DEJAVU_SANS against known numbers.
    @test sprint(show, DEJAVU_SANS) == "Font(DejaVu Sans Book)"
    face = only(DEJAVU_SANS.faces)
    @test face.family == "DejaVu Sans" && face.style == "Book"
    @test face.units_per_em == 2048 && face.index == 0
    @test Font(dejavu("DejaVuSans")) == DEJAVU_SANS != default_font()
end

@testset "agrees with FreeType: $(basename(path))" for path in
        (JULIAMONO, dejavu.(("DejaVuSans", "DejaVuSerif", "DejaVuSansMono", "DejaVuSans-Bold", "DejaVuSans-ExtraLight"))...)
    face = only(Font(path).faces)
    with_freetype_face(face) do handle
        record = unsafe_load(handle)
        @test face.glyph_count == record.num_glyphs
        @test (face.units_per_em, face.ascender, face.descender) ==
              (record.units_per_EM, record.ascender, record.descender)
        @test face.ascender - face.descender + face.line_gap == record.height
        @test all(UInt32(0):UInt32(0x2ffff)) do code
            OpenWindows._glyph_index(face.charmap, code) == FT.FT_Get_Char_Index(handle, code)
        end
        advance = Ref{FT.FT_Fixed}(0)
        @test all(0:face.glyph_count - 1) do glyph
            ccall((:FT_Get_Advance, FT.libfreetype), Cint, (FT.FT_Face, Cuint, Int32, Ptr{FT.FT_Fixed}),
                  handle, glyph, FT.FT_LOAD_NO_SCALE, advance)
            face.advances[min(glyph + 1, end)] == advance[]
        end
        glyphs = filter(!iszero, [FT.FT_Get_Char_Index(handle, UInt32(c))
                                  for c in ['A':'Z'; 'a':'z'; '0':'9'; collect(".,;:'\"-()")]])
        kerning = Ref(FT.FT_Vector(0, 0))
        @test all(Iterators.product(glyphs, glyphs)) do (left, right)
            FT.FT_Get_Kerning(handle, left, right, FT.FT_KERNING_UNSCALED, kerning)
            get(face.kerning, OpenWindows._kern_key(UInt32(left), UInt32(right)), 0) == kerning[].x
        end
    end
end

@testset "font metrics" begin
    font = DEJAVU_SANS
    metrics = font_metrics(font, 16)
    @test metrics.ascent > metrics.descent > 0
    @test font_metrics(font, 32).line_height > 1.8 * metrics.line_height
    @test font_metrics(font, 14) == OpenWindows.FontMetrics(13, 4, 17)
    # Whole pixels, and a line always holds the font's ascent and descent.
    @test all(1:0.25:100) do size
        m = font_metrics(font, size)
        all(isinteger, (m.ascent, m.descent, m.line_height)) && m.line_height >= m.ascent + m.descent
    end
    # They are the first face's.
    serif = Font(dejavu("DejaVuSerif"))
    @test font_metrics(Font(serif, font), 20) == font_metrics(serif, 20)
    @test_throws ArgumentError font_metrics(font, 0)
    @test_throws ArgumentError font_metrics(font, NaN)
    @test_throws ArgumentError font_metrics(font, 2001)
end

@testset "combining fonts" begin
    light, sans = Font(dejavu("DejaVuSans-ExtraLight")), DEJAVU_SANS
    both = Font(light, sans)
    @test both.faces == [light.faces[1], sans.faces[1]]
    @test sprint(show, both) == "Font(DejaVu Sans ExtraLight, DejaVu Sans Book)"
    @test Font(both, Font(dejavu("DejaVuSerif"))).faces[3].family == "DejaVu Serif"
    @test Font(light) == light
    @test both != Font(sans, light)
    @test_throws MethodError Font()
end

@testset "font collections" begin
    sans, serif = read(dejavu("DejaVuSans")), read(dejavu("DejaVuSerif"))
    collection = font_collection(sans, serif)
    first, second = Font(collection), Font(collection; index = 1)
    @test sprint(show, first) == "Font(DejaVu Sans Book)"
    @test sprint(show, second) == "Font(DejaVu Serif Book)"
    @test second.faces[1].index == 1
    # The same bytes with another index are another face.
    @test first != second && first != Font(sans)
    @test first.faces[1].charmap.starts == Font(sans).faces[1].charmap.starts
    @test second.faces[1].advances == Font(serif).faces[1].advances
    @test_throws "has 2 faces" Font(collection; index = 2)
    @test_throws "has one face" Font(sans; index = 1)
    @test_throws ArgumentError Font(collection; index = -1)
end

@testset "files that are not fonts" begin
    @test_throws "too short" Font(UInt8[1, 2, 3, 4])
    @test_throws "does not start like one" Font(rand(UInt8, 1000))
    @test_throws "decompress" Font(vcat(Vector{UInt8}("wOFF"), zeros(UInt8, 100)))
    # A font with no tables, and one cut short.
    @test_throws "no 'head' table" Font(vcat(UInt8[0, 1, 0, 0], zeros(UInt8, 8)))
    sans = read(dejavu("DejaVuSans"))
    @test_throws "past the end of the file" Font(sans[1:5000])
    @test_throws SystemError Font(joinpath(@__DIR__, "no such font.ttf"))
end
