# PNG images: writing them, for `write_png`, and reading them, for the color
# glyphs of fonts (see font/bitmaps.jl). zlib compresses them both ways.

using Zlib_jll: Zlib_jll

const PNG_SIGNATURE = (0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a)

# ---------------------------------------------------------------------------
# Writing PNG images.

"""
    write_png(filename, image) -> Int
    write_png(io::IO, image) -> Int

Write `image`, a matrix of colors indexed `image[row, column]` with
`image[1, 1]` at the top-left, as [`screenshot`](@ref) returns it, as a PNG
file, and return the number of bytes written:

    write_png("frame.png", screenshot(window))

Any `Colors.jl` color will do, taken as sRGB-encoded with straight (not
premultiplied) alpha, as `Colors.jl` has them; the file is marked as sRGB.
Each channel is clamped to 0 to 1 and rounded to 8 bits, NaN taken as 0, as
for a [`Vertex`](@ref); nothing else is lost.

The file is RGB if every pixel is opaque and RGBA otherwise, 8 bits a
channel, so `FileIO.load` reads it back as a `Matrix{RGB{N0f8}}` or a
`Matrix{RGBA{N0f8}}` of the same colors: compare it with
`RGBA{N0f8}.(loaded) == image`. It is compressed by zlib at its default
level, 6: a few percent larger than at its highest, 9, and several times
faster. It has no time or other metadata, so the same image always makes the
same bytes.
"""
write_png(io::IO, image::AbstractMatrix{<:Colorant}) = write(io, _encode_png(image))
write_png(filename::AbstractString, image::AbstractMatrix{<:Colorant}) =
    open(io -> write_png(io, image), filename, "w")

# The PNG file of `image`, as `write_png` writes it.
function _encode_png(image::AbstractMatrix{<:Colorant})
    height, width = size(image)
    (width > 0 && height > 0) || throw(ArgumentError("a PNG image has pixels, and this one is $height×$width"))
    max(width, height) <= typemax(Int32) || throw(ArgumentError("a PNG image is at most $(typemax(Int32)) pixels across"))
    opaque = all(color -> _rgba8(color).alpha == 1, image)
    step = opaque ? 3 : 4                                       # bytes a pixel: RGB or RGBA
    bytes = step * width
    # Each row is filtered in the way that makes its bytes smallest, counted
    # as signed, which deflate packs best as a rule.
    filtered = Vector{UInt8}(undef, height * (1 + bytes))
    line, previous = zeros(UInt8, bytes), zeros(UInt8, bytes)  # previous: the row above, zeros above the first
    for (y, row) in enumerate(axes(image, 1))
        for (x, column) in enumerate(axes(image, 2))
            c = _rgba8(image[row, column])
            at = step * (x - 1)
            line[at + 1], line[at + 2], line[at + 3] = reinterpret(c.r), reinterpret(c.g), reinterpret(c.b)
            opaque || (line[at + 4] = reinterpret(c.alpha))
        end
        _png_filter_row!(filtered, (y - 1) * (1 + bytes), line, previous, step)
        line, previous = previous, line
    end

    png = collect(UInt8, PNG_SIGNATURE)
    header = UInt8[]
    _put_be32!(header, width)
    _put_be32!(header, height)
    append!(header, (0x08, opaque ? 0x02 : 0x06, 0x00, 0x00, 0x00))  # 8 bits, RGB or RGBA, deflate, adaptive filters, not interlaced
    _png_chunk!(png, "IHDR", header)
    _png_chunk!(png, "sRGB", [0x00])                                     # perceptual rendering intent
    _png_chunk!(png, "gAMA", UInt8[0x00, 0x00, 0xb1, 0x8f])               # 1/2.2, as 45455, for decoders that do not know sRGB
    compressed = _zlib_compress(filtered)
    for start in 1:typemax(Int32):length(compressed)                      # chunks are at most 2³¹ - 1 bytes long
        _png_chunk!(png, "IDAT", @view compressed[start:min(end, start + typemax(Int32) - 1)])
    end
    _png_chunk!(png, "IEND", UInt8[])
    return png
