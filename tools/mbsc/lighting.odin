package mbsc

import "core:fmt"
import "core:strings"

/*
	The light built-ins, `light_diffuse(quat, view)` and `light_specular(quat, view)`, on PC and the Vita (G2 L3,
	docs/3ds_fragment_lighting_plan.md). The 3DS writes no code for them: its fragment lighting unit does the work and
	the `.tev` plan says how it is set (tev.odin). Here they are written as functions that follow what that unit
	computes, so a scene lights the same on all three targets, within the 8-bit and table rounding the 3DS adds:

	- the normal is +Z turned by the interpolated quaternion, normalized first, as the unit renormalizes it
	- primary = the scene's ambient + each light's diffuse colour * max(L.N, 0) * its fade
	- secondary = (each light's specular colour * (N.H)^shininess * its fade, only where L.N > 0) * the part's specular strength.
	  The `L.N > 0` gate is the unit's "clamp highlights", without which a light behind a surface still leaves a
	  highlight on it. The power is the D0 table the 3DS builds with LightLut_Phong
	- each result clamped to [0, 1]; the diffuse's alpha is 1 and the specular's 0. The `.tev` plan combines whole
	  colours, so `diffuse * texture + specular` adds the alphas too: a highlight of alpha 1 would make every lit pixel
	  opaque and break cut-outs and blending. At 0 a highlight adds colour and leaves the texture's alpha alone (the
	  3DS gets the same from an all-zero Fresnel table in the secondary alpha, measured on hardware in G2 L4-0)

	- a point or spot light's L is the way to its eye-space position (a sun's is its direction), and its fade is
	  1 / (1 + 0.09 d + 0.032 d^2) with d the distance in world units, times for a spot smoothstep(cos outer, cos inner,
	  cos of the angle from its axis). The curve is main's; on PC a light with a range fades by mbs_light_distance_fade's instead; the 3DS's DA and SP tables give
	  it to the level (G2 L8-0, measured on the real unit)

	The values arrive in the engine's lights block, filled once a frame with directions already in eye space (the
	unit's convention: the quaternion and `view` are eye space, see docs/shader_pica.md, "Fragment lighting (L0)"),
	and the material in the `render` block, once a draw. Names are fixed (`lights_*`, `<render block>_shininess`)
	because the Vita runtime finds uniforms by name.

	A light slot with nothing in it is zero colour, and a zero direction is kept zero rather than normalized into a
	NaN, so an unused slot adds exactly nothing. PC has 64 slots (decided 2026-11-25: a PC-only game is not held to the handhelds' 8), and
	64 turns for a scene with one sun would be every lit pixel paying for the most a game could set, so PC's block
	ends with `lights_count` and its loops stop there. The Vita's per-pixel shader is written differently for speed, see
	CG_LIGHT_FUNCTIONS: its first lit build, which ran all 8 slots twice, drew at 26 fps with one sun on the real Vita. The engine keeps the slots past the count zero as well, so a
	count that were ever too high would still add nothing.
*/

// get_max_lights is how many light slots a target has, which sizes the lights block. The 3DS's unit has 8 and the
// Vita matches it; PC has 64 (the engine's MAX_PC_LIGHTS). The engine's array size for each target must say the same
// (matchbox/light.odin), since the engine fills the block this sizes.
// get_max_joints is how many joints one skinned draw carries on a target (G6): the palette's size, and what a shader's
// JOINT_SLOT_COUNT is. The engine's limit for the target (mbi.skin_settings in matchbox/backend_*.odin) must say the
// same, since the engine fills the block this sizes. 22 on the 3DS is what its 96 float registers leave (three a joint)
// after the lit shader's own; revisit with the PC's 256 and the Vita's 64 (docs/g6_skinned_animation_plan.md)
get_max_joints :: proc(target: Target) -> int {
	switch target {
	case .PC:
		return 256
	case .VITA:
		return 64
	case .PICA200:
		return 22
	}
	return 22
}

get_max_lights :: proc(target: Target) -> int {
	switch target {
	case .PC:
		return 64
	case .VITA:
		return 8
	case .PICA200:
		return 8
	}
	return 8
}

// LIGHT_UNIFORM_NAMES are the lights block's fields, in the order the engine fills them: the ambient colour, then
// for every slot the direction (towards the light for a sun, back along the axis for a spot), its diffuse and specular
// colours, its position (w = kind: 0 directional, 1 point, 2 spot) and its cone (cos outer, cos inner, k = 1 / their difference, -outer * k), each a [4]f32. PC's
// block adds `lights_count` (an int) after them, then the rows of LIGHT_SCENE_NAMES (hlsl.odin).
@(rodata)
LIGHT_UNIFORM_NAMES := [?]string{"lights_ambient", "lights_direction", "lights_diffuse", "lights_specular", "lights_position", "lights_cone"}

/*
	LIGHT_SCENE_NAMES are the rows PC's block carries after `lights_count`, for what belongs to the scene rather than
	to a light (Lighting_Settings in light.odin). The Vita has the first four as uniforms, the 3DS ground and up, filled its own way (set_vertex_lit_hemisphere):
	  - lights_ground: rgb the ground's ambient colour, for a hemisphere
	  - lights_up: xyz the world's up in eye space, w 1 when the ambient is a hemisphere (the sky is `lights_ambient`)
	  - lights_fog_color: rgb, w 1 when fog is on
	  - lights_fog_range: x the distance fog starts, y 1 / (end - start), z the exposure, w the tonemap (0 none, 1 Reinhard, 2 ACES, 3 AgX)
	  - lights_shadow_params: y one texel of the shadow atlas in uv, z the depth bias, w how far to push a point out along its normal before looking it up (PC only, as is all of the shadow)
	A tonemap other than none also stops the light sums being clamped to 1, since it is the curve that brings them back
*/
@(rodata)
LIGHT_SCENE_NAMES := [?]string{"lights_ground", "lights_up", "lights_fog_color", "lights_fog_range", "lights_shadow_params"}

/*
	LIGHT_PC_ROW_NAMES and LIGHT_PC_ARRAYS are what only PC's block carries, after the scene rows: the handhelds' blocks
	stop at the scene rows, so these can grow without touching them (matchbox/light.odin's Pc_Row).
	  - lights_eye_to_world_x .. _z: the rows of the matrix taking an eye-space point back to the world, so a world-space
	    box can be tested from the eye-space point the light functions have
	  - lights_volume_params: x how many ambient volumes there are
	  - lights_eye_to_clip_x, _y, _w: the camera's projection's rows, taking an eye-space point to clip space, which finds
	    the pixel a point is drawn at in the ambient occlusion map
	  - lights_occlusion_params: x 1 when this camera drew an ambient occlusion map, y and z its size in pixels
	  - lights_dither_params: x 1 when the finish nudges each pixel by under a step of the screen, against banding
	  - lights_volumetric_params: x the steps along a pixel's ray (0 for no volumetric fog), y the density, z the anisotropy,
	    w the furthest distance; lights_volumetric_intensity x how bright the scattered light is
	  - lights_volume_min / _max: an ambient volume's box, world space; lights_volume_color its colour, linear, added to
	    the ambient of a lit point inside it (Ambient_Volume in light.odin)
	  - lights_shadow_light: per light slot, x its first tile in the shadow atlas (-1 for no shadow), y how many it has:
	    1 for a sun or a spot, 6 for a point light, one per face of a cube in the order +X, -X, +Y, -Y, +Z, -Z
	  - lights_tile_x .. _w: per tile, the four rows of the matrix taking an eye-space point to the tile's clip space;
	    lights_tile_rect its place in the atlas, uv: the corner in xy and the size in zw; lights_tile_depth its near and far
	    planes in xy, the rate its penumbra grows at in z (0 for a hard shadow), w 1 for perspective, 0 for a sun's box
*/
@(rodata)
LIGHT_PC_ROW_NAMES := [?]string{"lights_eye_to_world_x", "lights_eye_to_world_y", "lights_eye_to_world_z", "lights_volume_params", "lights_eye_to_clip_x", "lights_eye_to_clip_y", "lights_eye_to_clip_w", "lights_occlusion_params", "lights_dither_params", "lights_volumetric_params", "lights_volumetric_intensity"}

