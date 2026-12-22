@testset "drawing" begin
    window = headless(size = (40, 20), background = colorant"red")
    @test window.size == (40, 20) && window.scale == 1
    let maximized = headless(size = (40, 20), maximized = true)  # no screen to fill
        @test maximized.size == (40, 20)
        close(maximized)
    end
    @test_throws ErrorException screenshot(window)       # nothing drawn yet
    @test_throws ArgumentError end_drawing!(window)
    @test_throws ArgumentError draw_tri!(window, Vertex(0, 0, 0, 0, WHITE),
                                         Vertex(1, 0, 0, 0, WHITE), Vertex(0, 1, 0, 0, WHITE))
    @test_throws ArgumentError push_clip!(window, PixelRect(0, 0, 1, 1))
    # A vertex's color is 8-bit sRGB with straight alpha: clamped, rounded,
    # NaN taken as 0.
    @test sizeof(Vertex) == 20
    @test Vertex(0, 0, 0, 0, RGBA(2, NaN, 0.5, -1)).color == RGBA{N0f8}(1, 0, 0.502, 0)
    @test Vertex(0, 0, 0, 0, RGB(0.2, 0.4, 0.6)).color == RGBA{N0f8}(0.2, 0.4, 0.6, 1)

    # An empty frame is the background.
    @test begin_drawing!(window) === nothing
    @test end_drawing!(window)
    image = screenshot(window)
    @test size(image) == (20, 40)
    @test all(==(RGBA{N0f8}(1, 0, 0, 1)), image)

    # Geometry: x is the column, y is the row, colors round-trip through sRGB.
    begin_drawing!(window)
    rect!(window, 10, 5, 20, 10, RGB(0.2, 0.4, 0.6))
    end_drawing!(window)
    image = screenshot(window)
    inside = falses(20, 40)
    inside[6:15, 11:30] .= true
    @test all(close_to(image[i], RGB(0.2, 0.4, 0.6)) for i in findall(inside))
    @test all(image[i] == RGBA{N0f8}(1, 0, 0, 1) for i in findall(.!inside))

    # A frame that is begun again is discarded.
    begin_drawing!(window)
    rect!(window, 0, 0, 40, 20, colorant"blue")
    begin_drawing!(window)
    end_drawing!(window)
    @test all(==(RGBA{N0f8}(1, 0, 0, 1)), screenshot(window))

    # Later triangles cover earlier ones; the vector form draws the same thing.
    begin_drawing!(window)
    rect!(window, 0, 0, 40, 20, colorant"blue")
    green = RGBA(0, 1, 0, 1)
    draw_tri!(window, [Vertex(0, 0, 0, 0, green), Vertex(20, 0, 0, 0, green), Vertex(20, 20, 0, 0, green),
                       Vertex(0, 0, 0, 0, green), Vertex(20, 20, 0, 0, green), Vertex(0, 20, 0, 0, green)])
    draw_tri!(window, Vertex[])
    end_drawing!(window)
    image = screenshot(window)
    @test all(==(RGBA{N0f8}(0, 1, 0, 1)), image[:, 1:20])
    @test all(==(RGBA{N0f8}(0, 0, 1, 1)), image[:, 21:40])
    begin_drawing!(window)
    @test_throws ArgumentError draw_tri!(window, [Vertex(0, 0, 0, 0, green)])

    # Blending happens in linear light: half-covering black with white gives
    # the sRGB encoding of 0.5, not 0.5 itself.
    window.background = colorant"black"
    begin_drawing!(window)
    rect!(window, 0, 0, 40, 20, RGBA(1, 1, 1, 0.5))
    end_drawing!(window)
    @test all(pixel -> close_to(pixel, RGB(0.7354, 0.7354, 0.7354)), screenshot(window))
    close(window)
end

@testset "clipping" begin
    window = headless(size = (40, 20))
    begin_drawing!(window)
    push_clip!(window, PixelRect(10, 5, 20, 10))
    rect!(window, 0, 0, 40, 20, WHITE)
    push_clip!(window, PixelRect(0, 0, 15, 100))              # nested: intersects
    rect!(window, 0, 0, 40, 20, colorant"blue")
    push_clip!(window, PixelRect(30, 0, 5, 5))                # empty intersection
    rect!(window, 0, 0, 40, 20, colorant"red")
    pop_clip!(window)
    pop_clip!(window)
    @test_throws ArgumentError end_drawing!(window)      # one clip is still pushed
    @test_throws ArgumentError pop_clip!(window)         # ... and the frame is over

    begin_drawing!(window)
    push_clip!(window, PixelRect(10, 5, 20, 10))
    rect!(window, 0, 0, 40, 20, WHITE)
    push_clip!(window, PixelRect(0, 0, 15, 100))
    rect!(window, 0, 0, 40, 20, colorant"blue")
    push_clip!(window, PixelRect(30, 0, 5, 5))
    rect!(window, 0, 0, 40, 20, colorant"red")
    pop_clip!(window)
    pop_clip!(window)
    pop_clip!(window)
    @test_throws ArgumentError pop_clip!(window)
    rect!(window, 38, 18, 2, 2, colorant"lime")          # unclipped again
    end_drawing!(window)
    image = screenshot(window)
    expected = fill(RGBA{N0f8}(0, 0, 0, 1), 20, 40)
    expected[6:15, 11:30] .= RGBA{N0f8}(1, 1, 1, 1)
    expected[6:15, 11:15] .= RGBA{N0f8}(0, 0, 1, 1)
    expected[19:20, 39:40] .= RGBA{N0f8}(0, 1, 0, 1)
    @test image == expected
    close(window)
end

@testset "texture" begin
    window = headless(size = (40, 20))
    # White masks: column 1 is opaque, column 2 is transparent; row 2 is half.
    mask = FrontPane._coverage_texel
    image = [mask(0xff) mask(0x00); mask(0x80) mask(0x80)]
    where = add_to_atlas!(window, image)
    @test where isa PixelRect && (where.width, where.height) == (2, 2)
    image .= mask(0x00)                                   # the image was copied
    function draw()
        begin_drawing!(window)
        x, y = where.x, where.y
        rect!(window, 0, 0, 10, 20, WHITE; u = x + 0.5, v = y + 0.5)     # image[1, 1]
        rect!(window, 10, 0, 10, 20, WHITE; u = x + 1.5, v = y + 0.5)    # image[1, 2]
        rect!(window, 20, 0, 10, 20, WHITE; u = x + 0.5, v = y + 1.5)    # image[2, 1]
        end_drawing!(window)
        return screenshot(window)
    end
    shot = draw()
    half = RGB(0.7379, 0.7379, 0.7379)                    # sRGB encoding of 128/255
    @test all(==(RGBA{N0f8}(1, 1, 1, 1)), shot[:, 1:10])
    @test all(==(RGBA{N0f8}(0, 0, 0, 1)), shot[:, 11:20])
    @test all(pixel -> close_to(pixel, half), shot[:, 21:30])
    @test all(==(RGBA{N0f8}(0, 0, 0, 1)), shot[:, 31:40])
    @test draw() == shot                                  # it stays in the texture

    # Images do not disturb each other, plain shapes, or text, in one frame.
    ramp = add_to_atlas!(window, [mask(0x00) mask(0xff)])
    solid = add_to_atlas!(window, fill(mask(0xff), 3, 5))
    @test (ramp.width, ramp.height) == (2, 1) && (solid.width, solid.height) == (5, 3)
    @test draw() == shot
    begin_drawing!(window)
    # Texture coordinates are in texels and interpolate across a triangle pair.
    v = ramp.y + 0.5
    a, b = Vertex(0, 0, ramp.x, v, WHITE), Vertex(40, 0, ramp.x + 2, v, WHITE)
    c, d = Vertex(40, 10, ramp.x + 2, v, WHITE), Vertex(0, 10, ramp.x, v, WHITE)
    draw_tri!(window, (a, b, c))
    draw_tri!(window, (a, c, d))
    # Sampling well outside nothing: the whole of the solid image, edge to edge.
    e, f = Vertex(0, 10, solid.x, solid.y, WHITE), Vertex(20, 10, solid.x + 5, solid.y, WHITE)
    g, h = Vertex(20, 20, solid.x + 5, solid.y + 3, WHITE), Vertex(0, 20, solid.x, solid.y + 3, WHITE)
    draw_tri!(window, (e, f, g))
    draw_tri!(window, (e, g, h))
    rect!(window, 20, 10, 20, 10, colorant"red")          # plain color at (0, 0)
    end_drawing!(window)
    shot = screenshot(window)
    @test all(==(RGBA{N0f8}(0, 0, 0, 1)), shot[1:10, 1:9])     # the image's own edge, not its neighbors
    @test all(==(RGBA{N0f8}(1, 1, 1, 1)), shot[1:10, 31:40])
    @test issorted(Float64.(red.(shot[5, :])))
    @test all(==(RGBA{N0f8}(1, 1, 1, 1)), shot[11:20, 1:20])   # full coverage right up to its edges
    @test all(==(RGBA{N0f8}(1, 0, 0, 1)), shot[11:20, 21:40])

    # Many images: the atlas grows and earlier rectangles stay valid.
    rects = [add_to_atlas!(window, fill(mask(UInt8(i)), 40, 100)) for i in 1:60]
    @test allunique((r.x, r.y) for r in rects)
    @test size(window.gui.atlas.pixels, 2) > 256
    @test all(window.gui.atlas.pixels[Int(r.x) + 50, Int(r.y) + 20] == mask(UInt8(i)) for (i, r) in enumerate(rects))
    @test draw()[:, 1:10] == fill(RGBA{N0f8}(1, 1, 1, 1), 20, 10)

    # A color image is drawn in its colors, times the vertex color: half
    # transparent full red is sRGB-encoded half red in linear light.
    half_red = add_to_atlas!(window, fill(RGBA{N0f8}(0.737, 0, 0, 0.5), 2, 2))
    begin_drawing!(window)
    rect!(window, 0, 0, 20, 20, WHITE; u = half_red.x + 1, v = half_red.y + 1)
    rect!(window, 20, 0, 20, 20, RGBA(1, 1, 1, 0.5); u = half_red.x + 1, v = half_red.y + 1)
    end_drawing!(window)
    shot = screenshot(window)
    @test all(pixel -> close_to(pixel, RGB(0.737, 0, 0)), shot[:, 1:20])          # over black
    @test all(pixel -> close_to(pixel, RGB(0.537, 0, 0)), shot[:, 21:40])         # a quarter of it

    @test_throws ArgumentError add_to_atlas!(window, zeros(RGBA{N0f8}, 0, 4))
    @test_throws ArgumentError add_to_atlas!(window, zeros(RGBA{N0f8}, 4, 2000))
    close(window)
    @test_throws ArgumentError add_to_atlas!(window, image)
end

