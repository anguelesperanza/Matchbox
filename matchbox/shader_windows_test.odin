#+build windows

package matchbox

/*
	Game shaders on a real device (D3D12 on WARP, the software one; gpu_test_device_windows_test.odin): drawn into a render target and read back pixel by pixel.
	testdata/shaders/solid.mbs paints every pixel with its `paint` uniform, so a pixel says which shader drew it and
	whether set_shader_value reached it
*/

import "core:math"
import "core:math/linalg"
import "core:sync"
import "core:testing"


@(private = "file")
Saved_Device :: struct {
	backend:           Backend_State,
	opaque_items:      [dynamic]Render_Item,
	transparent_items: [dynamic]Render_Item,
	sprite_mesh:       Mesh,
	camera_active:     bool,
	state:             Render_Target_State,
	shader_state:      Shader_State,
	asset_path:        string,
	target_asset_path: string,
}

@(private = "file")
start_device :: proc(assets := TEST_ASSETS) -> (saved: Saved_Device, ok: bool) {
	sync.mutex_lock(&render_queue_lock)
	saved = {mbi.backend, mbi.opaque_items, mbi.transparent_items, mbi.sprite_mesh, mbi.camera_active, mbi.render_target_state, mbi.shader_state, mbi.asset_path, mbi.target_asset_path}
	if !start_test_gpu() do return saved, false
	mbi.opaque_items = {}
	mbi.transparent_items = {}
	mbi.shader_state = {}
	mbi.target_asset_path = ""
	mbi.asset_path = assets
	return saved, true
}

@(private = "file")
stop_device :: proc(saved: Saved_Device) {
	stop_test_gpu()
	mbi.backend = saved.backend
	mbi.opaque_items = saved.opaque_items
	mbi.transparent_items = saved.transparent_items
	mbi.sprite_mesh = saved.sprite_mesh
	mbi.camera_active = saved.camera_active
	mbi.render_target_state = saved.state
	mbi.shader_state = saved.shader_state
	mbi.asset_path = saved.asset_path
	mbi.target_asset_path = saved.target_asset_path
	sync.mutex_unlock(&render_queue_lock)
}

// find_asset adds "shaders/" to these
@(private = "file")
TEST_ASSETS :: #directory + "testdata/"

// Where Matchbox keeps the shaders a game copies into its own assets (optional/shaders/): read in place here
@(private = "file")
OPTIONAL_ASSETS :: #directory + "optional/"

@(private = "file")
SIZE :: 16

// One quad covering the whole target, drawn the way render_upscaled_target draws the picture, then the middle pixel
@(private = "file")
draw_cover :: proc(shader: Shader, use_state: bool) -> [4]u8 {
	target := create_render_target({width = SIZE, height = SIZE})
	defer destroy_render_target(&target)

	render_target_start(&target, [4]f32{0, 0, 0, 1})
	camera_start(create_screen_camera(SIZE))
	model := calculate_model_matrix({0, 0, 0}, linalg.QUATERNIONF32_IDENTITY, {SIZE, SIZE, 1})
	if use_state {
		set_shader(shader)
		queue_render(mbi.sprite_mesh, model, {1, 1, 1, 1}, .NONE, .NONE, {}, {0, 0, 1, 1}, 0)
	} else {
		queue_render(mbi.sprite_mesh, model, {1, 1, 1, 1}, .NONE, .NONE, {}, {0, 0, 1, 1}, 0, shader = shader)
	}
	camera_end()
	render_target_end()

	pixels := read_render_target_pixels(target)
	defer delete(pixels)
	offset := (SIZE / 2 * SIZE + SIZE / 2) * 4
	return {pixels[offset], pixels[offset + 1], pixels[offset + 2], pixels[offset + 3]}
}

@(test)
a_shader_the_game_loads_draws_and_takes_its_uniforms :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	shader, loaded := load_shader_checked("solid")
	testing.expect(t, loaded, "testdata/shaders/solid.pc.hlsl should load")
	if loaded == false do return
	defer destroy_shader(shader)

	// Before any uniform is set the block is zeros: black, not whatever the last draw left
	testing.expect_value(t, draw_cover(shader, true), [4]u8{0, 0, 0, 0})

	set_shader_value("paint", [4]f32{0, 1, 0, 1}, shader)
	testing.expect_value(t, draw_cover(shader, true), [4]u8{0, 255, 0, 255})

	// A second write reaches the next draw, so the value is not just the first one cached
	set_shader_value("paint", [4]f32{1, 0, 0, 1}, shader)
	testing.expect_value(t, draw_cover(shader, true), [4]u8{255, 0, 0, 255})

	// Back to the built-in: the plain white texture times the white tint
	testing.expect_value(t, draw_cover({}, true), [4]u8{255, 255, 255, 255})
}