// How many ambient volumes PC's block has room for: the engine's MAX_AMBIENT_VOLUMES must say the same
MAX_AMBIENT_VOLUMES :: 16

// How many tiles PC's shadow atlas is cut into at most: the engine's MAX_SHADOW_TILES must say the same
MAX_SHADOW_TILES :: 64

Light_Array :: struct {
	name:  string,
	count: int,
}

@(rodata)
LIGHT_PC_ARRAYS := [?]Light_Array {
	{"lights_volume_min", MAX_AMBIENT_VOLUMES},
	{"lights_volume_max", MAX_AMBIENT_VOLUMES},
	{"lights_volume_color", MAX_AMBIENT_VOLUMES},
	{"lights_shadow_light", 64}, // get_max_lights(.PC); a constant here, as an array's size must be
	{"lights_tile_x", MAX_SHADOW_TILES},
	{"lights_tile_y", MAX_SHADOW_TILES},
	{"lights_tile_z", MAX_SHADOW_TILES},
	{"lights_tile_w", MAX_SHADOW_TILES},
	{"lights_tile_rect", MAX_SHADOW_TILES},
	{"lights_tile_depth", MAX_SHADOW_TILES},
}

// write_light_basics writes the two small functions both forms of the light functions use: the normal from the
// quaternion, and a normalize that leaves a zero vector zero.
write_light_basics :: proc(builder: ^strings.Builder) {
	fmt.sbprintln(builder, "\n// The light built-ins, following the 3DS's fragment lighting unit (mbsc's lighting.odin says how).")
	fmt.sbprintln(builder, "float3 mbs_light_normal(float4 q) {")
	fmt.sbprintln(builder, "    float4 u = normalize(q);")
	fmt.sbprintln(builder, "    return float3(2.0 * (u.x * u.z + u.w * u.y), 2.0 * (u.y * u.z - u.w * u.x), 1.0 - 2.0 * (u.x * u.x + u.y * u.y));")
	fmt.sbprintln(builder, "}")
	fmt.sbprintln(builder, "\nfloat3 mbs_light_unit(float3 d) {")
	fmt.sbprintln(builder, "    return d * rsqrt(max(dot(d, d), 1e-12));")
	fmt.sbprintln(builder, "}")
}