@testset "color images" begin
    black, white = RGBA{N0f8}(0, 0, 0, 1), RGBA{N0f8}(1, 1, 1, 1)
    red, green, blue = RGBA{N0f8}(1, 0, 0, 1), RGBA{N0f8}(0, 1, 0, 1), RGBA{N0f8}(0, 0, 1, 1)
    window = headless(size = (40, 20))
    # One element is one pixel, placed by its row and column.
    picture = [red green blue; white black RGBA{N0f8}(0.2, 0.4, 0.6, 1)]
    begin_drawing!(window)
    @test draw_image!(window, picture, 5, 3) === nothing
    picture .= white                                     # it was copied
    end_drawing!(window)
    shot = screenshot(window)
    @test shot[4:5, 6:8] == [red green blue; white black RGBA{N0f8}(0.2, 0.4, 0.6, 1)]
    expected = fill(black, 20, 40)
    expected[4:5, 6:8] .= shot[4:5, 6:8]
    @test shot == expected

    # The copy lasts for one frame only.
    begin_drawing!(window)
    end_drawing!(window)
    @test all(==(black), screenshot(window))

    # Every color survives the trip exactly: a screenshot drawn back is the same picture.
    colorful = [RGBA{N0f8}(reinterpret(N0f8, UInt8(mod(7r + 13c, 256))), reinterpret(N0f8, UInt8(mod(31r, 256))),
                           reinterpret(N0f8, UInt8(mod(17c, 256))), 1) for r in 1:20, c in 1:40]
    begin_drawing!(window)
    draw_image!(window, colorful, 0, 0)
    end_drawing!(window)
    @test screenshot(window) == colorful
    begin_drawing!(window)
    draw_image!(window, screenshot(window), 0.4, -0.3)   # positions are rounded to whole pixels
    end_drawing!(window)
    @test screenshot(window) == colorful

    # A translucent background gives colors with straight alpha, like any
    # `Colors.jl` color, which `draw_image!` takes back as they are.
    window.background = RGBA(1, 0.5, 0, 0.5)
    begin_drawing!(window)
    end_drawing!(window)
    translucent = screenshot(window)
    @test all(pixel -> close_to(pixel, RGBA(1, 0.5, 0, 0.5)), translucent)
    window.background = colorant"black"
    begin_drawing!(window)
    draw_image!(window, translucent, 0, 0)
    end_drawing!(window)
    over_black = screenshot(window)
    begin_drawing!(window)
    draw_image!(window, fill(RGBA(1, 0.5, 0, 0.5), 20, 40), 0, 0)
    end_drawing!(window)
    @test all(close_to.(over_black, screenshot(window)))
    window.background = RGBA(0, 0, 0, 0)
    begin_drawing!(window)
    end_drawing!(window)
    @test all(==(RGBA{N0f8}(0, 0, 0, 0)), screenshot(window))

    # Other color types, alpha, and opacity. Blending is in linear light.
    window.background = colorant"white"
    begin_drawing!(window)
    draw_image!(window, fill(RGB{Float32}(1, 0, 0), 4, 4), 0, 0)
    draw_image!(window, fill(Gray{Float64}(0.0), 4, 4), 4, 0)
    draw_image!(window, fill(RGBA{Float32}(0, 0, 0, 0.5), 4, 4), 8, 0)
    draw_image!(window, fill(RGB{Float32}(0, 0, 0), 4, 4), 12, 0; opacity = 0.5)
    draw_image!(window, fill(RGBA{Float32}(0, 0, 0, 0), 4, 4), 16, 0)
    draw_image!(window, fill(RGB{Float32}(2, -1, NaN), 4, 4), 20, 0)        # out of range: clamped
    end_drawing!(window)
    shot = screenshot(window)
    @test all(==(red), shot[1:4, 1:4]) && all(==(black), shot[1:4, 5:8])
    half = RGB(0.7354, 0.7354, 0.7354)                   # half black over white
    @test all(pixel -> close_to(pixel, half), shot[1:4, 9:12])
    @test all(pixel -> close_to(pixel, half), shot[1:4, 13:16])
    @test all(==(white), shot[1:4, 17:20]) && all(==(red), shot[1:4, 21:24])
    @test all(==(white), shot[5:end, :])
    window.background = colorant"black"

    # Images, triangles and text are drawn in the order of the calls.
    begin_drawing!(window)
    rect!(window, 0, 0, 20, 20, colorant"white")
    draw_image!(window, fill(red, 10, 10), 5, 5)         # over the rectangle
    rect!(window, 10, 0, 10, 20, colorant"blue")         # over the image
    draw_image!(window, fill(green, 4, 4), 12, 8)        # over that
    draw_text!(window, "T", 25, 0; size = 16)
    end_drawing!(window)
    shot = screenshot(window)
    @test all(==(white), shot[1:5, 1:10]) && all(==(red), shot[6:15, 6:10])
    @test all(==(blue), shot[6:8, 11:20]) && all(==(green), shot[9:12, 13:16])
    @test any(!=(black), shot[:, 26:40])                 # the text is there too

    # Images are clipped, and one that is clipped away entirely costs nothing.
    begin_drawing!(window)
    push_clip!(window, PixelRect(2, 2, 4, 4))
    draw_image!(window, fill(red, 20, 40), 0, 0)
    pop_clip!(window)
    push_clip!(window, PixelRect(0, 0, 0, 0))
    draw_image!(window, fill(green, 20, 40), 0, 0)
    pop_clip!(window)
    @test length(window.frame_images) == 1
    draw_image!(window, fill(blue, 3, 3), 37, 17)        # and one that hangs off the window
    draw_image!(window, Matrix{RGBA{N0f8}}(undef, 0, 5), 0, 0)   # an empty image is nothing
    end_drawing!(window)
    shot = screenshot(window)
    expected = fill(black, 20, 40)
    expected[3:6, 3:6] .= red
    expected[18:20, 38:40] .= blue
    @test shot == expected

    # Many images of different sizes in one frame, more in the next: the
    # texture behind them grows, and each still shows its own pixels.
    window2 = headless(size = (300, 200))
    for round in 1:3
        begin_drawing!(window2)
        placed = Tuple{Int,Int,Int,RGBA{N0f8}}[]
        for i in 0:11 * round
            side = 3 + mod(5i, 17) * round
            color = RGBA{N0f8}(reinterpret(N0f8, UInt8(20 + 6i)), reinterpret(N0f8, UInt8(255 - 5i)), 0.5, 1)
            x, y = 20 * mod(i, 14), 55 * div(i, 14)
            draw_image!(window2, fill(color, side, side), x, y)
            push!(placed, (x, y, side, color))
        end
        draw_image!(window2, fill(blue, 3, 2500), -1100, 197)   # wider than the usual row
        end_drawing!(window2)
        shot = screenshot(window2)
        @test all(shot[y + 1, x + 1] == color for (x, y, side, color) in placed)
        @test all(shot[y + min(side, 19), x + min(side, 19)] == color for (x, y, side, color) in placed)
        @test all(==(blue), shot[198:200, :])
    end
    close(window2)

    # Frames in quick succession each show their own image.
    for i in 1:6
        begin_drawing!(window)
        draw_image!(window, fill(RGBA{N0f8}(reinterpret(N0f8, UInt8(40i)), 0, 0, 1), 20, 40), 0, 0)
        end_drawing!(window)
    end
    @test all(==(RGBA{N0f8}(reinterpret(N0f8, UInt8(240)), 0, 0, 1)), screenshot(window))
    # A frame that is begun again forgets its images.
    begin_drawing!(window)
    draw_image!(window, fill(green, 20, 40), 0, 0)
    begin_drawing!(window)
    end_drawing!(window)
    @test all(==(black), screenshot(window))

    @test_throws ArgumentError draw_image!(window, fill(red, 2, 2), 0, 0)   # not in a frame
    begin_drawing!(window)
    @test_throws ArgumentError draw_image!(window, fill(red, 1, 10^6), 0, 0)
    end_drawing!(window)
    close(window)
end

@testset "3D scene underneath" begin
    window = headless(size = (40, 20))
    @test window.device isa VkDevice && !isnull(window.device)
    @test window.queue isa VkQueue && window.queue_family_index >= 0
    @test window.color_format == VK_FORMAT_B8G8R8A8_SRGB           # as most windows are
    @test_throws ArgumentError begin_commands!(window)             # not in a frame
    begin_drawing!(window)
    rect!(window, 0, 0, 10, 20, WHITE)
    # Stand-in for a real scene: fill the left half with green.
    green = FrontPane._vk_clear_color((0.0f0, 1.0f0, 0.0f0, 1.0f0))
    function fill_left_half(command_buffer)
        attachment = Ref(VkClearAttachment(VK_IMAGE_ASPECT_COLOR_BIT, 0, green))
        area = Ref(VkClearRect(VkRect2D(VkOffset2D(0, 0), VkExtent2D(20, 20)), 0, 1))
        vkCmdClearAttachments(window, command_buffer, 1, attachment, 1, area)
    end
    commands = begin_commands!(window)
    @test commands isa Commands && commands.window === window
    @test (commands.width, commands.height) == (40, 20)
    @test !isnull(commands.image) && !isnull(commands.view) && !isnull(commands.depth_view)
    @test_throws ArgumentError rect!(window, 0, 0, 1, 1, WHITE)  # the interface is complete
    @test_throws ErrorException screenshot(window)              # the frame is not
    @test_throws ArgumentError end_pass!(commands)                 # none has begun
    begin_pass!(commands)
    @test_throws ArgumentError begin_pass!(commands)               # one is in progress
    fill_left_half(commands.command_buffer)
    draw_gui!(commands)
    @test end_pass!(commands) === nothing
    @test_throws ArgumentError end_pass!(commands)
    @test submit_commands!(commands) === nothing
    @test_throws ArgumentError submit_commands!(commands)                # it is over
    @test_throws ArgumentError draw_gui!(commands)
    image = screenshot(window)
    @test all(==(RGBA{N0f8}(1, 1, 1, 1)), image[:, 1:10])     # 2D on top of the scene
    @test all(==(RGBA{N0f8}(0, 1, 0, 1)), image[:, 11:20])    # the scene
    @test all(==(RGBA{N0f8}(0, 0, 0, 1)), image[:, 21:40])    # the background

    # A frame that is never ended, here in the middle of a render pass, is
    # lost, but not the window.
    begin_drawing!(window)
    lost = begin_commands!(window)
    begin_pass!(lost)
    fill_left_half(lost.command_buffer)
    begin_drawing!(window)
    @test_throws ArgumentError submit_commands!(lost)
    @test end_drawing!(window)
    @test all(==(RGBA{N0f8}(0, 0, 0, 1)), screenshot(window))

    # A frame can be closed on, too.
    begin_drawing!(window)
    begin_pass!(begin_commands!(window))
    close(window)
end

@testset "A render pass of the application's own" begin
    window = headless(size = (40, 20))
    device, g = window.device, window.graphics
    # Four samples per pixel and no depth, cleared to blue, and resolved into
    # the frame's image: nothing like the window's own pass.
    samples = VK_SAMPLE_COUNT_4_BIT
    info = @vkstruct VkImageCreateInfo(imageType = VK_IMAGE_TYPE_2D, format = window.color_format,
        extent = VkExtent3D(40, 20, 1), mipLevels = 1, arrayLayers = 1, samples = samples,
        tiling = VK_IMAGE_TILING_OPTIMAL, usage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT,
        sharingMode = VK_SHARING_MODE_EXCLUSIVE, initialLayout = VK_IMAGE_LAYOUT_UNDEFINED)
    image = @vkout VkImage vkCreateImage(window, device, info, C_NULL)
    requirements = @vkout VkMemoryRequirements vkGetImageMemoryRequirements(window, device, image)
    memory = FrontPane._allocate(g, requirements, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT)
    @vkcheck vkBindImageMemory(window, device, image, memory, 0)
    view = FrontPane._create_view(g, image, window.color_format, VK_IMAGE_ASPECT_COLOR_BIT)
    for round in 1:2            # the second with the pipeline the first one made
        begin_drawing!(window)
        rect!(window, 0, 0, 10, 20, WHITE)
        commands = begin_commands!(window)
        FrontPane._transition!(window, commands.command_buffer, image, 0, VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
            VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT, VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT)
        color = @vkstruct VkRenderingAttachmentInfo(imageView = view,
            imageLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            resolveMode = VK_RESOLVE_MODE_AVERAGE_BIT, resolveImageView = commands.view,
            resolveImageLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR, storeOp = VK_ATTACHMENT_STORE_OP_DONT_CARE,
            clearValue = clear_value(0, 0, 1))
        # A vector of attachments the first time, one the second.
        begin_pass!(commands, @vkstruct VkRenderingInfo(
            renderArea = VkRect2D(VkOffset2D(0, 0), VkExtent2D(commands.width, commands.height)),
            layerCount = 1, pColorAttachments = round == 1 ? [color] : color))
        draw_gui!(commands; depth_format = VK_FORMAT_UNDEFINED, samples)
        end_pass!(commands)
        submit_commands!(commands)
        shot = screenshot(window)
        @test all(==(RGBA{N0f8}(1, 1, 1, 1)), shot[:, 1:10])
        @test all(==(RGBA{N0f8}(0, 0, 1, 1)), shot[:, 11:40])
    end
    @test length(g.gui_pipelines) == 2
    begin_drawing!(window)
    @test end_drawing!(window)                                 # the window's own pass still works
    @test all(==(RGBA{N0f8}(0, 0, 0, 1)), screenshot(window))
    vkDestroyImageView(window, device, view, C_NULL)
    vkDestroyImage(window, device, image, C_NULL)
    vkFreeMemory(window, device, memory, C_NULL)
    close(window)
end

@testset "@vkstruct: a structure held by value that has pointers" begin
    # The `stage` of a compute pipeline is a whole `VkPipelineShaderStageCreateInfo`,
    # whose own pointers must be filled in when the pipeline's structure is passed.
    window = headless(size = (8, 8))
    device = window.device
    code = compile_glsl("""
        #version 450
        layout(local_size_x = 1) in;
        layout(constant_id = 0) const uint N = 1;
        void main() {}
        """, :comp)
    shader = @vkout VkShaderModule vkCreateShaderModule(window, device,
        @vkstruct(VkShaderModuleCreateInfo(codeSize = sizeof(code), pCode = code)), C_NULL)
    layout = @vkout VkPipelineLayout vkCreatePipelineLayout(window, device, @vkstruct(VkPipelineLayoutCreateInfo()), C_NULL)
    info = @vkstruct VkComputePipelineCreateInfo(layout = layout,
        stage = @vkstruct(VkPipelineShaderStageCreateInfo(stage = VK_SHADER_STAGE_COMPUTE_BIT,
            _module = shader, pName = "main",
            pSpecializationInfo = @vkstruct(VkSpecializationInfo(mapEntryCount = 1,
                pMapEntries = Ref(VkSpecializationMapEntry(0, 0, 4)), dataSize = 4, pData = Ref(UInt32(7)))))))
    @test info.stage.pName == "main"
    @test info.stage.pSpecializationInfo.pData == collect(reinterpret(UInt8, [UInt32(7)]))
    pipeline = @vkout VkPipeline vkCreateComputePipelines(window, device, VkPipelineCache(C_NULL), 1, info, C_NULL)
    @test !isnull(pipeline)
    vkDestroyPipeline(window, device, pipeline, C_NULL)
    # The same written in place, with the counts left to `@vkstruct`.
    info = @vkstruct VkComputePipelineCreateInfo(layout = layout,
        stage = VkPipelineShaderStageCreateInfo(stage = VK_SHADER_STAGE_COMPUTE_BIT, _module = shader,
            pName = "main", pSpecializationInfo = VkSpecializationInfo(
                pMapEntries = VkSpecializationMapEntry(0, 0, 4), pData = UInt32(7))))
    @test info.stage.pSpecializationInfo.mapEntryCount == 1
    @test info.stage.pSpecializationInfo.dataSize == 4
    pipeline = @vkout VkPipeline vkCreateComputePipelines(window, device, VkPipelineCache(C_NULL), 1, info, C_NULL)
    @test !isnull(pipeline)
    vkDestroyPipeline(window, device, pipeline, C_NULL)
    vkDestroyPipelineLayout(window, device, layout, C_NULL)
    vkDestroyShaderModule(window, device, shader, C_NULL)
    close(window)
end

@testset "device features" begin
    # Structures of whole Vulkan versions, in which what FrontPane needs
    # itself has to be turned on, next to a feature of Vulkan 1.0.
    seen = Ref(VkPhysicalDevice(C_NULL))
    window = headless(size = (8, 8);
        device_features = (@vkstruct(VkPhysicalDeviceFeatures(samplerAnisotropy = true)),
                           @vkstruct(VkPhysicalDeviceVulkan12Features(scalarBlockLayout = true))),
        configure_device = function (vk, physical_device)
            seen[] = physical_device
            @test FrontPane.device_extension_names(vk, physical_device) isa Set{String}
            return (extensions = String[],
                    features = @vkstruct(VkPhysicalDeviceVulkan13Features(synchronization2 = true)))
        end)
    @test seen[] == window.physical_device
    buffer = GPUBuffer(window, UInt32[1, 2, 3, 4])     # buffer addresses were turned on too
    @test buffer.address != 0
    begin_drawing!(window)
    rect!(window, 0, 0, 8, 8, WHITE)
    @test end_drawing!(window)
    @test all(==(RGBA{N0f8}(1, 1, 1, 1)), screenshot(window))
    close(window)

    # Nothing from the function, and a structure that FrontPane has no part in.
    window = headless(size = (8, 8); configure_device = Returns(nothing),
        device_features = @vkstruct(VkPhysicalDeviceVulkan11Features()))
    begin_drawing!(window)
    @test end_drawing!(window)
    close(window)

    # The structures of single features that a version took in are not taken.
    @test_throws "VkPhysicalDeviceVulkan13Features" headless(;
        device_features = @vkstruct(VkPhysicalDeviceDynamicRenderingFeatures()))
    @test_throws "VkPhysicalDeviceVulkan12Features" headless(;
        device_features = @vkstruct(VkPhysicalDeviceScalarBlockLayoutFeatures(scalarBlockLayout = true)))

    @test_throws ArgumentError headless(; device_features = (
        @vkstruct(VkPhysicalDeviceVulkan12Features()), @vkstruct(VkPhysicalDeviceVulkan12Features())))
    @test_throws ArgumentError headless(; device_features = @vkstruct(VkPhysicalDeviceFeatures2()))
    @test_throws ArgumentError headless(; device_features = 1)

    @test_throws ArgumentError headless(; configure_device = (_, _) -> (; layers = String[]))
    @test_throws "extensions that were asked for" headless(; device_extensions = ["VK_KHR_no_such_extension"])
