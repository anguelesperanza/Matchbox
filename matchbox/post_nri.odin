#+build windows, linux:android

package matchbox

/*
	PC's post-processing (post.odin says what it is for). Built from what a game has: render targets, render_upscaled_target and three
	engine shaders loaded as game shaders are (post_bloom_down, post_bloom_up, post_composite in matchbox/shaders), so their values and
	the bloom texture reach them through set_shader_value and set_shader_texture. Bloom halves the scene into RGBA16F levels, the first
	pass keeping only what is over the threshold, then walks back up adding each level, blurred, onto the one above; the composite adds
	the top level to the scene, tonemaps and grades. The levels and shaders are made the first time they are needed and kept, the levels
	made again when the scene's size or the level count changes
*/

/*What the post pass keeps between frames, in mbi.post_state*/
@(private)
Post_State :: struct {
	down:Shader,
	up:Shader,
	composite:Shader,
	levels:[MAX_BLOOM_LEVELS]Render_Target,
	level_count:int,
	scene_size:[2]i32, // the scene the levels were made for
}

/*
	render_post_processed_target draws `target` to the screen in `fit`, as render_upscaled_target does, with `settings`' bloom, tonemap
	and grade (post.odin). Before anything else is drawn to the screen, as its bloom draws render targets of its own; outside
	camera_start. Bloom and grade both off is render_upscaled_target with the tonemap
*/
render_post_processed_target :: proc(target:Render_Target, settings:Post_Settings, fit := Fit_Mode.FIT, tint := [4]f32{1, 1, 1, 1}) {
	ensure(mbi.camera_active == false, "render_post_processed_target was called inside camera_start")
	ensure(mbi.render_target_state.is_active == false, "render_post_processed_target draws to the screen: call it after render_target_end")
	ensure(target.width > 0, "The render target was never created")
	state := &mbi.post_state
	create_post_shaders()
	filled := calculate_post_settings(settings)

	bloom_on := filled.bloom.enabled
	if bloom_on {
		prepare_bloom_levels(state, {target.width, target.height}, filled.bloom.levels)
		bloom_on = state.level_count > 0
	}
	if bloom_on do render_bloom_levels(state, target, filled.bloom)

	composite := state.composite
	tonemap := filled.tonemap if filled.tonemap != .POST else .NONE
	bloom_values := [4]f32{0, 0, 0, f32(int(tonemap))}
	if bloom_on {
		top := state.levels[0]
		bloom_values.xyz = {filled.bloom.intensity, 1 / f32(top.width), 1 / f32(top.height)}
		set_shader_texture("bloom", top.texture, composite)
	} else {
		set_shader_texture("bloom", {}, composite)
	}
	grade := filled.grade
	set_shader_value("bloom_values", bloom_values, composite)
	set_shader_value("lift", [4]f32{grade.lift.r, grade.lift.g, grade.lift.b, 1 if grade.enabled else 0}, composite)
	set_shader_value("gamma", [4]f32{grade.gamma.r, grade.gamma.g, grade.gamma.b, 0}, composite)
	set_shader_value("gain", [4]f32{grade.gain.r, grade.gain.g, grade.gain.b, 0}, composite)
	set_shader_value("look", [4]f32{grade.contrast, grade.saturation, 0, 0}, composite)
	render_upscaled_target(target, fit, tint, composite)
}

/*
	Down: each level the four-texel average of the one above, the first thresholded. Up: from the smallest, each level blurred and
	added onto the one above it, times the scatter, so the top level ends up holding every width of glow
*/
@(private = "file")
render_bloom_levels :: proc(state:^Post_State, target:Render_Target, bloom:Bloom_Settings) {
	saved_blend := mbi.draw_state.blend
	defer mbi.draw_state.blend = saved_blend
	set_blend_mode(nil)

	source := target
	for index in 0 ..< state.level_count {
		set_shader_value("source", [4]f32{1 / f32(source.width), 1 / f32(source.height), bloom.threshold, bloom.knee}, state.down)
		set_shader_value("prefilter", f32(1 if index == 0 else 0), state.down)
		render_target_start(&state.levels[index], [4]f32{0, 0, 0, 1})
		render_upscaled_target(source, .STRETCH, shader = state.down)
		render_target_end()
		source = state.levels[index]
	}

	set_blend_mode(.ADDITIVE)
	for index := state.level_count - 1; index >= 1; index -= 1 {
		lower := state.levels[index]
		set_shader_value("source", [4]f32{1 / f32(lower.width), 1 / f32(lower.height), bloom.scatter, 0}, state.up)
		render_target_start(&state.levels[index - 1], nil) // kept: the level's own share stays under what is added
		render_upscaled_target(lower, .STRETCH, shader = state.up)
		render_target_end()
	}
}

/*The bloom levels for a scene this size, made again only when the size or the count changed*/
@(private = "file")
prepare_bloom_levels :: proc(state:^Post_State, scene:[2]i32, levels:int) {
	sizes, count := calculate_bloom_level_sizes(scene, levels)
	if state.scene_size == scene && state.level_count == count do return
	destroy_bloom_levels(state)
	for index in 0 ..< count {
		// LINEAR, so the up pass's tent reads between texels; float, so above-white light keeps its strength all the way down
		state.levels[index] = create_render_target({width = sizes[index].x, height = sizes[index].y, filter = .LINEAR, no_depth = true, format = .RGBA16F})
	}
	state.level_count = count
	state.scene_size = scene
}

@(private = "file")
destroy_bloom_levels :: proc(state:^Post_State) {
	for index in 0 ..< state.level_count do destroy_render_target(&state.levels[index])
	state.level_count = 0
	state.scene_size = {}
}

/*The three shaders, from the bytecode for the graphics API in use, the first time a post pass is drawn*/
@(private = "file")
create_post_shaders :: proc() {
	state := &mbi.post_state
	if state.composite.data != nil do return
	format := get_gpu_bytecode_format()
	down := [3][]u8{#load("shaders/post_bloom_down.pc.dxil"), #load("shaders/post_bloom_down.pc.dxbc"), #load("shaders/post_bloom_down.pc.spv")}
	up := [3][]u8{#load("shaders/post_bloom_up.pc.dxil"), #load("shaders/post_bloom_up.pc.dxbc"), #load("shaders/post_bloom_up.pc.spv")}
	composite := [3][]u8{#load("shaders/post_composite.pc.dxil"), #load("shaders/post_composite.pc.dxbc"), #load("shaders/post_composite.pc.spv")}
	state.down = create_built_in_shader("post_bloom_down", #load("shaders/post_bloom_down.pc.refl", string), down[format - 1])
	state.up = create_built_in_shader("post_bloom_up", #load("shaders/post_bloom_up.pc.refl", string), up[format - 1])
	state.composite = create_built_in_shader("post_composite", #load("shaders/post_composite.pc.refl", string), composite[format - 1])
}

/*Frees the post pass's targets and shaders, before the device goes: shutdown and the tests' stop_test_gpu*/
@(private)
destroy_post_state :: proc() {
	state := &mbi.post_state
	destroy_bloom_levels(state)
	destroy_shader(state.down)
	destroy_shader(state.up)
	destroy_shader(state.composite)
	state^ = {}
}