// write_light_functions writes the functions the light built-ins call. HLSL and Cg read them the same way, so both
// backends share this text; each declares the uniforms it reads in its own way first. `render_block` is the name the
// shader gave its `.RENDER` block (or the one the backend declared for it), whose material fields the specular
// reads. `loop_end` is what the loops count up to: a number, or the name of the uniform holding the count.
write_light_functions :: proc(builder: ^strings.Builder, render_block: string, loop_end: string) {
	write_light_basics(builder)
	write_light_finish(builder) // first: the sums below are limited by it
	write_light_shadow(builder)
	write_light_volume(builder)
	write_light_occlusion(builder)

	// A bulb's fade at distance d. `inverse_range` is 1 / Light.range, in the specular row's w (0 when there is none): then
	// 1 / (1 + 25 (d / range)^2), eased to exactly 0 at the range by (1 - (d / range)^4)^2 so nothing past it is lit at all.
	// Without one, main's fixed curve. A select rather than an if, for the reason mbs_light_sample gives below
	fmt.sbprintln(builder, "\nfloat mbs_light_distance_fade(float d, float inverse_range) {")
	fmt.sbprintln(builder, "    float r = d * inverse_range;")
	fmt.sbprintln(builder, "    float r2 = r * r;")
	fmt.sbprintln(builder, "    float window = saturate(1.0 - r2 * r2);")
	fmt.sbprintln(builder, "    float ranged = window * window / (1.0 + 25.0 * r2);")
	fmt.sbprintln(builder, "    return inverse_range > 0.0 ? ranged : 1.0 / (1.0 + d * (0.09 + 0.032 * d));")
	fmt.sbprintln(builder, "}")

	// One light seen from a pixel: the way to it in `l`, and how much of it arrives (the distance fade and a spot's
	// cone), 1 for a sun. `position` is the pixel in eye space, which is the view vector negated
	// Written without a branch on the kind: Vita3K's recompiled shader drew a point light on only a scatter of
	// pixels when the distance and the cone sat inside `if`s, and a lerp by 0 or 1 costs the same on a GPU that runs
	// both sides anyway. A sun gets a harmless `to` (its position row is zero) that the lerp throws away
	fmt.sbprintln(builder, "\nfloat mbs_light_sample(int i, float3 position, out float3 l) {")
	fmt.sbprintln(builder, "    float kind = lights_position[i].w;")
	// One return at the end, with both branches assigning `arrives` and `l`: a `return` inside the `if` made fxc warn
	// (X4000) that `l` and the result might be unassigned, as it folds an early exit into a flag it cannot follow
	fmt.sbprintln(builder, "    float arrives;")
	// PC only, kinds 3 (rectangle) and 4 (disk): the light is the point of the shape nearest the pixel, which then shines as a point
	// light does, from its front face only. `lights_direction` is the way it faces (not reversed, unlike a sun's) with its half height in w,
	// `lights_cone` the unit right vector with the half width (a disk's radius) in w. A cheap stand-in for integrating over the shape, and
	// exact for a pixel straight in front of a point inside it
	fmt.sbprintln(builder, "    if (kind > 2.5) {")
	fmt.sbprintln(builder, "        float3 normal = lights_direction[i].xyz;")
	fmt.sbprintln(builder, "        float3 right = lights_cone[i].xyz;")
	fmt.sbprintln(builder, "        float3 up = cross(normal, right);")
	fmt.sbprintln(builder, "        float3 away = position - lights_position[i].xyz;")
	fmt.sbprintln(builder, "        float2 local = float2(dot(away, right), dot(away, up));")
	fmt.sbprintln(builder, "        float2 extent = float2(lights_cone[i].w, lights_direction[i].w);")
	fmt.sbprintln(builder, "        float reach = length(local);")
	fmt.sbprintln(builder, "        float2 nearest = kind > 3.5 ? local * min(1.0, extent.x / max(reach, 1e-12)) : clamp(local, -extent, extent);")
	fmt.sbprintln(builder, "        float3 to = lights_position[i].xyz + right * nearest.x + up * nearest.y - position;")
	fmt.sbprintln(builder, "        float squared = max(dot(to, to), 1e-12);")
	fmt.sbprintln(builder, "        float inverse = rsqrt(squared);")
	fmt.sbprintln(builder, "        float d = squared * inverse;")
	fmt.sbprintln(builder, "        l = to * inverse;")
	fmt.sbprintln(builder, "        arrives = (dot(away, normal) > 0.0 ? 1.0 : 0.0) * mbs_light_distance_fade(d, lights_specular[i].w);")
	fmt.sbprintln(builder, "    } else {")
	fmt.sbprintln(builder, "        float is_point = step(0.5, kind);")
	fmt.sbprintln(builder, "        float is_spot = step(1.5, kind);")
	fmt.sbprintln(builder, "        float3 axis = lights_direction[i].xyz;")
	fmt.sbprintln(builder, "        float3 to = lights_position[i].xyz - position;")
	fmt.sbprintln(builder, "        float squared = max(dot(to, to), 1e-12);")
	fmt.sbprintln(builder, "        float inverse = rsqrt(squared);")
	fmt.sbprintln(builder, "        float d = squared * inverse;")
	fmt.sbprintln(builder, "        l = lerp(axis, to * inverse, is_point);")
	fmt.sbprintln(builder, "        float fade = lerp(1.0, mbs_light_distance_fade(d, lights_specular[i].w), is_point);")
	// smoothstep(cos outer, cos inner, cos angle), written out: HLSL's is undefined for equal edges
	fmt.sbprintln(builder, "        float t = saturate(dot(l, axis) * lights_cone[i].z + lights_cone[i].w);")
	fmt.sbprintln(builder, "        arrives = fade * lerp(1.0, t * t * (3.0 - 2.0 * t), is_spot);")
	fmt.sbprintln(builder, "    }")
	fmt.sbprintln(builder, "    return arrives;")
	fmt.sbprintln(builder, "}")
	fmt.sbprint(builder, LIGHT_VOLUMETRIC_FUNCTIONS_START)
	fmt.sbprintfln(builder, "        int total = (int)(%s);", loop_end)
	fmt.sbprint(builder, LIGHT_VOLUMETRIC_FUNCTIONS_END)

	fmt.sbprintln(builder, "\nfloat4 mbs_light_diffuse(float4 q, float3 view) {")
	fmt.sbprintln(builder, "    float3 n = mbs_light_normal(q);")
	// A hemisphere blends from the ground's colour (facing down) to the sky's (facing up); a flat ambient has lights_up.w = 0
	fmt.sbprintln(builder, "    float3 sum = lerp(lights_ambient.rgb, lerp(lights_ground.rgb, lights_ambient.rgb, dot(n, lights_up.xyz) * 0.5 + 0.5), lights_up.w);")
	fmt.sbprintln(builder, "    sum += mbs_light_volume(-view, n);")
	fmt.sbprintln(builder, "    sum *= mbs_light_occlusion(-view);")
	fmt.sbprintfln(builder, "    int total = (int)(%s);", loop_end)
	fmt.sbprintln(builder, "    for (int i = 0; i < total; i++) {")
	fmt.sbprintln(builder, "        float3 l;")
	fmt.sbprintln(builder, "        float fade = mbs_light_sample(i, -view, l) * mbs_light_shadow(i, -view, n);")
	fmt.sbprintln(builder, "        sum += lights_diffuse[i].rgb * (max(dot(l, n), 0.0) * fade);")
	fmt.sbprintln(builder, "    }")
	fmt.sbprintln(builder, "    return float4(mbs_light_limit(sum), 1.0);")
	fmt.sbprintln(builder, "}")

	// pow of exactly 0 is exp2(s * log2(0)), a NaN when the shininess is 0 too, so the base is kept just above it
	fmt.sbprintln(builder, "\nfloat4 mbs_light_specular(float4 q, float3 view) {")
	fmt.sbprintln(builder, "    float3 n = mbs_light_normal(q);")
	fmt.sbprintln(builder, "    float3 v = mbs_light_unit(view);")
	fmt.sbprintln(builder, "    float3 sum = float3(0.0, 0.0, 0.0);")
	fmt.sbprintfln(builder, "    int total = (int)(%s);", loop_end)
	fmt.sbprintln(builder, "    for (int i = 0; i < total; i++) {")
	fmt.sbprintln(builder, "        float3 l;")
	fmt.sbprintln(builder, "        float fade = mbs_light_sample(i, -view, l) * mbs_light_shadow(i, -view, n);")
	fmt.sbprintln(builder, "        float3 h = mbs_light_unit(l + v);")
	fmt.sbprintln(builder, "        float facing = dot(l, n) > 0.0 ? 1.0 : 0.0;")
	fmt.sbprintfln(builder, "        sum += lights_specular[i].rgb * (facing * fade * pow(max(dot(n, h), 1e-8), %s_shininess));", render_block)
	fmt.sbprintln(builder, "    }")
	fmt.sbprintfln(builder, "    return float4(mbs_light_limit(sum * %s_specular_strength), 0.0);", render_block)
	fmt.sbprintln(builder, "}")
}