end

# The two ways of writing a shader: in a file of its own, and in the Julia code.
const SCENE_VERTEX = @glsl_file "shaders/scene.vert"
const SCENE_FRAGMENT = compile_glsl("""
    #version 450
    layout(location = 0) in vec4 in_color;
    layout(location = 0) out vec4 out_color;

    void main() {
        out_color = in_color;
    }
    """, :frag)

@testset "GLSL" begin
    @test SCENE_VERTEX isa Vector{UInt32} && SCENE_VERTEX[1] == 0x07230203      # SPIR-V's magic number
    same_source = compile_glsl("""
        #version 450
        #extension GL_EXT_buffer_reference : require

        struct Vertex { vec4 position; vec4 color; };
        layout(buffer_reference, std430) readonly buffer Vertices { Vertex vertex[]; };
        layout(push_constant) uniform Constants { Vertices vertices; float depth; } constants;

        layout(location = 0) out vec4 out_color;

        void main() {
            Vertex v = constants.vertices.vertex[gl_VertexIndex];
            gl_Position = vec4(v.position.xy, constants.depth, 1.0);
            out_color = v.color;
        }
        """, :vert)
    @test same_source == SCENE_VERTEX
    # Mistakes say where, the given line offset added.
    broken = """
        #version 450
        void main() {
            undeclared = 1;
        }
        """
    @test_throws "shader.frag:13: 'undeclared'" compile_glsl(broken, :frag, "shader.frag", 10)
    @test_throws GLSLError compile_glsl(broken, :frag)
    @test_throws "the stage must be one of" compile_glsl("void main() {}", :vertex)
    @test_throws "must say the kind of shader" macroexpand(@__MODULE__, :(@glsl_file "shaders/scene.txt"))
    @test_throws "there is no file" macroexpand(@__MODULE__, :(@glsl_file "shaders/missing.vert"))
end

# One corner as SCENE_VERTEX declares it, and what it is told per draw.
struct SceneVertex
    position::NTuple{4,Float32}
    color::NTuple{4,Float32}
end
struct SceneConstants
    vertices::UInt64
    depth::Float32
    unused::Float32
end

# A block laid out like the Julia structure it is filled from, which `std430`
# would not do for these: three numbers each, 24 bytes a corner.
struct PackedVertex
    position::NTuple{3,Float32}
    color::NTuple{3,Float32}
end
const PACKED_VERTEX = compile_glsl("""
    #version 450
    #extension GL_EXT_buffer_reference : require
    #extension GL_EXT_scalar_block_layout : require

    struct Vertex { vec3 position; vec3 color; };
    layout(buffer_reference, scalar) readonly buffer Vertices { Vertex vertex[]; };
    layout(push_constant) uniform Constants { Vertices vertices; float depth; } constants;

    layout(location = 0) out vec4 out_color;

    void main() {
        Vertex v = constants.vertices.vertex[gl_VertexIndex];
        gl_Position = vec4(v.position.xy, constants.depth, 1.0);
        out_color = vec4(v.color, 1.0);
    }
    """, :vert)

@testset "what every window has" begin
    window = headless(size = (20, 10))
    @test sizeof(PackedVertex) == 24
    corners = GPUBuffer(window, [PackedVertex((x, y, 0), (0, 1, 0)) for (x, y) in ((-1, -1), (3, -1), (-1, 3))])
    pipeline = GPUPipeline(window, PACKED_VERTEX, SCENE_FRAGMENT)
    begin_drawing!(window)
    commands = begin_commands!(window)
    begin_pass!(commands)
    draw_pipeline!(commands.command_buffer, pipeline, SceneConstants(corners.address, 0.5, 0); vertices = 3)
    end_pass!(commands)
    submit_commands!(commands)
    @test all(==(RGBA{N0f8}(0, 1, 0, 1)), screenshot(window))
    @test isempty(FrontPane._baseline_missing(window, window.physical_device))
    close(window)
end

# The whole window, with no buffer: the corners come from their numbers, and
# texture coordinates run from (0, 0) at the top-left to (1, 1).
const PICTURE_VERTEX = compile_glsl("""
    #version 450
    layout(location = 0) out vec2 out_uv;

    void main() {
        out_uv = vec2((gl_VertexIndex << 1) & 2, gl_VertexIndex & 2);
        gl_Position = vec4(out_uv * 2.0 - 1.0, 0.5, 1.0);
    }
    """, :vert)
const PICTURE_FRAGMENT = compile_glsl("""
    #version 450
    #extension GL_EXT_nonuniform_qualifier : require
    layout(set = 0, binding = 0) uniform texture2D images[];
    layout(set = 0, binding = 1) uniform sampler samplers[];
    layout(push_constant) uniform Constants { uint picture; float level; float scale; uint sampler_index; } constants;
    layout(location = 0) in vec2 in_uv;
    layout(location = 0) out vec4 out_color;

    void main() {
        out_color = textureLod(sampler2D(images[constants.picture], samplers[constants.sampler_index]),
                               in_uv * constants.scale, constants.level);
    }
    """, :frag)
# Integers, for a pipeline that draws to an integer format.
const ID_FRAGMENT = compile_glsl("""
    #version 450
    layout(location = 0) in vec2 in_uv;
    layout(location = 0) out uvec4 out_id;

    void main() {
        out_id = uvec4(in_uv * 255.0, 0, 1);
    }
    """, :frag)
struct PictureConstants
    picture::UInt32
    level::Float32
    scale::Float32
    sampler::UInt32
end
PictureConstants(picture, level, scale) = PictureConstants(picture, level, scale, SAMPLER_NEAREST)

@testset "textures" begin
    window = headless(size = (20, 10))
    pipeline = GPUPipeline(window, PICTURE_VERTEX, PICTURE_FRAGMENT; depth = false)
    function shot(texture; level = 0, scale = 1, sampler = SAMPLER_NEAREST)
        begin_drawing!(window)
        commands = begin_commands!(window)
        begin_pass!(commands)
        draw_pipeline!(commands.command_buffer, pipeline, PictureConstants(texture.index, level, scale, sampler);
                       vertices = 3)
        submit_commands!(commands)
        return screenshot(window)
    end
    red, green, blue, white = RGBA{N0f8}(1, 0, 0, 1), RGBA{N0f8}(0, 1, 0, 1), RGBA{N0f8}(0, 0, 1, 1), RGBA{N0f8}(1, 1, 1, 1)
    quarters = [red green; blue white]
    quartered(image, a, b, c, d) = all(==(a), image[1:5, 1:10]) && all(==(b), image[1:5, 11:20]) &&
                                   all(==(c), image[6:10, 1:10]) && all(==(d), image[6:10, 11:20])

    # A picture as it is: `image[1, 1]` at the top-left.
    plain = GPUTexture(window, quarters; mipmaps = false)
    @test plain.index == 2 && (plain.width, plain.height) == (2, 2) && isopen(plain)
    @test !isnull(plain.handle) && !isnull(plain.view) && plain.format == VK_FORMAT_R8G8B8A8_SRGB
    @test plain isa GPUTexture && is_srgb(plain)
    @test quartered(shot(plain), red, green, blue, white)

    # A second one, of other colors, of another type, converted, and of
    # another kind, next to it.
    black = RGBA{N0f8}(0, 0, 0, 1)
    other = GPUTexture(window, RGB{Float32}[0 1; 1 0])
    @test other.index == 3 && other.format == VK_FORMAT_R8G8B8A8_SRGB
    @test quartered(shot(other), black, white, white, black)
    @test quartered(shot(plain), red, green, blue, white)
    # It repeats: twice the coordinates show four of it, so each quarter of
    # the window holds all of the picture.
    repeated = shot(other; scale = 2, sampler = SAMPLER_NEAREST_REPEAT)
    @test repeated[1, 1] == black && repeated[1, 8] == white && repeated[4, 1] == white && repeated[4, 8] == black
    @test repeated[1, 11] == black && repeated[1, 18] == white
    # Without repeating, the edge goes on.
    @test all(==(white), shot(plain; scale = 2)[6:10, 11:20])

    # The smaller copy that is used where the picture is drawn small is the
    # mean of its pixels, taken in linear light: half of each channel here.
    smooth = GPUTexture(window, quarters)
    @test all(pixel -> close_to(pixel, RGBA(0.735, 0.735, 0.735, 1); tolerance = 3 / 255), shot(smooth; level = 1))
    @test shot(smooth; level = 0)[1, 1] == red

    # New contents, which the smaller copy follows.
    @test write_texture!(smooth, fill(green, 2, 2)) === smooth
    @test all(==(green), shot(smooth; level = 1)) && all(==(green), shot(smooth))
    @test_throws ArgumentError write_texture!(smooth, fill(green, 3, 2))
    # Of any colors, which are converted.
    write_texture!(smooth, fill(BGRA{N0f8}(blue), 2, 2))
    @test all(==(blue), shot(smooth))
    write_texture!(smooth, fill(Gray(1.0), 2, 2))
    @test all(==(white), shot(smooth))

    # Shaders get colors with alpha multiplied in, in linear light: half of
    # red is the sRGB encoding of 0.5, 0.735. An image that has it multiplied
    # in already says so, multiplied into the encoded colors. Blended over
    # the black background, the frame holds just what the shader sees.
    clear(r, g, b, a) = RGBA{N0f8}(r, g, b, a)
    blending = GPUPipeline(window, PICTURE_VERTEX, PICTURE_FRAGMENT; depth = false, blend = true)
    function texel(texture)                     # what the shader sees, as stored
        begin_drawing!(window)
        commands = begin_commands!(window)
        begin_pass!(commands)
        draw_pipeline!(commands.command_buffer, blending, PictureConstants(texture.index, 0, 1); vertices = 3)
        submit_commands!(commands)
        return screenshot(window)[1, 1]
    end
    half = GPUTexture(window, fill(clear(1, 0, 0, 0.5), 1, 1); mipmaps = false)
    @test close_to(texel(half), RGBA(0.735, 0, 0, 1); tolerance = 2 / 255)
    write_texture!(half, fill(clear(0.5, 0, 0, 0.5), 1, 1); premultiplied = true)
    @test close_to(texel(half), RGBA(0.735, 0, 0, 1); tolerance = 2 / 255)
    write_texture!(half, fill(RGBA(0.214, 0, 0, 1), 1, 1); srgb = false)     # linear light, encoded
    @test close_to(texel(half), RGBA(0.5, 0, 0, 1); tolerance = 2 / 255)
    write_texture!(half, fill(clear(1, 0, 0, 0), 1, 1))                     # nothing there, no color
    @test texel(half) == clear(0, 0, 0, 1)
    @test_throws ArgumentError write_texture!(half, fill(red, 2, 2))

    # Numbers that are not colors reach the shader as they are.
    data = GPUTexture(window, fill(RGBA{N0f8}(0.5, 0.5, 0.5, 1), 1, 1); srgb = false)
    @test data.format == VK_FORMAT_R8G8B8A8_UNORM && !is_srgb(data)
    @test all(pixel -> close_to(pixel, RGBA(0.735, 0.735, 0.735, 1); tolerance = 3 / 255), shot(data))

    # A texture made while a frame is being recorded can be drawn in it.
    begin_drawing!(window)
    commands = begin_commands!(window)
    begin_pass!(commands)
    late = GPUTexture(window, fill(blue, 3, 5))
    draw_pipeline!(commands.command_buffer, pipeline, PictureConstants(late.index, 0, 1); vertices = 3)
    submit_commands!(commands)
    @test all(==(blue), screenshot(window))

    # Closing one frees its index for the next.
    close(other)
    close(other)
    @test !isopen(other)
    @test_throws ArgumentError write_texture!(other, RGB{Float32}[0 1; 1 0])
    again = GPUTexture(window, fill(red, 4, 4))
    @test again.index == 3
    @test all(==(red), shot(again)) && quartered(shot(plain), red, green, blue, white)

    @test_throws ArgumentError GPUTexture(window, Matrix{RGBA{N0f8}}(undef, 0, 3))
    @test window.graphics.texture_capacity >= 16

    # The window destroys what is left.
    close(window)
    @test !isopen(plain) && !isopen(smooth) && !isopen(again)
    @test_throws ArgumentError GPUTexture(window, quarters)
end

# Shows texture `picture` over the whole window, its value times `scale`:
# floats through `textures`, unsigned integers through `utextures`.
const SCALED_FRAGMENT = compile_glsl("""
    #version 450
    #extension GL_EXT_nonuniform_qualifier : require
    layout(set = 0, binding = 0) uniform texture2D images[];
    layout(set = 0, binding = 0) uniform utexture2D uimages[];
    layout(set = 0, binding = 1) uniform sampler samplers[];
    layout(push_constant) uniform Constants { uint picture; float scale; uint integers; } constants;
    layout(location = 0) in vec2 in_uv;
    layout(location = 0) out vec4 out_color;

    void main() {
        // samplers[0] is SAMPLER_NEAREST.
        vec4 value = constants.integers != 0 ? vec4(texture(usampler2D(uimages[constants.picture], samplers[0]), in_uv))
                                             : texture(sampler2D(images[constants.picture], samplers[0]), in_uv);
        out_color = vec4(value.rgb * constants.scale, 1.0);
    }
    """, :frag)
struct ScaledConstants
    picture::UInt32
    scale::Float32
    integers::UInt32
end

