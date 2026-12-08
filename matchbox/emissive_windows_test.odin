#+build windows

package matchbox

/*
	Emissive materials: what the glTF loader reads, and a lit plane in a scene with no light at all, which shows nothing
	but its glow. Drawn on each API NRI has (D3D12 and D3D11 on WARP, Vulkan on the GPU when there is one)
*/

import "core:fmt"
import "core:log"
import "core:os"
import "core:sync"
import "core:testing"

import nri "nri"

// A triangle whose material glows orange at strength 2 through a 1x1 texture, its sampler clamping
@(private = "file")
EMISSIVE_GLTF :: `{"asset":{"version":"2.0"},"extensionsUsed":["KHR_materials_emissive_strength"],"buffers":[{"byteLength":60,"uri":"data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAAAAAAAAAAAAAAAIA/AAAAAAAAAAAAAIA/"}],"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":24}],"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[1,1,0]},{"bufferView":1,"componentType":5126,"count":3,"type":"VEC2"}],"images":[{"uri":"data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8/5+hHgAHggJ/PchI7wAAAABJRU5ErkJggg=="}],"samplers":[{"wrapS":33071,"wrapT":33071}],"textures":[{"source":0,"sampler":0}],"materials":[{"emissiveFactor":[1,0.5,0],"emissiveTexture":{"index":0},"extensions":{"KHR_materials_emissive_strength":{"emissiveStrength":2}}}],"meshes":[{"primitives":[{"attributes":{"POSITION":0,"TEXCOORD_0":1},"material":0}]}],"nodes":[{"mesh":0}],"scenes":[{"nodes":[0]}],"scene":0}`

@(test)
a_gltf_emissive_reads_its_factor_strength_and_texture :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	path := fmt.tprintf("%s/matchbox_emissive_test.gltf", os.get_env_alloc("TEMP", context.temp_allocator))
	_ = os.write_entire_file(path, EMISSIVE_GLTF)
	defer os.remove(path)

	data, ok := read_gltf_model(path)
	if !testing.expect(t, ok, "the glTF should read") do return
	defer destroy_model_data(data)
	if !testing.expect_value(t, len(data.parts), 1) do return
	part := data.parts[0]
	// The factor times the strength is linear (2, 1, 0); the material holds it as sRGB, past 1 where it is brighter than white
	want := calculate_srgb_color({2, 1, 0, 1})
	for channel in 0 ..< 3 do testing.expectf(t, abs(part.material.emissive[channel] - want[channel]) < 1e-5, "emissive %v, wanted %v", part.material.emissive, want.rgb)
	image, has_image := part.emissive_image.?
	testing.expect(t, has_image && image == 0, "the emissive texture should be image 0")
	testing.expect_value(t, part.emissive_wrap, Wrap_Mode.CLAMP)
}

@(private = "file")
Emissive_Api :: struct {
	api:nri.GraphicsAPIEnum,
	software:bool,
	name:string,
}

@(test)
an_emissive_part_glows_in_a_scene_with_no_light :: proc(t:^testing.T) {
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

	for entry in ([3]Emissive_Api{{.D3D12, true, "D3D12"}, {.D3D11, true, "D3D11"}, {.VK, false, "Vulkan"}}) {
		mbi.opaque_items, mbi.transparent_items = {}, {}
		mbi.render_target_state = {}
		if !start_test_gpu({8, 8}, entry.api, entry.software) {
			log.infof("%v did not start, skipped", entry.name)
			continue
		}
		check_emissive_glow(t, entry.name)
		stop_test_gpu()
	}
}

@(private = "file")
check_emissive_glow :: proc(t:^testing.T, name:string) {
	set_lights({})
	set_lighting({enabled = true}) // no ambient and no lights: a lit surface is black but for its glow
	target := create_render_target({width = 8, height = 8})
	defer destroy_render_target(&target)
	vertices, indices := create_plane_geometry(4, context.temp_allocator)
	plane := create_lit_mesh(vertices, indices)
	defer destroy_mesh(plane)
	halves := [2][4]u8{{255, 255, 255, 255}, {0, 0, 0, 255}}
	mask := create_texture_from_pixels(&halves, 2, 1, .POINT)
	defer destroy_texture(mask)

	draw :: proc(target:^Render_Target, plane:Mesh, material:Material, emissive_texture:Texture) -> []u8 {
		render_target_start(target, [4]f32{0, 0, 0, 1})
		camera_start(create_camera_3d({0, 3, 0.001}, {0, 0, 0}, 50))
		render_mesh(plane, material = material, emissive_texture = emissive_texture)
		camera_end()
		render_target_end()
		return read_render_target_pixels(target^, context.temp_allocator)
	}
	pixel :: proc(pixels:[]u8, x:int) -> [4]u8 {
		at := (4 * 8 + x) * 4
		return {pixels[at], pixels[at + 1], pixels[at + 2], pixels[at + 3]}
	}
	near :: proc(a, b:[4]u8) -> bool {
		for channel in 0 ..< 4 do if abs(int(a[channel]) - int(b[channel])) > 2 do return false
		return true
	}
	orange := [4]u8{255, 128, 0, 255} // sRGB (1, 0.5, 0) decoded for the shader and encoded again by the target
	dark := mbi.model_settings.default_material
	testing.expectf(t, pixel(draw(&target, plane, dark, {}), 4) == [4]u8{0, 0, 0, 255}, "%v: with no light and no glow the plane should be black", name)

	glowing := dark
	glowing.emissive = {1, 0.5, 0}
	whole := pixel(draw(&target, plane, glowing, {}), 4)
	testing.expectf(t, near(whole, orange), "%v: the glow alone gave %v, wanted %v", name, whole, orange)

	// Through a texture white on one half and black on the other, only one side glows
	masked := draw(&target, plane, glowing, mask)
	left, right := pixel(masked, 1), pixel(masked, 6)
	lit_left := near(left, orange) && right == [4]u8{0, 0, 0, 255}
	lit_right := near(right, orange) && left == [4]u8{0, 0, 0, 255}
	testing.expectf(t, lit_left || lit_right, "%v: through the half mask the sides gave %v and %v", name, left, right)
}
