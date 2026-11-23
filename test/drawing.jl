@testset "drawing" begin
    window = headless(size = (40, 20), background = colorant"red")
    @test window.size == (40, 20) && window.scale == 1
    @test_throws ErrorException screenshot(window)       # nothing drawn yet
    @test_throws ArgumentError done_drawing!(window)
    @test_throws ArgumentError draw_tri!(window, Vertex(0, 0, 0, 0, WHITE),
                                         Vertex(1, 0, 0, 0, WHITE), Vertex(0, 1, 0, 0, WHITE))
    @test_throws ArgumentError push_clip!(window, Rect(0, 0, 1, 1))

    # An empty frame is the background.
    @test begin_drawing!(window) === window
    @test done_drawing!(window)
    image = screenshot(window)
    @test size(image) == (20, 40)
    @test all(==(RGBA{N0f8}(1, 0, 0, 1)), image)

    # Geometry: x is the column, y is the row, colors round-trip through sRGB.
    begin_drawing!(window)
    rect!(window, 10, 5, 20, 10, RGB(0.2, 0.4, 0.6))
    done_drawing!(window)
    image = screenshot(window)
    inside = falses(20, 40)
    inside[6:15, 11:30] .= true
    @test all(close_to(image[i], RGB(0.2, 0.4, 0.6)) for i in findall(inside))
    @test all(image[i] == RGBA{N0f8}(1, 0, 0, 1) for i in findall(.!inside))

    # A frame that is begun again is discarded.
    begin_drawing!(window)
    rect!(window, 0, 0, 40, 20, colorant"blue")
    begin_drawing!(window)
    done_drawing!(window)
    @test all(==(RGBA{N0f8}(1, 0, 0, 1)), screenshot(window))

    # Later triangles cover earlier ones; the vector form draws the same thing.
    begin_drawing!(window)
    rect!(window, 0, 0, 40, 20, colorant"blue")
    green = RGBA(0, 1, 0, 1)
    draw_tri!(window, [Vertex(0, 0, 0, 0, green), Vertex(20, 0, 0, 0, green), Vertex(20, 20, 0, 0, green),
                       Vertex(0, 0, 0, 0, green), Vertex(20, 20, 0, 0, green), Vertex(0, 20, 0, 0, green)])
    draw_tri!(window, Vertex[])
    done_drawing!(window)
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
    done_drawing!(window)
    @test all(pixel -> close_to(pixel, RGB(0.7354, 0.7354, 0.7354)), screenshot(window))
    close(window)
end

