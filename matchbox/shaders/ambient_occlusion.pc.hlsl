// HAND-WRITTEN, PC only, like skybox.pc.hlsl: there is no .mbs. The shader language reads textures through a sampler and has
// no Load, and both passes here read exact pixels of a depth map, where a filtered read would blend a near surface into a far
// one. ambient_occlusion_windows.odin compiles it at start up and binds it by fixed registers, not a reflection file.
//
// Two screen passes over the camera's depth (drawn by a depth-only pass of its opaque things):
//   fragment_occlusion: per pixel, the point's position and normal from the depth, then 16 points in the hemisphere over it,
//     each projected back to the screen and tested against the depth there: a point behind what the camera saw is hidden
//   fragment_blur: a 4 x 4 average that leaves out pixels at another depth, so the occlusion of a near thing does not
//     bleed onto the floor far behind it. 4 x 4 because the hemisphere is turned by a pattern that repeats every 4 pixels,
//     so the average over one repeat takes the pattern out

#if __SHADER_TARGET_MAJOR >= 6
#define MBS_TEXTURE_SPACE , space1
#else
#define MBS_TEXTURE_SPACE
#endif

cbuffer occlusion_block : register(b0) {
    float4 inverse_x; // the rows of the matrix from the camera's clip space (D3D depth, 0..1) to its eye space
    float4 inverse_y;
    float4 inverse_z;
    float4 inverse_w;
    float4 projection_x; // the x, y and w rows of the camera's projection, eye space to clip space
    float4 projection_y;
    float4 projection_w;
    float4 settings; // x the radius, world units; y the strength; zw the map's size in pixels
};

Texture2D<float> depth_map : register(t0 MBS_TEXTURE_SPACE);
Texture2D<float> blur_source : register(t0 MBS_TEXTURE_SPACE); // the blur's input, the occlusion pass's output
Texture2D<float> blur_depth : register(t5 MBS_TEXTURE_SPACE);

struct Varying {
    float4 position : SV_POSITION;
};

Varying vertex_main(uint id : SV_VertexID) {
    float2 corner = float2((id << 1) & 2, id & 2);
    Varying output = (Varying)0;
    output.position = float4(corner.x * 2.0 - 1.0, 1.0 - corner.y * 2.0, 0.0, 1.0);
    return output;
}

// Where the pixel's depth puts it in eye space. The pixel is clamped into the map: Load outside it answers 0, the near plane
float3 eye_position(Texture2D<float> depth, int2 pixel) {
    int2 size = int2(settings.zw);
    pixel = clamp(pixel, int2(0, 0), size - 1);
    float2 uv = (float2(pixel) + 0.5) / settings.zw;
    float4 clip = float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, depth.Load(int3(pixel, 0)), 1.0);
    float4 eye = float4(dot(inverse_x, clip), dot(inverse_y, clip), dot(inverse_z, clip), dot(inverse_w, clip));
    return eye.xyz / eye.w;
}

// Nearest the origin first, more of them close in, where contact shadows are, but none nearer than a fifth of the radius: a test
// that close moves less than the bias allows for on a surface seen at an angle, and could never count. Each is at least 9 degrees
// above the surface, since a test along it would find the surface itself
static const float3 KERNEL[16] = {
    float3(-0.1833, 0.0154, 0.0784),
    float3(-0.0450, 0.1950, 0.0369),
    float3(0.0895, -0.0822, 0.1764),
    float3(0.1675, -0.0672, 0.1458),
    float3(0.1229, -0.0673, 0.2153),
    float3(0.2264, 0.1530, 0.0938),
    float3(0.0549, 0.0186, 0.3228),
    float3(0.1482, 0.2331, 0.2524),
    float3(0.1555, 0.1317, 0.3759),
    float3(-0.2540, -0.1347, 0.3943),
    float3(-0.5454, -0.0438, 0.0960),
    float3(-0.4775, -0.3252, 0.2518),
    float3(0.5467, -0.3328, 0.3119),
    float3(-0.5705, -0.5292, 0.1895),
    float3(-0.6015, -0.0339, 0.6644),
    float3(-0.2622, 0.1331, 0.9558)
};

