#+build windows

package matchbox

/*
	Render
	======
	Handles the rendering

	PC, through NRI (gpu_windows.odin and the gpu_*_windows.odin beside it), on D3D12, Vulkan or D3D11. Everything
	drawn is 3D; 2D is an orthographic camera.

	Drawing is queued: render_mesh (and render_sprite / the shapes) only record
	a Render_Item between camera_start and camera_end. camera_end sorts the queue
	and issues the draw calls. See render_plan.md.
*/

import "core:mem"

import nri "nri"

Frame_Constants :: struct {
	view_projection:matrix[4,4]f32,
	time:f32, // seconds; the shader language's frame.time. Not filled in yet, so it is 0
	_pad:[3]f32, // HLSL starts a matrix on a whole row of 16 bytes
	view:matrix[4,4]f32, // the camera's view alone: a lit shader's eye space, where the lights block's directions are
}

Render_Constants :: struct {
	model:matrix[4,4]f32,
	tint:[4]f32,
	uv_rectangle:[4]f32, // matched to mesh.mbs by name: renaming it means regenerating every shader, the Vita .gxp included
	alpha_cutoff:f32,
	shininess:f32, // the part's material, read by the light built-ins (G2 L3); zero until lighting fills it (L6)
	specular_strength:f32,
	_pad:[1]f32,
	emissive:[4]f32, // the material's, linear; read by light_emissive (mbsc's lighting.odin), PC only
}

// HLSL constant buffers are a multiple of 16 bytes
#assert(size_of(Frame_Constants) % 16 == 0)
#assert(size_of(Render_Constants) % 16 == 0)
#assert(size_of(Lights_Block) % 16 == 0)

/*
	One compiled shader and what it reads. PC has three, as the handhelds do: mbi.pipeline (mesh.mbs),
	mbi.lit_pipeline (mesh_lit.mbs, per pixel) and mbi.vertex_lit_pipeline (mesh_vertex_lit.mbs, per vertex).
	Each binds the blocks its reflection lists, so the unlit shader never sees the lights block it doesn't declare
*/
Render_Pipeline :: struct {
	reflection:Shader_Reflection, // where everything the shader needs is bound, from its .pc.refl
	gpu:Gpu_Program, // its bytecode for the API in use (gpu_draw_windows.odin)
}

// linalg builds OpenGL clip space (depth -1..1); D3D wants 0..1: z_new = 0.5 * z + 0.5 * w
GL_TO_D3D_DEPTH :: matrix[4, 4]f32 {
	1, 0, 0,   0,
	0, 1, 0,   0,
	0, 0, 0.5, 0.5,
	0, 0, 0,   1,
}

// Geometry on the GPU. `create_mesh` makes one, `destroy_mesh` frees it.
Mesh :: struct {
	gpu_vertex_buffer:^nri.Buffer,
	gpu_index_buffer:^nri.Buffer,
	index_count:u32,
	lit:bool, // made by create_lit_mesh: Lit_Vertex, 48 bytes a vertex, with normals
	skinned:bool, // made by create_skinned_mesh: Skinned_Vertex, 56 bytes a vertex, with joints and weights (also lit)
	lines:bool, // drawn as a line list, one pixel wide, not as triangles (create_line_mesh)
}

/*Copies vertices and indices to the GPU. The slices can be freed afterwards*/
create_mesh :: proc(vertices:[]Vertex, indices:[]u16) -> (mesh:Mesh) {
	decoded := make([]Vertex, len(vertices), context.temp_allocator)
	for vertex, index in vertices do decoded[index] = {position = vertex.position, uv = vertex.uv, color = calculate_linear_color(vertex.color)}
	return create_mesh_from_bytes(mem.slice_to_bytes(decoded), len(decoded), indices)
}

/*Copies two or more vertices and their indices to the GPU as a line list, each pair of indices one line*/
create_line_mesh :: proc(vertices:[]Vertex, indices:[]u16) -> (mesh:Mesh) {
	mesh = create_mesh(vertices, indices)
	mesh.lines = true
	return
}

