# Tests for an application with a window, run without a display.
#
# A headless window draws to an image instead of the screen, and takes its
# input from `feed_*!` calls instead of the mouse and keyboard. So a test can
# do what a user would do, then look at the application's state and at the
# picture it drew. Every window here is also run under the Vulkan validation
# layer, which logs a Vulkan call that is wrong as an error: the tests fail if
# anything is logged as a warning or an error.

using TriangleDemo
using TriangleDemo: App, State, PANEL, step!, scene_transform, perspective,
                    SPEED, TITLE, PAUSED, RESET, COLOR
using StaticArrays: SVector
using FrontPane
using Colors
using Test
using Logging: Warn, global_logger
using Base.ScopedValues: @with

# Where a transform puts a point: divide by w, as the GPU does, for x and y in
# -1..1 (y down) and depth in 0..1.
clip(m, x, y, z) = (p = m * SVector(x, y, z, 1); p[1:3] / p[4])

# The pixel of an 800 × 600 picture where a transform puts a point, as (row, column).
function pixel(m, x, y, z)
    p = clip(m, x, y, z)
    return round(Int, (p[2] + 1) / 2 * 600), round(Int, (p[1] + 1) / 2 * 800)
end

# Whether a color is mostly red, or mostly blue.
reddish(c) = red(c) > 2 * max(green(c), blue(c))
bluish(c) = blue(c) > max(red(c), green(c))

# What is logged as a warning or an error is kept, to check at the end that
# nothing was.
logs = Test.TestLogger(min_level = Warn)
global_logger(logs)

