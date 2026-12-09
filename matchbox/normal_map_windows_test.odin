#+build windows

package matchbox

/*
	Normal maps: a flat plane lit by a low sun from the side, through normal textures leaning the normal towards it, away from it and
	up the picture, against the brightness worked out here from the texel and the light (decoded, normalised, N.L, encoded for the
	target); and a glTF whose material has a normalTexture, loaded and drawn. On each API NRI has
*/

import "core:fmt"
import "core:log"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:sync"
import "core:testing"

import nri "nri"

// A 1 x 1 plane facing +Y, laid out as create_plane_geometry's, with a 2 x 2 normal texture of (191, 128, 238): leaning towards +u,
// at scale 0.5. Roughness 1 for no highlight
@(private = "file")
NORMAL_MAP_GLTF :: `{"asset":{"version":"2.0"},"buffers":[{"byteLength":140,"uri":"data:application/octet-stream;base64,AAAAvwAAAAAAAAA/AAAAPwAAAAAAAAA/AAAAPwAAAAAAAAC/AAAAvwAAAAAAAAC/AAAAAAAAgD8AAAAAAAAAAAAAgD8AAAAAAAAAAAAAgD8AAAAAAAAAAAAAgD8AAAAAAAAAAAAAgD8AAIA/AACAPwAAgD8AAAAAAAAAAAAAAAAAAAEAAgAAAAIAAwA="}],"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":48},{"buffer":0,"byteOffset":48,"byteLength":48},{"buffer":0,"byteOffset":96,"byteLength":32},{"buffer":0,"byteOffset":128,"byteLength":12}],"accessors":[{"bufferView":0,"componentType":5126,"count":4,"type":"VEC3","min":[-0.5,0,-0.5],"max":[0.5,0,0.5]},{"bufferView":1,"componentType":5126,"count":4,"type":"VEC3"},{"bufferView":2,"componentType":5126,"count":4,"type":"VEC2"},{"bufferView":3,"componentType":5123,"count":6,"type":"SCALAR"}],"images":[{"uri":"data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEUlEQVR4nGPY3/DuPwgzwBgAb+YMsUHXXLYAAAAASUVORK5CYII="}],"textures":[{"source":0}],"materials":[{"normalTexture":{"index":0,"scale":0.5},"pbrMetallicRoughness":{"roughnessFactor":1,"metallicFactor":0}}],"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3,"material":0}]}],"nodes":[{"mesh":0}],"scenes":[{"nodes":[0]}],"scene":0}`

@(test)
a_gltf_normal_texture_is_read_with_its_scale :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	path := fmt.tprintf("%s/matchbox_normal_map_read_test.gltf", os.get_env_alloc("TEMP", context.temp_allocator))
	_ = os.write_entire_file(path, NORMAL_MAP_GLTF)
	defer os.remove(path)
	data, ok := read_gltf_model(path)
	if !testing.expect(t, ok, "the glTF should read") do return
	defer destroy_model_data(data)
	if !testing.expect_value(t, len(data.parts), 1) do return
	image, has_image := data.parts[0].normal_image.?
	testing.expect(t, has_image && image == 0, "the normal texture should be image 0")
	testing.expect_value(t, data.parts[0].normal_scale, 0.5)
	testing.expect_value(t, data.parts[0].image, -1) // a normal texture is not the colour's
}

@(private = "file")
Normal_Map_Api :: struct {
	api:nri.GraphicsAPIEnum,
	software:bool,
	name:string,
}

@(test)
a_normal_map_leans_the_light_as_its_texels_say :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved_backend, saved_opaque, saved_transparent := mbi.backend, mbi.opaque_items, mbi.transparent_items
	saved_camera, saved_targets, saved_lighting := mbi.camera_active, mbi.render_target_state, mbi.lighting
	defer {
		mbi.backend, mbi.opaque_items, mbi.transparent_items = saved_backend, saved_opaque, saved_transparent
		mbi.camera_active, mbi.render_target_state, mbi.lighting = saved_camera, saved_targets, saved_lighting
	}

	path := fmt.tprintf("%s/matchbox_normal_map_draw_test.gltf", os.get_env_alloc("TEMP", context.temp_allocator))
	_ = os.write_entire_file(path, NORMAL_MAP_GLTF)
	defer os.remove(path)

	for entry in ([3]Normal_Map_Api{{.D3D12, true, "D3D12"}, {.D3D11, true, "D3D11"}, {.VK, false, "Vulkan"}}) {
		mbi.opaque_items, mbi.transparent_items = {}, {}
		mbi.render_target_state = {}
		if !start_test_gpu({8, 8}, entry.api, entry.software) {
			log.infof("%v did not start, skipped", entry.name)
			continue
		}
		check_normal_map_light(t, entry.name, path)
		stop_test_gpu()
	}
}

/*What the target should hold for a white surface with tangent-space `texel` (bytes) at `scale`, under a sun shining towards `to_light`*/
@(private = "file")
calculate_expected_normal_light :: proc(texel:[3]u8, scale:f32, to_light:[3]f32) -> u8 {
	tangent := [3]f32{f32(texel.x) / 255 * 2 - 1, f32(texel.y) / 255 * 2 - 1, f32(texel.z) / 255 * 2 - 1}
	tangent.xy *= scale
	// The plane's u runs along +X and its v along +Z, so "up the picture" (green) is -Z, and out of the surface (blue) is +Y
	normal := linalg.normalize([3]f32{tangent.x, tangent.z, -tangent.y})
	light := max(linalg.dot(normal, linalg.normalize(to_light)), 0)
	encoded := light * 12.92 if light <= 0.0031308 else 1.055 * math.pow(light, 1 / 2.4) - 0.055
	return u8(encoded * 255 + 0.5)
}