@(test)
each_draw_reads_the_uniforms_it_was_queued_with :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return
	shader, loaded := load_shader_checked("solid")
	if !testing.expect(t, loaded, "testdata/shaders/solid.pc.hlsl should load") do return
	defer destroy_shader(shader)

	// Three quads in one camera: the left half green, the right half red, then the same red again on the right, which reuses
	// the red snapshot rather than keeping a third
	target := create_render_target({width = SIZE, height = SIZE})
	defer destroy_render_target(&target)
	render_target_start(&target, [4]f32{0, 0, 0, 1})
	camera_start(create_screen_camera(SIZE))
	set_shader(shader)
	half := [3]f32{SIZE / 2, SIZE, 1}
	set_shader_value("paint", [4]f32{0, 1, 0, 1}, shader)
	queue_render(mbi.sprite_mesh, calculate_model_matrix({-SIZE / 4, 0, 0}, linalg.QUATERNIONF32_IDENTITY, half), {1, 1, 1, 1}, .NONE, .NONE, {}, {0, 0, 1, 1}, 0)
	set_shader_value("paint", [4]f32{1, 0, 0, 1}, shader)
	queue_render(mbi.sprite_mesh, calculate_model_matrix({SIZE / 4, 0, 0}, linalg.QUATERNIONF32_IDENTITY, half), {1, 1, 1, 1}, .NONE, .NONE, {}, {0, 0, 1, 1}, 0)
	set_shader_value("paint", [4]f32{1, 0, 0, 1}, shader)
	queue_render(mbi.sprite_mesh, calculate_model_matrix({SIZE / 4, 0, 0}, linalg.QUATERNIONF32_IDENTITY, half), {1, 1, 1, 1}, .NONE, .NONE, {}, {0, 0, 1, 1}, 0)
	testing.expect_value(t, len(mbi.shader_values.snapshots), 2)
	set_shader({})
	camera_end()
	render_target_end()

	pixels := read_render_target_pixels(target, context.temp_allocator)
	pixel :: proc(pixels: []u8, x: int) -> [4]u8 {
		at := (SIZE / 2 * SIZE + x) * 4
		return {pixels[at], pixels[at + 1], pixels[at + 2], pixels[at + 3]}
	}
	testing.expect_value(t, pixel(pixels, SIZE / 4), [4]u8{0, 255, 0, 255})
	testing.expect_value(t, pixel(pixels, SIZE * 3 / 4), [4]u8{255, 0, 0, 255})
}

@(test)
a_shader_given_to_one_draw_does_not_change_the_state :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	shader, loaded := load_shader_checked("solid")
	if loaded == false do return
	defer destroy_shader(shader)
	set_shader_value("paint", [4]f32{0, 0, 1, 1}, shader)

	// The state is the built-in, so only the queued item carries the shader: this is how render_upscaled_target hands one over
	testing.expect_value(t, draw_cover(shader, false), [4]u8{0, 0, 255, 255})
	testing.expect(t, mbi.shader_state.current.data == nil, "queue_render with a shader must not set the state")
}

@(test)
a_game_shader_does_not_touch_the_built_ins_uniforms :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	shader, loaded := load_shader_checked("solid")
	if loaded == false do return
	defer destroy_shader(shader)

	// mesh.mbs declares no game uniform, so a name that only the game shader has is refused for the built-in. Its message
	// is what write_shader_value says, which the reflection tests cover; here the two blocks must be separate
	data := (^Shader_Data)(shader.data)
	// A block is its CPU copy, written into the frame's upload memory when drawn
	testing.expect(t, mbi.game_shadow == nil, "mesh.mbs has no game block, so a game shader's is not the built-in's")
	testing.expect_value(t, len(data.game_shadow), 16)
}

@(test)
a_missing_shader_is_not_loaded_and_says_so :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	_, loaded := load_shader_checked("no_such_shader")
	testing.expect(t, loaded == false, "a shader that is not in the assets must come back not loaded")
}

