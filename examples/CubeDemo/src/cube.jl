# The 3D part of the demo: the cube, where its corners go, and how it is drawn.
#
# The GPU draws triangles. For each corner, the vertex shader (at the end of
# this file) computes `transform * position` and the GPU divides the result by
# its w: x and y then run from -1 to 1 across the window (y down, in Vulkan)
# and z, from 0 (near) to 1 (far), is the depth that decides which triangle is
# in front. The fragment shader colors the pixels in between.
#
# The cube has one color, which the controls choose. Its faces are lit by a
# light from above, left and in front, so that they can be told apart.

# --- The cube: 6 faces, 2 triangles each, 3 corners each.

struct Corner                       # as `Vertex` in VERTEX_SHADER
    position::SVector{4,Float32}    # x, y, z, and w = 1
    normal::SVector{4,Float32}      # the way its face looks, and w = 0
end

# Each face is the square `normal ± u ± v`; the cube spans -1 to 1.
const FACES = (
    # normal            u                v
    (SA_F32[1, 0, 0],  SA_F32[0, 1, 0], SA_F32[0, 0, 1]),
    (SA_F32[-1, 0, 0], SA_F32[0, 0, 1], SA_F32[0, 1, 0]),
    (SA_F32[0, 1, 0],  SA_F32[0, 0, 1], SA_F32[1, 0, 0]),
    (SA_F32[0, -1, 0], SA_F32[1, 0, 0], SA_F32[0, 0, 1]),
    (SA_F32[0, 0, 1],  SA_F32[1, 0, 0], SA_F32[0, 1, 0]),
    (SA_F32[0, 0, -1], SA_F32[0, 1, 0], SA_F32[1, 0, 0]),
)

const CORNERS = [Corner(push(normal + s * u + t * v, 1), push(normal, 0))
                 for (normal, u, v) in FACES
                 for (s, t) in ((-1, -1), (1, -1), (1, 1), (-1, -1), (1, 1), (-1, 1))]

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
The transform of the cube's corners, for a window of `width` × `height` pixels,
seen by a camera turned `yaw` radians to the right and `pitch` down.
"""
function cube_transform(width, height, angle, distance, yaw = 0.0, pitch = 0.0)
    # Spin the cube, tip its top toward the camera, and put it `distance` ahead.
    placement = affine(cube_rotation(angle), SA[0, 0, -distance])
    # Turning the camera turns the world the other way round it.
    view = affine(RotX(pitch) * RotY(yaw))
    return perspective(deg2rad(50), width / height, 0.1, 100) * view * placement
end

"How the cube is turned in the world: spun by `angle`, its top tipped toward the camera."
cube_rotation(angle) = RotX(0.5) * RotY(angle)

# Where the light comes from, in the world: above, left, and in front.
const LIGHT = SA[-0.5, 1.0, 0.3] / sqrt(0.5^2 + 1.0^2 + 0.3^2)

"""
The light as seen from the cube, which is turned by `angle`: the cube's
normals stay as they are, and the light turns the other way instead.
"""
cube_light(angle) = transpose(cube_rotation(angle)) * LIGHT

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

# --- Drawing it.

struct Constants                    # as `Constants` in VERTEX_SHADER; sent with each draw
    transform::Mat4
    corners::UInt64                 # where the corners are in GPU memory
    padding::UInt64                 # a vec4 starts at a multiple of 16 bytes
    color::SVector{4,Float32}       # linear RGBA
    light::SVector{4,Float32}       # toward the light, from the cube; w = 0
end

# The two programs that run on the GPU, compiled to SPIR-V with the package.
# The vertex shader runs once per corner, `gl_VertexIndex` counting them, and
# reads it from GPU memory at the address in `constants`.
const VERTEX_SHADER = glsl"""
    #version 450
    #extension GL_EXT_buffer_reference : require

    struct Vertex { vec4 position; vec4 normal; };
    layout(buffer_reference, std430) readonly buffer Vertices { Vertex vertex[]; };
    layout(push_constant) uniform Constants {
        mat4 transform; Vertices vertices; vec4 color; vec4 light;
    } constants;

    layout(location = 0) out vec3 out_color;    // blended across the triangle

    void main() {
        Vertex v = constants.vertices.vertex[gl_VertexIndex];
        gl_Position = constants.transform * v.position;
        // Some light from everywhere, and more on faces turned to the light.
        float light = 0.2 + 0.8 * max(dot(v.normal.xyz, constants.light.xyz), 0.0);
        out_color = constants.color.rgb * light;
    }
    """vert

# The fragment shader runs once per pixel that a triangle covers.
const FRAGMENT_SHADER = glsl"""
    #version 450
    layout(location = 0) in vec3 in_color;
    layout(location = 0) out vec4 out_color;

    void main() {
        out_color = vec4(in_color, 1.0);        // linear light; the window is sRGB
    }
    """frag

# What the cube needs on the GPU. It belongs to the window and is freed with it.
struct Scene
    pipeline::GPUPipeline           # the two shaders
    corners::GPUBuffer              # CORNERS, in GPU memory
end

Scene(window::Window) =
    Scene(GPUPipeline(window, VERTEX_SHADER, FRAGMENT_SHADER), GPUBuffer(window, CORNERS))

# Draw the cube in `color`, in the window's render pass, on the command buffer
# of the frame.
function draw_scene(scene::Scene, window::Window, command_buffer, angle, distance,
                    yaw = 0.0, pitch = 0.0; color::Colorant = RGB(0.85, 0.29, 0.23))
    constants = Constants(cube_transform(window.size..., angle, distance, yaw, pitch),
                          scene.corners.address, 0, linear(color), push(cube_light(angle), 0))
    draw_pipeline!(command_buffer, scene.pipeline, constants; vertices = length(CORNERS))
    return
end