@(private = "file")
check_normal_map_light :: proc(t:^testing.T, name:string, path:string) {
	target := create_render_target({width = 8, height = 8})
	defer destroy_render_target(&target)
	vertices, indices := create_plane_geometry(4, context.temp_allocator)
	plane := create_lit_mesh(vertices, indices)
	defer destroy_mesh(plane)
	matte := Material{shininess = 1, specular_strength = 0}

	draw :: proc(target:^Render_Target, plane:Mesh, material:Material, normal_texture:Texture, scale:f32, model:Model, to_light:[3]f32, instanced := false) -> u8 {
		set_lights({{kind = .DIRECTIONAL, direction = -to_light, diffuse = {1, 1, 1, 1}}})
		render_target_start(target, [4]f32{0, 0, 0, 1})
		camera_start(create_camera_3d({0, 3, 0.001}, {0, 0, 0}, 50))
		if len(model.parts) > 0 {
			render_model(model, create_transform(scale = 4))
		} else if instanced {
			// Two copies, the second out of sight, so the instanced lit shader draws it
			models := [2]matrix[4, 4]f32{linalg.MATRIX4F32_IDENTITY, linalg.matrix4_translate_f32({0, -100, 0})}
			render_mesh_instanced(plane, models[:], material = material, normal_texture = normal_texture, normal_scale = scale)
		} else {
			render_mesh(plane, material = material, normal_texture = normal_texture, normal_scale = scale)
		}
		camera_end()
		render_target_end()
		pixels := read_render_target_pixels(target^, context.temp_allocator)
		return pixels[(4 * 8 + 4) * 4]
	}
	texture_of :: proc(texel:[3]u8) -> Texture {
		pixels := [4][4]u8{}
		for &pixel in pixels do pixel = {texel.x, texel.y, texel.z, 255}
		return create_texture_from_pixels(&pixels, 2, 2, .POINT, linear = true)
	}

	set_lighting({enabled = true}) // no ambient: a pixel is the sun's N.L alone
	from_right := [3]f32{1, 1, 0} // a sun low in the +X sky
	from_back := [3]f32{0, 1, -1} // and one low towards -Z, which is up the picture
	towards_u := [3]u8{191, 128, 238} // about 30 degrees towards +u
	away_u := [3]u8{64, 128, 238}
	up_picture := [3]u8{128, 191, 238}
	Case :: struct {
		texel:[3]u8,
		scale:f32,
		to_light:[3]f32,
		label:string,
	}
	cases := [?]Case{
		{{128, 128, 255}, 1, from_right, "a flat normal texture"},
		{towards_u, 1, from_right, "leaning towards the light"},
		{away_u, 1, from_right, "leaning away from it"},
		{towards_u, 0.5, from_right, "leaning towards it at half scale"},
		{towards_u, 0, from_right, "leaning towards it at scale 0"},
		{up_picture, 1, from_back, "leaning up the picture, towards a light that way"},
		{up_picture, 1, {0, 1, 1}, "leaning up the picture, away from a light the other way"},
	}
	flat := draw(&target, plane, matte, {}, 1, {}, from_right)
	testing.expectf(t, abs(int(flat) - int(calculate_expected_normal_light({128, 128, 255}, 0, from_right))) <= 2, "%v: no normal texture gave %v", name, flat)
	for test_case in cases {
		texture := texture_of(test_case.texel)
		defer destroy_texture(texture)
		got := draw(&target, plane, matte, texture, test_case.scale, {}, test_case.to_light)
		want := calculate_expected_normal_light(test_case.texel, test_case.scale, test_case.to_light)
		testing.expectf(t, abs(int(got) - int(want)) <= 2, "%v: %v gave %v, wanted %v", name, test_case.label, got, want)
	}

	// The instanced lit shader leans it the same way
	leaning := texture_of(towards_u)
	defer destroy_texture(leaning)
	instanced := draw(&target, plane, matte, leaning, 1, {}, from_right, instanced = true)
	instanced_want := calculate_expected_normal_light(towards_u, 1, from_right)
	testing.expectf(t, abs(int(instanced) - int(instanced_want)) <= 2, "%v: drawn instanced gave %v, wanted %v", name, instanced, instanced_want)

	// The glTF's normal texture, made linear and at its scale of 0.5, is what a loaded model's part draws with
	model := load_model_from_path(path)
	defer destroy_model(model)
	part := model.parts[0]
	testing.expectf(t, part.normal_texture.gpu_view != nil && part.normal_texture.linear && part.normal_scale == 0.5, "%v: the part's normal texture %v, scale %v", name, part.normal_texture, part.normal_scale)
	got := draw(&target, plane, matte, {}, 1, model, from_right)
	want := calculate_expected_normal_light(towards_u, 0.5, from_right)
	testing.expectf(t, abs(int(got) - int(want)) <= 2, "%v: the glTF model gave %v, wanted %v (flat would be %v)", name, got, want, flat)
}
