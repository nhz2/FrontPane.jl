# Shared by the test files.

headless(; kwargs...) = open_window(; headless = true, software = !GPU, validation = VALIDATION, kwargs...)

const WHITE = RGBA(1, 1, 1, 1)

# Two triangles covering the rectangle, with a constant color and texel.
function rect!(window, x, y, w, h, color; u = 0, v = 0)
    a, b = Vertex(x, y, u, v, color), Vertex(x + w, y, u, v, color)
    c, d = Vertex(x + w, y + h, u, v, color), Vertex(x, y + h, u, v, color)
    draw_tri!(window, a, b, c)
    draw_tri!(window, a, c, d)
end

# Call `f` with the address of what `x` holds, as `ccall` would pass it as a
# `P`: converted with `cconvert`, which is kept alive while `f` runs.
function with_pointer(f, ::Type{P}, x) where {P<:Ptr}
    converted = Base.cconvert(P, x)
    return GC.@preserve converted f(Base.unsafe_convert(P, converted))
end

# Whether a texel's color is no more than its alpha allows, with its alpha
# multiplied in, in linear light, and sRGB-encoded.
is_premultiplied(p) =
    all(c -> reinterpret(c) <= reinterpret(FrontPane._coverage_texel(reinterpret(p.alpha)).r) + 1, (p.r, p.g, p.b))

# The texel of a straight sRGB color of four bytes.
function texel_of_straight(r, g, b, a)
    alpha = a / 255.0f0
    linear(c) = FrontPane.SRGB_DECODED[c + 1] * alpha
    return FrontPane._texel(linear(r), linear(g), linear(b), alpha)
end

close_to(pixel, color; tolerance = 2 / 255) =
    all(abs(Float64(getfield(pixel, f)) - Float64(getfield(convert(RGBA{Float64}, color), f))) <= tolerance
        for f in (:r, :g, :b, :alpha))

# A small enum of our own, to test the macro apart from `Button`.
module Fruits
    using FrontPane: @namespaced_enum
    @namespaced_enum Fruit::UInt8 Basket begin
        apple
        pear = 5
        plum; fig
    end
end

# The keys held for shortcuts (select all, copy, ...) and for moving by words,
# which macOS has on other keys than the rest.
const COMMAND = Sys.isapple() ? Buttons.key_left_super : Buttons.key_left_control
const WORDS = Sys.isapple() ? Buttons.key_left_alt : Buttons.key_left_control

# The file the default font is read from.
const ARTIFACTS_TOML = joinpath(dirname(@__DIR__), "Artifacts.toml")
const JULIAMONO_PATH = joinpath(artifact_path(artifact_hash("JuliaMono", ARTIFACTS_TOML)), "JuliaMono-Regular.ttf")

# The fonts of the whole DejaVu release, of which the package has only
# DejaVuSans.ttf: downloaded the first time the tests need them, checked, and
# kept as an artifact.
function dejavu(name)
    tree = Base.SHA1("593260a2736434f271a0f7eb6f9282b68cc0c4af")
    if !artifact_exists(tree)
        url = "https://github.com/dejavu-fonts/dejavu-fonts/releases/download/version_2_37/dejavu-fonts-ttf-2.37.tar.bz2"
        downloaded = download_artifact(tree, url, "fa9ca4d13871dd122f61258a80d01751d603b4d3ee14095d65453b4e846e17d7")
        downloaded === true || throw(downloaded)
    end
    return joinpath(artifact_path(tree), "dejavu-fonts-ttf-2.37", "ttf", name * ".ttf")
end

# Font files the package does not come with, downloaded the first time the
# tests need them, checked, and kept as an artifact, whose tree hash is
# `tree`, for the next time: a vector of (URL, name, SHA-256).
function downloaded_artifact(tree::Base.SHA1, files)
    if !artifact_exists(tree)
        made = create_artifact() do dir
            for (url, name, hash) in files
                path = joinpath(dir, name)
                download(url, path)
                bytes2hex(open(sha256, path)) == hash || error("$url is not the file the tests know")
                # The tree hash counts whether a file is executable. On
                # Windows a downloaded file takes its folder's permissions,
                # which can make it executable, so set them as Pkg does.
                chmod(path, 0o644)
            end
        end
        made == tree || error("the artifact of $(first.(files)) is $made, not $tree")
    end
    return artifact_path(tree)
