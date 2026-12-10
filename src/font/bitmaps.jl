# Color glyphs that are PNG images, from the 'CBLC' and 'CBDT' tables, as
# Noto Color Emoji has them. FreeType reads PNG images only when it is built
# with libpng, which FreeType2_jll is not, so they are read here: where each
# glyph's image is, when the face is loaded, and the image itself when the
# glyph is rendered, scaled from the size it was made at to the size of the
# text (see `_render_bitmap_glyph!`). PNG itself is read in png.jl.
#
# A face can have them in several sizes. Each glyph is drawn from the size
# HarfBuzz would choose: the smallest that is not smaller than the text, else
# the largest; of those that have the glyph. Images of other formats than PNG,
# and the 'sbix' table of Apple's fonts, are not read.

_i8(table::SfntTable, at::Integer) = reinterpret(Int8, _u8(table, at))

# The sizes of color bitmaps of `tables`, each with the glyphs it has. A
# face whose 'CBLC' or 'CBDT' is damaged is read as if it had none, and an
# index of where images are that is damaged as if it were not there.
function _read_color_bitmaps(tables::Dict{String,SfntTable}, glyph_count::Int)
    strikes = BitmapStrike[]
    cblc, cbdt = get(tables, "CBLC", nothing), get(tables, "CBDT", nothing)
    (cblc === nothing || cbdt === nothing) && return strikes
    try
        for s in 0:Int(_u32(cblc, 4)) - 1
            record = 8 + 48s
            strike = BitmapStrike(_u8(cblc, record + 44), _u8(cblc, record + 45), Dict{UInt32,BitmapGlyph}())
            (strike.ppem_x > 0 && strike.ppem_y > 0) || continue
            array, array_count = Int(_u32(cblc, record)), Int(_u32(cblc, record + 8))
            for i in 0:array_count - 1
                try
                    first, last = Int(_u16(cblc, array + 8i)), Int(_u16(cblc, array + 8i + 2))
                    _read_index_subtable!(strike.glyphs, cblc, cbdt, array + Int(_u32(cblc, array + 8i + 4)),
                                          first, last, glyph_count)
                catch e
                    e isa ArgumentError || rethrow()
                end
            end
            isempty(strike.glyphs) || push!(strikes, strike)
        end
        return strikes
    catch e
        e isa ArgumentError || rethrow()
        return BitmapStrike[]
    end
end

# The size of `strikes` that `glyph` is drawn from at `size_key`, and its
# image there, or `nothing` if no size has it.
function _bitmap_of(strikes::Vector{BitmapStrike}, glyph::UInt32, size_key::Int64)
    best = nothing
    best_ppem = 0
    for strike in strikes
        haskey(strike.glyphs, glyph) || continue
        ppem = max(strike.ppem_x, strike.ppem_y)
        if best === nothing || (64ppem >= size_key && ppem < best_ppem) || (64best_ppem < size_key && ppem > best_ppem)
            best, best_ppem = strike, ppem
        end
    end
    best === nothing && return nothing
    return best, best.glyphs[glyph]
end

# Whether `glyph` is drawn from an image.
_is_bitmap(face::FontFace, glyph::UInt32) = any(strike -> haskey(strike.glyphs, glyph), face.bitmaps)

# Add the glyphs of the index subtable at `at` of 'CBLC', for glyphs `first`
# to `last`, whose images are PNG images.
function _read_index_subtable!(glyphs::Dict{UInt32,BitmapGlyph}, cblc::SfntTable, cbdt::SfntTable, at::Int,
                               first::Int, last::Int, glyph_count::Int)
    index_format, image_format, images = Int(_u16(cblc, at)), Int(_u16(cblc, at + 2)), Int(_u32(cblc, at + 4))
    image_format in (17, 18, 19) || return
    # Each glyph's image as (glyph, start, end) in 'CBDT', and the metrics of
    # them all for those whose images do not have their own.
    entries = Tuple{Int,Int,Int}[]
    metrics = at + 12                   # where formats 2 and 5 have their "big" metrics
    if index_format == 1 || index_format == 3       # offsets of 4 bytes, or of 2
        for (k, glyph) in enumerate(first:last)
            push!(entries, (glyph, images + _image_offset(cblc, at, index_format, k - 1),
                            images + _image_offset(cblc, at, index_format, k)))
        end
    elseif index_format == 2
        image_size = Int(_u32(cblc, at + 8))
        for (k, glyph) in enumerate(first:last)
            push!(entries, (glyph, images + (k - 1) * image_size, images + k * image_size))
        end
    elseif index_format == 4
        for k in 0:Int(_u32(cblc, at + 8)) - 1
            record = at + 12 + 4k
            push!(entries, (Int(_u16(cblc, record)), images + Int(_u16(cblc, record + 2)),
                            images + Int(_u16(cblc, record + 6))))
        end
    elseif index_format == 5
        image_size = Int(_u32(cblc, at + 8))
        for k in 0:Int(_u32(cblc, at + 20)) - 1
            push!(entries, (Int(_u16(cblc, at + 24 + 2k)), images + k * image_size, images + (k + 1) * image_size))
        end
    else
        return
    end
    for (glyph, start, stop) in entries
        # Of two entries for a glyph, the first is read, as FreeType and
        # HarfBuzz read it.
        (0 < glyph < glyph_count && first <= glyph <= last && start < stop && !haskey(glyphs, glyph)) || continue
        # The image's metrics, in pixels of the size, and where its PNG is.
        if image_format == 19
            (index_format == 2 || index_format == 5) || continue
            height, width = _u8(cblc, metrics), _u8(cblc, metrics + 1)
            left, top = _i8(cblc, metrics + 2), _i8(cblc, metrics + 3)
            png = start + 4
        else
            height, width = _u8(cbdt, start), _u8(cbdt, start + 1)
            left, top = _i8(cbdt, start + 2), _i8(cbdt, start + 3)
            png = start + (image_format == 17 ? 9 : 12)
        end
        png_length = Int(_u32(cbdt, png - 4))
        (width > 0 && height > 0 && png + png_length <= min(stop, cbdt.length)) || continue
        glyphs[UInt32(glyph)] = BitmapGlyph(cbdt.offset + png, png_length, left, top, width, height)
    end
    return
