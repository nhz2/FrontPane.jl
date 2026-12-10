#version 450
#extension GL_EXT_nonuniform_qualifier : require
// FrontPane 2D overlay fragment shader.

layout(push_constant) uniform Push {
    vec2 inv_half_size;
    int mode;
    int picture;
    int sampler_index;
} pc;

// The window's textures: the interface's own two (the atlas, and the color
// images drawn in this frame), then the application's (see `GPUTexture`),
// and its samplers. The whole draw uses one of each, so the indices are
// uniform.
layout(set = 0, binding = 0) uniform texture2D images[];
layout(set = 0, binding = 1) uniform sampler samplers[];

layout(location = 0) in vec2 in_uv;
layout(location = 1) in vec4 in_color;

layout(location = 0) out vec4 out_color;

void main() {
    // A color in linear light, as the vertex shader makes the vertex color.
    // The output must have its alpha multiplied in: mode 1 has it apart.
    vec4 texel = texture(sampler2D(images[pc.picture], samplers[pc.sampler_index]), in_uv);
    if (pc.mode == 1) texel.rgb *= texel.a;
    out_color = texel * in_color;
}