# The software renderer can do nearly everything with every format, and other
# devices cannot: so a window takes a format only for what every device can do
# with it, whatever the device at hand can.
@testset "the formats every window has" begin
    window = headless(size = (20, 10))
    g = window.graphics
    mixed, blended = VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT, VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT
    @test window.depth_format == VK_FORMAT_D32_SFLOAT
    @test g.formats == FrontPane.BASELINE_FORMATS
    @test allunique(first.(FrontPane.BASELINE_FORMATS))
    @test isempty(FrontPane._formats_missing(window, window.physical_device, FrontPane.BASELINE_FORMATS))
    # The device can do more than the window takes: that is the point. Under
    # the validation layer it is asked through the layer, which is told no
    # more than the window takes (see validation.jl).
    properties = FrontPane.@vkout VkFormatProperties vkGetPhysicalDeviceFormatProperties(
        window, window.physical_device, VK_FORMAT_D32_SFLOAT)
    @test (properties.optimalTilingFeatures & mixed != 0) == !VALIDATION
    @test FrontPane._format_uses(g, VK_FORMAT_D32_SFLOAT) & mixed == 0
    # Desktop GPUs mix single floats and 16 bits from 0 to 1 and blend into single floats, and many
    # phones do not: so no window does unless it was opened for it.
    @test FrontPane._format_uses(g, VK_FORMAT_R32_SFLOAT) & (mixed | blended) == 0
    @test FrontPane._format_uses(g, VK_FORMAT_R16_UNORM) & (mixed | blended) == blended
    @test FrontPane._format_uses(g, VK_FORMAT_R16_SFLOAT) & (mixed | blended) == mixed | blended

    # A picture has mipmaps unless told otherwise; numbers have none unless asked for,
    # whatever their format. Half floats are mixed, and can have them; integers and single floats cannot.
    floats = GPUTexture(window, Float32[1 2; 3 4])
    @test floats.format == VK_FORMAT_R32_SFLOAT && floats.levels == 1
    @test_throws "VK_FORMAT_R32_SFLOAT => VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT" GPUTexture(
        window, Float32[1 2; 3 4]; mipmaps = true)
    @test GPUTexture(window, Float16[1 2; 3 4]).levels == 1
    @test GPUTexture(window, Float16[1 2; 3 4]; mipmaps = true).levels == 2
    # A picture of single floats is told to have none.
    @test_throws "mipmaps = false" GPUTexture(window, fill(RGB{Float32}(1, 0, 0), 2, 2);
                                              format = VK_FORMAT_R32G32B32A32_SFLOAT)
    @test GPUTexture(window, fill(RGB{Float32}(1, 0, 0), 2, 2); format = VK_FORMAT_R32G32B32A32_SFLOAT,
                     mipmaps = false).levels == 1
    @test GPUTexture(window, fill(RGB{Float32}(1, 0, 0), 2, 2); format = VK_FORMAT_R16G16B16A16_SFLOAT).levels == 2
    @test GPUTexture(window, fill(UInt32(0), 4, 4); format = VK_FORMAT_A2B10G10R10_UNORM_PACK32).levels == 1
    @test GPUTexture(window, UInt8[1 2; 3 4]).levels == 1
    @test_throws "VK_FORMAT_R8_UINT" GPUTexture(window, UInt8[1 2; 3 4]; mipmaps = true)
    # 16 bits from 0 to 1, which Vulkan does not promise, and nearly every device has: but not mixed.
    sixteens = GPUTexture(window, Colors.N0f16[0 1; 1 0])
    @test sixteens.format == VK_FORMAT_R16_UNORM && sixteens.levels == 1
    @test_throws "VK_FORMAT_R16_UNORM => VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT" GPUTexture(
        window, Colors.N0f16[0 1; 1 0]; mipmaps = true)
    wide = GPUTexture(window, 4, 4; format = VK_FORMAT_R16G16B16A16_UNORM)
    @test_throws "VK_FORMAT_R16_SNORM" GPUTexture(window, 4, 4; format = VK_FORMAT_R16_SNORM)
    @test_throws "VK_FORMAT_R16_SNORM => VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT" GPUTexture(
        window, Int16[0 1; 1 0]; format = VK_FORMAT_R16_SNORM)
    # Mixed, but with no smaller copies: nothing is promised to be drawn to it.
    @test GPUTexture(window, Int8[0 127; -127 0]; format = VK_FORMAT_R8_SNORM).levels == 1
    @test_throws "VK_FORMAT_FEATURE_BLIT_DST_BIT" GPUTexture(window, Int8[0 127; -127 0]; format = VK_FORMAT_R8_SNORM,
                                                            mipmaps = true)
    @test_throws "VK_FORMAT_X8_D24_UNORM_PACK32" GPUTexture(window, 4, 4; format = VK_FORMAT_X8_D24_UNORM_PACK32)
    @test_throws "VK_FORMAT_R8G8B8_UNORM" GPUTexture(window, 4, 4; format = VK_FORMAT_R8G8B8_UNORM)
    @test_throws "VkFormat(1) => VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT | VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT" GPUTexture(
        window, 4, 4; format = VK_FORMAT_R4G4_UNORM_PACK8)
    # Uses that it does not promise of a format.
    @test_throws "VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT" GPUTexture(window, 4, 4; format = VK_FORMAT_R16_SFLOAT,
                                                                 usage = VK_IMAGE_USAGE_STORAGE_BIT)
    @test_throws "VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT" GPUTexture(window, 4, 4; format = VK_FORMAT_R16_UNORM,
                                                                 usage = VK_IMAGE_USAGE_STORAGE_BIT)
    @test_throws "VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT" GPUTexture(
        window, 4, 4; format = VK_FORMAT_B10G11R11_UFLOAT_PACK32)
    @test GPUTexture(window, 4, 4; format = VK_FORMAT_R32G32B32A32_SFLOAT, usage = VK_IMAGE_USAGE_STORAGE_BIT |
                     VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT) isa GPUTexture
    @test_throws "make the image with Vulkan" GPUTexture(window, 4, 4; usage = VK_IMAGE_USAGE_TRANSIENT_ATTACHMENT_BIT)

    # Pipelines: 16 bits from 0 to 1 are drawn to and blended into; single floats and integers are drawn to.
    target = GPUTexture(window, 4, 4; format = VK_FORMAT_R32G32B32A32_SFLOAT)
    @test GPUPipeline(window, PICTURE_VERTEX, PICTURE_FRAGMENT; blend = true, color_format = wide.format,
                      depth_format = VK_FORMAT_UNDEFINED) isa GPUPipeline
    @test GPUPipeline(window, PICTURE_VERTEX, PICTURE_FRAGMENT; color_format = target.format,
                      depth_format = VK_FORMAT_UNDEFINED) isa GPUPipeline
    @test_throws "VK_FORMAT_R32G32B32A32_SFLOAT => VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT" GPUPipeline(
        window, PICTURE_VERTEX, PICTURE_FRAGMENT; blend = true, color_format = target.format,
        depth_format = VK_FORMAT_UNDEFINED)
    # An integer format is written integers: a shader's floats would be undefined there.
    @test GPUPipeline(window, PICTURE_VERTEX, ID_FRAGMENT; depth = false,
                      color_format = VK_FORMAT_R8G8B8A8_UINT, depth_format = VK_FORMAT_UNDEFINED) isa GPUPipeline
    @test_throws "VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT" GPUPipeline(
        window, PICTURE_VERTEX, ID_FRAGMENT; blend = true, color_format = VK_FORMAT_R8G8B8A8_UINT,
        depth_format = VK_FORMAT_UNDEFINED)
    @test_throws "VK_FORMAT_D24_UNORM_S8_UINT" GPUPipeline(window, PICTURE_VERTEX, PICTURE_FRAGMENT;
                                                           depth_format = VK_FORMAT_D24_UNORM_S8_UINT)
    @test_throws ArgumentError GPUPipeline(window, PICTURE_VERTEX, PICTURE_FRAGMENT;
                                           color_format = VK_FORMAT_B10G11R11_UFLOAT_PACK32)

    # The interface: it mixes texels unless told not to, blends, and reads colors.
    ids = GPUTexture(window, UInt8[1 2; 3 4])
    depths = GPUTexture(window, 4, 4; format = window.depth_format)
    begin_drawing!(window)
    rect = PixelRect(0, 0, 4, 4)
    @test_throws "SAMPLER_NEAREST" draw_texture!(window, depths, rect)
    @test_throws "VK_FORMAT_D32_SFLOAT => VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT" draw_texture!(
        window, depths, rect; sampler = SAMPLER_ANISOTROPIC_REPEAT)
    @test_throws "VK_FORMAT_R8_UINT" draw_texture!(window, ids, rect; sampler = SAMPLER_NEAREST)
    @test_throws "sampler2DShadow" draw_texture!(window, depths, rect; sampler = SAMPLER_SHADOW)
    @test_throws "VK_FORMAT_R32_SFLOAT => VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT" draw_texture!(
        window, floats, rect)
    @test_throws "VK_FORMAT_R16_UNORM" draw_texture!(window, sixteens, rect)
    draw_texture!(window, floats, rect; sampler = SAMPLER_NEAREST)
    draw_texture!(window, depths, PixelRect(4, 0, 4, 4); sampler = SAMPLER_NEAREST_REPEAT)
    commands = begin_commands!(window)
    whole = GPUTexture(window, 4, 4; format = VK_FORMAT_R8G8B8A8_UINT)
    begin_pass!(commands, whole; background = nothing)
    @test_throws "VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT" draw_gui!(commands)      # nothing blends into integers
    end_pass!(commands)
    begin_pass!(commands, target)
    @test_throws "VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT" draw_gui!(commands)      # nor into single floats
    end_pass!(commands)
    begin_pass!(commands, wide)
    draw_gui!(commands)                             # into 16 bits from 0 to 1
    end_pass!(commands)
    begin_pass!(commands)
    draw_gui!(commands)
    submit_commands!(commands)
    shown = screenshot(window)
    @test all(==(RGBA{N0f8}(1, 0, 0, 1)), shown[1:4, 1:8])     # 1 and more, and depths of 1, in red
    close(window)

    # A window opened for more takes it, on a device that has it.
    window = headless(size = (20, 10), device_formats = (
        VK_FORMAT_D32_SFLOAT => VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT,
        VK_FORMAT_R32_SFLOAT => VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT,
        VK_FORMAT_R32G32B32A32_SFLOAT => VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT |
                                         VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT,
        VK_FORMAT_R16_SNORM => VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT | VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT |
                               VK_FORMAT_FEATURE_BLIT_SRC_BIT | VK_FORMAT_FEATURE_BLIT_DST_BIT,
        VK_FORMAT_B10G11R11_UFLOAT_PACK32 => VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT |
                                             VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT))
    @test length(window.graphics.formats) == length(FrontPane.BASELINE_FORMATS) + 1
    depths = GPUTexture(window, 4, 4; format = window.depth_format)
    signed = GPUTexture(window, Int16[0 1; 1 0]; format = VK_FORMAT_R16_SNORM, mipmaps = true)
    @test signed.format == VK_FORMAT_R16_SNORM && signed.levels == 2
    # Single floats, mixed: with mipmaps, which a picture of them then has like any other, and blended into.
    @test GPUTexture(window, Float32[1 2; 3 4]; mipmaps = true).levels == 2
    @test GPUTexture(window, fill(RGB{Float32}(1, 0, 0), 2, 2); format = VK_FORMAT_R32G32B32A32_SFLOAT).levels == 2
    @test_throws "VK_FORMAT_R32G32_SFLOAT" GPUTexture(window, fill((1.0f0, 0.0f0), 2, 2); mipmaps = true)   # not asked for
    @test GPUPipeline(window, PICTURE_VERTEX, PICTURE_FRAGMENT; blend = true,
                      color_format = VK_FORMAT_R32G32B32A32_SFLOAT, depth_format = VK_FORMAT_UNDEFINED) isa GPUPipeline
    @test_throws ArgumentError GPUTexture(window, fill((Int16(1), Int16(0)), 2, 2); format = VK_FORMAT_R16G16_SNORM)    # not asked for
    @test GPUPipeline(window, PICTURE_VERTEX, PICTURE_FRAGMENT; blend = true,
                      color_format = VK_FORMAT_B10G11R11_UFLOAT_PACK32, depth_format = VK_FORMAT_UNDEFINED) isa GPUPipeline
    begin_drawing!(window)
    draw_texture!(window, depths, PixelRect(0, 0, 20, 10))      # with a sampler that mixes
    end_drawing!(window)
    @test all(==(RGBA{N0f8}(1, 0, 0, 1)), screenshot(window))
    close(window)

    # Where a device is asked what it has, a format can be used only there.
    seen = Ref(false)
    window = headless(size = (20, 10), configure_device = (vk, physical_device) -> begin
        properties = FrontPane.@vkout VkFormatProperties vkGetPhysicalDeviceFormatProperties(
            vk, physical_device, VK_FORMAT_R16_SNORM)
        seen[] = true
        properties.optimalTilingFeatures & VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT == 0 && return nothing
        (formats = (VK_FORMAT_R16_SNORM => VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT,),)
    end)
    @test seen[] && GPUTexture(window, Int16[0 1; 1 0]; format = VK_FORMAT_R16_SNORM).levels == 1
    @test_throws "VK_FORMAT_R16_SNORM" GPUTexture(window, Int16[0 1; 1 0]; format = VK_FORMAT_R16_SNORM,
                                                 mipmaps = true)       # asked for being looked up only
    close(window)

    # No device has it: none is used, and with nothing to fall back on that is an error.
    @test_throws "VK_FORMAT_R8G8B8_UNORM for VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT" headless(
        device_formats = (VK_FORMAT_R8G8B8_UNORM => VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT,))
    @test_throws "does not have" headless(configure_device = (vk, physical_device) ->
        (formats = [VK_FORMAT_R8G8B8_UNORM => VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT],))
    @test_throws "pairs of a format" headless(device_formats = (VK_FORMAT_R16_UNORM,))
    # A use is one of the 32 bits of a `VkFormatFeatureFlags`: the later ones are not taken, with an error that says so.
    @test_throws "`VK_FORMAT_FEATURE_2_...` bits" headless(
        device_formats = (VK_FORMAT_D32_SFLOAT => VK_FORMAT_FEATURE_2_SAMPLED_IMAGE_DEPTH_COMPARISON_BIT,))
    @test_throws "`VK_FORMAT_FEATURE_2_...` bits" headless(configure_device = (vk, physical_device) ->
        (formats = (VK_FORMAT_D32_SFLOAT => VK_FORMAT_FEATURE_2_SAMPLED_IMAGE_DEPTH_COMPARISON_BIT,),))
    @test_throws "is not a format" headless(device_formats = (-1 => VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT,))
    # The same bit by its later name is taken.
    window = headless(device_formats = (VK_FORMAT_D32_SFLOAT => VK_FORMAT_FEATURE_2_SAMPLED_IMAGE_FILTER_LINEAR_BIT,))
    @test FrontPane._format_uses(window.graphics, VK_FORMAT_D32_SFLOAT) & VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT != 0
    close(window)
    @test_throws "`formats`" headless(configure_device = (vk, physical_device) -> (format = 1,))
end