/*Copies vertices with normals and indices to the GPU, for a model part. The slices can be freed afterwards*/
create_lit_mesh :: proc(vertices:[]Lit_Vertex, indices:[]u16) -> (mesh:Mesh) {
	decoded := make([]Lit_Vertex, len(vertices), context.temp_allocator)
	for vertex, index in vertices {
		decoded[index] = vertex
		decoded[index].color = calculate_linear_color(vertex.color)
	}
	return create_lit_mesh_from_linear(decoded, indices)
}

/*Copies skinned vertices and indices to the GPU, for a skinned model part. The slices can be freed afterwards*/
create_skinned_mesh :: proc(vertices:[]Skinned_Vertex, indices:[]u16) -> (mesh:Mesh) {
	decoded := make([]Skinned_Vertex, len(vertices), context.temp_allocator)
	for vertex, index in vertices {
		decoded[index] = vertex
		decoded[index].color = calculate_linear_color(vertex.color)
	}
	return create_skinned_mesh_from_linear(decoded, indices)
}

// create_lit_mesh without the sRGB decode, for glTF's vertex colours, which the spec makes linear already
@(private)
create_lit_mesh_from_linear :: proc(vertices:[]Lit_Vertex, indices:[]u16) -> (mesh:Mesh) {
	mesh = create_mesh_from_bytes(mem.slice_to_bytes(vertices), len(vertices), indices)
	mesh.lit = true
	return
}

// create_skinned_mesh without the sRGB decode, as create_lit_mesh_from_linear
@(private)
create_skinned_mesh_from_linear :: proc(vertices:[]Skinned_Vertex, indices:[]u16) -> (mesh:Mesh) {
	mesh = create_mesh_from_bytes(mem.slice_to_bytes(vertices), len(vertices), indices)
	mesh.lit = true
	mesh.skinned = true
	return
}


/*The three kinds of mesh differ only in how many bytes a vertex has; the buffers are made the same way*/
@(private = "file")
create_mesh_from_bytes :: proc(vertex_bytes:[]u8, vertex_count:int, indices:[]u16) -> (mesh:Mesh) {
	assert(vertex_count > 0 && len(indices) > 0, "A mesh needs vertices and indices")
	assert(vertex_count <= 65536, "A mesh with 16-bit indices can have at most 65536 vertices")
	return create_gpu_mesh(vertex_bytes, indices)
}

destroy_mesh :: proc(mesh:Mesh) {
	destroy_gpu_mesh(mesh)
}

/*What render.odin's sort groups opaque items by: the texture, then the mesh, so the same
GPU objects are bound back to back*/
@(private)
calculate_render_item_sort_key :: proc(item:Render_Item) -> [2]uintptr {
	return {uintptr(item.texture.gpu_view), uintptr(item.mesh.gpu_vertex_buffer)}
}

/*Issues the draw call for one queued item. The render state is already set*/
@(private)
render_item :: proc(item:Render_Item) {
	render_gpu_item(item)
}

/*
	Which shader draws `item`, on either path: a built-in by its mesh and the lighting, unless a game shader has a
	variant for it, which is then returned in `custom` too
*/
@(private)
choose_render_pipeline :: proc(item:Render_Item) -> (pipeline:^Render_Pipeline, custom:^Shader_Data) {
	// A lit mesh is shaded only while lighting is on. Off, it goes through the unlit shader like everything else,
	// as models drew before lighting existed: a Lit_Vertex starts with a whole Vertex, so the unlit input layout
	// reads it unchanged with the longer stride. A separate switch rather than "lit when there are lights", so a
	// scene whose lights are all removed goes dark instead of flipping back to unlit (light.odin)
	pipeline = &mbi.pipeline
	if item.mesh.skinned {
		// A skinned mesh is never unlit-shaded by the plain shader (it would draw the bind pose): lighting off picks the
		// skinned unlit one, and per-vertex lighting is drawn per pixel (see Backend_State)
		pipeline = &mbi.skinned_lit_pipeline if mbi.lighting.settings.enabled else &mbi.skinned_pipeline
	} else if item.mesh.lit && mbi.lighting.settings.enabled {
		switch get_lighting_mode(item.material) {
		case .PER_PIXEL:  pipeline = &mbi.lit_pipeline
		case .PER_VERTEX: pipeline = &mbi.vertex_lit_pipeline
		}
	}

	// A game shader replaces the built-in for the meshes it has a pipeline for (shader_windows.odin)
	if custom = choose_shader(item); custom != nil {
		pipeline = &custom.skinned if item.mesh.skinned else &custom.plain
	}
	return
}

