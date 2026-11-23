#version 450
// OpenWindows 2D overlay fragment shader.

layout(push_constant) uniform Push {
    vec2 inv_half_size;
    vec2 inv_tex_size;
    int mode;
} pc;

// The window's atlas: one channel that scales the opacity of the vertex color.
layout(set = 0, binding = 0) uniform sampler2D atlas;
// The color images drawn in this frame. The format is sRGB, so sampling gives
// linear light, with straight alpha.
layout(set = 0, binding = 1) uniform sampler2D images;

layout(location = 0) in vec2 in_uv;
layout(location = 1) in vec4 in_color;

layout(location = 0) out vec4 out_color;

void main() {
    if (pc.mode == 0) {
        out_color = in_color * texture(atlas, in_uv).r;
    } else {
        vec4 texel = texture(images, in_uv);
        out_color = vec4(texel.rgb * texel.a, texel.a) * in_color.a;
    }
}