@testset "textures of numbers, and of other formats" begin
    window = headless(size = (20, 10))
    pipeline = GPUPipeline(window, PICTURE_VERTEX, SCALED_FRAGMENT; depth = false)
    function shot(texture; scale = 1, integers = false)
        begin_drawing!(window)
        commands = begin_commands!(window)
        begin_pass!(commands)
        draw_pipeline!(commands.command_buffer, pipeline, ScaledConstants(texture.index, scale, integers);
                       vertices = 3)
        submit_commands!(commands)
        return screenshot(window)
    end
    red, black, white = RGBA{N0f8}(1, 0, 0, 1), RGBA{N0f8}(0, 0, 0, 1), RGBA{N0f8}(1, 1, 1, 1)
    quartered(image, a, b, c, d) = all(==(a), image[1:5, 1:10]) && all(==(b), image[1:5, 11:20]) &&
                                   all(==(c), image[6:10, 1:10]) && all(==(d), image[6:10, 11:20])

    # One channel of half floats, read as (r, 0, 0, 1), bit for bit.
    heights = GPUTexture(window, Float16[0 1; 1 4])
    @test heights.format == VK_FORMAT_R16_SFLOAT && !is_srgb(heights) && heights.levels == 1
    @test quartered(shot(heights), black, red, red, red)
    # 4 is not clamped: a quarter of it is 1.
    @test quartered(shot(heights; scale = 0.25), black, RGBA{N0f8}(0.537, 0, 0, 1), RGBA{N0f8}(0.537, 0, 0, 1), red)
    @test write_texture!(heights, Float16[1 0; 0 0]) === heights
    @test quartered(shot(heights), red, black, black, black)
    @test_throws ArgumentError write_texture!(heights, Float32[1 0; 0 0])           # of another size
    @test_throws ArgumentError write_texture!(heights, fill(RGB(1, 0, 0), 2, 2))     # colors

    # Tuples are channels; their type picks the format.
    @test GPUTexture(window, fill((1.0f0, 0.0f0), 2, 2)).format == VK_FORMAT_R32G32_SFLOAT
    @test GPUTexture(window, fill(ntuple(_ -> N0f8(1), 4), 2, 2)).format == VK_FORMAT_R8G8B8A8_UNORM
    four = GPUTexture(window, fill(Float16.((0, 1, 0, 1)), 2, 2))
    @test four.format == VK_FORMAT_R16G16B16A16_SFLOAT
    @test all(==(RGBA{N0f8}(0, 1, 0, 1)), shot(four))

    # Integers: looked up as such, between texels not mixed, with no mipmaps.
    ids = GPUTexture(window, UInt32[0 1; 2 4])
    @test ids.format == VK_FORMAT_R32_UINT && ids.levels == 1
    @test quartered(shot(ids; scale = 1, integers = true), black, red, red, red)
    @test GPUTexture(window, Int16[1 2]).format == VK_FORMAT_R16_SINT
    @test GPUTexture(window, fill((0x01, 0x02), 1, 1)).format == VK_FORMAT_R8G8_UINT
    @test_throws ArgumentError GPUTexture(window, UInt8[1 2]; mipmaps = true)        # cannot be mixed

    # Another format of the same size: these bytes are sRGB-encoded colors.
    encoded = GPUTexture(window, fill((0xff, 0x00, 0x00, 0xff), 2, 2); format = VK_FORMAT_R8G8B8A8_SRGB)
    @test all(==(red), shot(encoded))
    @test_throws ArgumentError GPUTexture(window, Float32[1 2]; format = VK_FORMAT_R16_SFLOAT)   # 4 bytes, not 2
    @test_throws ArgumentError GPUTexture(window, fill((1.0, 2.0, 3.0), 2, 2))        # no such format
    @test_throws ArgumentError GPUTexture(window, fill("a", 2, 2))

    # Colors brighter than white, in half floats, in linear light.
    bright = GPUTexture(window, fill(RGB{Float32}(4, 1, 0), 2, 2); format = VK_FORMAT_R16G16B16A16_SFLOAT)
    @test bright.format == VK_FORMAT_R16G16B16A16_SFLOAT && is_srgb(bright)
    # sRGB 1 is linear 1, and the curve goes on beyond it: sRGB 4 is about 25.3.
    image = shot(bright; scale = 1 / 32)
    @test close_to(image[1, 1], RGBA(0.902, 0.192, 0, 1); tolerance = 4 / 255)
    # Numbers in linear light, with alpha multiplied in.
    write_texture!(bright, fill(RGBA{Float32}(2, 0, 0, 0.5), 2, 2); srgb = false)
    @test close_to(shot(bright; scale = 0.5)[1, 1], RGBA(0.735, 0, 0, 1); tolerance = 2 / 255)
    @test GPUTexture(window, fill(RGB(1, 0, 0), 2, 2); format = VK_FORMAT_R32G32B32A32_SFLOAT,
                     mipmaps = false).format == VK_FORMAT_R32G32B32A32_SFLOAT
    @test_throws ArgumentError GPUTexture(window, fill(RGB(1, 0, 0), 2, 2); format = VK_FORMAT_R16_SFLOAT)

    # A texture made with nothing in it, for a use of one's own, holds what is written to it.
    stored = GPUTexture(window, 2, 2; format = VK_FORMAT_R32_SFLOAT, usage = VK_IMAGE_USAGE_STORAGE_BIT)
    @test stored.format == VK_FORMAT_R32_SFLOAT && stored.usage & VK_IMAGE_USAGE_STORAGE_BIT != 0
    @test stored.usage & VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT == 0
    @test all(==(black), shot(stored))                                  # nothing there: zeros
    write_texture!(stored, Float32[0 1; 1 1])
    @test quartered(shot(stored), black, red, red, red)

    # An image view of one's own, given an index; closing it frees the index
    # and leaves the view alone. Here the view is a texture's.
    mine = GPUTexture(window, Float16[0 1; 1 1]; mipmaps = false)
    view = TextureSlot(window, mine.view, 2, 2)
    @test view isa TextureSlot && view.index != mine.index && view.view == mine.view
    @test (view.width, view.height) == (2, 2) && isopen(view)
    @test quartered(shot(view), black, red, red, red)
    # In the interface too.
    begin_drawing!(window)
    draw_texture!(window, view, PixelRect(0, 0, 20, 10); sampler = SAMPLER_NEAREST)
    end_drawing!(window)
    @test quartered(screenshot(window), black, red, red, red)
    # A sampler of one's own: this one mirrors, so twice the coordinates show
    # the texture and then its mirror image.
    handle = @vkout VkSampler vkCreateSampler(window, window.device, @vkstruct(VkSamplerCreateInfo(
        magFilter = VK_FILTER_NEAREST, minFilter = VK_FILTER_NEAREST,
        addressModeU = VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT, addressModeV = VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT,
        addressModeW = VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT)), C_NULL)
    mirrored = SamplerSlot(window, handle)
    @test mirrored.index == 7 && mirrored.sampler == handle && isopen(mirrored)
    begin_drawing!(window)
    commands = begin_commands!(window)
    begin_pass!(commands)
    draw_pipeline!(commands.command_buffer, GPUPipeline(window, PICTURE_VERTEX, PICTURE_FRAGMENT; depth = false),
                   PictureConstants(mine.index, 0, 2, mirrored.index); vertices = 3)
    submit_commands!(commands)
    image = screenshot(window)
    @test image[1, 1] == black && image[1, 6] == red && image[1, 11] == red && image[1, 16] == black
    # In the interface too, where a third of the window shows the texture from (0, 0) to (3, 1).
    begin_drawing!(window)
    draw_texture!(window, mine, PixelRect(0, 0, 18, 2); crop = PixelRect(0, 0, 6, 1), sampler = mirrored)
    @test_throws ArgumentError draw_texture!(window, mine, PixelRect(0, 0, 2, 2); sampler = 7)
    end_drawing!(window)
    image = screenshot(window)
    @test image[1, 1] == black && image[1, 4] == red && image[1, 7] == red && image[1, 10] == black &&
          image[1, 13] == black && image[1, 16] == red
    @test_throws ArgumentError SamplerSlot(window, VkSampler(C_NULL))
    index = view.index
    close(view)
    @test !isopen(view) && isopen(mine)
    @test TextureSlot(window, mine.view, 2, 2).index == index
    @test_throws ArgumentError TextureSlot(window, VkImageView(C_NULL), 2, 2)

    # The arrays themselves, and the one layout of every pipeline, for
    # pipelines made with Vulkan.
    @test FrontPane.pipeline_layout(window) == pipeline.layout
    @test GPUPipeline(window, PICTURE_VERTEX, PICTURE_FRAGMENT).layout == pipeline.layout
    @test !isnull(FrontPane.texture_set(window)) && !isnull(FrontPane.texture_set_layout(window))

    close(mirrored)                        # before the sampler, which is ours, is destroyed
    @test !isopen(mirrored)
    begin_drawing!(window)
    @test_throws ArgumentError draw_texture!(window, mine, PixelRect(0, 0, 2, 2); sampler = mirrored)
    end_drawing!(window)
    again = SamplerSlot(window, handle)
    @test again.index == 7                 # the index is given out again
    close(again)
    vkDestroySampler(window, window.device, handle, C_NULL)
    close(window)
    @test !isopen(heights) && !isopen(mine)
    @test_throws ArgumentError FrontPane.texture_set(window)
    @test_throws ArgumentError FrontPane.pipeline_layout(window)
end

# Copies a texel of texture `picture` to a buffer: one found by its address,
# with the window's own pipeline layout, and one that is a descriptor of the
# pipeline's own, in set 1 of a layout that begins as the window's does.
const TEXEL_TO_ADDRESS = compile_glsl("""
    #version 450
    #extension GL_EXT_nonuniform_qualifier : require
    #extension GL_EXT_buffer_reference : require
    layout(local_size_x = 1) in;
    layout(set = 0, binding = 0) uniform texture2D images[];
    layout(set = 0, binding = 1) uniform sampler samplers[];
    layout(buffer_reference, std430) buffer Result { vec4 texel; };
    layout(push_constant) uniform Constants { Result result; uint picture; } constants;

    void main() {
        constants.result.texel = texelFetch(sampler2D(images[constants.picture], samplers[0]), ivec2(1, 0), 0);
    }
    """, :comp)
const TEXEL_TO_SET = compile_glsl("""
    #version 450
    #extension GL_EXT_nonuniform_qualifier : require
    layout(local_size_x = 1) in;
    layout(set = 0, binding = 0) uniform texture2D images[];
    layout(set = 0, binding = 1) uniform sampler samplers[];
    layout(set = 1, binding = 0, std430) buffer Result { vec4 texel; } result;
    layout(push_constant) uniform Constants { uint picture; } constants;

    void main() {
        result.texel = texelFetch(sampler2D(images[constants.picture], samplers[0]), ivec2(0, 1), 0);
    }
    """, :comp)
struct TexelConstants
    result::UInt64
    picture::UInt32
    padding::UInt32
end

@testset "textures are bound once for a frame" begin
    # With the validation layer, which checks what is bound at every draw and
    # dispatch, and whose remarks would fail the tests.
    window = open_window(; headless = true, software = true, size = (20, 10), validation = true)
    device = window.device
    numbers = GPUTexture(window, Float32[1 2; 3 4]; mipmaps = false)
    red, blue = RGBA{N0f8}(1, 0, 0, 1), RGBA{N0f8}(0, 0, 1, 1)
    reds = GPUTexture(window, fill(red, 2, 2); mipmaps = false)
    blues = GPUTexture(window, fill(blue, 2, 2); mipmaps = false)
    picture = GPUPipeline(window, PICTURE_VERTEX, PICTURE_FRAGMENT; depth = false)
    other = GPUPipeline(window, PICTURE_VERTEX, PICTURE_FRAGMENT; depth = false, blend = true)
    by_address, in_set = GPUBuffer(window, 16), GPUBuffer(window, 16)
    back = CPUBuffer(window, 32)

    compute_pipeline(code, layout) = begin
        shader = @vkout VkShaderModule vkCreateShaderModule(window, device,
            @vkstruct(VkShaderModuleCreateInfo(codeSize = sizeof(code), pCode = code)), C_NULL)
        info = @vkstruct VkComputePipelineCreateInfo(layout = layout,
            stage = VkPipelineShaderStageCreateInfo(stage = VK_SHADER_STAGE_COMPUTE_BIT, _module = shader, pName = "main"))
        pipeline = @vkout VkPipeline vkCreateComputePipelines(window, device, VkPipelineCache(C_NULL), 1, info, C_NULL)
        vkDestroyShaderModule(window, device, shader, C_NULL)
        pipeline
    end
    # A pipeline with the window's layout binds nothing.
    shared = FrontPane.pipeline_layout(window)
    to_address = compute_pipeline(TEXEL_TO_ADDRESS, shared)
    # One with a set of its own binds only that, as set 1.
    set_layout = @vkout VkDescriptorSetLayout vkCreateDescriptorSetLayout(window, device,
        @vkstruct(VkDescriptorSetLayoutCreateInfo(pBindings = VkDescriptorSetLayoutBinding(binding = 0,
            descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, descriptorCount = 1,
            stageFlags = VK_SHADER_STAGE_COMPUTE_BIT))), C_NULL)
    layout = @vkout VkPipelineLayout vkCreatePipelineLayout(window, device,
        @vkstruct(VkPipelineLayoutCreateInfo(pSetLayouts = (FrontPane.texture_set_layout(window), set_layout),
            pPushConstantRanges = VkPushConstantRange(VK_SHADER_STAGE_ALL, 0, 128))), C_NULL)
    pool = @vkout VkDescriptorPool vkCreateDescriptorPool(window, device,
        @vkstruct(VkDescriptorPoolCreateInfo(maxSets = 1,
            pPoolSizes = VkDescriptorPoolSize(VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1))), C_NULL)
    set = @vkout VkDescriptorSet vkAllocateDescriptorSets(window, device,
        @vkstruct(VkDescriptorSetAllocateInfo(descriptorPool = pool, pSetLayouts = set_layout)))
    vkUpdateDescriptorSets(window, device, 1, @vkstruct(VkWriteDescriptorSet(dstSet = set, dstBinding = 0,
        descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
        pBufferInfo = VkDescriptorBufferInfo(in_set.handle, 0, VK_WHOLE_SIZE))), 0, C_NULL)
    to_set = compute_pipeline(TEXEL_TO_SET, layout)

    begin_drawing!(window)
    draw_texture!(window, blues, PixelRect(10, 0, 10, 10); sampler = SAMPLER_NEAREST)
    commands = begin_commands!(window)
    cmd = commands.command_buffer
    vkCmdBindPipeline(commands, cmd, VK_PIPELINE_BIND_POINT_COMPUTE, to_address)
    vkCmdPushConstants(commands, cmd, shared, VK_SHADER_STAGE_ALL, 0, sizeof(TexelConstants),
                       Ref(TexelConstants(by_address.address, numbers.index, 0)))
    vkCmdDispatch(commands, cmd, 1, 1, 1)
    vkCmdBindPipeline(commands, cmd, VK_PIPELINE_BIND_POINT_COMPUTE, to_set)
    vkCmdBindDescriptorSets(commands, cmd, VK_PIPELINE_BIND_POINT_COMPUTE, layout, 1, 1, Ref(set), 0, C_NULL)
    vkCmdPushConstants(commands, cmd, layout, VK_SHADER_STAGE_ALL, 0, 4, Ref(numbers.index))
    vkCmdDispatch(commands, cmd, 1, 1, 1)
    copy_buffer!(commands, back, by_address)
    copy_buffer!(commands, back, in_set; dst_offset = 16)
    # Then the window's pass: a pipeline, the interface over its right half,
    # and another pipeline over the interface, blending nothing in.
    begin_pass!(commands)
    draw_pipeline!(cmd, picture, PictureConstants(reds.index, 0, 1); vertices = 3)
    draw_gui!(commands)
    clear = GPUTexture(window, fill(RGBA{N0f8}(0, 0, 0, 0), 1, 1); mipmaps = false)   # made in the frame
    draw_pipeline!(cmd, other, PictureConstants(clear.index, 0, 1); vertices = 3)
    submit_commands!(commands)
    # What the shaders wrote, copied back.
    @test read_buffer(back, Float32) == [2, 0, 0, 1, 3, 0, 0, 1]
    shot = screenshot(window)
    @test all(==(red), shot[:, 1:10]) && all(==(blue), shot[:, 11:20])

    vkDestroyPipeline(window, device, to_address, C_NULL)
    vkDestroyPipeline(window, device, to_set, C_NULL)
    vkDestroyPipelineLayout(window, device, layout, C_NULL)
    vkDestroyDescriptorPool(window, device, pool, C_NULL)
    vkDestroyDescriptorSetLayout(window, device, set_layout, C_NULL)
    close(window)