@testset "clipping" begin
    window = headless(size = (40, 20))
    begin_drawing!(window)
    push_clip!(window, Rect(10, 5, 20, 10))
    rect!(window, 0, 0, 40, 20, WHITE)
    push_clip!(window, Rect(0, 0, 15, 100))              # nested: intersects
    rect!(window, 0, 0, 40, 20, colorant"blue")
    push_clip!(window, Rect(30, 0, 5, 5))                # empty intersection
    rect!(window, 0, 0, 40, 20, colorant"red")
    pop_clip!(window)
    pop_clip!(window)
    @test_throws ArgumentError done_drawing!(window)     # one clip is still pushed
    @test_throws ArgumentError pop_clip!(window)         # ... and the frame is over

    begin_drawing!(window)
    push_clip!(window, Rect(10, 5, 20, 10))
    rect!(window, 0, 0, 40, 20, WHITE)
    push_clip!(window, Rect(0, 0, 15, 100))
    rect!(window, 0, 0, 40, 20, colorant"blue")
    push_clip!(window, Rect(30, 0, 5, 5))
    rect!(window, 0, 0, 40, 20, colorant"red")
    pop_clip!(window)
    pop_clip!(window)
    pop_clip!(window)
    @test_throws ArgumentError pop_clip!(window)
    rect!(window, 38, 18, 2, 2, colorant"lime")          # unclipped again
    done_drawing!(window)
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
    # Column 1 is opaque, column 2 is transparent; row 2 is half.
    image = UInt8[0xff 0x00; 0x80 0x80]
    where = append_texture!(window, image)
    @test where isa Rect && (where.width, where.height) == (2, 2)
    image .= 0x00                                         # the image was copied
    function draw()
        begin_drawing!(window)
        x, y = where.x, where.y
        rect!(window, 0, 0, 10, 20, WHITE; u = x + 0.5, v = y + 0.5)     # image[1, 1]
        rect!(window, 10, 0, 10, 20, WHITE; u = x + 1.5, v = y + 0.5)    # image[1, 2]
        rect!(window, 20, 0, 10, 20, WHITE; u = x + 0.5, v = y + 1.5)    # image[2, 1]
        done_drawing!(window)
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
    ramp = append_texture!(window, [0.0 1.0])
    solid = append_texture!(window, fill(Gray{N0f8}(1), 3, 5))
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
    done_drawing!(window)
    shot = screenshot(window)
    @test all(==(RGBA{N0f8}(0, 0, 0, 1)), shot[1:10, 1:9])     # the image's own edge, not its neighbors
    @test all(==(RGBA{N0f8}(1, 1, 1, 1)), shot[1:10, 31:40])
    @test issorted(Float64.(red.(shot[5, :])))
    @test all(==(RGBA{N0f8}(1, 1, 1, 1)), shot[11:20, 1:20])   # full coverage right up to its edges
    @test all(==(RGBA{N0f8}(1, 0, 0, 1)), shot[11:20, 21:40])

    # Many images: the atlas grows and earlier rectangles stay valid.
    rects = [append_texture!(window, fill(UInt8(i), 40, 100)) for i in 1:60]
    @test allunique((r.x, r.y) for r in rects)
    @test size(window.gui.atlas.pixels, 1) > 256
    @test all(window.gui.atlas.pixels[Int(r.y) + 20, Int(r.x) + 50] == i for (i, r) in enumerate(rects))
    @test draw()[:, 1:10] == fill(RGBA{N0f8}(1, 1, 1, 1), 20, 10)

    @test_throws ArgumentError append_texture!(window, zeros(UInt8, 0, 4))
    @test_throws ArgumentError append_texture!(window, zeros(UInt8, 4, 2000))
    close(window)
    @test_throws ArgumentError append_texture!(window, image)
end