end

# Mozilla's build of Twemoji, a font of color emoji ('COLR' version 0).
twemoji_path() = joinpath(downloaded_artifact(Base.SHA1("cdb4ce20e074d6b6a67659a99b0721deb963a769"), [
    ("https://github.com/mozilla/twemoji-colr/releases/download/v0.7.0/Twemoji.Mozilla.ttf",
     "Twemoji.Mozilla.ttf", "6d90152ee0d29e82fe2a87793af5aa4b7ad13e6538360889e141e81ed299ee8e")]),
    "Twemoji.Mozilla.ttf")

# Google's fonts of test glyphs for 'COLR' version 1, with every kind of paint,
# the same as fonts with a clip list, without one, and variable: see
# https://github.com/googlefonts/color-fonts/blob/main/config/test_glyphs-glyf_colr_1.py
const COLR1_FONTS = [
    ("test_glyphs-glyf_colr_1.ttf", "8aa611b1ca97044ac6f13dc982fde29256612f0a5acc6ef47ca541a7a5b99b28"),
    ("test_glyphs-glyf_colr_1_no_cliplist.ttf", "27a99ab512b0057c10f8e40d13130b3cf45fd581fa17721e312c09204b842a64"),
    ("test_glyphs-glyf_colr_1_variable.ttf", "ad575a09d6748aebcb3b90ffd384c64d5c64b5fd9927967e7cd7cc0d70c98d34"),
]
colr1_path(name) = joinpath(downloaded_artifact(Base.SHA1("c4eb0b1cda2ab698c1d1badd391d4547773da505"), [
    ("https://raw.githubusercontent.com/googlefonts/color-fonts/e830e042b0e93fd5b0197a7fe9f0398f6d87f467/fonts/$file",
     file, hash) for (file, hash) in COLR1_FONTS]), name)

# Noto Color Emoji as 'COLR' version 1, the emoji font of Fedora and of
# Chrome.
noto_colr1_path() = joinpath(downloaded_artifact(Base.SHA1("ed03a043592f717213d1a8ab72a477ec3b48846e"), [
    ("https://raw.githubusercontent.com/googlefonts/noto-emoji/v2026-09-24-unicode18_0/2D/fonts/Noto-COLRv1.ttf",
     "Noto-COLRv1.ttf", "b8e25ea68db82f9e4d0aee921f4420be2be39887bd5c893a2ad98710531f9d0c")]),
    "Noto-COLRv1.ttf")

# Small fonts of color bitmaps ('CBLC' and 'CBDT') from HarfBuzz's tests: a
# few glyphs of Noto Color Emoji, kept with each kind of index of where the
# images are, and in one or two sizes, and two fonts with the images' metrics
# in the index.
const CBDT_FONTS = [
    ("NotoColorEmoji.subset.ttf", "67c04abfbef8f3a1102d21ae8112adeb4fed7e74a05dc1e40825d81b82086ab7"),
    ("NotoColorEmoji.subset.index_format3.ttf", "eed4b14890a282e0dab6c3be5a4f11458c3fed5cf426aa249aadbf6ec7723236"),
    ("NotoColorEmoji.subset.multiple_size_tables.ttf",
     "b4a059c85eefc9cdd83fb568bf39ffdb9f4d7f7c028386e95abd19ec6a5469e9"),
    ("cbdt-format19-index2.ttf", "4e959ee68990ecc98ca2ad9b26ef38dc0fa24df0c3b5b3cbfc864b8f8b20b4d6"),
    ("cbdt-format19-index5.ttf", "384b177ed5fe227e74a3bcf3d234d3f4c020bdee549682c1b515084cb3bcda27"),
]
cbdt_path(name) = joinpath(downloaded_artifact(Base.SHA1("5ef5015b3d2730f81fd1032571bd6b174e98ff61"), [
    ("https://raw.githubusercontent.com/harfbuzz/harfbuzz/15.2.0/test/api/fonts/$file", file, hash)
    for (file, hash) in CBDT_FONTS]), name)