@with FrontPane.HEADLESS => true FrontPane.SOFTWARE => true FrontPane.VALIDATION => true @testset "TriangleDemo" begin
    window = open_window(; size = (800, 600))
    app = App(window)
    state = app.state
    # Just inside the top left corner of the panel of controls, where no control is.
    panel = pixel_rect(window, PANEL)
    corner = (panel.x + 3, panel.y + 3)

    @testset "the first frame" begin
        @test (state.speed, state.distance, state.paused) == (1.0, 5.0, false)
        @test step!(app)
        image = screenshot(window)
        @test size(image) == (600, 800)
        # The first triangle faces the camera, in its color, and the corners
        # show the background.
        @test reddish(image[pixel(scene_transform(800, 600, 0, 5), 0.3, 0, 0)...])
        @test all(pixel -> max(red(pixel), green(pixel), blue(pixel)) < 0.1,
                  (image[590, 10], image[590, 790], image[10, 790]))
        # The controls are drawn over the scene, on a panel.
        @test image[Int(corner[2]), Int(corner[1])] != image[590, 10]
    end

    @testset "the transforms" begin
        # The near plane has depth 0 and the far plane 1.
        projection = perspective(deg2rad(50), 4 / 3, 0.1, 100)
        @test clip(projection, 0, 0, -0.1)[3] ≈ 0 atol = 1e-5
        @test clip(projection, 0, 0, -100)[3] ≈ 1
        # The middle of the triangles is in the middle of the window, in front of the camera.
        middle = clip(scene_transform(800, 600, 1.0, 5.0), 0, 0, 0)
        @test middle[1:2] ≈ [0, 0] atol = 1e-5
        @test 0 < middle[3] < 1
    end

    @testset "the nearer triangle hides the farther" begin
        # Turned an eighth, the first triangle's left half comes toward the
        # camera and its right half goes away, and the second's the other way.
        state.angle = π / 4
        step!(app)
        image = screenshot(window)
        straight = scene_transform(800, 600, 0, 5)      # for places in the picture
        @test reddish(image[pixel(straight, -0.2, 0, 0)...])
        @test bluish(image[pixel(straight, 0.2, 0, 0)...])
    end

    @testset "the triangles turn with time" begin
        # A headless window's clock only moves when time is fed.
        state.angle = 0
        step!(app)
        @test state.angle == 0
        feed_time!(window, 500_000_000)
        step!(app)
        @test state.angle ≈ 0.5
        first_picture = screenshot(window)
        feed_time!(window, 500_000_000)
        step!(app)
        @test state.angle ≈ 1.0 && screenshot(window) != first_picture
        state.speed = 2
        feed_time!(window, 250_000_000)
        step!(app)
        @test state.angle ≈ 1.5
    end

    @testset "the controls" begin
        step!(app)
        # The checkbox pauses, and paused triangles stay where they are.
        use_checkbox!(window, PAUSED, true); step!(app)
        @test state.paused
        angle = state.angle
        feed_time!(window, 1_000_000_000)                # a second passes
        step!(app)
        @test state.angle == angle
        use_checkbox!(window, PAUSED, false); step!(app)
        @test !state.paused

        # The slider sets the speed, and the text field the title.
        use_slider!(window, SPEED, 2); step!(app)
        @test state.speed == 2
        use_text_field!(window, TITLE, "Hello"); step!(app)
        @test state.title == "Hello"

        # The color picker colors the first triangle.
        state.angle = 0                                 # facing the camera
        use_color_picker!(window, COLOR, RGB(0.3, 0.8, 0.2)); step!(app)
        @test state.color == RGBA{Colors.N0f8}(0.3, 0.8, 0.2, 1)
        first = screenshot(window)[pixel(scene_transform(800, 600, 0, state.distance), 0.3, 0, 0)...]
        @test green(first) > max(red(first), blue(first))
        # Escape while the picker is open closes it, and does not quit.
        feed_click!(window, COLOR); step!(app)
        feed_key!(window, Buttons.key_escape); step!(app)
        @test !should_close(window)

        # The button puts things back.
        state.distance = 20
        use_button!(window, RESET); step!(app)
        @test (state.angle, state.distance, state.speed) == (0, 5, 1)
    end

    @testset "input that is not for a control" begin
        step!(app)
        # Scrolling zooms, over the controls too: none of them uses the wheel.
        feed_mouse_position!(window, 600, 400)
        feed_scroll!(window, 0, 1)
        step!(app)
        @test state.distance ≈ 4.5
        feed_mouse_position!(window, corner...)
        feed_scroll!(window, 0, 1)
        step!(app)
        @test state.distance ≈ 4.05
        # Dragging the scene turns the triangles, a hundredth of a radian a pixel;
        # dragging on the panel does not.
        angle = state.angle
        feed_mouse_position!(window, 600, 400)
        feed_button!(window, Buttons.mouse_left, true)
        feed_mouse_position!(window, 650, 380)
        step!(app)
        @test state.angle ≈ angle + 0.5
        feed_button!(window, Buttons.mouse_left, false)
        feed_mouse_position!(window, corner...)
        feed_button!(window, Buttons.mouse_left, true)
        feed_mouse_position!(window, 650, 380)
        step!(app)
        feed_button!(window, Buttons.mouse_left, false)
        step!(app)
        @test state.angle ≈ angle + 0.5
        # E looks around with the mouse, and Escape stops looking.
        feed_key!(window, Buttons.key_e); step!(app)
        @test window.mouse_locked
        feed_locked_motion!(window, 100, -50); step!(app)
        feed_button!(window, Buttons.mouse_left, true); feed_button!(window, Buttons.mouse_left, false)
        step!(app)
        @test state.clicks == 1
        @test state.yaw ≈ 0.3 && state.pitch ≈ -0.15
        middle = clip(scene_transform(800, 600, state.angle, state.distance, state.yaw, state.pitch), 0, 0, 0)
        @test middle[1] < 0 && middle[2] > 0     # looking right and up, the triangles are left and lower
        feed_key!(window, Buttons.key_tab); step!(app)        # the controls take no keys meanwhile
        @test !wants_keyboard(window)
        feed_key!(window, Buttons.key_escape); step!(app)
        @test !window.mouse_locked && !should_close(window)
        feed_locked_motion!(window, 100, 0); step!(app)    # no longer locked
        @test state.yaw ≈ 0.3
        # Space pauses, unless it is being typed into the title.
        feed_key!(window, Buttons.key_space); step!(app)
        @test state.paused
        feed_key!(window, Buttons.key_space); step!(app)
        @test !state.paused
        feed_click!(window, TITLE); step!(app)
        feed_key!(window, Buttons.key_space); step!(app)
        @test !state.paused
        feed_key!(window, Buttons.key_e); step!(app)         # nor does E look around
        @test !window.mouse_locked
        feed_key!(window, Buttons.key_escape); step!(app)    # leaves the field, does not quit
        @test !should_close(window)
        feed_key!(window, Buttons.key_escape); step!(app)
        @test should_close(window)
    end

    close(window)

    @testset "the program" begin
        # The whole thing, as `main` runs it, for a few frames.
        @test (@with FrontPane.FRAME_LIMIT => 3 TriangleDemo.main()) == 0
    end

    @testset "nothing was logged as a warning or an error" begin
        @test isempty(logs.logs)
    end
end
