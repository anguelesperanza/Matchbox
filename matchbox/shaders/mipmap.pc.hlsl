// HAND-WRITTEN, PC only, like skybox.pc.hlsl: a render target's mipmaps are remade on the GPU at render_target_end
// (gpu_target_windows.odin), and there is nothing a game would change in it, so it has no .mbs.
//
// Each level is drawn from the one above it, bound alone as t0 through a view of that one level. One linear sample in
// the middle of each 2x2 block averages the four, and the sRGB view decodes them before the average and the sRGB
// target encodes it after: the average is in linear light, as the CPU's levels are (texture_mipmap.odin).

#if __SHADER_TARGET_MAJOR >= 6
#define MBS_TEXTURE_SPACE , space1
#define MBS_SAMPLER_SPACE , space2
#else
#define MBS_TEXTURE_SPACE
#define MBS_SAMPLER_SPACE
#endif

struct Varying {
    float4 position : SV_POSITION;
    float2 uv : TEXCOORD0;
};

Varying vertex_main(uint id : SV_VertexID) {
    // One triangle over the whole level, as the skybox's
    float2 corner = float2((id << 1) & 2, id & 2);
    Varying output = (Varying)0;
    output.position = float4(corner.x * 2.0 - 1.0, 1.0 - corner.y * 2.0, 0.0, 1.0);
    output.uv = corner;
    return output;
}

Texture2D<float4> larger_level : register(t0 MBS_TEXTURE_SPACE);
SamplerState level_sampler : register(s0 MBS_SAMPLER_SPACE); // linear, clamped

float4 fragment_main(Varying v) : SV_TARGET {
    return larger_level.SampleLevel(level_sampler, v.uv, 0.0);
}
