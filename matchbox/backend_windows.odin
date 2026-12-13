#+build windows

package matchbox

/*
	Backend (PC)
	============
	This is the PC specific backend implementation.

	What only the PC has: the window, Win32 input and GameInput, and drawing through NRI (gpu_windows.odin).
*/

import win "core:sys/windows"

import gi "vendor:windows/GameInput"

import nri "nri"

// Bytes of typed text kept per frame: a fixed array bound, so a constant. A person types a few characters a frame; a paste would not come through WM_CHAR
MAX_TEXT_INPUT :: 256

@(private)
Backend_State :: struct {
	// Win32
	window:win.HWND,
	event_message:^win.MSG,

	keys_pressed: #sparse [Key]bool,
	keys_released: #sparse [Key]bool,
	keys_held: #sparse [Key]bool,
	keys_repeated: #sparse [Key]bool, // went down this frame, auto-repeats included; keys_pressed leaves the repeats out
	typed_text: [MAX_TEXT_INPUT]u8, // UTF-8 typed this frame (WM_CHAR)
	typed_text_length: int,
	typed_high_surrogate: u16, // the first half of a character outside the BMP, waiting for its second
	window_samples: i32, // set_window_samples: the swapchain's sample count, 1 when off
	close_confirmation: bool, // set_close_confirmation: the close button asks the game instead of closing
	minimum_window_size: [2]i32, // set_minimum_window_size, the drawing area in pixels; zero is no limit
	close_requested: bool, // the window's close button was pressed this frame (WM_CLOSE)
	pressed_key: Maybe(Key), // the first key that went down this frame, for get_pressed_key
	window_mode: Window_Mode, // set_window_mode
	windowed_area: win.RECT, // the drawing area in desktop pixels from before FULLSCREEN, put back when the window leaves it
	logger_made: bool, // init made mbi.logger (the game's context had none), so shutdown destroys it
	vsync_off: bool, // set_vsync(false); stored inverted so the zero value, before init and under odin test, is vsync on
	window_status: Window_Status, // focus, minimised and resized, from the window's messages (window_windows.odin)
	window_cloaked: bool, // init shows the window cloaked; the first present uncloaks it (show_window)
	window_icon: win.HICON, // set_window_icon's, destroyed when replaced and at shutdown; nil for Windows' own
	frame_pacing: Frame_Pacing, // set_target_frame_rate and the wait it makes poll_events do (frame_pacing_windows.odin)
	frame_pacing_settings: Frame_Pacing_Settings,

	mouse_wheel_value:i16,
	mouse_wheel_horizontal_value:i16, // positive is right; added up over the frame, like mouse_wheel_value
	cursor_shape:Cursor_Shape, // what set_cursor_shape asked for
	cursor_hidden:bool, // set_cursor_visible(false)
	cursors:[Cursor_Shape]win.HCURSOR, // loaded at init; nil until then, and WM_SETCURSOR leaves the cursor alone while one is nil
	dropped_files:[dynamic]Dropped_File, // this frame's, paths on the heap; freed when the next frame starts
	mouse_position:[2]i32,
	mouse_pressed:[Mouse]bool,
	mouse_released:[Mouse]bool,
	mouse_held:[Mouse]bool,
	mouse_capture:Mouse_Capture,
	input_script:Input_Script, // play_input_script's (input_script_windows.odin)
	post_state:Post_State, // render_post_processed_target's bloom levels and shaders (post_windows.odin)

	// GameInput
	input:^gi.IGameInput,
	gamepads:[MAX_GAMEPADS]Gamepad_State, // by id (gamepad_windows.odin)

	// For feature parity; the controller on PC can also be a button as the 3DS
	// so added these as values to set the value where the trigger being >= to
	// will be considered "pressed"
	left_trigger_as_button_value:f32,
	right_trigger_as_button_value:f32,

	shadow_map:Shadow_Map, // the caster's depth, drawn at camera_end when a light casts (shadow_windows.odin)
	ambient_occlusion:Ambient_Occlusion_Map, // drawn at camera_end when Lighting_Settings.ambient_occlusion is on (ambient_occlusion_windows.odin)
	camera_view_projection:matrix[4, 4]f32, // what camera_start set the frame constants to, which the shadow pass puts back

	// The three shaders, each with what it reads (render_windows.odin). `pipeline` (shaders/mesh.mbs) draws
	// everything unlit; while lighting is on, `lit_pipeline` (shaders/mesh_lit.mbs) draws lit meshes per pixel and
	// `vertex_lit_pipeline` (shaders/mesh_vertex_lit.mbs) per vertex, as each part's material says
	pipeline:Render_Pipeline,
	lit_pipeline:Render_Pipeline,
	vertex_lit_pipeline:Render_Pipeline,

	// Skinned meshes (G6): mesh_skinned.mbs unlit and mesh_skinned_lit.mbs per pixel. A skinned part asking for per-vertex
	// lighting is drawn per pixel (there is no per-vertex skinned shader), so a model looks the same on every target
	skinned_pipeline:Render_Pipeline,
	skinned_lit_pipeline:Render_Pipeline,

	// The three above drawing many copies at once (instancing_windows.odin): render_mesh_instanced, and the runs of alike items
	// camera_end merges into one draw (batch_windows.odin). Each reads a copy's model, tint and uv rectangle from a second stream
	instanced_pipeline:Render_Pipeline,
	lit_instanced_pipeline:Render_Pipeline,
	vertex_lit_instanced_pipeline:Render_Pipeline,
	instances:[dynamic]Render_Instance, // the copies render_mesh_instanced queued this pass, which its items point into
	shader_texture_sets:[dynamic][MAX_GPU_TEXTURE_REGISTERS]^nri.Descriptor, // set_shader_texture's textures as this pass's items were queued (shader_windows.odin)
	shader_values:Shader_Value_Snapshots, // set_shader_value's uniforms as this pass's items were queued (shader_windows.odin)
	batch_settings:Batch_Settings,

	// The game's own uniforms for mesh.mbs, set by name with set_shader_value: kept on the CPU so one value can change,
	// and written to the frame's upload memory when a draw needs them (gpu_draw_windows.odin)
	game_shadow:[]byte,
	game_dirty:bool,
	gpu_game_constants:Gpu_Constant_Binding, // where game_shadow was last written, for a draw with no snapshot of its own
	game_snapshot:int, // 1 + game_shadow's last snapshot in mbi.shader_values, which a draw queued with the same values reuses

	// The sky (skybox_windows.odin): its shader, and the one render_skybox recorded for the camera being drawn
	skybox:Skybox_State,

	// Fixed values the PC backend works with
	shader_format:Shader_Format,
	skin_settings:Skin_Settings,

	// The device, the frames and what draws (gpu_windows.odin)
	gpu:Gpu_State,
	gpu_settings:Gpu_Settings,
}