end

# Shows, over the whole window, whether `reference` is nearer than the depths
# in texture `picture`: white where it is, black where it is not.
const SHADOW_FRAGMENT = compile_glsl("""
    #version 450
    #extension GL_EXT_nonuniform_qualifier : require
    layout(set = 0, binding = 0) uniform texture2D images[];
    layout(set = 0, binding = 1) uniform sampler samplers[];
    layout(push_constant) uniform Constants { uint picture; float reference; uint sampler_index; } constants;
    layout(location = 0) in vec2 in_uv;
    layout(location = 0) out vec4 out_color;

    void main() {
        float lit = texture(sampler2DShadow(images[constants.picture], samplers[constants.sampler_index]),
                            vec3(in_uv, constants.reference));
        out_color = vec4(vec3(lit), 1.0);
    }
    """, :frag)
function shot_shadow(window, texture, reference)
    pipeline = GPUPipeline(window, PICTURE_VERTEX, SHADOW_FRAGMENT; depth = false)
    begin_drawing!(window)
    commands = begin_commands!(window)
    begin_pass!(commands)
    draw_pipeline!(commands.command_buffer, pipeline, (texture.index, Float32(reference), SAMPLER_SHADOW); vertices = 3)
    submit_commands!(commands)
    close(pipeline)
    return screenshot(window)
end

@testset "drawing to a texture" begin
    window = headless(size = (20, 10))
    picture = GPUPipeline(window, PICTURE_VERTEX, PICTURE_FRAGMENT; depth = false)
    red, green, blue, white = RGBA{N0f8}(1, 0, 0, 1), RGBA{N0f8}(0, 1, 0, 1), RGBA{N0f8}(0, 0, 1, 1), RGBA{N0f8}(1, 1, 1, 1)
    black, nothing_there = RGBA{N0f8}(0, 0, 0, 1), RGBA{N0f8}(0, 0, 0, 0)
    quarters = GPUTexture(window, [red green; blue white]; mipmaps = false)
    quartered(image, a, b, c, d) = all(==(a), image[1:5, 1:10]) && all(==(b), image[1:5, 11:20]) &&
                                   all(==(c), image[6:10, 1:10]) && all(==(d), image[6:10, 11:20])
    show!(commands, texture) = draw_pipeline!(commands.command_buffer, picture,
                                              PictureConstants(texture.index, 0, 1); vertices = 3)
    # One frame: `to_texture(commands)` records what comes before the window's
    # own pass, in which `texture` is then shown over the whole window.
    function shot(to_texture, texture)
        begin_drawing!(window)
        commands = begin_commands!(window)
        to_texture(commands)
        begin_pass!(commands)
        show!(commands, texture)
        submit_commands!(commands)
        return screenshot(window)
    end

    # A texture with nothing in it, to draw to, and another for the depths
    # of the passes that do. Both are textures like any other.
    target = GPUTexture(window, 8, 4)
    depths = GPUTexture(window, 8, 4; format = window.depth_format)
    @test target isa GPUTexture && depths isa GPUTexture
    @test target.index == 3 && (target.width, target.height) == (8, 4) && isopen(target)
    @test target.format == window.color_format && target.levels == 1 && !is_srgb(target)
    @test target.usage & VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT != 0
    @test quarters.usage & VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT == 0     # made from an image
    @test depths.index == 4 && depths.format == window.depth_format
    @test depths.usage & VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT != 0
    @test all(==(nothing_there), shot(Returns(nothing), target))        # transparent until drawn to
    @test all(==(red), shot(Returns(nothing), depths))                  # the farthest depth, in the red channel

    # Drawn to and shown in the same frame.
    image = shot(target) do commands
        begin_pass!(commands, target; depth = depths)
        @test_throws ArgumentError begin_pass!(commands)                # one is in progress
        show!(commands, quarters)
        end_pass!(commands)
    end
    @test quartered(image, red, green, blue, white)
    # It keeps what was drawn, in later frames.
    @test quartered(shot(Returns(nothing), target), red, green, blue, white)

    # A pass starts from the background, the window's or one of its own, or
    # from what was there.
    window.background = RGBA(0, 0, 1, 1)
    just_cleared(; kwargs...) = shot(target) do commands
        begin_pass!(commands, target; depth = depths, kwargs...)
        end_pass!(commands)
    end
    @test all(==(blue), just_cleared())
    @test all(==(green), just_cleared(; background = RGB(0, 1, 0)))
    @test all(==(green), just_cleared(; background = nothing))
    window.background = RGBA(0, 0, 0, 1)

    # The depths that a pass leaves are looked up as colors are: here those
    # of a triangle at 0.5 that covers the texture, and then, in the same
    # frame, of a pass that only cleared them.
    deep = GPUPipeline(window, PICTURE_VERTEX, PICTURE_FRAGMENT)
    image = shot(depths) do commands
        begin_pass!(commands, target; depth = depths)
        show!(commands, quarters)                       # without depth: writes none
        draw_pipeline!(commands.command_buffer, deep, PictureConstants(quarters.index, 0, 1); vertices = 3)
        end_pass!(commands)
    end
    @test all(pixel -> close_to(pixel, RGBA(0.735, 0, 0, 1); tolerance = 3 / 255), image)
    # Compared, with the sampler that does that: 0.25 is nearer than what is there, 0.75 is not.
    @test all(==(white), shot_shadow(window, depths, 0.25)) && all(==(black), shot_shadow(window, depths, 0.75))
    image = shot(depths) do commands
        begin_pass!(commands, target; depth = depths)
        draw_pipeline!(commands.command_buffer, deep, PictureConstants(quarters.index, 0, 1); vertices = 3)
        end_pass!(commands)
        begin_pass!(commands, target; depth = depths)
        end_pass!(commands)
    end
    @test all(==(red), image)

    # The pass that is left open at the end of a frame is ended with it, and
    # the texture is then one to look colors up in.
    begin_drawing!(window)
    commands = begin_commands!(window)
    begin_pass!(commands, target; depth = depths, background = RGB(1, 0, 0))
    submit_commands!(commands)
    @test all(==(red), shot(Returns(nothing), target))

    # In the interface: stretched over a rectangle, in the order of the calls,
    # clipped, and with an opacity.
    begin_drawing!(window)
    draw_texture!(window, quarters, PixelRect(0, 0, 10, 10); sampler = SAMPLER_NEAREST)
    push_clip!(window, PixelRect(10, 0, 5, 10))
    draw_texture!(window, target, PixelRect(10, 0, 10, 10); sampler = SAMPLER_NEAREST)
    pop_clip!(window)
    draw_texture!(window, target, PixelRect(0, 0, 0, 5); sampler = SAMPLER_NEAREST)                        # nothing to it
    @test end_drawing!(window)
    image = screenshot(window)
    @test all(==(red), image[1:5, 1:5]) && all(==(green), image[1:5, 6:10])
    @test all(==(blue), image[6:10, 1:5]) && all(==(white), image[6:10, 6:10])
    @test all(==(red), image[:, 11:15]) && all(==(black), image[:, 16:20])
    begin_drawing!(window)
    draw_texture!(window, target, PixelRect(0, 0, 20, 10); opacity = 0.5)
    end_drawing!(window)
    @test all(pixel -> close_to(pixel, RGBA(0.735, 0, 0, 1); tolerance = 3 / 255), screenshot(window))

    # Part of a texture: a quarter of it, a half, and past its edge, where
    # the edge texels repeat.
    begin_drawing!(window)
    draw_texture!(window, quarters, PixelRect(0, 0, 5, 5); crop = PixelRect(1, 0, 1, 1), sampler = SAMPLER_NEAREST)
    draw_texture!(window, quarters, PixelRect(0, 5, 10, 5); crop = PixelRect(0, 1, 2, 1), sampler = SAMPLER_NEAREST)
    draw_texture!(window, quarters, PixelRect(10, 0, 10, 10); crop = PixelRect(1, 1, 2, 2), sampler = SAMPLER_NEAREST)
    end_drawing!(window)
    image = screenshot(window)
    @test all(==(green), image[1:5, 1:5]) && all(==(black), image[1:5, 6:10])
    @test all(==(blue), image[6:10, 1:5]) && all(==(white), image[6:10, 6:10])
    @test all(==(white), image[:, 11:20])

    # A picture with alpha, in the interface: half of red over black is half
    # of red in linear light, 0.735 when encoded.
    begin_drawing!(window)
    draw_texture!(window, GPUTexture(window, fill(RGBA(1, 0, 0, 0.5), 1, 1)), PixelRect(0, 0, 20, 10))
    end_drawing!(window)
    @test all(pixel -> close_to(pixel, RGBA(0.735, 0, 0, 1); tolerance = 3 / 255), screenshot(window))

    # Drawn to, and shown in the interface, in one frame.
    begin_drawing!(window)
    draw_texture!(window, target, PixelRect(0, 0, 20, 10); sampler = SAMPLER_NEAREST)
    commands = begin_commands!(window)
    begin_pass!(commands, target; depth = depths)
    show!(commands, quarters)
    end_pass!(commands)
    begin_pass!(commands)
    draw_gui!(commands)
    submit_commands!(commands)
    @test quartered(screenshot(window), red, green, blue, white)

    # Without a depth image, and of another format: the pipelines say so.
    bright = GPUTexture(window, 4, 4; format = VK_FORMAT_R16G16B16A16_SFLOAT)
    to_bright = GPUPipeline(window, PICTURE_VERTEX, PICTURE_FRAGMENT; depth = false,
                            color_format = bright.format, depth_format = VK_FORMAT_UNDEFINED)
    image = shot(bright) do commands
        begin_pass!(commands, bright)
        draw_pipeline!(commands.command_buffer, to_bright, PictureConstants(quarters.index, 0, 1); vertices = 3)
        end_pass!(commands)
    end
    @test quartered(image, red, green, blue, white)

    # What cannot be done.
    begin_drawing!(window)
    other = headless(size = (4, 4))
    @test_throws ArgumentError draw_texture!(window, GPUTexture(other, 2, 2), PixelRect(0, 0, 1, 1))
    close(other)
    commands = begin_commands!(window)
    @test_throws ArgumentError begin_pass!(commands, quarters)          # made from an image, not to be drawn to
    @test_throws ArgumentError begin_pass!(commands, depths)            # depths, not colors
    @test_throws ArgumentError begin_pass!(commands, target; depth = target)       # colors, not depths
    @test_throws ArgumentError begin_pass!(commands, bright; depth = depths)       # of another size
    close(bright)
    @test_throws ArgumentError begin_pass!(commands, bright)
    begin_pass!(commands, target; depth = depths)                       # after all that, one that can
    submit_commands!(commands)
    @test_throws ArgumentError write_texture!(target, fill(red, 4, 8))  # not a format that colors are written in
    @test_throws ArgumentError GPUTexture(window, 0, 4)
    @test_throws ArgumentError GPUTexture(window, 4, 4; format = VK_FORMAT_D32_SFLOAT_S8_UINT)   # with a stencil
    @test_throws ArgumentError GPUTexture(window, 4, 4; format = window.depth_format,
                                          usage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT)             # not a color
    close(depths)
    @test !isopen(depths) && isopen(target)
    @test GPUTexture(window, 1, 1).index == 4                           # the index is given out again
    close(window)
    @test !isopen(target)
end