/*
	Which share of a light reaches a point (PC only; Light.casts_shadow and Lighting_Settings.shadow in light.odin). Every light that casts has
	tiles in one shadow atlas: a sun or a spot one, a point light six, the faces of a cube around it, of which the one the point is in is
	looked up. A tile is the depth that light's pass wrote, looked up with a comparison sampler that does the "is this point nearer than what
	the light saw" test in hardware and, on a bilinear filter, blends the four tests: the 3 x 3 grid of them makes the edge soft over about
	three texels. The lookups are held a texel and a half inside the tile, so the grid never reads its neighbour's. Outside a tile is lit, not
	dark, so a sun's shadow does not end in a hard wall where its tile does
*/
@(private = "file")
write_light_shadow :: proc(builder: ^strings.Builder) {
	fmt.sbprint(builder, `
Texture2D<float> mbs_shadow_map : register(t7 MBS_TEXTURE_SPACE);
SamplerComparisonState mbs_shadow_sampler : register(s7 MBS_SAMPLER_SPACE); // bound, unread: mbs_shadow_lookup says why

// A tile's depth back to a distance from the light: a perspective tile's is 1/z-shaped between its planes, a sun's box straight
float mbs_shadow_distance(float4 depth, float z) {
    return depth.w > 0.5 ? depth.x * depth.y / (depth.y - z * (depth.y - depth.x)) : depth.x + z * (depth.y - depth.x);
}

// The other way: the tile's depth for a distance from the light
float mbs_shadow_depth(float4 depth, float distance) {
    return depth.w > 0.5 ? depth.y * (distance - depth.x) / (distance * (depth.y - depth.x)) : (distance - depth.x) / (depth.y - depth.x);
}

// How wide the penumbra is, in the tile's uv, for a blocker and a point at these distances from the light (mbs_light_shadow_tile says why)
float mbs_shadow_spread(float4 depth, float receiver, float blocker) {
    return depth.w > 0.5 ? depth.z * (receiver - blocker) / (blocker * receiver) : depth.z * (receiver - blocker);
}

// 16 points spread evenly over a disk of radius 1, for the blocker search and the blur
static const float2 MBS_SHADOW_DISK[16] = {
    float2(-0.9420, -0.3991), float2(0.9456, -0.7689), float2(-0.0942, -0.9294), float2(0.3450, 0.2939),
    float2(-0.9159, 0.4577), float2(-0.8154, -0.8791), float2(-0.3828, 0.2768), float2(0.9748, 0.7565),
    float2(0.4432, -0.9751), float2(0.5374, -0.4737), float2(-0.2650, -0.4189), float2(0.7920, 0.1910),
    float2(-0.2419, 0.9971), float2(-0.8141, 0.9144), float2(0.1998, 0.7864), float2(0.1438, -0.1410)
};

// Where a point lands in tile t: its uv in the tile, and its distance from the light
float3 mbs_shadow_place(int t, float4 depth, float3 q) {
    float4 p = float4(q, 1.0);
    float4 clip = float4(dot(lights_tile_x[t], p), dot(lights_tile_y[t], p), dot(lights_tile_z[t], p), dot(lights_tile_w[t], p));
    float3 ndc = clip.xyz / max(clip.w, 1e-6);
    return float3(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5, mbs_shadow_distance(depth, ndc.z));
}

/*
	A sample, offset from the point in the tile's uv is compared with where the point's own surface is there, not with the point: the map
	holds that surface too, and wherever the light skims it, it falls away from the light across the map faster than any one bias covers,
	so the far side of a sample's reach striped the surface with its own shadow. The slope is how fast the surface's distance changes per
	uv, the slack the bias
*/
float mbs_shadow_compare(float4 depth, float receiver, float2 slope, float slack, float2 offset) {
    return mbs_shadow_depth(depth, receiver + dot(slope, offset) - slack);
}

/*
	One lookup at a point in the atlas, the four texels around it each compared with where the point's own surface is at that texel's middle,
	then blended as a bilinear filter would. A comparison sampler compares all four with one value, so the slack would need half a texel
	of the slope as well, and where the light skims a floor that is more than the gap between the floor and a wall standing on it
*/
float mbs_shadow_lookup(float2 at, float2 centre, float4 rect, float4 depth, float receiver, float2 slope, float slack) {
    float resolution = 1.0 / lights_shadow_params.y;
    float2 f = at * resolution - 0.5;
    float2 first = floor(f);
    float2 w = f - first;
    float4 lit;
    [unroll] for (int k = 0; k < 4; k++) {
        float2 texel = first + float2(k & 1, k >> 1);
        float2 middle = (texel + 0.5) * lights_shadow_params.y;
        float stored = mbs_shadow_map.Load(int3(int2(texel), 0));
        lit[k] = mbs_shadow_compare(depth, receiver, slope, slack, (middle - centre) / rect.zw) <= stored ? 1.0 : 0.0;
    }
    return lerp(lerp(lit.x, lit.y, w.x), lerp(lit.z, lit.w, w.x), w.y);
}

float mbs_light_shadow_tile(int t, float3 position, float3 n) {
    float4 depth = lights_tile_depth[t];
    float3 here = mbs_shadow_place(t, depth, position);
    float4 clip_w = float4(position, 1.0);
    if (dot(lights_tile_w[t], clip_w) <= 1e-6) return 1.0;
    float2 local = here.xy;
    float receiver = here.z;
    float z = mbs_shadow_depth(depth, receiver);
    if (local.x < 0.0 || local.x > 1.0 || local.y < 0.0 || local.y > 1.0 || z > 1.0 || z < 0.0) return 1.0;
    float4 rect = lights_tile_rect[t];
    float2 margin = lights_shadow_params.yy * 1.5;
    float2 low = rect.xy + margin;
    float2 high = rect.xy + rect.zw - margin;
    float2 centre = rect.xy + local * rect.zw;
    float2 uv = clamp(centre, low, high);
    float texel = lights_shadow_params.y / rect.z; // one texel, in the tile's uv

    // The surface's slope in the tile, from where two points a centimetre along it land; none for a surface edge on to the light,
    // which it barely lights, and none past fifty times the distance per uv (a surface 88 degrees off the light), where it would only
    // lift the whole of a shadow off a floor seen that low
    float3 normal = normalize(n);
    float3 side = abs(normal.y) < 0.9 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0);
    float3 along = normalize(cross(normal, side)) * 0.01;
    float3 across = cross(normal, along);
    float3 a = mbs_shadow_place(t, depth, position + along) - here;
    float3 b = mbs_shadow_place(t, depth, position + across) - here;
    float determinant = a.x * b.y - b.x * a.y;
    float2 slope = abs(determinant) > 1e-14 ? float2(a.z * b.y - b.z * a.y, b.z * a.x - a.z * b.x) / determinant : float2(0.0, 0.0);
    float steepest = 50.0 * (depth.w > 0.5 ? receiver : depth.y);
    if (dot(slope, slope) > steepest * steepest) slope = float2(0.0, 0.0);
    // The bias is a distance from the light, not a step of depth: a perspective tile's depth is 1/z-shaped, so a fixed step of it was
    // 0.16 m at 2 m from a bulb and 0.64 m at 4 m, and a point that far behind a 0.2 m wall was lit through it. As a share of the depth
    // range it is what it always was for a sun, whose box's depth is straight
    float slack = lights_shadow_params.z * (depth.y - depth.x);

    if (depth.z <= 0.0) {
        float lit = 0.0;
        for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) {
                lit += mbs_shadow_lookup(uv + float2(dx, dy) * lights_shadow_params.y, centre, rect, depth, receiver, slope, slack);
            }
        }
        return lit / 9.0;
    }

    // Soft: find how far off what blocks the light is, then blur over as wide a disk as a light that size would cast past it. The
    // search looks where a blocker could hide part of the light, which is widest for one right by the light; both are held to a
    // twentieth of the tile, so a far wall's shadow stays a shadow rather than a smear, and to a texel and a half at least
    float search = clamp(mbs_shadow_spread(depth, receiver, depth.x + 1e-3 * (depth.y - depth.x)), texel * 1.5, 0.05);
    // The disk is turned by a hash of the point, so neighbouring pixels sample different spots and the steps between texels become noise
    float turn = frac(sin(dot(position, float3(12.9898, 78.233, 37.719))) * 43758.5453) * 6.2831853;
    float2x2 rotation = float2x2(cos(turn), -sin(turn), sin(turn), cos(turn));
    float resolution = 1.0 / lights_shadow_params.y;
    float blockers = 0.0;
    float found = 0.0;
    for (int i = 0; i < 16; i++) {
        float2 at = clamp(uv + mul(rotation, MBS_SHADOW_DISK[i]) * search * rect.zw, low, high);
        int2 texel_at = int2(at * resolution);
        float stored = mbs_shadow_map.Load(int3(texel_at, 0));
        float2 middle = (float2(texel_at) + 0.5) * lights_shadow_params.y;
        if (stored < mbs_shadow_compare(depth, receiver, slope, slack, (middle - centre) / rect.zw)) {
            blockers += mbs_shadow_distance(depth, stored);
            found += 1.0;
        }
    }
    if (found < 0.5) return 1.0;
    float spread = clamp(mbs_shadow_spread(depth, receiver, blockers / found), texel * 1.5, 0.05);
    float lit = 0.0;
    for (int j = 0; j < 16; j++) {
        float2 at = clamp(uv + mul(rotation, MBS_SHADOW_DISK[j]) * spread * rect.zw, low, high);
        lit += mbs_shadow_lookup(at, centre, rect, depth, receiver, slope, slack);
    }
    return lit / 16.0;
}

float mbs_light_shadow(int i, float3 position, float3 n) {
    float4 shadow = lights_shadow_light[i];
    if (shadow.x < -0.5) return 1.0;
    int tile = (int)(shadow.x + 0.5);
    if (shadow.y > 1.5) {
        // A point light's face: the axis the way from the light to the point is longest along, in the world, where the cube's faces are
        float3 away = position - lights_position[i].xyz;
        float3 w = float3(dot(lights_eye_to_world_x.xyz, away), dot(lights_eye_to_world_y.xyz, away), dot(lights_eye_to_world_z.xyz, away));
        float3 a = abs(w);
        int face = (a.x >= a.y && a.x >= a.z) ? (w.x >= 0.0 ? 0 : 1) : ((a.y >= a.z) ? (w.y >= 0.0 ? 2 : 3) : (w.z >= 0.0 ? 4 : 5));
        tile += face;
    }
    return mbs_light_shadow_tile(tile, position + n * lights_shadow_params.w, n);
}
`)
}

