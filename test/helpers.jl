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

# The fonts of the DejaVu release, whose contents the tests know.
const DEJAVU = joinpath(artifact_path(artifact_hash("DejaVu", ARTIFACTS_TOML)), "dejavu-fonts-ttf-2.37", "ttf")
dejavu(name) = joinpath(DEJAVU, name * ".ttf")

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