@testset "color images" begin
    black, white = RGBA{N0f8}(0, 0, 0, 1), RGBA{N0f8}(1, 1, 1, 1)
    red, green, blue = RGBA{N0f8}(1, 0, 0, 1), RGBA{N0f8}(0, 1, 0, 1), RGBA{N0f8}(0, 0, 1, 1)
    window = headless(size = (40, 20))
    # One element is one pixel, placed by its row and column.
    picture = [red green blue; white black RGBA{N0f8}(0.2, 0.4, 0.6, 1)]
    begin_drawing!(window)
    @test draw_image!(window, picture, 5, 3) === window
    picture .= white                                     # it was copied
    done_drawing!(window)
    shot = screenshot(window)
    @test shot[4:5, 6:8] == [red green blue; white black RGBA{N0f8}(0.2, 0.4, 0.6, 1)]
    expected = fill(black, 20, 40)
    expected[4:5, 6:8] .= shot[4:5, 6:8]
    @test shot == expected

    # The copy lasts for one frame only.
    begin_drawing!(window)
    done_drawing!(window)
    @test all(==(black), screenshot(window))

    # Every color survives the trip exactly: a screenshot drawn back is the same picture.
    colorful = [RGBA{N0f8}(reinterpret(N0f8, UInt8(mod(7r + 13c, 256))), reinterpret(N0f8, UInt8(mod(31r, 256))),
                           reinterpret(N0f8, UInt8(mod(17c, 256))), 1) for r in 1:20, c in 1:40]
    begin_drawing!(window)
    draw_image!(window, colorful, 0, 0)
    done_drawing!(window)
    @test screenshot(window) == colorful
    begin_drawing!(window)
    draw_image!(window, screenshot(window), 0.4, -0.3)   # positions are rounded to whole pixels
    done_drawing!(window)
    @test screenshot(window) == colorful

    # Other color types, alpha, and opacity. Blending is in linear light.
    window.background = colorant"white"
    begin_drawing!(window)
    draw_image!(window, fill(RGB{Float32}(1, 0, 0), 4, 4), 0, 0)
    draw_image!(window, fill(Gray{Float64}(0.0), 4, 4), 4, 0)
    draw_image!(window, fill(RGBA{Float32}(0, 0, 0, 0.5), 4, 4), 8, 0)
    draw_image!(window, fill(RGB{Float32}(0, 0, 0), 4, 4), 12, 0; opacity = 0.5)
    draw_image!(window, fill(RGBA{Float32}(0, 0, 0, 0), 4, 4), 16, 0)
    draw_image!(window, fill(RGB{Float32}(2, -1, NaN), 4, 4), 20, 0)        # out of range: clamped
    done_drawing!(window)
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
    done_drawing!(window)
    shot = screenshot(window)
    @test all(==(white), shot[1:5, 1:10]) && all(==(red), shot[6:15, 6:10])
    @test all(==(blue), shot[6:8, 11:20]) && all(==(green), shot[9:12, 13:16])
    @test any(!=(black), shot[:, 26:40])                 # the text is there too

    # Images are clipped, and one that is clipped away entirely costs nothing.
    begin_drawing!(window)
    push_clip!(window, Rect(2, 2, 4, 4))
    draw_image!(window, fill(red, 20, 40), 0, 0)
    pop_clip!(window)
    push_clip!(window, Rect(0, 0, 0, 0))
    draw_image!(window, fill(green, 20, 40), 0, 0)
    pop_clip!(window)
    @test length(window.frame_images) == 1
    draw_image!(window, fill(blue, 3, 3), 37, 17)        # and one that hangs off the window
    draw_image!(window, Matrix{RGBA{N0f8}}(undef, 0, 5), 0, 0)   # an empty image is nothing
    done_drawing!(window)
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
        done_drawing!(window2)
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
        done_drawing!(window)
    end
    @test all(==(RGBA{N0f8}(reinterpret(N0f8, UInt8(240)), 0, 0, 1)), screenshot(window))
    # A frame that is begun again forgets its images.
    begin_drawing!(window)
    draw_image!(window, fill(green, 20, 40), 0, 0)
    begin_drawing!(window)
    done_drawing!(window)
    @test all(==(black), screenshot(window))

    @test_throws ArgumentError draw_image!(window, fill(red, 2, 2), 0, 0)   # not in a frame
    begin_drawing!(window)
    @test_throws ArgumentError draw_image!(window, fill(red, 1, 10^6), 0, 0)
    done_drawing!(window)
    close(window)
end

@testset "3D scene underneath" begin
    window = headless(size = (40, 20))
    @test window.device isa VkDevice && window.device != C_NULL
    @test window.render_pass isa VkRenderPass && window.render_pass != C_NULL
    @test window.queue isa VkQueue && window.queue_family_index >= 0
    @test window.color_format == VK_FORMAT_R8G8B8A8_SRGB
    calls = 0
    begin_drawing!(window)
    rect!(window, 0, 0, 10, 20, WHITE)
    shown = done_drawing!(window) do command_buffer
        calls += 1
        # Stand-in for a real scene: fill the left half with green.
        green = OpenWindows._vk_clear_color((0.0f0, 1.0f0, 0.0f0, 1.0f0))
        attachment = Ref(VkClearAttachment(VK_IMAGE_ASPECT_COLOR_BIT, 0, green))
        area = Ref(VkClearRect(VkRect2D(VkOffset2D(0, 0), VkExtent2D(20, 20)), 0, 1))
        vkCmdClearAttachments(command_buffer, 1, attachment, 1, area)
    end
    @test shown && calls == 1
    image = screenshot(window)
    @test all(==(RGBA{N0f8}(1, 1, 1, 1)), image[:, 1:10])     # 2D on top of the scene
    @test all(==(RGBA{N0f8}(0, 1, 0, 1)), image[:, 11:20])    # the scene
    @test all(==(RGBA{N0f8}(0, 0, 0, 1)), image[:, 21:40])    # the background

    # A scene that throws loses its frame but not the window.
    begin_drawing!(window)
    @test_throws ErrorException done_drawing!(_ -> error("scene failed"), window)
    begin_drawing!(window)
    @test done_drawing!(window)
    @test all(==(RGBA{N0f8}(0, 0, 0, 1)), screenshot(window))
    close(window)
end

