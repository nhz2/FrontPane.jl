# The 3D part of the demo: two triangles, where their corners go, and how they
# are drawn.
#
# The GPU draws triangles. For each corner, the vertex shader (at the end of
# this file) computes `transform * position` and the GPU divides the result by
# its w: x and y then run from -1 to 1 across the window (y down, in Vulkan)
# and z, from 0 (near) to 1 (far), is the depth that decides which triangle is
# in front. The fragment shader colors the pixels in between.
#
# The two triangles cross, so each hides part of the other, pixel by pixel as
# the depth decides. The first has the color the controls choose.

# --- The triangles.

struct Triangle                             # as `Triangle` in VERTEX_SHADER
    corners::NTuple{3,SVector{4,Float32}}   # each x, y, z, and w = 1
    color::SVector{4,Float32}               # linear RGBA
end

"""
    linear(color) -> SVector{4,Float32}

`color`, whose channels are sRGB as color pickers and `Colors.jl` have them,
in linear light, as shaders work.
"""
function linear(color::Colorant)
    c = convert(RGB{Float32}, color)
    # The sRGB transfer function, undone. Colors.jl has it only internally.
    channel(x) = x <= 0.04045f0 ? x / 12.92f0 : ((x + 0.055f0) / 1.055f0)^2.4f0
    return SA_F32[channel(c.r), channel(c.g), channel(c.b), 1]
end

"""
    triangles(color) -> Vector{Triangle}

The two triangles, their corners 1 from the middle. The first points up, in
the plane z = 0, in `color`; the second points down, in the plane x = 0, in
blue. They cross along the vertical axis.
"""
triangles(color::Colorant) = [
    Triangle((SA_F32[0, 1, 0, 1], SA_F32[-sqrt(3) / 2, -0.5, 0, 1], SA_F32[sqrt(3) / 2, -0.5, 0, 1]),
             linear(color)),
    Triangle((SA_F32[0, -1, 0, 1], SA_F32[0, 0.5, -sqrt(3) / 2, 1], SA_F32[0, 0.5, sqrt(3) / 2, 1]),
             linear(RGB(0.22, 0.55, 0.85))),
]

# --- Where the corners go.

const Mat4 = SMatrix{4,4,Float32,16}    # a GLSL mat4: same layout, column-major

"Turn by the 3×3 `rotation`, then move by `shift`."
affine(rotation, shift = SA[0, 0, 0]) = Mat4(vcat(hcat(rotation, shift), SA[0 0 0 1]))

"""
    perspective(fov, aspect, near, far) -> Mat4

Project for a camera at the origin looking down -z, seeing `fov` radians from
bottom to top, onto a picture `aspect` times as wide as high.
"""
function perspective(fov, aspect, near, far)
    f = 1 / tan(fov / 2)
    # Depth is (a z + b) / -z; a and b make it 0 at z = -near and 1 at z = -far.
    a, b = far / (near - far), near * far / (near - far)
    return @SMatrix Float32[f/aspect  0  0  0
                            0        -f  0  0      # -f: Vulkan's y points down
                            0         0  a  b
                            0         0 -1  0]     # w = -z, the distance ahead
end

"""
The transform of the triangles' corners, for a window of `width` × `height`
pixels, seen by a camera turned `yaw` radians to the right and `pitch` down.
"""
function scene_transform(width, height, angle, distance, yaw = 0.0, pitch = 0.0)
    # Spin round the vertical axis, and put them `distance` ahead.
    placement = affine(RotY(angle), SA[0, 0, -distance])
    # Turning the camera turns the world the other way round it.
    view = affine(RotX(pitch) * RotY(yaw))
    return perspective(deg2rad(50), width / height, 0.1, 100) * view * placement
end

# --- Drawing them.

struct Constants                    # as `Constants` in VERTEX_SHADER; sent with each draw
    transform::Mat4
    triangles::UInt64               # where the triangles are in GPU memory
end

# The two programs that run on the GPU, compiled to SPIR-V with the package.
# The vertex shader runs once per corner, `gl_VertexIndex` counting them: three
# for each triangle, which it reads from GPU memory at the address in
# `constants`.
const VERTEX_SHADER = compile_glsl("""
    #version 450
    #extension GL_EXT_buffer_reference : require

    struct Triangle { vec4 corners[3]; vec4 color; };
    layout(buffer_reference, std430) readonly buffer Triangles { Triangle triangle[]; };
    layout(push_constant) uniform Constants { mat4 transform; Triangles triangles; } constants;

    layout(location = 0) out vec3 out_color;

    void main() {
        Triangle t = constants.triangles.triangle[gl_VertexIndex / 3];
        gl_Position = constants.transform * t.corners[gl_VertexIndex % 3];
        out_color = t.color.rgb;
    }
    """, :vert)

# The fragment shader runs once per pixel that a triangle covers.
const FRAGMENT_SHADER = compile_glsl("""
    #version 450
    layout(location = 0) in vec3 in_color;
    layout(location = 0) out vec4 out_color;

    void main() {
        out_color = vec4(in_color, 1.0);        // linear light; the window is sRGB
    }
    """, :frag)

# What the triangles need on the GPU. It belongs to the window and is freed with it.
struct Scene
    pipeline::GPUPipeline           # the two shaders
    triangles::GPUBuffer            # the two triangles, in the GPU's own memory
    staging::CPUBuffer              # where they are written, to be copied to `triangles`
end

function Scene(window::Window)
    bytes = 2 * sizeof(Triangle)
    return Scene(GPUPipeline(window, VERTEX_SHADER, FRAGMENT_SHADER), GPUBuffer(window, bytes),
                 CPUBuffer(window, bytes))
end

# Copy the two triangles, the first in `color`, to the GPU, as a command of the
# frame: every frame, so that a color just picked shows. Copies are recorded
# outside render passes, so this goes before the window's.
function write_scene!(commands::Commands, scene::Scene; color::Colorant)
    write_buffer!(scene.staging, triangles(color))          # the GPU is not using it now
    copy_buffer!(commands, scene.triangles, scene.staging)
    return
end

# Draw the two triangles in the window's render pass, on the command buffer of
# the frame.
function draw_scene(scene::Scene, window::Window, command_buffer, angle, distance,
                    yaw = 0.0, pitch = 0.0)
    constants = Constants(scene_transform(window.size..., angle, distance, yaw, pitch), scene.triangles.address)
    draw_pipeline!(command_buffer, scene.pipeline, constants; vertices = 6)    # two triangles
    return
end