end

# Offset `k` of the index subtable at `at`, of format 1 or 3.
_image_offset(cblc::SfntTable, at::Int, format::Int, k::Int) =
    Int(format == 1 ? _u32(cblc, at + 8 + 4k) : _u16(cblc, at + 8 + 2k))

# Make the glyphs of `strikes` color glyphs in `color` (see `FontFace`),
# with their boxes in `boxes`: the box around those of their images in each
# size, in design units, made bigger to whole ones. A glyph that 'COLR' draws
# stays as it does, and is taken out of `strikes`. Returns `color`, made if it
# was empty.
function _add_bitmap_glyphs!(color::Vector{Bool}, boxes::Vector{NTuple{4,Int32}}, strikes::Vector{BitmapStrike},
                             units_per_em::Int32)
    isempty(strikes) && return color
    colr = copy(color)
    isempty(color) && (color = fill(false, length(boxes)))
    for strike in strikes
        isempty(colr) || filter!(((glyph, _),) -> !colr[glyph + 1], strike.glyphs)
        x(pixels, mode) = Int32(div(Int(pixels) * units_per_em, Int(strike.ppem_x), mode))
        y(pixels, mode) = Int32(div(Int(pixels) * units_per_em, Int(strike.ppem_y), mode))
        for (glyph, b) in strike.glyphs
            box = (x(b.left, RoundDown), y(b.top - b.height, RoundDown), x(b.left + b.width, RoundUp),
                   y(b.top, RoundUp))
            if color[glyph + 1]             # in another size too
                old = boxes[glyph + 1]
                box = (min(old[1], box[1]), min(old[2], box[2]), max(old[3], box[3]), max(old[4], box[4]))
            end
            color[glyph + 1] = true
            boxes[glyph + 1] = box
        end
    end
    filter!(strike -> !isempty(strike.glyphs), strikes)
    return color
end

# ---------------------------------------------------------------------------
# Rendering.

# Render bitmap glyph `b` of `strike` of `face` at `size_key` into `colors`,
# four numbers a pixel, in linear light with alpha multiplied in, `width` by
# `height` pixels whose top-left corner is `left` right of the pen and `top`
# above the baseline: its box (see `_glyph_box`), which the image is scaled
# into. They are all zero already. An image that cannot be read draws
# nothing.
function _render_bitmap_glyph!(colors::Vector{Float32}, face::FontFace, strike::BitmapStrike,
                               b::BitmapGlyph, size_key::Int64, left::Int, top::Int, width::Int, height::Int)
    image = _decode_png(face.data, b.png, b.png_length)
    image === nothing && return
    straight, image_width, image_height = image
    # Where the image goes, in pixels of the text: the pixels of its size,
    # scaled by how much bigger the text is. Its columns and rows are spread
    # over that evenly.
    size = size_key / 64
    scale_x, scale_y = size / strike.ppem_x, size / strike.ppem_y
    image_left, image_top = b.left * scale_x, b.top * scale_y
    per_x = image_width / (b.width * scale_x)       # image pixels per pixel of the text
    per_y = image_height / (b.height * scale_y)
    columns = _resampling_weights(width, (left - image_left) * per_x, per_x, image_width)
    rows = _resampling_weights(height, (image_top - top) * per_y, per_y, image_height)
    # The rows of the image that are used, in linear light with alpha
    # multiplied in, scaled across, and then down.
    across = zeros(Float32, 4width, image_height)
    used = falses(image_height)
    foreach(row -> foreach(r -> used[r[1] + 1] = true, row), rows)
    linear = zeros(Float32, 4image_width)
    for r in 1:image_height
        used[r] || continue
        for c in 0:image_width - 1
            from = 4(image_width * (r - 1) + c)
            a = straight[from + 4] / 255.0f0
            for k in 1:3
                linear[4c + k] = SRGB_DECODED[straight[from + k] + 1] * a
            end
            linear[4c + 4] = a
        end
        for (x, column) in enumerate(columns), (c, weight) in column, k in 1:4
            across[4(x - 1) + k, r] += weight * linear[4c + k]
        end
    end
    for (y, row) in enumerate(rows), x in 1:width
        to = 4(width * (y - 1) + x - 1)
        for k in 1:4
            colors[to + k] = sum(weight * across[4(x - 1) + k, r + 1] for (r, weight) in row; init = 0.0f0)
        end
    end
    return
end

# For each of `count` pixels in a line of the text, the pixels of a line of
# `image_count` image pixels it takes its color from, with their weights:
# pixel `i` (from 1) covers image pixels `start + (i - 1) * per` to
# `start + i * per`. It is the average over that, or over one image pixel
# about its middle if it covers less, which is to blend the nearest two. Parts
# outside the image are transparent.
function _resampling_weights(count::Int, start::Float64, per::Float64, image_count::Int)
    weights = [Tuple{Int,Float32}[] for _ in 1:count]
    half = max(per, 1.0) / 2
    for i in 1:count
        middle = start + (i - 0.5) * per
        from, to = middle - half, middle + half
        for c in max(0, floor(Int, from)):min(image_count - 1, ceil(Int, to) - 1)
            overlap = min(c + 1, to) - max(c, from)
            overlap > 0 && push!(weights[i], (c, Float32(overlap / (2half))))
        end
    end
    return weights
end