@(test)
the_pipeline_that_draws_a_mesh_follows_what_the_shader_has :: proc(t: ^testing.T) {
	// No GPU: the choice is made from what the shader declared and what the mesh is
	plain_mesh := Mesh{}
	lit_mesh := Mesh{lit = true}
	skinned_mesh := Mesh{lit = true, skinned = true}

	flat := Shader_Data{has_plain = true}
	flat_shader := Shader{data = &flat}
	testing.expect(t, choose_shader({mesh = plain_mesh, shader = flat_shader}) == &flat, "a plain shader draws a plain mesh")
	testing.expect(t, choose_shader({mesh = lit_mesh, shader = flat_shader}) == &flat, "a plain shader draws a lit mesh")
	testing.expect(t, choose_shader({mesh = skinned_mesh, shader = flat_shader}) == nil, "no skinned variant: the built-in draws a skinned mesh")

	needs_normal := Shader_Data{has_plain = true, reads_normal = true, has_skinned = true}
	normal_shader := Shader{data = &needs_normal}
	testing.expect(t, choose_shader({mesh = plain_mesh, shader = normal_shader}) == nil, "a shader that reads the normal cannot draw a mesh with none")
	testing.expect(t, choose_shader({mesh = lit_mesh, shader = normal_shader}) == &needs_normal, "it draws a lit one")
	testing.expect(t, choose_shader({mesh = skinned_mesh, shader = normal_shader}) == &needs_normal, "and a skinned one, since it has a variant")

	testing.expect(t, choose_shader({mesh = lit_mesh}) == nil, "no shader set: the built-in")
}

@(test)
the_queue_groups_items_by_shader_first :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)

	saved_items := mbi.opaque_items
	saved_transparent := mbi.transparent_items
	saved_screen := mbi.screen_pass
	defer {
		mbi.opaque_items = saved_items
		mbi.transparent_items = saved_transparent
		mbi.screen_pass = saved_screen
	}
	mbi.opaque_items = make([dynamic]Render_Item, context.temp_allocator)
	mbi.transparent_items = make([dynamic]Render_Item, context.temp_allocator)
	mbi.screen_pass = false

	// Two shaders that are only identities here; nothing dereferences them. Submitted as built-in, shader, built-in,
	// shader: a texture or mesh difference must not pull the two groups apart
	high := Shader{data = rawptr(uintptr(0x1000))}
	append(&mbi.opaque_items, Render_Item{shader = high}, Render_Item{}, Render_Item{shader = high}, Render_Item{})
	sort_render_queue()
	changes := 0
	for index in 1 ..< len(mbi.opaque_items) {
		if mbi.opaque_items[index].shader.data != mbi.opaque_items[index - 1].shader.data do changes += 1
	}
	testing.expect_value(t, changes, 1)
}

@(test)
the_sky_and_game_shaders_cost_nothing_until_a_game_asks :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	// Startup made the five built-in pipelines and nothing else: no sky shaders, no current game shader
	testing.expect(t, !mbi.skybox.gpu_ready, "the sky's programs are made by the first sky, not at startup")
	testing.expect(t, mbi.shader_state.current.data == nil)

	faces: [6][16][4]u8
	pointers: [6]rawptr
	for &face, index in faces do pointers[index] = &face
	sky := create_skybox_cubemap(pointers, 4)
	defer destroy_skybox(sky)
	testing.expect(t, mbi.skybox.gpu_ready && mbi.skybox.gpu_cubemap.gpu.fragment != nil, "the first sky makes them")
}

// ---------------------------------------------------------------------------
// The PSX shaders (optional/shaders/)
// ---------------------------------------------------------------------------

@(private = "file")
read_pixel :: proc(pixels: []u8, x, y: int) -> [4]u8 {
	offset := (y * SIZE + x) * 4
	return {pixels[offset], pixels[offset + 1], pixels[offset + 2], pixels[offset + 3]}
}

// How far a pixel is from what was worked out by hand, per channel: the target stores 8 bits and rounds
@(private = "file")
is_near :: proc(got, want: [4]u8, tolerance: int) -> bool {
	for channel in 0 ..< 4 {
		if abs(int(got[channel]) - int(want[channel])) > tolerance do return false
	}
	return true
}

