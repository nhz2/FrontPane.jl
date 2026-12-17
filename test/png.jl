# PNG images: writing them (`write_png`), and reading them (for color glyphs).

include("png_cases.jl")

decode(png) = FrontPane._decode_png(png, 0, length(png))

# The pixels of `image` as the decoder gives them: straight RGBA, 8 bits a
# channel, row by row.
rgba_bytes(image) = vec(reinterpret(UInt8, permutedims(FrontPane._rgba8.(image))))

# CRC-32 as PNG has it, bit by bit, to check zlib's by.
function crc32(data)
    crc = 0xffffffff
    for byte in data
        crc ⊻= byte
        for _ in 1:8
            crc = isodd(crc) ? (crc >> 1) ⊻ 0xedb88320 : crc >> 1
        end
    end
    return ~crc
end

read_be32(bytes) = Int(bytes[1]) << 24 | Int(bytes[2]) << 16 | Int(bytes[3]) << 8 | Int(bytes[4])

# The chunks of a PNG file, as tag => body, each checked against its CRC.
function png_chunks(png::Vector{UInt8})
    @test png[1:8] == [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
    chunks = Pair{String,Vector{UInt8}}[]
    at = 8
    while at < length(png)
        n = read_be32(png[at + 1:at + 4])
        @test read_be32(png[at + 9 + n:at + 12 + n]) == crc32(png[at + 5:at + 8 + n])
        push!(chunks, String(png[at + 5:at + 8]) => png[at + 9:at + 8 + n])
        at += 12 + n
    end
    @test at == length(png)
    return chunks
end

# The filter byte of each row of a PNG file of `height` rows of `bytes` bytes.
function row_filters(png, height, bytes)
    compressed = reduce(vcat, [body for (tag, body) in png_chunks(png) if tag == "IDAT"])
    inflated = zeros(UInt8, height * (1 + bytes))
    inflated_length = Ref(Culong(length(inflated)))
    @test 0 == ccall((:uncompress, FrontPane.Zlib_jll.libz), Cint, (Ptr{UInt8}, Ref{Culong}, Ptr{UInt8}, Culong),
                     inflated, inflated_length, compressed, length(compressed))
    @test inflated_length[] == length(inflated)
    return inflated[1:1 + bytes:end]
end

@testset "writing PNG images" begin
    level(k) = (k % 256) / 255
    # Each image as RGB if every pixel is opaque, and RGBA otherwise.
    cases = [
        ("black and white", [Gray{N0f8}(isodd(i + j)) for i in 1:9, j in 1:13], 2),
        ("grays", [Gray{N0f8}(level(7i * j)) for i in 1:30, j in 1:30], 2),
        ("grays and alpha", [GrayA{N0f8}(level(i * j), (i + j) / 100) for i in 1:30, j in 1:30], 6),
        ("three colors", [(colorant"red", colorant"lime", colorant"blue")[(i + j) % 3 + 1] for i in 1:9, j in 1:13], 2),
        ("colors", [RGB{N0f8}(level(3i), level(5j), level(i * j)) for i in 1:40, j in 1:40], 2),
        ("colors, one transparent",
         [i == j ? RGBA{N0f8}(0, 0, 0, 0) : RGBA{N0f8}(level(3i), level(5j), level(i * j), 1) for i in 1:40, j in 1:40], 6),
        ("colors and alpha", [RGBA{N0f8}(level(3i), level(5j), level(i * j), (i + j) / 80) for i in 1:40, j in 1:40], 6),
        ("opaque RGBA", [RGBA{N0f8}(level(3i), level(5j), level(i * j), 1) for i in 1:40, j in 1:40], 2),
        ("one pixel", fill(RGBA{N0f8}(0.1, 0.2, 0.3, 0.4), 1, 1), 6),
        ("a wide row", [RGB{N0f8}(0.5, level(j), 0) for i in 1:1, j in 1:1000], 2),
        ("a tall column", [RGBA{N0f8}(0.5, level(i), 0, 0.5) for i in 1:1000, j in 1:1], 6),
    ]
    for (name, image, color_type) in cases
        png = FrontPane._encode_png(image)
        chunks = png_chunks(png)
        @test first.(chunks) == ["IHDR", "sRGB", "gAMA", "IDAT", "IEND"]
        @test chunks[2] == ("sRGB" => [0x00]) && chunks[3] == ("gAMA" => [0x00, 0x00, 0xb1, 0x8f])
        header = chunks[1].second
        @test (read_be32(header[1:4]), read_be32(header[5:8])) == (size(image, 2), size(image, 1))
        @test (header[10], header[9], header[11:13]) == (color_type, 8, [0x00, 0x00, 0x00])
        @test decode(png) == (rgba_bytes(image), size(image, 2), size(image, 1))
        @test FrontPane._encode_png(image) == png               # the same image, the same bytes
    end

    # Every image the reader is tested with, written and read back.
    for (name, _, expected) in PNG_CASES
        image = permutedims(reshape(reinterpret(RGBA{N0f8}, expected), 7, 5))
        @test decode(FrontPane._encode_png(image)) == (expected, 7, 5)
    end

    # The same pixels make the same file, whatever their colors' type.
    grays = cases[2][2]
    png = FrontPane._encode_png(grays)
    @test FrontPane._encode_png(RGB{N0f8}.(grays)) == png
    @test FrontPane._encode_png(RGBA{N0f8}.(grays)) == png
    @test FrontPane._encode_png(BGRA{N0f8}.(grays)) == png
    @test FrontPane._encode_png(RGBA{Float32}.(grays)) == png
    @test FrontPane._encode_png(@view cases[5][2][3:20, 5:31]) == FrontPane._encode_png(cases[5][2][3:20, 5:31])
    # Colors are rounded as a vertex's are: clamped, NaN taken as 0.
    odd = [RGBA{Float32}(2, NaN, 0.5, -1) RGBA{Float32}(0.2, 0.4, 0.6, 0.5) HSV(120, 0.5, 0.5)]
    @test decode(FrontPane._encode_png(odd))[1] == rgba_bytes(odd) ==
          [0xff, 0x00, 0x80, 0x00, 0x33, 0x66, 0x99, 0x80, 0x40, 0x80, 0x40, 0xff]

    # Each row is filtered in the way that suits it.
    smooth = [RGB{N0f8}(level(i + j), level(2i), level(255 - j)) for i in 1:64, j in 1:64]
    filters = row_filters(FrontPane._encode_png(smooth), 64, 3 * 64)
    @test all(<=(4), filters) && count(!=(0), filters) > 32
    @test length(FrontPane._encode_png(smooth)) < 3 * 64 * 64 ÷ 10
    @test all(<=(4), row_filters(FrontPane._encode_png(cases[7][2]), 40, 4 * 40))

    # To a file or a stream, it is the same bytes.
    png = FrontPane._encode_png(smooth)
    mktempdir() do dir
        path = joinpath(dir, "smooth.png")
        @test write_png(path, smooth) == length(png)
        @test read(path) == png
    end
    io = IOBuffer()
    @test write_png(io, smooth) == length(png) && take!(io) == png
    @test png[end - 11:end] == hex2bytes("0000000049454e44ae426082")

    @test_throws ArgumentError FrontPane._encode_png(Matrix{RGB{N0f8}}(undef, 0, 5))
    @test_throws ArgumentError write_png(IOBuffer(), Matrix{RGB{N0f8}}(undef, 3, 0))
end

@testset "a screenshot as a PNG image" begin
    window = headless(size = (120, 70), background = RGBA(0.1, 0.2, 0.3, 0.5))
    begin_drawing!(window)
    draw_rect!(window, PixelRect(10, 10, 60, 30), RGBA{N0f8}(0.9, 0.3, 0.1, 1))
    draw_text!(window, "Abc", 15, 50; size = 16)
    end_drawing!(window)
    image = screenshot(window)
    @test decode(FrontPane._encode_png(image)) == (rgba_bytes(image), 120, 70)
    close(window)
end

@testset "reading PNG images" begin
    for (name, png, expected) in PNG_CASES
        @test FrontPane._decode_png(png, 0, length(png)) == (expected, 7, 5)
        # It can be anywhere in the file.
        @test FrontPane._decode_png([zeros(UInt8, 3); png; 0x00], 3, length(png)) == (expected, 7, 5)
    end
    png = PNG_CASES[1][2]
    @test FrontPane._decode_png(png, 0, length(png) - 1) !== nothing            # without its end
    # Damaged ones are not read, and nothing is read outside them.
    @test FrontPane._decode_png(png, 0, 20) === nothing                         # cut short
    @test FrontPane._decode_png(png, 1, length(png) - 1) === nothing            # not a PNG image
    @test FrontPane._decode_png(png, 0, length(png) + 1) === nothing            # past the end of the file
    @test FrontPane._decode_png(png, -1, 8) === nothing
    idat = findfirst(codeunits("IDAT"), png)[1]
    damaged = copy(png); damaged[idat + 6] ⊻= 0xff                              # compressed data
    @test FrontPane._decode_png(damaged, 0, length(damaged)) === nothing
    huge = copy(png); huge[17:20] .= (0x00, 0x00, 0x10, 0x00)                    # 4096 pixels wide
    @test FrontPane._decode_png(huge, 0, length(huge)) === nothing
    narrow = copy(png); narrow[20] = 0x06                                       # 6 pixels wide, as data for 7
    @test FrontPane._decode_png(narrow, 0, length(narrow)) === nothing
    for (at, value) in ((25, 0x07), (26, 0x05), (27, 0x01), (28, 0x01), (29, 0x02))   # bad header fields
        bad = copy(png); bad[at] = value
        @test FrontPane._decode_png(bad, 0, length(bad)) === nothing
    end
end