# The two ways of writing a shader: in a file of its own, and in the Julia code.
const SCENE_VERTEX = @glsl_file "shaders/scene.vert"
const SCENE_FRAGMENT = glsl"""
    #version 450
    layout(location = 0) in vec4 in_color;
    layout(location = 0) out vec4 out_color;

    void main() {
        out_color = in_color;
    }
    """frag

@testset "GLSL macros" begin
    @test SCENE_VERTEX isa Vector{UInt32} && SCENE_VERTEX[1] == 0x07230203      # SPIR-V's magic number
    same_source = glsl"""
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
        """vert
    @test same_source == SCENE_VERTEX
    # Mistakes are reported when the code is compiled, saying where.
    broken = :(glsl"""
        #version 450
        void main() {
            undeclared = 1;
        }
        """frag)
    @test_throws r"does not compile:\n.*line:3: 'undeclared'"s macroexpand(@__MODULE__, broken)
    @test_throws "needs a stage" macroexpand(@__MODULE__, :(glsl"void main() {}"))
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

@testset "scene helpers" begin
    # One triangle that covers the whole window, in one color.
    covering(color) = [SceneVertex((x, y, 0, 1), color) for (x, y) in ((-1, -1), (3, -1), (-1, 3))]
    red, green, blue = (1, 0, 0, 1), (0, 1, 0, 1), (0, 0, 1, 1)
    window = headless(size = (20, 10))
    pipeline = GPUPipeline(window, SCENE_VERTEX, SCENE_FRAGMENT)
    buffer = GPUBuffer(window, covering(green))
    @test buffer.address != 0 && buffer.size == 3 * sizeof(SceneVertex)
    @test buffer.handle != C_NULL && pipeline.handle != C_NULL && pipeline.layout != C_NULL
    @test isopen(buffer) && isopen(pipeline)
    function frame(draws)
        begin_drawing!(window)
        @test done_drawing!(draws, window)
        return screenshot(window)
    end
    draw(command_buffer, pipeline, buffer, depth) =
        draw_pipeline!(command_buffer, pipeline, SceneConstants(buffer.address, depth, 0); vertices = 3)
    @test all(==(RGBA{N0f8}(0, 1, 0, 1)), frame(c -> draw(c, pipeline, buffer, 0.5)))

    # New contents for the same buffer.
    @test copyto!(buffer, covering(red)) === buffer
    @test all(==(RGBA{N0f8}(1, 0, 0, 1)), frame(c -> draw(c, pipeline, buffer, 0.5)))
    @test_throws ArgumentError copyto!(buffer, vcat(covering(red), covering(red)))
    @test_throws ArgumentError copyto!(buffer, Any[1, 2])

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
    copyto!(farther, covering((0, 0, 0.5, 0.5)))
    window.background = RGBA(1, 0, 0, 1)
    image = frame(c -> draw(c, blended, farther, 0.5))
    @test all(pixel -> pixel.r > 0.6 && pixel.b > 0.6 && pixel.g == 0, image)

    # The 2D drawing still goes on top.
    begin_drawing!(window)
    rect!(window, 0, 0, 10, 10, WHITE)
    done_drawing!(c -> draw(c, pipeline, buffer, 0.5), window)
    image = screenshot(window)
    @test all(==(RGBA{N0f8}(1, 1, 1, 1)), image[:, 1:10]) && all(==(RGBA{N0f8}(1, 0, 0, 1)), image[:, 11:20])

    # Push constants have to be plain data of a size Vulkan takes.
    begin_drawing!(window)
    @test_throws ArgumentError done_drawing!(c -> draw_pipeline!(c, pipeline, (0x01, 0x02); vertices = 3), window)
    begin_drawing!(window)
    @test_throws ArgumentError done_drawing!(c -> draw_pipeline!(c, pipeline, ntuple(_ -> 0.0, 17); vertices = 3), window)

    # Closing one, and using it afterwards.
    close(farther)
    close(farther)
    @test !isopen(farther)
    @test_throws ArgumentError copyto!(farther, covering(red))
    close(flat)
    begin_drawing!(window)
    @test_throws ArgumentError done_drawing!(c -> draw(c, flat, buffer, 0.5), window)
    @test_throws ArgumentError GPUBuffer(window, 0)
    @test_throws ArgumentError GPUPipeline(window, UInt8[1, 2, 3], collect(reinterpret(UInt8, SCENE_FRAGMENT)))

    # The window destroys what is left: `buffer`, `pipeline` and `blended`.
    close(window)
    @test !isopen(buffer) && !isopen(pipeline) && !isopen(blended)
    close(buffer)
    @test_throws ArgumentError GPUBuffer(window, 16)
    @test_throws ArgumentError GPUPipeline(window, SCENE_VERTEX, SCENE_FRAGMENT)