end

# Put `line`, whose pixels are `step` bytes each, filtered in the way that
# makes its bytes smallest, after its filter byte at `at` of `out`, given the
# row above it.
function _png_filter_row!(out::Vector{UInt8}, at::Int, line::Vector{UInt8}, previous::Vector{UInt8}, step::Int)
    best, best_cost = 0, typemax(Int)
    for filter in 0:4
        cost = 0
        for i in eachindex(line)
            cost += abs(Int(_png_filtered(filter, line, previous, i, step) % Int8))
            cost >= best_cost && break
        end
        if cost < best_cost
            best, best_cost = filter, cost
        end
    end
    out[at + 1] = best % UInt8
    for i in eachindex(line)
        out[at + 1 + i] = _png_filtered(best, line, previous, i, step)
    end
    return nothing
end

# Byte `i` of `line` filtered with `filter`: what is left of it when what the
# bytes before it and above it predict is taken away. `_unfilter!` undoes it.
function _png_filtered(filter::Int, line::Vector{UInt8}, previous::Vector{UInt8}, i::Int, step::Int)
    a = i > step ? Int(line[i - step]) : 0
    b = Int(previous[i])
    c = i > step ? Int(previous[i - step]) : 0
    predicted = filter == 1 ? a : filter == 2 ? b : filter == 3 ? (a + b) >> 1 :
                filter == 4 ? _paeth(a, b, c) : 0
    return (Int(line[i]) - predicted) % UInt8
end

function _put_be32!(out::Vector{UInt8}, value::Integer)
    append!(out, ((value >> 24) % UInt8, (value >> 16) % UInt8, (value >> 8) % UInt8, value % UInt8))
    return out
end

# Append the chunk of `tag` with `body` to `out`: its length, tag, body and
# the CRC of its tag and body.
function _png_chunk!(out::Vector{UInt8}, tag::String, body::AbstractVector{UInt8})
    _put_be32!(out, length(body))
    start = length(out) + 1
    append!(out, codeunits(tag))
    append!(out, body)
    return _put_be32!(out, _crc32(@view out[start:end]))
end

_crc32(data::AbstractVector{UInt8}) =
    ccall((:crc32, Zlib_jll.libz), Culong, (Culong, Ptr{UInt8}, Cuint), 0, data, length(data)) % UInt32

# `data` compressed by zlib at its default level, 6. Level 9 makes screenshots
# only 3 to 6% smaller and takes 3 to 10 times as long.
function _zlib_compress(data::Vector{UInt8})
    bound = ccall((:compressBound, Zlib_jll.libz), Culong, (Culong,), length(data))
    compressed = Vector{UInt8}(undef, bound)
    compressed_length = Ref(Culong(bound))
    result = ccall((:compress2, Zlib_jll.libz), Cint, (Ptr{UInt8}, Ref{Culong}, Ptr{UInt8}, Culong, Cint),
                   compressed, compressed_length, data, length(data), 6)
    result == 0 || error("zlib could not compress the image (error $result)")
    return resize!(compressed, compressed_length[])
end

# ---------------------------------------------------------------------------
# Reading PNG images.


# Images bigger than this are not read: emoji are a hundred or so pixels
# across.
const MAX_PNG_SIDE = 1024

# The passes of an interlaced image: the first column and row of each, and
# the columns and rows from one pixel of it to the next.
const ADAM7 = ((0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4), (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2))

_be32(data::Vector{UInt8}, at::Int) =
    Int(data[at + 1]) << 24 | Int(data[at + 2]) << 16 | Int(data[at + 3]) << 8 | Int(data[at + 4])