@(test)
the_psx_picture_filter_dithers_reduces_colour_and_draws_scanlines :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device(OPTIONAL_ASSETS)
	defer stop_device(saved)
	if ok == false do return

	post, loaded := load_shader_checked("psx_post")
	testing.expect(t, loaded, "optional/shaders/psx_post.pc.hlsl should load")
	if loaded == false do return
	defer destroy_shader(post)

	// A flat mid grey, 0.502 in display space, in a target 16 pixels wide, sampled on a grid of 4 cells: each cell is 4 x 4 pixels
	source := create_render_target({width = SIZE, height = SIZE})
	defer destroy_render_target(&source)
	grey := math.pow(f32(0.502), 2.2) // 0.502 as the screen shows it; the filter works in display space
	render_target_start(&source, calculate_srgb_color({grey, grey, grey, 1})) // a clear colour is sRGB since P4, so the linear grey is encoded to reach the target unchanged
	render_target_end()

	destination := create_render_target({width = SIZE, height = SIZE})
	defer destroy_render_target(&destination)
	set_shader_value("grid", [2]f32{4, 4}, post)
	render_target_start(&destination, [4]f32{1, 0, 1, 1})
	camera_start(create_screen_camera(SIZE))
	model := calculate_model_matrix({0, 0, 0}, linalg.QUATERNIONF32_IDENTITY, {SIZE, SIZE, 1})
	queue_render(mbi.sprite_mesh, model, {1, 1, 1, 1}, .NONE, .NONE, source.texture, {0, 0, 1, 1}, 0, shader = post)
	camera_end()
	render_target_end()
	pixels := read_render_target_pixels(destination)
	defer delete(pixels)

	// Worked by hand from the shader's own steps, for 0.502 grey in display space. dither = bayer(x, y) / 16 - 0.5, then + dither * 2/31,
	// then rounded to five bits (n / 31), then darkened by 12% on every odd cell row:
	//   cell (0,0): bayer 0   -> 0.4697 -> 15/31 = 0.4839
	//   cell (1,0): bayer 8   -> 0.5020 -> 16/31 = 0.5161
	//   cell (0,1): bayer 12, odd row -> 0.5181 -> 16/31 * 0.88 = 0.4542
	//   cell (1,1): bayer 4 (-0.25), odd row -> 0.4859 -> 15/31 * 0.88 = 0.4258
	// The shader takes the result back to linear (gamma 2.2) and the target is sRGB, so what is read back is the sRGB
	// encode of display^2.2: within a step or two of the display value. The encode is the standard's, written here
	encode :: proc(display: f32) -> u8 {
		linear := math.pow(display, 2.2)
		encoded := 12.92 * linear if linear <= 0.0031308 else 1.055 * math.pow(linear, 1.0 / 2.4) - 0.055
		return u8(encoded * 255 + 0.5)
	}
	cases := [?]struct {
		x, y:   int,
		linear: f32,
	}{{1, 1, 15.0 / 31}, {5, 1, 16.0 / 31}, {1, 5, 16.0 / 31 * 0.88}, {5, 5, 15.0 / 31 * 0.88}}
	for entry in cases {
		want := encode(entry.linear)
		testing.expectf(t, is_near(read_pixel(pixels, entry.x, entry.y), {want, want, want, 255}, 1), "pixel (%d, %d): got %v, want %d", entry.x, entry.y, read_pixel(pixels, entry.x, entry.y), want)
	}

	// The pixels inside a cell are the same: it is coarse pixels, not a smooth gradient
	testing.expect_value(t, read_pixel(pixels, 0, 0), read_pixel(pixels, 3, 3))
}

// A lit quad, `size` on a side, facing the camera
@(private = "file")
create_lit_quad :: proc(size: [2]f32) -> Mesh {
	half := size / 2
	white := [4]f32{1, 1, 1, 1}
	vertices := [4]Lit_Vertex {
		{vertex = {position = {-half.x, -half.y, 0}, uv = {0, 1}, color = white}, normal = {0, 0, 1}},
		{vertex = {position = {half.x, -half.y, 0}, uv = {1, 1}, color = white}, normal = {0, 0, 1}},
		{vertex = {position = {half.x, half.y, 0}, uv = {1, 0}, color = white}, normal = {0, 0, 1}},
		{vertex = {position = {-half.x, half.y, 0}, uv = {0, 0}, color = white}, normal = {0, 0, 1}},
	}
	indices := [6]u16{0, 1, 2, 0, 2, 3}
	return create_lit_mesh(vertices[:], indices[:])
}