/*
	The ambient volume a point is in adds its colour to the ambient (PC only; Ambient_Volume in light.odin). The point is
	first moved 0.1 world units out along its normal, so the two faces of a wall a room's box ends at take the light of
	the room each faces rather than both falling on the same side of the box's edge. The first box that holds it counts
*/
@(private = "file")
write_light_volume :: proc(builder: ^strings.Builder) {
	fmt.sbprint(builder, `
float3 mbs_light_volume(float3 position, float3 n) {
    float4 p = float4(position + n * 0.1, 1.0);
    float3 world = float3(dot(lights_eye_to_world_x, p), dot(lights_eye_to_world_y, p), dot(lights_eye_to_world_z, p));
    int total = (int)(lights_volume_params.x);
    for (int i = 0; i < total; i++) {
        if (all(world >= lights_volume_min[i].xyz) && all(world <= lights_volume_max[i].xyz)) return lights_volume_color[i].rgb;
    }
    return float3(0.0, 0.0, 0.0);
}
`)
}

/*
	How much of the ambient reaches a point, from the camera's ambient occlusion map (PC only; Lighting_Settings.ambient_occlusion in
	light.odin). The map is at t5, one value a pixel at the camera's size, so the point is projected to find its pixel and read with Load:
	a sampler would blend across an edge between a near and a far surface. Load, not SV_Position, so a per-vertex shader can call it too.
	With no map (lights_occlusion_params.x 0) nothing is read: white is bound there then, and Load outside a 1 x 1 texture answers 0
*/
@(private = "file")
write_light_occlusion :: proc(builder: ^strings.Builder) {
	fmt.sbprint(builder, `
Texture2D<float> mbs_occlusion_map : register(t5 MBS_TEXTURE_SPACE);

float mbs_light_occlusion(float3 position) {
    if (lights_occlusion_params.x < 0.5) return 1.0;
    float4 p = float4(position, 1.0);
    float3 clip = float3(dot(lights_eye_to_clip_x, p), dot(lights_eye_to_clip_y, p), dot(lights_eye_to_clip_w, p));
    if (clip.z <= 1e-6) return 1.0;
    float2 pixel = float2(clip.x / clip.z * 0.5 + 0.5, 0.5 - clip.y / clip.z * 0.5) * lights_occlusion_params.yz;
    int2 at = clamp(int2(pixel), int2(0, 0), int2(lights_occlusion_params.yz) - 1);
    return mbs_occlusion_map.Load(int3(at, 0));
}
`)
}

// The scene finish's curves (see LIGHT_SCENE_NAMES), the same text in the HLSL and the Cg. The tonemap curves are the usual published ones:
// Reinhard's x / (1 + x), Narkowicz's fit of the ACES curve, and AgX by way of the polynomial fit of its contrast curve that Three.js carries
LIGHT_TONEMAP_FUNCTIONS :: `
// Light sums are clamped to 1 unless a tonemap is on: then they are left bright for the curve to bring down
float3 mbs_light_limit(float3 sum) {
    return lights_fog_range.w > 0.5 ? max(sum, 0.0) : saturate(sum);
}

float3 mbs_agx_contrast(float3 x) {
    float3 x2 = x * x;
    float3 x4 = x2 * x2;
    return 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4 - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232;
}

float3 mbs_agx(float3 v) {
    const float3x3 input_matrix = float3x3(0.842479062253094, 0.0423282422610123, 0.0423756549057051, 0.0784335999999992, 0.878468636469772, 0.0784336, 0.0792237451477643, 0.0791661274605434, 0.879142973793104);
    const float3x3 output_matrix = float3x3(1.19687900512017, -0.0528968517574562, -0.0529716355144438, -0.0980208811401368, 1.15190312990417, -0.0980434501171241, -0.0990297440797205, -0.0989611768448433, 1.15107367264116);
    v = mul(v, input_matrix);
    v = clamp(log2(max(v, 1e-10)), -12.47393, 4.026069);
    v = (v + 12.47393) / (4.026069 + 12.47393);
    v = mbs_agx_contrast(v);
    v = mul(v, output_matrix);
    return pow(max(v, 0.0), 2.2); // the framebuffer is sRGB, so the picture is handed over as linear light
}

float3 mbs_tonemap(float3 c, float kind) {
    if (kind > 2.5) return saturate(mbs_agx(c));
    if (kind > 1.5) return saturate((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14));
    if (kind > 0.5) return c / (1.0 + c);
    return saturate(c);
}
`

/*
	light_emissive (PC only): the render block's emissive colour, linear, times the emissive texture at `uv`. The texture
	sits at t6, the register below the shadow map's, and the engine binds white there for a part with none, so the colour
	alone glows; s6 is the draw's own sampler, so it filters and wraps as the part's texture does. Alpha 0, as the
	highlight's, so adding it leaves the surface's alpha and its cut-out alone
*/
write_light_emissive :: proc(builder: ^strings.Builder, render_block: string) {
	fmt.sbprintln(builder, "\nTexture2D mbs_emissive_map : register(t6 MBS_TEXTURE_SPACE);")
	fmt.sbprintln(builder, "SamplerState mbs_emissive_sampler : register(s6 MBS_SAMPLER_SPACE);")
	fmt.sbprintln(builder, "float4 mbs_light_emissive(float2 uv) {")
	fmt.sbprintfln(builder, "    return float4(%s_emissive.rgb * mbs_emissive_map.Sample(mbs_emissive_sampler, uv).rgb, 0.0);", render_block)
	fmt.sbprintln(builder, "}")
}