# The PNG image of `length` bytes from `start` (counting from 0) of `data`, as
# RGBA, sRGB-encoded with straight alpha, as PNG has it, 4 bytes a pixel row
# by row, with its width and height; or `nothing` if it is damaged, too big,
# or not a PNG image.
function _decode_png(data::Vector{UInt8}, start::Int, png_length::Int)
    stop = start + png_length
    (0 <= start && stop <= length(data) && png_length >= 8 &&
     all(k -> data[start + k] == PNG_SIGNATURE[k], 1:8)) || return nothing
    width = height = depth = color_type = interlace = 0
    palette, transparency, compressed = UInt8[], UInt8[], UInt8[]
    at = start + 8
    while at + 12 <= stop
        chunk_length, tag = _be32(data, at), String(data[at + 5:at + 8])
        body = at + 8
        (chunk_length >= 0 && body + chunk_length + 4 <= stop) || return nothing
        chunk = @view data[body + 1:body + chunk_length]
        if tag == "IHDR"
            chunk_length == 13 || return nothing
            width, height = _be32(data, body), _be32(data, body + 4)
            depth, color_type, interlace = Int(chunk[9]), Int(chunk[10]), Int(chunk[13])
            (chunk[11] == 0 && chunk[12] == 0) || return nothing
        elseif tag == "PLTE"
            palette = collect(chunk)
        elseif tag == "tRNS"
            transparency = collect(chunk)
        elseif tag == "IDAT"
            append!(compressed, chunk)
        elseif tag == "IEND"
            break
        end
        at = body + chunk_length + 4
    end
    channels = color_type in (0, 2, 3, 4, 6) ? (1, 0, 3, 1, 2, 0, 4)[color_type + 1] : 0
    (channels > 0 && depth in (color_type in (0, 3) ? (1, 2, 4, 8, 16) : (8, 16)) &&
     !(color_type == 3 && depth == 16) && 0 < width <= MAX_PNG_SIDE && 0 < height <= MAX_PNG_SIDE &&
     interlace in (0, 1)) || return nothing
    format = PngFormat(width, height, channels, depth, color_type, palette, transparency)
    return _png_pixels(compressed, format, interlace == 0 ? [(0, 0, 1, 1)] : collect(ADAM7))
end

# What the pixels of a PNG image are: its header, palette and transparency.
struct PngFormat
    width::Int
    height::Int
    channels::Int
    depth::Int                          # bits a channel
    color_type::Int
    palette::Vector{UInt8}
    transparency::Vector{UInt8}
end

# The bytes of a row of `width` pixels, after the byte that says how it is
# filtered: its pixels' bits, to whole bytes.
_png_row_bytes(format::PngFormat, width::Int) = cld(width * format.channels * format.depth, 8)

# The pixels of an image from its `compressed` data, made of `passes`, as
# `_decode_png` returns them.
function _png_pixels(compressed::Vector{UInt8}, format::PngFormat, passes::Vector{NTuple{4,Int}})
    width, height = format.width, format.height
    # The size of each pass, and of all of them inflated.
    sizes = [(cld(width - x, dx), cld(height - y, dy)) for (x, y, dx, dy) in passes]
    total = 0
    for (w, h) in sizes
        w > 0 && h > 0 && (total += h * (1 + _png_row_bytes(format, w)))
    end
    inflated = zeros(UInt8, total)
    inflated_length = Ref(Culong(total))
    result = ccall((:uncompress, Zlib_jll.libz), Cint, (Ptr{UInt8}, Ref{Culong}, Ptr{UInt8}, Culong),
                   inflated, inflated_length, compressed, length(compressed))
    (result == 0 && inflated_length[] == total) || return nothing
    rgba = zeros(UInt8, 4width * height)
    step = max(1, format.channels * format.depth ÷ 8)   # the bytes from a pixel to the same byte of the one before
    at = 0
    for ((x0, y0, dx, dy), (w, h)) in zip(passes, sizes)
        (w > 0 && h > 0) || continue
        bytes = _png_row_bytes(format, w)
        for row in 0:h - 1
            _unfilter!(inflated, at, bytes, row == 0 ? -1 : at - bytes - 1, step) || return nothing
            line = @view inflated[at + 2:at + 1 + bytes]
            y = y0 + row * dy
            for column in 0:w - 1
                pixel = _png_pixel(line, column, format)
                to = 4(width * y + x0 + column * dx)
                for k in 1:4
                    rgba[to + k] = pixel[k]
                end
            end
            at += 1 + bytes
        end
    end
    return rgba, width, height