// The middle pixel of a lit quad drawn with `shader` and the grid set, on a blue background. Lighting is off, so the lit
// shader paints the surface black, plus what `material` gives off: black is the quad, blue is the background
@(private = "file")
draw_lit_quad :: proc(shader: Shader, size: [2]f32, material := Material{}) -> [4]u8 {
	target := create_render_target({width = SIZE, height = SIZE})
	defer destroy_render_target(&target)
	mesh := create_lit_quad(size)
	defer destroy_mesh(mesh)

	render_target_start(&target, [4]f32{0, 0, 1, 1})
	camera_start(create_screen_camera(SIZE))
	set_shader(shader)
	queue_render(mesh, linalg.MATRIX4F32_IDENTITY, {1, 1, 1, 1}, .NONE, .NONE, {}, {0, 0, 1, 1}, 0, material)
	set_shader({})
	camera_end()
	render_target_end()

	pixels := read_render_target_pixels(target)
	defer delete(pixels)
	return read_pixel(pixels, SIZE / 2, SIZE / 2)
}

@(test)
the_psx_mesh_shader_snaps_vertices_to_its_grid :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device(OPTIONAL_ASSETS)
	defer stop_device(saved)
	if ok == false do return

	psx, loaded := load_shader_checked("psx")
	testing.expect(t, loaded, "optional/shaders/psx.pc.hlsl should load")
	if loaded == false do return
	defer destroy_shader(psx)
	testing.expect(t, (^Shader_Data)(psx.data).has_skinned, "psx_skinned.pc.hlsl sits beside psx and is loaded with it")

	// A quad 1.6 pixels wide centred on the middle of a 16 pixel target, so it covers the pixel centres 7.5 and 8.5. On a grid
	// of 8 cells (2 pixels each) both its edges, at 7.2 and 8.8, round to the same cell corner (8), so the quad has no width and
	// nothing is drawn; on a fine grid it is where it should be. The blue background means the snap ran
	set_shader_value("psx_grid", [2]f32{8, 8}, psx)
	testing.expect_value(t, draw_lit_quad(psx, {1.6, 1.6}), [4]u8{0, 0, 255, 255})

	// Each axis on its own: a quad narrow in x but tall collapses only if x is snapped, and the other way round for y
	testing.expect_value(t, draw_lit_quad(psx, {1.6, 6}), [4]u8{0, 0, 255, 255})
	testing.expect_value(t, draw_lit_quad(psx, {6, 1.6}), [4]u8{0, 0, 255, 255})

	set_shader_value("psx_grid", [2]f32{320, 240}, psx)
	testing.expect_value(t, draw_lit_quad(psx, {1.6, 1.6}), [4]u8{0, 0, 0, 255})

	// Zero reads as 320 x 240 and not as "no cells", which would divide by zero
	set_shader_value("psx_grid", [2]f32{0, 0}, psx)
	testing.expect_value(t, draw_lit_quad(psx, {1.6, 1.6}), [4]u8{0, 0, 0, 255})
}

@(test)
the_psx_picture_filter_without_dither_is_flat_coarse_pixels :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device(OPTIONAL_ASSETS)
	defer stop_device(saved)
	if ok == false do return

	post, loaded := load_shader_checked("psx_no_dither_post")
	testing.expect(t, loaded, "optional/shaders/psx_no_dither_post.pc.* should load")
	if loaded == false do return
	defer destroy_shader(post)

	// 0.502 in display space on the left half and black on the right, split at 7 pixels of 16: inside the second of 4 cells, whose
	// centre is at 6, so the whole cell is grey
	source := create_render_target({width = SIZE, height = SIZE})
	defer destroy_render_target(&source)
	linear := math.pow(f32(0.502), 2.2)
	render_target_start(&source, [4]f32{0, 0, 0, 1})
	camera_start(create_screen_camera(SIZE))
	left := calculate_model_matrix({-4.5, 0, 0}, linalg.QUATERNIONF32_IDENTITY, {7, SIZE, 1})
	queue_render(mbi.sprite_mesh, left, calculate_srgb_color({linear, linear, linear, 1}), .NONE, .NONE, {}, {0, 0, 1, 1}, 0)
	camera_end()
	render_target_end()

	destination := create_render_target({width = SIZE, height = SIZE})
	defer destroy_render_target(&destination)
	set_shader_value("grid", [2]f32{4, 4}, post)

	// By hand from the shader's steps: grey * 1.25 = 0.6275, half way to its curve (3c^2 - 2c^3 = 0.6871) = 0.6573. A brightness of 2 is
	// the square root first: 0.7085 * 1.25 = 0.8857, curve 0.9637, half way 0.9247. No brightness set is a zero, which leaves it be
	cases := [?]struct {
		brightness: f32,
		display:    f32,
	}{{0, 0.6573}, {1, 0.6573}, {2, 0.9247}}
	for entry in cases {
		if entry.brightness > 0 do set_shader_value("brightness", entry.brightness, post)
		render_target_start(&destination, [4]f32{1, 0, 1, 1})
		camera_start(create_screen_camera(SIZE))
		model := calculate_model_matrix({0, 0, 0}, linalg.QUATERNIONF32_IDENTITY, {SIZE, SIZE, 1})
		queue_render(mbi.sprite_mesh, model, {1, 1, 1, 1}, .NONE, .NONE, source.texture, {0, 0, 1, 1}, 0, shader = post)
		camera_end()
		render_target_end()
		pixels := read_render_target_pixels(destination)
		defer delete(pixels)

		shown := calculate_srgb_color({math.pow(entry.display, 2.2), 0, 0, 1}).r
		want := u8(shown * 255 + 0.5)
		for y in 0 ..< int(SIZE) do for x in 0 ..< int(SIZE) {
			expected := [4]u8{want, want, want, 255} if x < 8 else [4]u8{0, 0, 0, 255} // every pixel alike: no dots and no lines
			got := read_pixel(pixels, x, y)
			testing.expectf(t, is_near(got, expected, 2), "brightness %v, pixel (%d, %d): got %v, want %v", entry.brightness, x, y, got, expected)
		}
	}
}