/*
	light_normal_map (PC only): the normal leaned by the part's normal texture at t4 (s4 is the draw's own sampler), glTF's
	convention: red along the way u grows, green along the way v shrinks (up the picture), blue out of the surface, the
	first two times `normal_scale`. The tangents come from how the eye-space position and the uv change across the pixel
	(a cotangent frame) rather than from the mesh, so Lit_Vertex, which the handhelds share, has no tangent to carry,
	and a glTF's own TANGENT is not read. Solving the two derivatives for the surface's gradients of u and v divides by
	their determinant; only its sign is kept, as both are scaled to the longer anyway, and it is what keeps the frame the
	right way round whichever way the API's ddy points. The engine binds white there and a scale of 0 for a part with no
	normal texture, which leans nothing: (1, 1, 1) with x and y times 0 is straight out
*/
write_light_normal_map :: proc(builder: ^strings.Builder, render_block: string) {
	fmt.sbprintln(builder, "\nTexture2D mbs_normal_map : register(t4 MBS_TEXTURE_SPACE);")
	fmt.sbprintln(builder, "SamplerState mbs_normal_sampler : register(s4 MBS_SAMPLER_SPACE);")
	fmt.sbprintln(builder, "float4 mbs_light_normal_map(float4 q, float3 view, float2 uv) {")
	fmt.sbprintln(builder, "    float3 n = mbs_light_normal(q);")
	fmt.sbprintln(builder, "    float3 dp1 = ddx(-view);")
	fmt.sbprintln(builder, "    float3 dp2 = ddy(-view);")
	fmt.sbprintln(builder, "    float2 duv1 = ddx(uv);")
	fmt.sbprintln(builder, "    float2 duv2 = ddy(uv);")
	fmt.sbprintln(builder, "    float3 across1 = cross(dp2, n);")
	fmt.sbprintln(builder, "    float3 across2 = cross(n, dp1);")
	fmt.sbprintln(builder, "    float3 along_u = across1 * duv1.x + across2 * duv2.x;")
	fmt.sbprintln(builder, "    float3 along_v = across1 * duv1.y + across2 * duv2.y;")
	fmt.sbprintln(builder, "    float turn = dot(n, cross(dp1, dp2)) < 0.0 ? -1.0 : 1.0;")
	fmt.sbprintln(builder, "    float scale = turn * rsqrt(max(max(dot(along_u, along_u), dot(along_v, along_v)), 1e-30));")
	fmt.sbprintln(builder, "    float3 texel = mbs_normal_map.Sample(mbs_normal_sampler, uv).xyz * 2.0 - 1.0;")
	fmt.sbprintfln(builder, "    texel.xy *= %s_normal_scale;", render_block)
	fmt.sbprintln(builder, "    float3 leaned = normalize((along_u * texel.x - along_v * texel.y) * scale + n * texel.z);")
	fmt.sbprintln(builder, "    return normalize(float4(-leaned.y, leaned.x, 0.0, max(1.0 + leaned.z, 0.00001)));")
	fmt.sbprintln(builder, "}")
}

/*
	light_toon (PC only): the lights on a surface that has two colours, `lit` and `shade`, as MToon (VRoid's material, VRM's
	VRMC_materials_mtoon) works it out. `shading` holds its three numbers:
	  - x, the shift: how far the edge between the two moves off the line where the surface turns from the light. Towards 1 all of it is lit
	  - y, the toony: how hard that edge is, 0 a slow fade and 1 a step
	  - z, the evenness: how little the ambient follows the way the surface faces, 0 all of it and 1 not at all

	Not light_diffuse cut into steps: that stops at 0 where the surface turns away, and the shift has to move the edge past there.
	A shadow is the shade colour too, not black, so it multiplies the band rather than the light. Only the first sun shows
	`shade`: were every light to, a second one would brighten the side it cannot reach. The ambient occlusion map is left out, whose soft
	smudges are what this look is without.

	Without a tonemap to bring it down, the sum stops at the surface's own colour, as MToon's does (the shade's where it is brighter and the point is in it, or a blue shade on an orange shirt would lose its blue): a sun and an ambient that together pass 1 would wash pale skin
	out to white, where a toon surface is meant to be the colour it was painted
*/
write_light_toon :: proc(builder: ^strings.Builder, loop_end: string) {
	fmt.sbprint(builder, `
float4 mbs_light_toon(float4 q, float3 view, float3 lit, float3 shade, float3 shading) {
    float3 n = mbs_light_normal(q);
    float up = dot(n, lights_up.xyz) * (1.0 - shading.z) * 0.5 + 0.5;
    float3 ambient = lerp(lights_ambient.rgb, lerp(lights_ground.rgb, lights_ambient.rgb, up), lights_up.w);
    float3 sum = lit * (ambient + mbs_light_volume(-view, n));
    bool shaded = false;
    float3 most = lit;
`)
	fmt.sbprintfln(builder, "    int total = (int)(%s);", loop_end)
	fmt.sbprint(builder, `    for (int i = 0; i < total; i++) {
        float3 l;
        float arrives = mbs_light_sample(i, -view, l);
        float band = saturate((dot(l, n) + shading.x + 1.0 - shading.y) / max(2.0 - 2.0 * shading.y, 1e-3));
        band *= mbs_light_shadow(i, -view, n);
        bool first = !shaded && lights_position[i].w < 0.5;
        shaded = shaded || first;
        float3 color = lerp(first ? shade : float3(0.0, 0.0, 0.0), lit, band);
        most = max(most, color);
        sum += lights_diffuse[i].rgb * arrives * color;
    }
    return float4(lights_fog_range.w > 0.5 ? max(sum, 0.0) : clamp(sum, 0.0, saturate(most)), 1.0);
}
`)
}

// PC's finish, whose colours are linear light already
@(private = "file")
write_light_finish :: proc(builder: ^strings.Builder) {
	fmt.sbprint(builder, LIGHT_TONEMAP_FUNCTIONS)
	fmt.sbprint(builder, `
// Written with the light functions, after the shadows and the light sample it needs (mbs_light_volumetric there)
float3 mbs_light_volumetric(float3 view, out float transmittance);

// Volumetric fog first, as light arriving with the surface's, then exposure, the curve, and the distance fog, so the fog colour reaches the
// screen as it was chosen
float4 mbs_light_finish(float4 color, float3 view) {
    float3 rgb = color.rgb;
    if (lights_volumetric_params.x > 0.5) {
        float transmittance;
        float3 scattered = mbs_light_volumetric(view, transmittance);
        rgb = rgb * transmittance + scattered;
    }
    rgb *= lights_fog_range.z;
    // Tonemap.POST, 4, leaves the curve to the post pass and the sums unclamped (mbs_light_limit already let them past 1)
    rgb = lights_fog_range.w > 3.5 ? max(rgb, 0.0) : mbs_tonemap(rgb, lights_fog_range.w);
    float fog = saturate((length(view) - lights_fog_range.x) * lights_fog_range.y) * lights_fog_color.w;
    rgb = lerp(rgb, lights_fog_color.rgb, fog);
    if (lights_dither_params.x > 0.5) {
        // The screen stores sRGB in 8 bits, so the nudge is up to half a step either way of that, made in sRGB and taken back to linear
        // light: the same nudge made in linear light would be several steps in the darks, where banding shows, and nothing in the lights.
        // The point's eye-space position stands in for the pixel, which this function is not given: each pixel's differs, so its hash does
        float noise = frac(sin(dot(view, float3(12.9898, 78.233, 37.719)) * 1000.0) * 43758.5453) - 0.5;
        float3 encoded = saturate(rgb);
        encoded = lerp(1.055 * pow(encoded, 1.0 / 2.4) - 0.055, encoded * 12.92, step(encoded, 0.0031308));
        encoded = saturate(encoded + noise / 255.0);
        float3 decoded = lerp(pow((encoded + 0.055) / 1.055, 2.4), encoded / 12.92, step(encoded, 0.04045));
        rgb = lerp(decoded, rgb, step(1.0, rgb)); // above 1 the screen clamps anyway, and a tonemap off leaves sums there
    }
    return float4(rgb, color.a);
}
`)
}