# FreeType, which the tests check the reading of fonts against.
const FT = FreeType

# Open `face` in FreeType and call `f` with the FT_Face. Unless FreeType
# must be able to open it (`required`), return nothing if it cannot.
function with_freetype_face(f, face; required::Bool = true)
    library = Ref{FT.FT_Library}(C_NULL)
    @assert FT.FT_Init_FreeType(library) == 0
    handle = Ref{FT.FT_Face}(C_NULL)
    data = face.data
    try
        GC.@preserve data begin
            opened = FT.FT_New_Memory_Face(library[], pointer(data), length(data), face.index, handle) == 0
            required && @assert opened
            opened || return nothing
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

# Fonts of CFF outlines from HarfBuzz's tests: a few glyphs each of Source Han
# Sans (CID-keyed, with font dicts), of Adobe's prototype variable font (CFF2),
# and of fonts with "seac" accented glyphs, flex, an expert charset, and the
# dotsection operator; and the whole of Source Sans Pro.
const CFF_FONTS = [
    ("AdobeVFPrototype.abc.otf", "f5bf9efe5b1aab25e2eb4dbaee0e1a2dff257dab4badf941fad63e4868d39048"),
    ("SourceHanSans-Regular.41,3041,4C2E.otf", "5db26fc23bca49e8404e0a0f50b131fd6a157583af94820babe33503e3d058b5"),
    ("SourceHanSans-Regular.41,4C2E.otf", "15acdc5728f8311dda1a37578f1a94d49add3418b52269b23fab76d213550fb4"),
    ("SourceSansPro-Regular.otf", "cd978d919f1c6015f2b61530ece710215762bc39ba54e0b977005582c9b86a1d"),
    ("cff1_dotsect.nohints.otf", "513d69c3d1007587ff210b892f602ab4fd12c998e43ab2cee2794d95ac7f472d"),
    ("cff1_expert.otf", "df64b9f3e5e5bd6178ef53f3c9a8de050159485e66f296faf1c27c4851be6b39"),
    ("cff1_flex.otf", "5ca9c999cadd86c053ba92204b4bab4fe049656ae346f906e8a003c06af034e5"),
    ("cff1_seac.otf", "4ee08ad34af3e7e0516f39271a361218edbdb8bd630b9c9d0934ad81172701f8"),
]
cff_path(name) = joinpath(downloaded_artifact(Base.SHA1("929639fb3817187b31cbcee36ed748e06331b1c9"), [
    ("https://raw.githubusercontent.com/harfbuzz/harfbuzz/15.2.0/test/api/fonts/$file", file, hash)
    for (file, hash) in CFF_FONTS]), name)

# A font collection (a .ttc file) made of the given font files' bytes, in order.
function font_collection(fonts::Vector{UInt8}...)
    u32(x) = reinterpret(UInt8, [hton(UInt32(x))])
    padded(n) = 4 * cld(n, 4)
    bases = Int[]
    cursor = padded(12 + 4 * length(fonts))
    for font in fonts
        push!(bases, cursor)
        cursor += padded(length(font))
    end
    out = vcat(Vector{UInt8}("ttcf"), u32(0x00010000), u32(length(fonts)), map(u32, bases)...)
    for (font, base) in zip(fonts, bases)
        append!(out, zeros(UInt8, base - length(out)))
        copy = Base.copy(font)
        # Offsets in the table directory are from the start of the file.
        for i in 0:Int(ntoh(reinterpret(UInt16, font[5:6])[1])) - 1
            at = 12 + 16i + 8
            offset = ntoh(reinterpret(UInt32, font[at + 1:at + 4])[1])
            copy[at + 1:at + 4] = u32(offset + base)
        end
        append!(out, copy)
    end
    return out
end
