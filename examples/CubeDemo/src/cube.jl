# The 3D part of the demo: the cube, where its corners go, and how it is drawn.
#
# The GPU draws triangles. For each corner, the vertex shader (at the end of
# this file) computes `transform * position` and the GPU divides the result by
# its w: x and y then run from -1 to 1 across the window (y down, in Vulkan)
# and z, from 0 (near) to 1 (far), is the depth that decides which triangle is
# in front. The fragment shader colors the pixels in between.

# --- The cube: 6 faces, 2 triangles each, 3 corners each.

struct Corner                       # as `Vertex` in VERTEX_SHADER
    position::SVector{4,Float32}    # x, y, z, and w = 1
    color::SVector{4,Float32}       # linear RGBA
end

# Each face is the square `normal ± u ± v`; the cube spans -1 to 1.
const FACES = (
    # normal            u                v                color
    (SA_F32[1, 0, 0],  SA_F32[0, 1, 0], SA_F32[0, 0, 1], SA_F32[0.9, 0.1, 0.1, 1]),
    (SA_F32[-1, 0, 0], SA_F32[0, 0, 1], SA_F32[0, 1, 0], SA_F32[0.1, 0.7, 0.7, 1]),
    (SA_F32[0, 1, 0],  SA_F32[0, 0, 1], SA_F32[1, 0, 0], SA_F32[0.1, 0.8, 0.1, 1]),
    (SA_F32[0, -1, 0], SA_F32[1, 0, 0], SA_F32[0, 0, 1], SA_F32[0.7, 0.1, 0.7, 1]),
    (SA_F32[0, 0, 1],  SA_F32[1, 0, 0], SA_F32[0, 1, 0], SA_F32[0.1, 0.2, 0.9, 1]),
    (SA_F32[0, 0, -1], SA_F32[0, 1, 0], SA_F32[1, 0, 0], SA_F32[0.8, 0.7, 0.1, 1]),
)

const CORNERS = [Corner(push(normal + s * u + t * v, 1), color)
                 for (normal, u, v, color) in FACES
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
    placement = affine(RotX(0.5) * RotY(angle), SA[0, 0, -distance])
    # Turning the camera turns the world the other way round it.
    view = affine(RotX(pitch) * RotY(yaw))
    return perspective(deg2rad(50), width / height, 0.1, 100) * view * placement
end

# --- Drawing it.

struct Constants                    # as `Constants` in VERTEX_SHADER; sent with each draw
    transform::Mat4
    corners::UInt64                 # where the corners are in GPU memory
end

# The two programs that run on the GPU, compiled to SPIR-V with the package.
# The vertex shader runs once per corner, `gl_VertexIndex` counting them, and
# reads it from GPU memory at the address in `constants`.
const VERTEX_SHADER = glsl"""
    #version 450
    #extension GL_EXT_buffer_reference : require

    struct Vertex { vec4 position; vec4 color; };
    layout(buffer_reference, std430) readonly buffer Vertices { Vertex vertex[]; };
    layout(push_constant) uniform Constants { mat4 transform; Vertices vertices; } constants;

    layout(location = 0) out vec3 out_color;    // blended across the triangle

    void main() {
        Vertex v = constants.vertices.vertex[gl_VertexIndex];
        gl_Position = constants.transform * v.position;
        out_color = v.color.rgb;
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

# Draw the cube, in the window's render pass, on the command buffer of the frame.
function draw_scene(scene::Scene, window::Window, command_buffer, angle, distance,
                    yaw = 0.0, pitch = 0.0)
    constants = Constants(cube_transform(window.size..., angle, distance, yaw, pitch),
                          scene.corners.address)
    draw_pipeline!(command_buffer, scene.pipeline, constants; vertices = length(CORNERS))
    return
end