end

@testset "many windows and frames" begin
    windows = [headless(size = (16 * i, 16)) for i in 1:3]
    for frame in 1:20, window in windows
        begin_drawing!(window)
        for i in 1:frame * 50      # grows the vertex buffer several times
            rect!(window, 0, 0, 4, 4, WHITE)
        end
        @test done_drawing!(window)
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
        done_drawing!(window)
    end
    @test istaskdone(sleeper) && fetch(sleeper)
    foreach(close, windows)
    @test_throws ArgumentError open_window(headless = true, size = (0, 10))
end

@testset "a window for the length of a function" begin
    kept = nothing
    result = open_window(; headless = true, size = (16, 8), validation = VALIDATION) do window
        kept = window
        isopen(window) ? :open : :closed
    end
    @test result === :open && !isopen(kept)
    # It is closed when the function throws, too.
    @test_throws "the body failed" open_window(; headless = true, size = (16, 8)) do window
        kept = window
        error("the body failed")
    end
    @test !isopen(kept)
end

@testset "defaults from scoped values" begin
    software_device(window) = (@vkout VkPhysicalDeviceProperties vkGetPhysicalDeviceProperties(
        window.physical_device)).deviceType == VK_PHYSICAL_DEVICE_TYPE_CPU
    only_headless = "software renderer only draws headless windows"
    @test OpenWindows.HEADLESS[] === OpenWindows.SOFTWARE[] === OpenWindows.FRAME_LIMIT[] === nothing
    # Set for a scope, they are the defaults of `open_window`: here, a
    # headless window on the software renderer, without any keyword.
    window = @with OpenWindows.HEADLESS => true open_window(; size = (16, 8), validation = VALIDATION)
    @test window.handle == C_NULL && software_device(window)
    close(window)
    # A keyword wins over the scoped value, which is how this one fails: the
    # software renderer needs a headless window, on every platform.
    @with OpenWindows.HEADLESS => true begin
        @test_throws only_headless open_window(; headless = false, software = true)
    end
    @test_throws only_headless open_window(; software = true)
    @with OpenWindows.SOFTWARE => true begin
        @test_throws only_headless open_window()
        window = open_window(; headless = true, size = (16, 8), validation = VALIDATION)
        @test window.handle == C_NULL && software_device(window)
        close(window)
    end

    # A frame limit makes `should_close` true after that many frames.
    function frames_until_close(window)
        count = 0
        while !should_close(window) && count < 10
            begin_drawing!(window)
            done_drawing!(window)
            count += 1
        end
        close(window)
        return count
    end
    @test frames_until_close(headless(; size = (16, 8), frame_limit = 3)) == 3
    @test frames_until_close(headless(; size = (16, 8))) == 10
    @with OpenWindows.FRAME_LIMIT => 2 begin
        @test frames_until_close(headless(; size = (16, 8))) == 2
        @test frames_until_close(headless(; size = (16, 8), frame_limit = 4)) == 4
    end
    @test_throws "frame limit must be positive" headless(; frame_limit = 0)
end

@testset "the frame's time" begin
    window = headless(size = (16, 8))
    @test (window.time, window.dt) == (0, 0)
    begin_drawing!(window)
    @test (window.time, window.dt) == (0, 0)                 # nothing fed: no time passed
    done_drawing!(window)
    feed_time!(window, 16_666_667)
    begin_drawing!(window)
    @test (window.time, window.dt) == (16_666_667, 16_666_667)
    feed_time!(window, 1)                                     # fixed for the frame
    @test window.time == 16_666_667
    done_drawing!(window)
    feed_time!(window, 999)
    begin_drawing!(window)
    @test (window.time, window.dt) == (16_667_667, 1000)
    done_drawing!(window)
    close(window)
end