/*Picks the depth, blend and cull of the draws that follow: they are part of the pipeline render_gpu_item chooses*/
@(private)
set_render_state :: proc(depth:Depth_Mode, blend:Blend_Mode, cull:Cull_Mode) {
	mbi.gpu.draw.depth, mbi.gpu.draw.blend, mbi.gpu.draw.cull = depth, blend, cull
}

/*Sets the combined view * projection matrix used by everything drawn until it is called again*/
@(private)
set_frame_constants :: proc(view_projection:matrix[4, 4]f32, view:matrix[4, 4]f32) {
	constants := Frame_Constants{view_projection = view_projection, time = f32(get_time()), view = view}
	if mbi.gpu.recording.active do mbi.gpu.draw.constants[.FRAME] = write_gpu_constants(&constants, size_of(Frame_Constants))
}

/*
	Fills the lights block for the camera being drawn: the lights' directions are in eye space, so they change with
	the view, once per camera rather than once per frame
*/
@(private)
set_lights_constants :: proc() {
	if !mbi.gpu.recording.active do return
	// A lit game shader still reads the block with lighting off, and only what was written this frame is bound, so an
	// empty block is written: no lights, so its loops run no turns and no shadow is looked up
	block:Lights_Block
	if mbi.lighting.settings.enabled {
		block = calculate_lights_block(mbi.lighting, mbi.view)
		// A screen pass draws no shadow atlas (render_shadow_map), so a lit mesh in one is not shadowed by whatever the last world camera left
		if mbi.screen_pass do for &light in block.shadow_light do light = {-1, 0, 0, 0}
		set_occlusion_rows(&block)
	}
	mbi.gpu.draw.constants[.LIGHTS] = write_gpu_constants(&block, size_of(Lights_Block))
}

/*Only the 3DS measures the GPU's time (render_3ds_freestanding_arm32.odin); the PC answers {0, 0}*/
get_gpu_times :: proc() -> [2]f32 {
	return {}
}

/*Starts a frame. Call once per frame before drawing anything*/
render_start :: proc() {
	begin_gpu_frame()
	begin_internal_frame() // a game with set_internal_resolution on draws into its target from here
}

/*Renders final output -- Present all the gathered data this frame to the screen*/
render_end :: proc() {
	ensure(mbi.camera_active == false, "camera_end was not called before render_end")
	ensure(mbi.render_target_state.is_active == false || mbi.render_target_state.internal_frame, "render_target_end was not called before render_end")
	end_internal_frame()
	end_gpu_frame()
}

/*
	Smooths the edges of everything drawn to the window: `samples` is 2, 4 or 8, and 1 turns it off (how a window starts).
	Returns what the GPU gave, which is `samples` or the next count down it does. Call it between frames; it remakes the frame's
	target, so a frame is not the place, and the first frame after it is the one that shows the change. Costs memory and fill rate
	in proportion to the count, so 4 is the usual choice. A render target is separate: it asks for its own in Render_Target_Settings
*/
set_window_samples :: proc(samples:i32) -> i32 {
	return set_gpu_window_samples(samples)
}

/*Fills the whole window with `color`*/
clear_background :: proc(color:[4]f32) {
	clear_gpu_pass(color) // the pass is the active target's, else the frame's
}

/*Fills the screen itself, whatever target is being drawn to*/
@(private)
clear_screen :: proc(color:[4]f32) {
	// Called by end_internal_frame once the target has ended, so the pass being drawn is the frame's
	clear_gpu_pass(color)
}