@(test)
the_psx_mesh_shader_without_dither_snaps_and_glows :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device(OPTIONAL_ASSETS)
	defer stop_device(saved)
	if ok == false do return

	psx, loaded := load_shader_checked("psx_no_dither")
	testing.expect(t, loaded, "optional/shaders/psx_no_dither.pc.* should load")
	if loaded == false do return
	defer destroy_shader(psx)
	testing.expect(t, (^Shader_Data)(psx.data).has_skinned, "psx_no_dither_skinned.pc.* sits beside psx_no_dither and is loaded with it")

	// The same quad as the psx test's: no width on a grid of 8, and there on a fine one
	set_shader_value("psx_grid", [2]f32{8, 8}, psx)
	testing.expect_value(t, draw_lit_quad(psx, {1.6, 1.6}), [4]u8{0, 0, 255, 255})
	set_shader_value("psx_grid", [2]f32{320, 240}, psx)
	testing.expect_value(t, draw_lit_quad(psx, {1.6, 1.6}), [4]u8{0, 0, 0, 255})

	// What psx leaves out: the light a material gives off, and the fog over it. Neither is worked out with lighting off
	set_lighting({enabled = true})
	defer set_lighting({})
	glowing := Material{emissive = {0, 1, 0}}
	testing.expect_value(t, draw_lit_quad(psx, {8, 8}, glowing), [4]u8{0, 255, 0, 255})
	set_lighting({enabled = true, fog = {enabled = true, color = {1, 0, 0, 1}, start = 0, end = 0.001}})
	testing.expect_value(t, draw_lit_quad(psx, {8, 8}, glowing), [4]u8{255, 0, 0, 255})
}