/*
	Volumetric fog (PC only; Lighting_Settings.volumetric in matchbox/light.odin), called by the finish. The ray from the eye to the
	surface is cut into `steps` pieces, out to the furthest distance, the first piece's length jittered by a hash of the point so the
	steps between pixels turn to noise rather than bands. At each, every light's share arrives as it does at a surface (mbs_light_sample:
	the fade, a spot's cone, a range), times whether the point is in its shadow, times Henyey-Greenstein's phase function scaled so that
	scattering the same every way is 1, times the density and the piece's length, dimmed by the fog between it and the eye. The surface's
	own colour is dimmed by all of it (`transmittance`).

	The shadow is one texel of the atlas, not the filtered lookup the surfaces have: a ray's samples are spread along it, which blurs a
	beam's edge as much as a filter would, at a sixteenth of the cost. Nor does it need the surface's slope, since a point in the air
	has none; the depth bias alone keeps a beam from shadowing itself.
*/
LIGHT_VOLUMETRIC_FUNCTIONS_START :: `
float mbs_volume_shadow(int i, float3 position) {
    float4 shadow = lights_shadow_light[i];
    if (shadow.x < -0.5) return 1.0;
    int t = (int)(shadow.x + 0.5);
    if (shadow.y > 1.5) {
        float3 away = position - lights_position[i].xyz;
        float3 w = float3(dot(lights_eye_to_world_x.xyz, away), dot(lights_eye_to_world_y.xyz, away), dot(lights_eye_to_world_z.xyz, away));
        float3 a = abs(w);
        t += (a.x >= a.y && a.x >= a.z) ? (w.x >= 0.0 ? 0 : 1) : ((a.y >= a.z) ? (w.y >= 0.0 ? 2 : 3) : (w.z >= 0.0 ? 4 : 5));
    }
    if (dot(lights_tile_w[t], float4(position, 1.0)) <= 1e-6) return 1.0;
    float4 depth = lights_tile_depth[t];
    float3 here = mbs_shadow_place(t, depth, position);
    float z = mbs_shadow_depth(depth, here.z - lights_shadow_params.z * (depth.y - depth.x));
    if (here.x < 0.0 || here.x > 1.0 || here.y < 0.0 || here.y > 1.0 || z > 1.0 || z < 0.0) return 1.0;
    float4 rect = lights_tile_rect[t];
    int2 texel = int2((rect.xy + here.xy * rect.zw) / lights_shadow_params.y);
    return z <= mbs_shadow_map.Load(int3(texel, 0)) ? 1.0 : 0.0;
}

float3 mbs_light_volumetric(float3 view, out float transmittance) {
    float distance = length(view);
    float3 direction = -view / max(distance, 1e-6);
    float reach = min(distance, lights_volumetric_params.w);
    int steps = max((int)(lights_volumetric_params.x + 0.5), 1);
    float density = lights_volumetric_params.y;
    float g = lights_volumetric_params.z;
    float piece = reach / steps;
    float jitter = frac(sin(dot(view, float3(39.346, 11.135, 83.155))) * 43758.5453);
    float through = exp(-density * piece);
    float3 scattered = float3(0.0, 0.0, 0.0);
    transmittance = 1.0;
    for (int s = 0; s < steps; s++) {
        float3 position = direction * (piece * (s + jitter));
        float3 arriving = float3(0.0, 0.0, 0.0);
`
LIGHT_VOLUMETRIC_FUNCTIONS_END :: `        for (int i = 0; i < total; i++) {
            float3 l;
            float arrives = mbs_light_sample(i, position, l);
            if (arrives <= 0.0) continue;
            float cosine = dot(l, direction);
            float phase = (1.0 - g * g) / pow(max(1.0 + g * g - 2.0 * g * cosine, 1e-4), 1.5);
            arriving += lights_diffuse[i].rgb * (arrives * phase * mbs_volume_shadow(i, position));
        }
        scattered += arriving * (transmittance * density * piece);
        transmittance *= through;
    }
    // Past the furthest distance the surface is seen through the fog as it stands there, not scattered into any more
    return scattered * lights_volumetric_intensity.x;
}
`

// The Vita's finish: its colours are sRGB as written, so the curve and the fog blend run decoded by a 2.2 power, as PC's run in linear; the engine sends the fog colour decoded and the exposure to the 1 / 2.2
CG_LIGHT_FINISH :: `
float4 mbs_light_finish(float4 color, float3 view) {
    float3 rgb = color.rgb * lights_fog_range.z;
    if (lights_fog_range.w > 0.5 || lights_fog_color.w > 0.5) {
        float3 light = mbs_tonemap(pow(max(rgb, 0.0), 2.2), lights_fog_range.w);
        float fog = saturate((length(view) - lights_fog_range.x) * lights_fog_range.y) * lights_fog_color.w;
        rgb = pow(lerp(light, lights_fog_color.rgb, fog), 1.0 / 2.2);
    } else {
        rgb = saturate(rgb);
    }
    return float4(rgb, color.a);
}
`


// CG_LIGHT_FUNCTIONS is the Vita's form of the light functions (the HLSL's are write_light_functions), made for what
// the Vita's fragment unit is bound by: a lit pixel measured 26 fps with one sun and 11 with two more lights on the real
// console, against 60 per vertex. Four things differ from the HLSL's, none of them in what a pixel comes out as:
//  - one pass, not two. light_diffuse and light_specular both run `mbs_light_all`, which keeps its results in statics
//    and works once; the second call finds them done (psp2cgc sees the flag is set and drops the test, so the program
//    is as long as one pass). The cost is that both calls must pass the same arguments, which mbsc checks;
//  - the lights arrive sorted by kind (suns, then points, then spots; matchbox/light.odin does it for the Vita), with
//    `lights_split` holding where each run ends and the total, so a sun is a direction and nothing else and a point
//    has no cone;
//  - the loops run the engine's counts, so a scene with one sun runs one turn;
//  - the highlight is skipped for a part whose specular strength is 0 (a pixel gets the same black, for a whole third of
//    the program: measured on the Vita, a floor with strength 0 ran 31 fps against 24 with the bulbs on), and N.H is
//    worked from the half vector without normalising it first, which is the same number in fewer instructions.
// `@RENDER@` is the render block's name.
CG_LIGHT_FUNCTIONS :: `
static float3 mbs_light_diffuse_sum;
static float3 mbs_light_specular_sum;
static float mbs_light_done = 0.0;

// One light's share, given the way to it and how much of it arrives.
void mbs_light_add(int i, float3 l, float fade, float3 n, float3 v) {
    float facing = dot(l, n);
    mbs_light_diffuse_sum += lights_diffuse[i].rgb * (max(facing, 0.0) * fade);
    if (@RENDER@_specular_strength > 0.0) {
        float3 hu = l + v;
        float nh = dot(n, hu) * rsqrt(max(dot(hu, hu), 1e-12));
        mbs_light_specular_sum += lights_specular[i].rgb * ((facing > 0.0 ? 1.0 : 0.0) * fade * pow(max(nh, 1e-8), @RENDER@_shininess));
    }
}

// The distance fade of a bulb at distance d: 1 / (1 + 0.09 d + 0.032 d d).
float mbs_light_fade(float d) {
    return 1.0 / (1.0 + d * (0.09 + 0.032 * d));
}

void mbs_light_all(float4 q, float3 view) {
    if (mbs_light_done == 0.0) {
        float3 n = mbs_light_normal(q);
        float3 v = mbs_light_unit(view);
        float3 position = -view;
        mbs_light_diffuse_sum = lights_ambient.rgb;
        // A hemisphere blends decoded, as PC's does in linear (CG_LIGHT_FINISH says why); the engine sends the ground decoded
        if (lights_up.w > 0.5) {
            mbs_light_diffuse_sum = pow(lerp(lights_ground.rgb, pow(lights_ambient.rgb, 2.2), dot(n, lights_up.xyz) * 0.5 + 0.5), 1.0 / 2.2);
        }
        mbs_light_specular_sum = float3(0.0, 0.0, 0.0);
        int suns = (int)(lights_split.x);
        int points = (int)(lights_split.y);
        int total = (int)(lights_split.z);
        for (int i = 0; i < suns; i++) {
            mbs_light_add(i, lights_direction[i].xyz, 1.0, n, v);
        }
        for (int i = suns; i < points; i++) {
            float3 to = lights_position[i].xyz - position;
            float squared = max(dot(to, to), 1e-12);
            float inverse = rsqrt(squared);
            mbs_light_add(i, to * inverse, mbs_light_fade(squared * inverse), n, v);
        }
        for (int i = points; i < total; i++) {
            float3 to = lights_position[i].xyz - position;
            float squared = max(dot(to, to), 1e-12);
            float inverse = rsqrt(squared);
            float3 l = to * inverse;
            // smoothstep(cos outer, cos inner, cos angle), written out: Cg's is undefined for equal edges
            float t = saturate(dot(l, lights_direction[i].xyz) * lights_cone[i].z + lights_cone[i].w);
            mbs_light_add(i, l, mbs_light_fade(squared * inverse) * (t * t * (3.0 - 2.0 * t)), n, v);
        }
        mbs_light_diffuse_sum = mbs_light_limit(mbs_light_diffuse_sum);
        mbs_light_specular_sum = mbs_light_limit(mbs_light_specular_sum * @RENDER@_specular_strength);
        mbs_light_done = 1.0;
    }
}

float4 mbs_light_diffuse(float4 q, float3 view) {
    mbs_light_all(q, view);
    return float4(mbs_light_diffuse_sum, 1.0);
}

float4 mbs_light_specular(float4 q, float3 view) {
    mbs_light_all(q, view);
    return float4(mbs_light_specular_sum, 0.0);
}
`