float fragment_occlusion(Varying v) : SV_TARGET {
    int2 pixel = int2(v.position.xy);
    if (depth_map.Load(int3(pixel, 0)) >= 1.0) return 1.0; // nothing drawn here: the sky
    float3 p = eye_position(depth_map, pixel);

    // The normal from the neighbours, each side taking the one nearer in depth: across an edge the farther one is another surface
    float3 left = eye_position(depth_map, pixel - int2(1, 0));
    float3 right = eye_position(depth_map, pixel + int2(1, 0));
    float3 up = eye_position(depth_map, pixel - int2(0, 1));
    float3 down = eye_position(depth_map, pixel + int2(0, 1));
    float3 across = abs(right.z - p.z) < abs(p.z - left.z) ? right - p : p - left;
    float3 along = abs(down.z - p.z) < abs(p.z - up.z) ? down - p : p - up;
    float3 n = normalize(cross(along, across));
    if (dot(n, -p) < 0.0) n = -n;

    // A turn of the hemisphere from a 4 x 4 pattern, so neighbouring pixels test different directions and the blur averages them
    float angle = (float((pixel.x & 3) + 4 * (pixel.y & 3)) + 0.5) * (6.2831853 / 16.0);
    float3 turn = float3(cos(angle), sin(angle), 0.0);
    float3 t = turn - n * dot(turn, n);
    t = dot(t, t) > 1e-6 ? normalize(t) : normalize(cross(n, float3(0.0, 1.0, 0.0)) + float3(1e-4, 0.0, 0.0));
    float3 b = cross(n, t);

    float radius = settings.x;
    // What the test is allowed to be off by. A test point is compared with the surface at the centre of the pixel it lands in, up to
    // half a pixel from where it is; across that half pixel a surface seen at an angle moves in depth by the tangent of the angle, which
    // on a floor seen from low down is many pixels. Without this a flat floor darkens itself; a fixed bias that large would throw away
    // the small tests near the point, which are the ones that find a contact
    float pixel_size = 2.0 * dot(projection_w, float4(p, 1.0)) / (abs(projection_y.y) * settings.w);
    float facing = max(abs(dot(n, normalize(-p))), 0.1);
    float bias = 0.02 * radius + pixel_size * (0.5 + sqrt(1.0 - facing * facing) / facing);
    float hidden = 0.0;
    for (int i = 0; i < 16; i++) {
        float3 s = p + (t * KERNEL[i].x + b * KERNEL[i].y + n * KERNEL[i].z) * radius;
        float4 e = float4(s, 1.0);
        float3 clip = float3(dot(projection_x, e), dot(projection_y, e), dot(projection_w, e));
        if (clip.z <= 1e-6) continue;
        float2 uv = float2(clip.x / clip.z * 0.5 + 0.5, 0.5 - clip.y / clip.z * 0.5);
        float3 seen = eye_position(depth_map, int2(uv * settings.zw));
        // The camera looks down -z, so a surface in front of the test point has the larger z. Far in front is another object
        // that only covers it on screen, and fades out rather than darkening a wall far behind a pillar
        float in_range = saturate(radius / max(abs(p.z - seen.z), 1e-4));
        hidden += (seen.z >= s.z + bias ? 1.0 : 0.0) * in_range;
    }
    return 1.0 - settings.y * (hidden / 16.0);
}

float fragment_blur(Varying v) : SV_TARGET {
    int2 pixel = int2(v.position.xy);
    float centre = eye_position(blur_depth, pixel).z;
    float tolerance = 0.1 * abs(centre) + 0.01;
    float sum = 0.0;
    float weight = 0.0;
    for (int y = -2; y < 2; y++) {
        for (int x = -2; x < 2; x++) {
            int2 at = clamp(pixel + int2(x, y), int2(0, 0), int2(settings.zw) - 1);
            float w = abs(eye_position(blur_depth, at).z - centre) <= tolerance ? 1.0 : 0.0;
            sum += blur_source.Load(int3(at, 0)) * w;
            weight += w;
        }
    }
    return weight > 0.0 ? sum / weight : blur_source.Load(int3(pixel, 0));
}
