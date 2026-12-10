#version 450
#extension GL_EXT_nonuniform_qualifier : require
#extension GL_EXT_samplerless_texture_functions : require
// FrontPane 2D overlay vertex shader.
// Positions are framebuffer pixels (origin top-left, y down), texture
// coordinates are texels, colors are 8-bit sRGB with straight alpha.

layout(push_constant) uniform Push {
    vec2 inv_half_size; // 2 / framebuffer size
    int mode;           // 0: the texel has alpha multiplied in, 1: straight alpha
    int picture;        // which of the window's textures
    int sampler_index;  // ... and samplers
} pc;

layout(set = 0, binding = 0) uniform texture2D images[];

layout(location = 0) in vec2 in_pos;
layout(location = 1) in vec2 in_uv;
layout(location = 2) in vec4 in_color;

layout(location = 0) out vec2 out_uv;
layout(location = 1) out vec4 out_color;

void main() {
    gl_Position = vec4(in_pos * pc.inv_half_size - 1.0, 0.0, 1.0);
    out_uv = in_uv / vec2(textureSize(images[pc.picture], 0));
    // To linear light, with alpha multiplied in, as the texels are: mixed
    // across the triangle, and multiplied by the texel, as such.
    vec3 linear = mix(in_color.rgb / 12.92, pow((in_color.rgb + 0.055) / 1.055, vec3(2.4)),
                      greaterThan(in_color.rgb, vec3(0.04045)));
    out_color = vec4(linear * in_color.a, in_color.a);
}