/*Everything drawn until camera_end is seen through this camera*/
camera_start :: proc(camera:Camera) {
	ensure(mbi.camera_active == false, "camera_start called again before camera_end")

	check_camera_destination(camera)
	draw_size := get_draw_size()
	window :=[2]f32{f32(draw_size.x), f32(draw_size.y)}
	aspect := calculate_window_aspect()

	// With pixel_snap, draw through a copy moved onto the pixel grid. render_sprite reads
	// pixel_scale to snap sprite edges the same way
	used := calculate_camera_snapped(camera, window)
	mbi.pixel_scale = calculate_camera_snap_scale(camera, window.y)

	mbi.view = calculate_camera_view_matrix(used) // render_mesh needs it to sort transparent items
	if camera.screen {
		// What clip_start needs to turn HUD units into this target's pixels
		mbi.clip.units_to_pixels = window.y / calculate_camera_view_height(used)
		mbi.clip.centre_units = {used.position.x, used.position.y}
		mbi.clip.target_pixels = {draw_size.x, draw_size.y}
	}
	mbi.camera_active = true
	mbi.screen_pass = camera.screen
	mbi.camera_fov_y = used.fov_y if used.projection == .PERSPECTIVE else 0 // billboards read these two (billboard.odin)
	mbi.camera_window_height = window.y
	mbi.camera_view_height = calculate_camera_view_height(used)
	// While the bottom screen fills the window, the world and HUD are not shown. bottom_screen_start
	// sets this again for its own pass (bottom_screen_one_surface.odin)
	mbi.discard_pass = is_top_screen_hidden()

	// linalg builds OpenGL depth (-1..1); GL_TO_D3D_DEPTH converts it to D3D's 0..1
	view_projection := GL_TO_D3D_DEPTH * calculate_camera_projection_gl(used, aspect) * mbi.view
	set_view_culling(used, aspect)
	mbi.camera_view_projection = view_projection // render_shadow_map puts it back after drawing from the light
	set_frame_constants(view_projection, mbi.view)
}

/*Sorts and draws everything queued since camera_start*/
camera_end :: proc() {
	ensure(mbi.camera_active == true, "camera_end called without camera_start")

	// A hidden pass was queued but is never drawn
	if mbi.discard_pass == true {
		mbi.skybox.has_pending = false
		clear(&mbi.opaque_items)
		clear(&mbi.transparent_items)
		mbi.queued_items = 0
		clear(&mbi.skin_state.rows)
		mbi.camera_active = false
		mbi.screen_pass = false
		mbi.discard_pass = false
		return
	}
	note_screen_drawn()

	// A screen camera has no depth buffer to lean on, so what is drawn last lands on top
	depth_opaque := Depth_Mode.OPAQUE
	depth_transparent := Depth_Mode.TRANSPARENT

	sort_render_queue()
	set_lights_constants()
	render_shadow_map()
	render_ambient_occlusion()
	draw_pending_skybox() // first, so everything else covers it

	target_pixels := get_draw_size()
	set_scissor({}, false, target_pixels) // the whole target, until an item says otherwise

	if mbi.screen_pass {
		// One order for solid and see-through alike, each with its own blend (order_screen_pass_items says why)
		ensure(mbi.clip.depth == 0, "clip_start without a clip_end before screen_end")
		was_clipped := false
		previous: Clip_Rectangle
		for item in order_screen_pass_items(mbi.opaque_items[:], mbi.transparent_items[:]) {
			// The scissor only changes when the clip does, so a list of rows under one clip sets it once
			if item.clipped != was_clipped || (item.clipped && item.clip != previous) {
				set_scissor(item.clip, item.clipped, target_pixels)
				was_clipped = item.clipped
				previous = item.clip
			}
			set_render_state(.DISABLED, item.blend, item.cull)
			render_item(item)
		}
	} else {
		for item in mbi.opaque_items {
			set_render_state(depth_opaque, .NONE, item.cull)
			render_item(item)
		}

		for item in mbi.transparent_items {
			set_render_state(depth_transparent, .ALPHA, item.cull)
			render_item(item)
		}
	}

	clear(&mbi.opaque_items)
	clear(&mbi.transparent_items)
	mbi.queued_items = 0
	clear(&mbi.skin_state.rows)
	mbi.camera_active = false
	mbi.screen_pass = false
}
