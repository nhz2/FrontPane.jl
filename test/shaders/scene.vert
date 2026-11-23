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