/*
	mtoon.mbs through render_model, so what a part's Toon_Material says reaches the shader: a quad facing +Z under suns shining straight, at a
	slant and from behind. Every want is one of the part's two colours whole, never something between, which is what makes it toon
*/
@(test)
the_toon_shader_draws_a_part_in_its_lit_or_its_shade_colour :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device(OPTIONAL_ASSETS)
	defer stop_device(saved)
	if ok == false do return
	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved_lighting := mbi.lighting
	defer mbi.lighting = saved_lighting

	toon, loaded := load_shader_checked("mtoon")
	testing.expect(t, loaded, "optional/shaders/mtoon should load")
	if loaded == false do return
	defer destroy_shader(toon)
	testing.expect(t, (^Shader_Data)(toon.data).has_skinned && (^Shader_Data)(toon.data).reads_toon, "mtoon_skinned is loaded with it, and both ask for the toon values")

	target := create_render_target({width = SIZE, height = SIZE})
	defer destroy_render_target(&target)
	half := [4]u8{128, 128, 128, 255}
	grey := create_texture_from_pixels(&half, 1, 1, .POINT)
	defer destroy_texture(grey)
	parts := [1]Model_Part{{mesh = create_lit_quad({SIZE, SIZE}), color = {0.8, 0.6, 0.4, 1}}}
	defer destroy_mesh(parts[0].mesh)

	Case :: struct {
		label:string,
		toon:Maybe(Toon_Material),
		suns:[]Light,
		ambient, tint:[4]f32,
		want:[4]u8,
	}
	white, none := [4]f32{1, 1, 1, 1}, [4]f32{0, 0, 0, 1}
	plain := Toon_Material{shade_color = {0.2, 0.4, 0.6}, toony = 0.9}
	shifted, textured := plain, plain
	shifted.shift = 0.71
	textured.shade_texture = grey
	facing := create_directional_light({0, 0, -1})
	slanted := create_directional_light({0.954, 0, 0.3}) // from behind, 17 degrees past the edge: a light sum of 0
	behind := create_directional_light({0, 0, 1})
	lit, shade := [4]u8{204, 153, 102, 255}, [4]u8{51, 102, 153, 255}
	cases := []Case {
		{"facing the sun", plain, {facing}, none, white, lit},
		{"turned from it", plain, {slanted}, none, white, shade},
		{"turned from it with the edge moved", shifted, {slanted}, none, white, lit},
		{"two suns behind, of which one shades", plain, {behind, behind}, none, white, shade},
		{"sun and ambient past full", plain, {facing}, white, white, lit},
		{"no light at all", plain, {}, none, white, {0, 0, 0, 255}},
		// sRGB 0.6 through a texture of 128: 0.3185 * 0.2159 in linear light is 0.0688, sRGB 0.29
		{"a shade texture", textured, {behind}, none, white, {20, 47, 74, 255}},
		// The tint reaches the shade too: a tint of 0.5 is 0.2140 in linear light
		{"tinted in the shade", plain, {behind}, none, {0.5, 0.5, 0.5, 1}, {20, 47, 74, 255}},
		// A part with no settings is shaded with the default's colour times its own
		{"no toon settings, facing", nil, {facing}, none, white, lit},
		{"no toon settings, turned", nil, {behind}, none, white, {161, 113, 83, 255}},
	}
	for entry in cases {
		set_lights(entry.suns)
		set_lighting({enabled = true, ambient = entry.ambient})
		parts[0].toon = entry.toon
		render_target_start(&target, [4]f32{0, 0, 0, 1})
		camera_start(create_screen_camera(SIZE))
		set_shader(toon)
		render_model(Model{parts = parts[:]}, create_transform([3]f32{0, 0, 0}), entry.tint)
		set_shader({})
		camera_end()
		render_target_end()
		got := read_pixel(read_render_target_pixels(target, context.temp_allocator), SIZE / 2, SIZE / 2)
		testing.expectf(t, is_near(got, entry.want, 2), "%s: %v, not %v", entry.label, got, entry.want)
	}
}

