#version 450
// FrontPane 2D overlay vertex shader.
// Positions are framebuffer pixels (origin top-left, y down), texture
// coordinates are texels, colors are sRGB-encoded with straight alpha.

layout(push_constant) uniform Push {
    vec2 inv_half_size; // 2 / framebuffer size
    vec2 inv_tex_size;  // 1 / size of the texture this batch samples
    int mode;           // 0: coverage, 1: color with straight alpha, 2: with alpha multiplied in
    int picture;        // which of the window's textures
    int sampler_index;  // ... and samplers
} pc;

layout(location = 0) in vec2 in_pos;
layout(location = 1) in vec2 in_uv;
layout(location = 2) in vec4 in_color;

layout(location = 0) out vec2 out_uv;
layout(location = 1) out vec4 out_color;

vec3 srgb_to_linear(vec3 c) {
    return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));
}

void main() {
    gl_Position = vec4(in_pos * pc.inv_half_size - 1.0, 0.0, 1.0);
    out_uv = in_uv * pc.inv_tex_size;
    vec4 c = clamp(in_color, 0.0, 1.0);
    // Linear light, premultiplied alpha.
    out_color = vec4(srgb_to_linear(c.rgb) * c.a, c.a);
}