/*
	The PC's half of `mbi`'s initial values (matchbox_info.odin sets `backend =
	BACKEND_DEFAULTS`). A constant because a global's initial value must be known at compile
	time, and the shared file can't name an NRI format or a PC-only Vertex_Attribute
*/
BACKEND_DEFAULTS :: Backend_State {
	// The most joints one draw may use. **Revisit later:** the user plans a PC-only pass that raises this for PC games
	// at the cost of models that no longer compile to the other targets. It is a setting rather than shared code so
	// that raising it is this number and the shaders' JOINT_SLOT_COUNT (tools/mbsc/lighting.odin get_max_joints)
	skin_settings = {joint_limit = 256, layer_limit = 4},
	// The high-resolution timer wakes within about half a millisecond; the rest is spun, which costs a core for that long
	frame_pacing_settings = {spin_seconds = 0.001},
	batch_settings = {enabled = true},
	gpu_settings = {
		frame_format = .RGBA8_SRGB,
		depth_format = .D32_SFLOAT,
		depth_stencil_format = .D32_SFLOAT_S8_UINT, // the same 32-bit depth, so nothing drawn moves against the shadow map's
		swapchain_texture_count = MAX_GPU_FRAMES + 1, // one being shown, one waiting, one being drawn
		vulkan_binding_offsets = {sRegister = 100, tRegister = 200, bRegister = 300, uRegister = 400},
		upload_chunk_size = 256 * 1024, // a frame's constants in a small scene fit several times over
		texture_sets_per_pool = 1024, // a set is made when the texture changes, and sorting groups a texture's draws
	},
	shader_format = {
		reflection_version = 1,
		vertex_attributes = {
			{"position", "[3]f32", .RGB32_SFLOAT, u32(offset_of(Vertex, position)), false, false, false},
			{"texcoord", "[2]f32", .RG32_SFLOAT, u32(offset_of(Vertex, uv)), false, false, false},
			{"color", "[4]f32", .RGBA32_SFLOAT, u32(offset_of(Vertex, color)), false, false, false},
			{"normal", "[3]f32", .RGB32_SFLOAT, u32(offset_of(Lit_Vertex, normal)), true, false, false},
			// Both are bytes read as 0..1 (a joint is scaled back to 0..255 in the shader: a UINT format would hand a float input the integer's bits)
			{"joints", "[4]f32", .RGBA8_UNORM, u32(offset_of(Skinned_Vertex, joints)), true, true, false},
			{"weights", "[4]f32", .RGBA8_UNORM, u32(offset_of(Skinned_Vertex, weights)), true, true, false},
			// An instanced draw's copies (instancing_windows.odin); a lit instanced shader reads them beside a normal, so they are not `lit`
			{"instance_model_x", "[4]f32", .RGBA32_SFLOAT, u32(offset_of(Render_Instance, model_x)), false, false, true},
			{"instance_model_y", "[4]f32", .RGBA32_SFLOAT, u32(offset_of(Render_Instance, model_y)), false, false, true},
			{"instance_model_z", "[4]f32", .RGBA32_SFLOAT, u32(offset_of(Render_Instance, model_z)), false, false, true},
			{"instance_model_w", "[4]f32", .RGBA32_SFLOAT, u32(offset_of(Render_Instance, model_w)), false, false, true},
			{"instance_tint", "[4]f32", .RGBA32_SFLOAT, u32(offset_of(Render_Instance, tint)), false, false, true},
			{"instance_uv_rectangle", "[4]f32", .RGBA32_SFLOAT, u32(offset_of(Render_Instance, uv_rectangle)), false, false, true},
		},
	},
}

/*What only a PC render target has besides its texture: what the GPU draws into (gpu_target_windows.odin). The colour is `texture.gpu_texture`*/
@(private)
Backend_Render_Target :: struct {
	gpu_msaa:^nri.Texture, // drawn into when multisampled, then resolved into the colour
	gpu_depth:^nri.Texture,
	gpu_color_view:^nri.Descriptor, // the attachment view of what is drawn into
	gpu_depth_view:^nri.Descriptor,
	gpu_resolved:^nri.Texture, // multisampled with mipmaps: resolved here, then copied into the first level (gpu_target_windows.odin)
	gpu_levels:[]Gpu_Target_Level, // a target with mipmaps: the levels after the first, each drawn from the one before at render_target_end
	gpu_format:nri.Format, // the colour's: RGBA8 sRGB or RGBA16 float, as Render_Target.format says
}

/*What only a PC texture has: the GPU texture and the view a draw samples it through. Embedded in Texture with `using`*/
@(private)
Backend_Texture :: struct {
	gpu_texture:^nri.Texture,
	gpu_view:^nri.Descriptor,
}
