# The 3D scene behind the pages: a cube drawn with Vulkan, turning.
#
# For each corner, the vertex shader (at the end of this file) computes
# `transform * position`, and the GPU divides the result by its w: x and y then
# run from -1 to 1 across the window (y down, in Vulkan) and z, from 0 (near)
# to 1 (far), is the depth that decides which face is in front. The faces are
# lit by a light from above, left and in front, so that they can be told apart.
# TriangleDemo explains the same steps at more length.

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

"Project for a camera at the origin looking down -z, seeing `fov` radians from bottom to top."
function perspective(fov, aspect, near, far)
    f = 1 / tan(fov / 2)
    a, b = far / (near - far), near * far / (near - far)    # depth 0 at near, 1 at far
    return @SMatrix Float32[f/aspect  0  0  0
                            0        -f  0  0      # -f: Vulkan's y points down
                            0         0  a  b
                            0         0 -1  0]
end

"How the cube is turned: spun by `angle`, its top tipped toward the camera."
cube_rotation(angle) = RotX(0.5) * RotY(angle)

"The transform of the cube's corners, 5 ahead of the camera, in a window of `width` × `height` pixels."
cube_transform(width, height, angle) =
    perspective(deg2rad(50), width / height, 0.1, 100) * affine(cube_rotation(angle), SA[0, 0, -5])

# Where the light comes from, in the world: above, left, and in front. The
# shader works on the cube as it is, unturned, so the light turns the other way.
const LIGHT = SA[-0.5, 1.0, 0.3] / sqrt(0.5^2 + 1.0^2 + 0.3^2)
cube_light(angle) = push(transpose(cube_rotation(angle)) * LIGHT, 0)

# --- Drawing it.

struct Constants                    # as `Constants` in VERTEX_SHADER; sent with each draw
    transform::Mat4
    corners::UInt64                 # where the corners are in GPU memory
    padding::UInt64                 # a vec4 starts at a multiple of 16 bytes
    light::SVector{4,Float32}       # toward the light, from the cube; w = 0
end

const VERTEX_SHADER = compile_glsl("""
    #version 450
    #extension GL_EXT_buffer_reference : require

    struct Vertex { vec4 position; vec4 normal; };
    layout(buffer_reference, std430) readonly buffer Vertices { Vertex vertex[]; };
    layout(push_constant) uniform Constants {
        mat4 transform; Vertices vertices; vec4 light;
    } constants;

    layout(location = 0) out vec3 out_color;

    const vec3 COLOR = vec3(0.69, 0.064, 0.043);    // linear light; sRGB (0.85, 0.29, 0.23)

    void main() {
        Vertex v = constants.vertices.vertex[gl_VertexIndex];
        gl_Position = constants.transform * v.position;
        // Some light from everywhere, and more on faces turned to the light.
        out_color = COLOR * (0.2 + 0.8 * max(dot(v.normal.xyz, constants.light.xyz), 0.0));
    }
    """, :vert)

const FRAGMENT_SHADER = compile_glsl("""
    #version 450
    layout(location = 0) in vec3 in_color;
    layout(location = 0) out vec4 out_color;

    void main() {
        out_color = vec4(in_color, 1.0);
    }
    """, :frag)

# What the cube needs on the GPU. It belongs to the window and is freed with it.
struct Scene
    pipeline::GPUPipeline
    corners::GPUBuffer
end

Scene(window::Window) =
    Scene(GPUPipeline(window, VERTEX_SHADER, FRAGMENT_SHADER), GPUBuffer(window, CORNERS))

# Draw the cube turned by `angle`, in the render pass in progress on the
# command buffer of the frame, which draws to `width` × `height` pixels: the
# window's own, or one to a texture.
function draw_scene(scene::Scene, width, height, command_buffer, angle)
    constants = Constants(cube_transform(width, height, angle), scene.corners.address, 0, cube_light(angle))
    draw_pipeline!(command_buffer, scene.pipeline, constants; vertices = length(CORNERS))
    return
end