# A pipeline draws only in a render pass of the formats it was made for, and
# not every driver, nor the validation layer, says so of one that was not.
# `begin_pass!` knows the formats of the passes it begins for the window and
# for a texture, so what draws in them is checked.
@testset "what draws in a pass was made for it" begin
    window = headless(size = (20, 10))
    red, blue = RGBA{N0f8}(1, 0, 0, 1), RGBA{N0f8}(0, 0, 1, 1)
    reds = GPUTexture(window, fill(red, 2, 2); mipmaps = false)
    target = GPUTexture(window, 20, 10)
    depths = GPUTexture(window, 20, 10; format = window.depth_format)
    lights = GPUTexture(window, 20, 10; format = VK_FORMAT_R16G16B16A16_SFLOAT)
    constants = PictureConstants(reds.index, 0, 0.5)
    make(; kwargs...) = GPUPipeline(window, PICTURE_VERTEX, PICTURE_FRAGMENT; kwargs...)
    with_depths, without = make(), make(depth_format = VK_FORMAT_UNDEFINED)
    for_lights = make(color_format = lights.format, depth_format = VK_FORMAT_UNDEFINED)
    four = make(samples = VK_SAMPLE_COUNT_4_BIT)
    draw(commands, pipeline) = draw_pipeline!(commands.command_buffer, pipeline, constants; vertices = 3)
    g = window.graphics
    @test !g.pass_known

    begin_drawing!(window)
    draw_texture!(window, reds, PixelRect(0, 0, 20, 10))
    commands = begin_commands!(window)
    # Before any pass, and between passes, nothing is known.
    @test !g.pass_known
    # A pass to a texture has no depths unless it is given them.
    begin_pass!(commands, target)
    @test g.pass_known && g.pass_color == target.format && g.pass_depth == VK_FORMAT_UNDEFINED
    @test_throws "a pass to a texture has no depths unless it is given `depth`" draw(commands, with_depths)
    @test_throws "depth_format = VK_FORMAT_D32_SFLOAT" draw(commands, with_depths)
    @test_throws "the pipeline was made for" draw(commands, for_lights)
    draw(commands, without)
    @test_throws "`draw_gui!` was told of" draw_gui!(commands; depth_format = window.depth_format)
    @test_throws ArgumentError draw_gui!(commands; samples = VK_SAMPLE_COUNT_4_BIT)
    draw_gui!(commands)                             # for the pass in progress
    draw_gui!(commands; color_format = target.format, depth_format = VK_FORMAT_UNDEFINED)       # said, and right
    end_pass!(commands)
    @test !g.pass_known
    # With depths.
    begin_pass!(commands, target; depth = depths)
    @test g.pass_depth == depths.format
    @test_throws "the pipeline was made for" draw(commands, without)
    @test_throws "more than one sample a pixel" draw(commands, four)
    draw(commands, with_depths)
    draw_gui!(commands)
    end_pass!(commands)
    # Of another format.
    begin_pass!(commands, lights)
    @test_throws "color_format = VK_FORMAT_R16G16B16A16_SFLOAT" draw(commands, without)
    draw(commands, for_lights)
    draw_gui!(commands)
    end_pass!(commands)
    # The window's own.
    begin_pass!(commands)
    @test g.pass_color == window.color_format && g.pass_depth == window.depth_format
    @test_throws "the pipeline was made for" draw(commands, without)
    @test_throws "`draw_gui!` was told of" draw_gui!(commands; depth_format = VK_FORMAT_UNDEFINED)
    draw(commands, with_depths)
    draw_gui!(commands)
    submit_commands!(commands)
    @test !g.pass_known
    @test all(==(red), screenshot(window))

    # A pass that the application describes is its own to get right: nothing is known of it.
    begin_drawing!(window)
    commands = begin_commands!(window)
    begin_pass!(commands, @vkstruct VkRenderingInfo(
        renderArea = VkRect2D(VkOffset2D(0, 0), VkExtent2D(commands.width, commands.height)), layerCount = 1,
        pColorAttachments = VkRenderingAttachmentInfo(imageView = commands.view,
            imageLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR, clearValue = clear_value(0, 0, 1))))
    @test !g.pass_known
    draw_gui!(commands; depth_format = VK_FORMAT_UNDEFINED)
    submit_commands!(commands)
    @test all(==(blue), screenshot(window))

    # A frame that is given up leaves no pass behind.
    begin_drawing!(window)
    commands = begin_commands!(window)
    begin_pass!(commands, target)
    @test g.pass_known
    begin_drawing!(window)
    @test !g.pass_known
    end_drawing!(window)
    close(window)
end

@testset "scene helpers" begin
    # One triangle that covers the whole window, in one color.
    covering(color) = [SceneVertex((x, y, 0, 1), color) for (x, y) in ((-1, -1), (3, -1), (-1, 3))]
    red, green, blue = (1, 0, 0, 1), (0, 1, 0, 1), (0, 0, 1, 1)
    window = headless(size = (20, 10))
    pipeline = GPUPipeline(window, SCENE_VERTEX, SCENE_FRAGMENT)
    buffer = GPUBuffer(window, covering(green))
    @test buffer.address != 0 && buffer.size == 3 * sizeof(SceneVertex)
    @test !isnull(buffer.handle) && !isnull(pipeline.handle) && !isnull(pipeline.layout)
    @test isopen(buffer) && isopen(pipeline)
    staging = CPUBuffer(window, buffer.size)
    # With `copy`, a buffer => vertices, those vertices are copied into the
    # buffer first.
    function frame(draws; copy = nothing)
        begin_drawing!(window)
        recording = begin_commands!(window)
        if copy !== nothing
            write_buffer!(staging, copy.second)
            copy_buffer!(recording, copy.first, staging)
        end
        begin_pass!(recording)
        draws(recording.command_buffer)
        draw_gui!(recording)
        submit_commands!(recording)             # ends the pass
        return screenshot(window)
    end
    draw(command_buffer, pipeline, buffer, depth) =
        draw_pipeline!(command_buffer, pipeline, SceneConstants(buffer.address, depth, 0); vertices = 3)
    @test all(==(RGBA{N0f8}(0, 1, 0, 1)), frame(c -> draw(c, pipeline, buffer, 0.5)))

    # New contents for the same buffer.
    @test all(==(RGBA{N0f8}(1, 0, 0, 1)), frame(c -> draw(c, pipeline, buffer, 0.5); copy = buffer => covering(red)))
    @test all(==(RGBA{N0f8}(1, 0, 0, 1)), frame(c -> draw(c, pipeline, buffer, 0.5)))      # and they stay

    # With depth, what is nearer stays; without it, what is drawn last does.
    farther = GPUBuffer(window, covering(blue))
    both(pipeline) = frame() do command_buffer
        draw(command_buffer, pipeline, buffer, 0.2)
        draw(command_buffer, pipeline, farther, 0.8)
    end
    @test all(==(RGBA{N0f8}(1, 0, 0, 1)), both(pipeline))
    flat = GPUPipeline(window, SCENE_VERTEX, SCENE_FRAGMENT; depth = false)
    @test all(==(RGBA{N0f8}(0, 0, 1, 1)), both(flat))

    # Blending lays a half transparent color over the background.
    blended = GPUPipeline(window, SCENE_VERTEX, SCENE_FRAGMENT; blend = true)
    window.background = RGBA(1, 0, 0, 1)
    image = frame(c -> draw(c, blended, farther, 0.5); copy = farther => covering((0, 0, 0.5, 0.5)))
    @test all(pixel -> pixel.r > 0.6 && pixel.b > 0.6 && pixel.g == 0, image)

    # The 2D drawing still goes on top.
    begin_drawing!(window)
    rect!(window, 0, 0, 10, 10, WHITE)
    recording = begin_commands!(window)
    begin_pass!(recording)
    draw(recording.command_buffer, pipeline, buffer, 0.5)
    draw_gui!(recording)
    end_pass!(recording)
    submit_commands!(recording)
    image = screenshot(window)
    @test all(==(RGBA{N0f8}(1, 1, 1, 1)), image[:, 1:10]) && all(==(RGBA{N0f8}(1, 0, 0, 1)), image[:, 11:20])

    # Push constants have to be plain data of a size Vulkan takes.
    @test_throws ArgumentError frame(c -> draw_pipeline!(c, pipeline, (0x01, 0x02); vertices = 3))
    @test_throws ArgumentError frame(c -> draw_pipeline!(c, pipeline, ntuple(_ -> 0.0, 17); vertices = 3))

    # Closing one, and using it afterwards.
    close(farther)
    close(farther)
    @test !isopen(farther)
    @test_throws ArgumentError frame(c -> nothing; copy = farther => covering(red))
    close(flat)
    @test_throws ArgumentError frame(c -> draw(c, flat, buffer, 0.5))
    @test_throws ArgumentError GPUBuffer(window, 0)
    @test_throws ArgumentError GPUPipeline(window, UInt8[1, 2, 3], collect(reinterpret(UInt8, SCENE_FRAGMENT)))

    # The window destroys what is left: `buffer`, `staging`, `pipeline` and `blended`.
    close(window)
    @test !isopen(buffer) && !isopen(staging) && !isopen(pipeline) && !isopen(blended)
    close(buffer)
    close(staging)
    @test_throws ArgumentError CPUBuffer(window, 16)
    @test_throws ArgumentError GPUBuffer(window, 16)
    @test_throws ArgumentError GPUPipeline(window, SCENE_VERTEX, SCENE_FRAGMENT)
end

@testset "buffer copies" begin
    # Under the validation layer, which would remark on a copy that is not
    # in step with the GPU.
    window = open_window(; headless = true, software = !GPU, size = (20, 10), validation = true)

    # On the CPU, to and from memory it sees.
    buffer = CPUBuffer(window, 32)
    @test buffer.size == 32 && buffer.pointer != C_NULL && !isnull(buffer.handle) && isopen(buffer)
    numbers = Float32.(1:8)
    @test write_buffer!(buffer, numbers) === buffer
    @test read_buffer(buffer, Float32) == numbers
    @test read_buffer(buffer) == reinterpret(UInt8, numbers)
    @test read_buffer!(zeros(Float32, 8), buffer) == numbers
    @test FrontPane.copy_from_mapped!(zeros(Float32, 8), buffer.pointer) == numbers
    # Part of it, `offset` bytes in: the rest is left as it was.
    write_buffer!(buffer, Float32[10, 11]; offset = 8)
    @test read_buffer(buffer, Float32) == Float32[1, 2, 10, 11, 5, 6, 7, 8]
    write_buffer!(buffer, view(Float32[0, 20, 21, 0], 2:3); offset = 24)
    @test read_buffer(buffer, Float32) == Float32[1, 2, 10, 11, 5, 6, 20, 21]
    @test read_buffer(buffer, Float32; offset = 4, count = 3) == Float32[2, 10, 11]
    @test read_buffer(buffer, Float32; offset = 12) == Float32[11, 5, 6, 20, 21]
    @test read_buffer(buffer, NTuple{2,Float32}; count = 1) == [(1.0f0, 2.0f0)]
    into = zeros(Float32, 4)
    read_buffer!(view(into, 2:3), buffer; offset = 8)
    @test into == Float32[0, 10, 11, 0]
    write_buffer!(buffer, UInt8[0xff]; offset = 31)                 # the last byte
    @test read_buffer(buffer; offset = 31) == [0xff]
    @test read_buffer(buffer; offset = 32) == UInt8[]               # nothing at the end
    @test write_buffer!(buffer, Float32[]; offset = 32) === buffer
    # Outside the buffer, and what cannot be copied.
    @test_throws ArgumentError write_buffer!(buffer, zeros(Float32, 9))
    @test_throws ArgumentError write_buffer!(buffer, zeros(Float32, 2); offset = 25)
    @test_throws ArgumentError write_buffer!(buffer, zeros(Float32, 1); offset = -1)
    @test_throws ArgumentError write_buffer!(buffer, Any[1])
    @test_throws ArgumentError read_buffer!(zeros(Float32, 9), buffer)
    @test_throws ArgumentError read_buffer(buffer, Float32; offset = 4, count = 8)
    @test_throws ArgumentError read_buffer(buffer; offset = -1)
    @test_throws ArgumentError read_buffer(buffer; count = -1)
    @test_throws ArgumentError read_buffer!(Any[1], buffer)
    @test_throws ArgumentError read_buffer(buffer, Any)
    @test_throws ArgumentError read_buffer(buffer, Nothing)
    @test read_buffer(CPUBuffer(window, UInt32[1, 2, 3]), UInt32) == [1, 2, 3]
    @test_throws ArgumentError CPUBuffer(window, 0)
    @test_throws ArgumentError CPUBuffer(window, Any[1])
    close(buffer)
    close(buffer)
    @test !isopen(buffer)
    @test_throws ArgumentError write_buffer!(buffer, numbers)
    @test_throws ArgumentError read_buffer(buffer)

    # The GPU's own memory, with what it starts with, copied back in a frame.
    gpu = GPUBuffer(window, numbers)
    @test gpu.size == 32 && gpu.address != 0
    back = CPUBuffer(window, 32)
    function in_frame(record)
        begin_drawing!(window)
        commands = begin_commands!(window)
        record(commands)
        submit_commands!(commands)
    end
    in_frame(commands -> @test copy_buffer!(commands, back, gpu) === back)
    @test read_buffer(back, Float32) == numbers

    # Each copy comes where it is recorded, after the commands before it and
    # before those after it; it copies what is in a `CPUBuffer` when the
    # frame runs.
    staging = CPUBuffer(window, Float32[10, 11, 12, 13])
    early, late = CPUBuffer(window, 32), CPUBuffer(window, 32)
    begin_drawing!(window)
    commands = begin_commands!(window)
    copy_buffer!(commands, early, gpu)
    copy_buffer!(commands, gpu, staging; dst_offset = 8, src_offset = 4, bytes = 8)
    copy_buffer!(commands, late, gpu)
    copy_buffer!(commands, late, late; src_offset = 16, bytes = 8)      # within one buffer
    copy_buffer!(commands, gpu, staging; dst_offset = 28, src_offset = 12)
    write_buffer!(staging, Float32[20]; offset = 12)                   # before the frame runs
    made = GPUBuffer(window, UInt32[4, 5])                              # made while it is recorded
    copy_buffer!(commands, back, made)
    copy_buffer!(commands, back, gpu; bytes = 0)                       # nothing
    # Not in a render pass, outside a buffer, or between overlapping ranges.
    begin_pass!(commands)
    @test_throws ArgumentError copy_buffer!(commands, back, gpu)
    end_pass!(commands)
    @test_throws ArgumentError copy_buffer!(commands, back, staging; dst_offset = 20)
    @test_throws ArgumentError copy_buffer!(commands, back, gpu; src_offset = 4, dst_offset = 8)
    @test_throws ArgumentError copy_buffer!(commands, back, gpu; src_offset = -4, bytes = 4)
    @test_throws ArgumentError copy_buffer!(commands, back, gpu; bytes = -1)
    @test_throws ArgumentError copy_buffer!(commands, late, late; src_offset = 4, bytes = 8)
    @test_throws ArgumentError copy_buffer!(commands, back, buffer)                  # closed
    submit_commands!(commands)
    @test read_buffer(early, Float32) == numbers
    @test read_buffer(late, Float32) == Float32[5, 6, 11, 12, 5, 6, 7, 8]
    @test read_buffer(back, UInt32; count = 2) == [4, 5]
    in_frame(commands -> copy_buffer!(commands, back, gpu))
    @test read_buffer(back, Float32) == Float32[1, 2, 11, 12, 5, 6, 7, 20]
    @test_throws ArgumentError copy_buffer!(commands, back, gpu)                     # the frame is over

    # Fills, in order with copies, of either kind of buffer.
    filled = GPUBuffer(window, 32)
    in_frame() do commands
        @test fill_buffer!(commands, filled, UInt32(0)) === filled
        fill_buffer!(commands, filled, reinterpret(UInt32, 1.0f0); offset = 8, bytes = 8)
        fill_buffer!(commands, filled, 0xffffffff; offset = 28)             # to the end
        copy_buffer!(commands, back, filled)
        fill_buffer!(commands, back, 0x00000002; offset = 24, bytes = 4)   # after the copy
        fill_buffer!(commands, filled, UInt32(0); bytes = 0)                      # nothing
        @test_throws ArgumentError fill_buffer!(commands, filled, UInt32(0); offset = 2)
        @test_throws ArgumentError fill_buffer!(commands, filled, UInt32(0); bytes = 6)
        @test_throws ArgumentError fill_buffer!(commands, filled, UInt32(0); offset = 36)
        @test_throws ArgumentError fill_buffer!(commands, filled, UInt32(0); offset = 16, bytes = 20)
        @test_throws ArgumentError fill_buffer!(commands, filled, UInt32(0); bytes = -4)
        @test_throws MethodError fill_buffer!(commands, filled, 1.0f0)      # reinterpret it first
        begin_pass!(commands)
        @test_throws ArgumentError fill_buffer!(commands, filled, UInt32(0))
        end_pass!(commands)
    end
    one = reinterpret(UInt32, 1.0f0)
    @test read_buffer(back, UInt32) == [0, 0, one, one, 0, 0, 2, 0xffffffff]
    @test_throws ArgumentError fill_buffer!(commands, filled, UInt32(0))       # the frame is over

    # The errors say what is wrong.
    message(f) = try f(); "" catch e; e.msg end
    in_frame() do commands
        @test occursin("past its end", message(() -> copy_buffer!(commands, back, gpu; src_offset = 36)))
        @test occursin("the destination", message(() -> copy_buffer!(commands, back, gpu; dst_offset = 8)))
        @test occursin("the source", message(() -> copy_buffer!(commands, back, gpu; bytes = 40)))
        @test occursin("closed", message(() -> copy_buffer!(commands, back, buffer)))
        @test occursin("4-byte words", message(() -> fill_buffer!(commands, filled, UInt32(0); offset = 2)))
    end

    # One `CPUBuffer` written and copied from every frame, there and back.
    n = 300_000
    big, there, again = GPUBuffer(window, 4n), CPUBuffer(window, 4n), CPUBuffer(window, 4n)
    values = rand(Float32, n)
    for round in 1:3
        write_buffer!(there, values)
        in_frame() do commands
            copy_buffer!(commands, big, there)
            copy_buffer!(commands, again, big)
        end
        @test read_buffer(again, Float32) == values
        values .+= 1
    end

    # A frame that is not submitted copies nothing.
    write_buffer!(back, zeros(Float32, 8))
    begin_drawing!(window)
    commands = begin_commands!(window)
    copy_buffer!(commands, back, gpu)
    begin_drawing!(window)                      # gives the frame up
    end_drawing!(window)
    @test read_buffer(back, Float32) == zeros(Float32, 8)

    # A buffer of another window.
    other = headless(size = (4, 4))
    theirs, mine = GPUBuffer(other, 16), CPUBuffer(other, 16)
    in_frame() do commands
        @test_throws ArgumentError copy_buffer!(commands, back, theirs)
        @test_throws ArgumentError copy_buffer!(commands, mine, gpu; bytes = 16)
    end
    close(other)
    @test !isopen(theirs) && !isopen(mine)

    # A copy that fails leaves no buffer behind.
    held = length(window.graphics.cpu_buffers), length(window.graphics.buffers)
    @test_throws ErrorException GPUBuffer(window, 1:100)        # not laid out in memory as an `Array`
    @test_throws ErrorException CPUBuffer(window, 1:100)
    @test (length(window.graphics.cpu_buffers), length(window.graphics.buffers)) == held
    # Closing the window while a frame is recorded: ending it is an error that says so.
    doomed = headless(size = (4, 4))
    begin_drawing!(doomed)
    frame_commands = begin_commands!(doomed)
    close(doomed)
    @test occursin("window was closed", message(() -> submit_commands!(frame_commands)))

    # Shaders draw what is copied in the frame before the pass.
    covering(color) = [SceneVertex((x, y, 0, 1), color) for (x, y) in ((-1, -1), (3, -1), (-1, 3))]
    pipeline = GPUPipeline(window, SCENE_VERTEX, SCENE_FRAGMENT)
    vertices = GPUBuffer(window, covering((0, 1, 0, 1)))
    staging = CPUBuffer(window, vertices.size)
    function frame(copy = commands -> nothing)
        begin_drawing!(window)
        commands = begin_commands!(window)
        copy(commands)
        begin_pass!(commands)
        draw_pipeline!(commands.command_buffer, pipeline, SceneConstants(vertices.address, 0.5, 0); vertices = 3)
        submit_commands!(commands)
        return screenshot(window)
    end
    @test all(==(RGBA{N0f8}(0, 1, 0, 1)), frame())
    write_buffer!(staging, covering((1, 0, 0, 1)))
    @test all(==(RGBA{N0f8}(1, 0, 0, 1)), frame(c -> copy_buffer!(c, vertices, staging)))
    @test all(==(RGBA{N0f8}(1, 0, 0, 1)), frame())      # and it stays
    # Only the colors, which follow the positions in each vertex.
    blue = (0.0f0, 0.0f0, 1.0f0, 1.0f0)
    write_buffer!(staging, [blue])
    @test all(==(RGBA{N0f8}(0, 0, 1, 1)), frame() do commands
        for i in 0:2
            copy_buffer!(commands, vertices, staging; dst_offset = i * sizeof(SceneVertex) + 16, bytes = 16)
        end
        copy_buffer!(commands, staging, vertices)           # after them, to see
    end)
    @test read_buffer(staging, SceneVertex) == covering(blue)

    # The arguments of a draw, in a buffer, read by the GPU (`vkCmdDrawIndirect`).
    arguments = GPUBuffer(window, UInt32[3, 1, 0, 0])   # vertices, instances, first vertex, first instance
    indirect(change = commands -> nothing) = begin
        begin_drawing!(window)
        commands = begin_commands!(window)
        change(commands)
        begin_pass!(commands)
        cmd = commands.command_buffer
        vkCmdBindPipeline(window, cmd, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline.handle)
        vkCmdPushConstants(window, cmd, pipeline.layout, FrontPane.PUSH_CONSTANT_STAGES, 0, sizeof(SceneConstants),
                           Ref(SceneConstants(vertices.address, 0.5, 0)))
        vkCmdDrawIndirect(window, cmd, arguments.handle, 0, 1, 16)
        submit_commands!(commands)
        screenshot(window)
    end
    window.background = RGBA(0, 0, 0, 1)
    @test all(==(RGBA{N0f8}(0, 0, 1, 1)), indirect())
    # No vertices, set in the frame: nothing is drawn.
    @test all(==(RGBA{N0f8}(0, 0, 0, 1)), indirect(c -> fill_buffer!(c, arguments, UInt32(0); bytes = 4)))
    close(window)
    @test !isopen(vertices) && !isopen(staging) && !isopen(arguments)