/*
	The rim, the matcap and the outline, on a ball 8 units across in a picture 16 high, with the sun straight behind the eye. A row through its
	middle is measured: the ball is pixels 4 to 11, and a line 2 units wide the two on each side of it
*/
@(test)
the_toon_shader_draws_a_rim_and_an_outline :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device(OPTIONAL_ASSETS)
	defer stop_device(saved)
	if ok == false do return
	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved_lighting := mbi.lighting
	defer mbi.lighting = saved_lighting
	toon, loaded := load_shader_checked("mtoon")
	if testing.expect(t, loaded, "optional/shaders/mtoon should load") == false do return
	defer destroy_shader(toon)

	target := create_render_target({width = SIZE, height = SIZE})
	defer destroy_render_target(&target)
	black, grey := [4]u8{0, 0, 0, 255}, [4]u8{128, 128, 128, 255}
	black_texture, grey_texture := create_texture_from_pixels(&black, 1, 1, .POINT), create_texture_from_pixels(&grey, 1, 1, .POINT)
	defer destroy_texture(black_texture)
	defer destroy_texture(grey_texture)
	ball := create_sphere_model(4)
	defer destroy_model(ball)
	ball.parts[0].color = {0, 0, 0.4, 1}
	straight := Camera{position = {0, 0, 20}, target = {0, 0, 0}, up = {0, 1, 0}, view_height = 16, near = 0.1, far = 100, zoom = 1, projection = .ORTHOGRAPHIC}
	// Far enough off that the ball is still about 8 pixels of 16, and a share of the height is still 2 of them
	narrow := create_camera_3d({0, 0, 200}, {0, 0, 0}, math.to_degrees(2 * math.atan(f32(8.0 / 200))))

	Case :: struct {
		label:string,
		toon:Toon_Material,
		camera:Camera,
		sun:bool,
		tint:[4]f32,
		outside, edge, middle:[4]u8, // pixels 2, 4 and 8 of the row
	}
	white, sky := [4]f32{1, 1, 1, 1}, [4]u8{0, 255, 0, 255}
	body, line, red := [4]u8{0, 0, 102, 255}, [4]u8{204, 0, 102, 255}, [4]f32{1, 0, 0, 1}
	base := Toon_Material{shade_color = {0, 0, 0}, toony = 0.9, shift = 0.9} // lit all over
	world, screen, masked, hollow, glowing, dimmed, sheen := base, base, base, base, base, base, base
	world.outline = {mode = .WORLD, width = 2, color = {0.8, 0, 0.4}}
	screen.outline = {mode = .SCREEN, width = 0.125, color = {0.8, 0, 0.4}}
	masked.outline = {mode = .WORLD, width = 2, color = {0.8, 0, 0.4}, width_texture = black_texture}
	hollow.outline = {mode = .WORLD, width = 2, color = {1, 1, 1}, lighting = 1}
	glowing.rim = {color = {0.5, 0, 0}, power = 100, lift = 0.6}
	dimmed.rim = {color = {0.5, 0, 0}, power = 100, lift = 0.6, lighting = 1}
	sheen.rim = {matcap_color = {1, 0, 0}, matcap_texture = grey_texture}
	cases := []Case {
		{"neither", base, straight, true, white, sky, body, body},
		{"a line 2 units wide", world, straight, true, white, line, body, body},
		{"the same as a share of the height", screen, straight, true, white, line, body, body},
		{"the same share, in perspective", screen, narrow, true, white, line, body, body},
		{"no width where the texture is black", masked, straight, true, white, sky, body, body},
		{"a line in the surface's own colour", hollow, straight, true, white, body, body, body},
		{"a tinted line", world, straight, true, red, {204, 0, 0, 255}, {0, 0, 0, 255}, {0, 0, 0, 255}},
		{"a rim that keeps to the edge", glowing, straight, true, white, sky, {128, 0, 102, 255}, body},
		{"a rim that shines in the dark", glowing, straight, false, white, sky, {128, 0, 0, 255}, {0, 0, 0, 255}},
		{"a rim the lights dim", dimmed, straight, false, white, sky, {0, 0, 0, 255}, {0, 0, 0, 255}},
		{"a matcap", sheen, straight, true, white, sky, {128, 0, 102, 255}, {128, 0, 102, 255}},
	}
	for entry in cases {
		set_lights({create_directional_light({0, 0, -1})} if entry.sun else {})
		set_lighting({enabled = true})
		ball.parts[0].toon = entry.toon
		render_target_start(&target, [4]f32{0, 1, 0, 1})
		camera_start(entry.camera)
		set_shader(toon)
		render_model(ball, create_transform([3]f32{0, 0, 0}), entry.tint)
		set_shader({})
		camera_end()
		render_target_end()
		pixels := read_render_target_pixels(target, context.temp_allocator)
		columns, names := [3]int{2, 4, 8}, [3]string{"outside", "edge", "middle"}
		for want, index in ([3][4]u8{entry.outside, entry.edge, entry.middle}) {
			got := read_pixel(pixels, columns[index], SIZE / 2)
			testing.expectf(t, is_near(got, want, 2), "%s, %s: %v, not %v", entry.label, names[index], got, want)
		}
	}

	// Which draws have one queued at all: a see-through part would show the shell through it, and with no depth test it would be on top
	ball.parts[0].toon = world
	Queued :: struct {
		label:string,
		tint:[4]f32,
		blend:Maybe(Blend_Mode),
		depth:Maybe(Depth_Mode),
		want:int,
	}
	saved_draw_state := mbi.draw_state
	defer mbi.draw_state = saved_draw_state
	queued := []Queued {
		{"an opaque part", white, nil, nil, 1},
		{"a see-through tint", {1, 1, 1, 0.5}, nil, nil, 0},
		{"a forced blend", white, .ADDITIVE, nil, 0},
		{"no depth test", white, nil, .DISABLED, 0},
	}
	for entry in queued {
		render_target_start(&target, [4]f32{0, 1, 0, 1})
		camera_start(straight)
		mbi.draw_state.blend, mbi.draw_state.depth = entry.blend, entry.depth
		set_shader(toon)
		render_model(ball, create_transform([3]f32{0, 0, 0}), entry.tint)
		outlines := 0
		for item in mbi.opaque_items do if item.is_outline do outlines += 1
		for item in mbi.transparent_items do if item.is_outline do outlines += 1
		testing.expectf(t, outlines == entry.want, "%s: %d outlines, not %d", entry.label, outlines, entry.want)
		set_shader({})
		mbi.draw_state = saved_draw_state
		camera_end()
		render_target_end()
	}
}