// write_light_functions_cg writes the Vita's light functions (CG_LIGHT_FUNCTIONS) and its finish; `render_block` is as in write_light_functions.
write_light_functions_cg :: proc(builder: ^strings.Builder, render_block: string) {
	write_light_basics(builder)
	fmt.sbprint(builder, LIGHT_TONEMAP_FUNCTIONS)
	fmt.sbprint(builder, CG_LIGHT_FINISH)
	text, _ := strings.replace_all(CG_LIGHT_FUNCTIONS, "@RENDER@", render_block, context.temp_allocator)
	fmt.sbprint(builder, text)
}

// calls_light_builtin says whether any procedure of the module calls `light_diffuse` or `light_specular`, which is
// what brings in the lights block. The HLSL and Cg backends notice it while they write the call; the reflection file
// is written without writing the shader, so it walks the IR instead.
calls_light_builtin :: proc(ir: ^IR_Module) -> bool {
	for info in ir.procs {
		if statements_call_light(info.body) {
			return true
		}
	}
	return false
}

@(private = "file")
statements_call_light :: proc(statements: []^IR_Stmt) -> bool {
	for statement in statements {
		switch s in statement.variant {
		case IR_Declare:
			if expression_calls_light(s.init) do return true
		case IR_Assign:
			if expression_calls_light(s.target) || expression_calls_light(s.value) do return true
		case IR_If:
			if expression_calls_light(s.condition) || statements_call_light(s.then) || statements_call_light(s.otherwise) do return true
		case IR_For:
			if expression_calls_light(s.from) || expression_calls_light(s.to) || statements_call_light(s.body) do return true
		case IR_Return:
			if expression_calls_light(s.value) do return true
		case IR_Eval:
			if expression_calls_light(s.call) do return true
		case IR_Block:
			if statements_call_light(s.body) do return true
		}
	}
	return false
}

@(private = "file")
expression_calls_light :: proc(expression: ^IR_Expr) -> bool {
	if expression == nil {
		return false
	}
	switch e in expression.variant {
	case IR_Float, IR_Int, IR_Bool, IR_Zero, IR_Var_Ref, IR_Uniform_Ref, IR_Texture_Ref:
		return false
	case IR_Unary:
		return expression_calls_light(e.operand)
	case IR_Binary:
		return expression_calls_light(e.left) || expression_calls_light(e.right)
	case IR_Swizzle:
		return expression_calls_light(e.base)
	case IR_Field:
		return expression_calls_light(e.base)
	case IR_Index:
		return expression_calls_light(e.base) || expression_calls_light(e.index)
	case IR_Convert:
		return expression_calls_light(e.operand)
	case IR_Construct:
		return any_calls_light(e.args)
	case IR_Builtin_Call:
		return e.name == "light_diffuse" || e.name == "light_specular" || e.name == "light_finish" || e.name == "light_emissive" || e.name == "light_normal_map" || e.name == "light_toon" || any_calls_light(e.args)
	case IR_Proc_Call:
		// the callee is in ir.procs too, so its body is walked there
		return any_calls_light(e.args)
	}
	return false
}

@(private = "file")
any_calls_light :: proc(expressions: []^IR_Expr) -> bool {
	for expression in expressions {
		if expression_calls_light(expression) do return true
	}
	return false
}

/*
	write_light_reflection writes the PC lights block's `block` line, or its `value` lines, into a reflection file, so
	the engine can check its own Lights_Block against what the HLSL declares when it starts, as it does `frame` and
	`render`. The layout is HLSL's: the ambient row, then each array at one row a slot, then `lights_count` on a row
	of its own, the block rounded up to whole rows.
*/
write_light_reflection :: proc(builder: ^strings.Builder, values: bool) {
	slots := get_max_lights(.PC)
	row := 16
	array_size := slots * row
	count_offset := row + (len(LIGHT_UNIFORM_NAMES) - 1) * array_size
	scene_offset := count_offset + row
	pc_row_offset := scene_offset + len(LIGHT_SCENE_NAMES) * row
	array_offset := pc_row_offset + len(LIGHT_PC_ROW_NAMES) * row
	end := array_offset
	for array in LIGHT_PC_ARRAYS do end += array.count * row
	if values == false {
		fmt.sbprintfln(builder, "block lights %d %d", LIGHTS_REGISTER, end)
		return
	}
	fmt.sbprintfln(builder, "value lights ambient [4]f32 0 %d 0 0", row)
	for name, index in LIGHT_UNIFORM_NAMES[1:] {
		// the reflection names a field without the block's `lights_` in front, as frame's and render's are
		fmt.sbprintfln(builder, "value lights %s [4]f32 %d %d %d %d", strings.trim_prefix(name, "lights_"), row + index * array_size, array_size, slots, row)
	}
	fmt.sbprintfln(builder, "value lights count i32 %d 4 0 0", count_offset)
	for name, index in LIGHT_SCENE_NAMES {
		fmt.sbprintfln(builder, "value lights %s [4]f32 %d %d 0 0", strings.trim_prefix(name, "lights_"), scene_offset + index * row, row)
	}
	for name, index in LIGHT_PC_ROW_NAMES {
		fmt.sbprintfln(builder, "value lights %s [4]f32 %d %d 0 0", strings.trim_prefix(name, "lights_"), pc_row_offset + index * row, row)
	}
	offset := array_offset
	for array in LIGHT_PC_ARRAYS {
		fmt.sbprintfln(builder, "value lights %s [4]f32 %d %d %d %d", strings.trim_prefix(array.name, "lights_"), offset, array.count * row, array.count, row)
		offset += array.count * row
	}
}

// declares_lights says whether the shader declares the lights block itself (`@(uniform = .LIGHTS) lights`, G2 L5).
declares_lights :: proc(ir: ^IR_Module) -> bool {
	for uniform in ir.uniforms {
		if uniform.kind == .LIGHTS do return true
	}
	return false
}