end

@testset "many windows and frames" begin
    windows = [headless(size = (16 * i, 16)) for i in 1:3]
    for frame in 1:20, window in windows
        begin_drawing!(window)
        for i in 1:frame * 50      # grows the vertex buffer several times
            rect!(window, 0, 0, 4, 4, WHITE)
        end
        @test end_drawing!(window)
    end
    @test all(size(screenshot(window)) == (16, 16 * i) for (i, window) in enumerate(windows))

    # A loop that only polls and draws must not starve other tasks: timers
    # and I/O for the whole process are serviced from this thread.
    window = windows[1]
    sleeper = Threads.@spawn (sleep(0.02); true)
    deadline = time_ns() + 10_000_000_000
    while !istaskdone(sleeper) && time_ns() < deadline
        empty!(poll_events!(window))
        begin_drawing!(window)
        end_drawing!(window)
    end
    @test istaskdone(sleeper) && fetch(sleeper)
    foreach(close, windows)
    @test_throws ArgumentError open_window(headless = true, software = true, size = (0, 10))
end

@testset "a window for the length of a function" begin
    kept = nothing
    result = open_window(; headless = true, software = true, size = (16, 8), validation = VALIDATION) do window
        kept = window
        isopen(window) ? :open : :closed
    end
    @test result === :open && !isopen(kept)
    # It is closed when the function throws, too.
    @test_throws "the body failed" open_window(; headless = true, software = true, size = (16, 8)) do window
        kept = window
        error("the body failed")
    end
    @test !isopen(kept)
end

@testset "defaults from scoped values" begin
    software_device(window) = (@vkout VkPhysicalDeviceProperties vkGetPhysicalDeviceProperties(
        window, window.physical_device)).deviceType == VK_PHYSICAL_DEVICE_TYPE_CPU
    @test FrontPane.HEADLESS[] === FrontPane.SOFTWARE[] === FrontPane.VALIDATION[] === false
    @test FrontPane.FRAME_LIMIT[] === typemax(Int)
    # Set for a scope, they are the defaults of `open_window`: here, a
    # headless window on the software renderer, without any keyword.
    window = @with FrontPane.HEADLESS => true FrontPane.SOFTWARE => true open_window(;
        size = (16, 8), validation = VALIDATION)
    @test window.handle == C_NULL && software_device(window)
    close(window)
    # A keyword wins over the scoped value. (The software renderer on screen
    # is in onscreen.jl.)
    @with FrontPane.HEADLESS => false FrontPane.SOFTWARE => false begin
        window = open_window(; headless = true, software = true, size = (16, 8), validation = VALIDATION)
        @test window.handle == C_NULL && software_device(window)
        close(window)
    end
    # A value FRONTPANE_VALIDATION does not know is an error, but only where it
    # is read: when neither the keyword nor the scoped value turns validation on.
    withenv("FRONTPANE_VALIDATION" => "yes") do
        @test_throws "FRONTPANE_VALIDATION is \"yes\"" open_window(; headless = true, software = true, size = (16, 8))
        close(open_window(; headless = true, software = true, size = (16, 8), validation = VALIDATION))
    end

    # A frame limit makes `should_close` true after that many frames.
    function frames_until_close(window)
        count = 0
        while !should_close(window) && count < 10
            begin_drawing!(window)
            end_drawing!(window)
            count += 1
        end
        close(window)
        return count
    end
    @test frames_until_close(headless(; size = (16, 8), frame_limit = 3)) == 3
    @test frames_until_close(headless(; size = (16, 8))) == 10
    @with FrontPane.FRAME_LIMIT => 2 begin
        @test frames_until_close(headless(; size = (16, 8))) == 2
        @test frames_until_close(headless(; size = (16, 8), frame_limit = 4)) == 4
        @test frames_until_close(headless(; size = (16, 8), frame_limit = typemax(Int))) == 10
    end
    @test_throws "frame limit must be positive" headless(; frame_limit = 0)
end

@testset "WindowSettings" begin
    settings = WindowSettings(; title = SubString("a title", 3), size = (UInt8(16), 8), background = RGB(1, 0, 0),
                              software = !GPU, validation = VALIDATION, device_extensions = [SubString("x")],
                              device_formats = (VK_FORMAT_R16_SNORM => VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT,))
    @test settings.title === "title" && settings.size === (16, 8)
    @test settings.background === RGBA{Float32}(1, 0, 0, 1)
    @test settings.device_extensions == ["x"] && settings.device_extensions isa Vector{String}
    @test settings.headless === settings.frame_limit === nothing
    @test_throws "window size must be positive" WindowSettings(; size = (0, 8))
    @test_throws "frame limit must be positive" WindowSettings(; frame_limit = 0)
    @test_throws "pairs of a format" WindowSettings(; device_formats = (VK_FORMAT_R16_UNORM,))

    # What is left `nothing` is looked up where the window is opened, not
    # where the settings were made. They open more than one window alike.
    settings = WindowSettings(; size = (16, 8), software = !GPU, validation = VALIDATION,
                              device_formats = (VK_FORMAT_R16_SNORM => VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT,))
    @with FrontPane.HEADLESS => true FrontPane.FRAME_LIMIT => 2 begin
        for _ in 1:2
            frames = open_window(settings) do window
                @test window.handle == C_NULL && window.size == (16, 8)
                count = 0
                while !should_close(window) && count < 10
                    begin_drawing!(window)
                    end_drawing!(window)
                    count += 1
                end
                count
            end
            @test frames == 2
        end
    end
    @test settings.device_formats == [VK_FORMAT_R16_SNORM => UInt32(VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT)]

    # The icon is copied, in one type, and made square, the picture in the middle.
    picture = [RGBA(1, 0, 0, 0.5) RGB(0, 1, 0) Gray(0.5)]
    row = RGBA{N0f8}[RGBA(1, 0, 0, 0.5), RGBA(0, 1, 0, 1), RGBA(0.5, 0.5, 0.5, 1)]
    settings = WindowSettings(; icon = picture)
    @test settings.icon isa Vector{Matrix{RGBA{N0f8}}} && isempty(WindowSettings().icon)
    square = only(settings.icon)
    @test size(square) == (3, 3) && square[2, :] == row && all(iszero, square[[1, 3], :])
    @test only(WindowSettings(; icon = permutedims(picture)).icon)[:, 2] == row
    again = only(WindowSettings(; icon = square).icon)
    @test again == square && again !== square
    @test_throws "must have pixels" WindowSettings(; icon = zeros(RGBA{N0f8}, 0, 4))
    @test size(only(WindowSettings(; icon = zeros(RGBA{N0f8}, 1024, 1)).icon)) == (1024, 1024)
    @test_throws "at most 1024 pixels" WindowSettings(; icon = zeros(RGBA{N0f8}, 1, 1025))
    # Or a list of images, of any colors, kept the smallest first, one at each size.
    images = WindowSettings(; icon = [zeros(RGB{N0f8}, 4, 4), picture, zeros(Gray{N0f8}, 2, 1)]).icon
    @test images isa Vector{Matrix{RGBA{N0f8}}} && size.(images) == [(2, 2), (3, 3), (4, 4)]
    @test images[2] == square
    @test WindowSettings(; icon = images).icon == images                  # as kept, it goes back in
    @test_throws "3×3 once square" WindowSettings(; icon = [picture, zeros(RGB{N0f8}, 3, 2)])
    @test isempty(WindowSettings(; icon = WindowSettings().icon).icon)     # none, as kept
    @test_throws "matrices of colors" WindowSettings(; icon = [zeros(3, 3)])
    close(headless(; size = (16, 8), icon = picture))          # it has nowhere to be shown
end

@testset "the frame's time" begin
    window = headless(size = (16, 8))
    @test (window.time, window.dt) == (0, 0)
    begin_drawing!(window)
    @test (window.time, window.dt) == (0, 0)                 # nothing fed: no time passed
    end_drawing!(window)
    feed_time!(window, 16_666_667)
    begin_drawing!(window)
    @test (window.time, window.dt) == (16_666_667, 16_666_667)
    feed_time!(window, 1)                                     # fixed for the frame
    @test window.time == 16_666_667
    end_drawing!(window)
    feed_time!(window, 999)
    begin_drawing!(window)
    @test (window.time, window.dt) == (16_667_667, 1000)
    end_drawing!(window)
    close(window)
end