end

# Undo the filter of the row of `bytes` bytes after the filter byte at `at`
# of `data`, given where the row before it starts the same way (-1 for none).
function _unfilter!(data::Vector{UInt8}, at::Int, bytes::Int, before::Int, step::Int)
    filter = data[at + 1]
    filter <= 4 || return false
    for i in 1:bytes
        k = at + 1 + i
        a = i > step ? Int(data[k - step]) : 0
        b = before >= 0 ? Int(data[before + 1 + i]) : 0
        c = (i > step && before >= 0) ? Int(data[before + 1 + i - step]) : 0
        predicted = filter == 1 ? a : filter == 2 ? b : filter == 3 ? (a + b) >> 1 :
                    filter == 4 ? _paeth(a, b, c) : 0
        data[k] = (Int(data[k]) + predicted) % UInt8
    end
    return true
end

function _paeth(a::Int, b::Int, c::Int)
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    return pa <= pb && pa <= pc ? a : pb <= pc ? b : c
end

# Pixel `column` (from 0) of `line`, the row of an image, as straight RGBA.
function _png_pixel(line::AbstractVector{UInt8}, column::Int, format::PngFormat)
    depth, color_type, transparency = format.depth, format.color_type, format.transparency
    if depth < 8                         # one channel, several pixels a byte, the first in the high bits
        bit = column * depth
        raw = Int(line[bit ÷ 8 + 1] >> (8 - depth - bit % 8)) & (1 << depth - 1)
        first = UInt8(raw * 255 ÷ (1 << depth - 1))
        at, bytes = 0, 1
    else
        bytes = depth ÷ 8
        at = column * format.channels * bytes
        raw = bytes == 1 ? Int(line[at + 1]) : Int(line[at + 1]) << 8 | Int(line[at + 2])
        first = line[at + 1]
    end
    if color_type == 3
        palette = format.palette
        3raw + 3 <= length(palette) || return (0x00, 0x00, 0x00, 0x00)
        alpha = raw < length(transparency) ? transparency[raw + 1] : 0xff
        return (palette[3raw + 1], palette[3raw + 2], palette[3raw + 3], alpha)
    elseif color_type == 0
        transparent = length(transparency) >= 2 && raw == Int(transparency[1]) << 8 | Int(transparency[2])
        return (first, first, first, transparent ? 0x00 : 0xff)
    elseif color_type == 4
        return (first, first, first, _png_sample(line, at, bytes, 2))
    end
    green, blue = _png_sample(line, at, bytes, 2), _png_sample(line, at, bytes, 3)
    if color_type == 2
        transparent = length(transparency) >= 6
        for k in 1:3
            transparent || break
            transparent = _png_word(line, at, bytes, k) == Int(transparency[2k - 1]) << 8 | transparency[2k]
        end
        return (first, green, blue, transparent ? 0x00 : 0xff)
    end
    return (first, green, blue, _png_sample(line, at, bytes, 4))
end

# Channel `k` of the pixel at `at` of a row, of `bytes` bytes.
_png_word(line::AbstractVector{UInt8}, at::Int, bytes::Int, k::Int) =
    bytes == 1 ? Int(line[at + k]) : Int(line[at + 2k - 1]) << 8 | Int(line[at + 2k])

# The high byte of channel `k` of the pixel at `at` of a row.
_png_sample(line::AbstractVector{UInt8}, at::Int, bytes::Int, k::Int) = line[at + (k - 1) * bytes + 1]
