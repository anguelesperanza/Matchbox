package matchbox

import "base:runtime"

/*
	matchbox_info
	=============

	The global struct that runs Matchbox
	It's shared amongst targets.
	Target specific backend data is stored with	`using backend:Backend_State`

	What each backend defines for the shared files (backend_<target>.odin, unless noted):
	- the types `Backend_State`, `Backend_Texture` and `Mesh`, and the constant `BACKEND_DEFAULTS`
	- `load_texture`, `create_texture_from_pixels`, `destroy_texture`, `get_window_size`,
	  `calculate_mouse_world_position`
	- `camera_start` and `camera_end` (render_<target>.odin)
	- `bake_font_atlas` (font_<target>.odin)
	A target missing one fails its own check script, because a shared file calls it.
*/

Matchbox_Info :: struct {
	is_running:bool,
	did_resize:bool,
	window_size:[2]i32, // the window's drawing area on PC, the screen on the Vita, the top screen on the 3DS (get_bottom_screen_size has the other)
	asset_path:string, // shared assets
	target_asset_path:string, // this target's own assets

	// The render queue, filled between camera_start and camera_end (render.odin)
	camera_active:bool,
	screen_pass:bool,
	discard_pass:bool,
	view:matrix[4,4]f32,
	view_culling:View_Culling, // what camera_start leaves for render_sprite to skip quads off screen (camera.odin)
	camera_fov_y:f32, // degrees, of the camera being drawn through; 0 for an orthographic one
	camera_window_height:f32, // pixels tall, of the target that camera draws to (the 3DS bottom screen is not the top one's)
	camera_view_height:f32, // units tall, of that camera after zoom: an orthographic one's pixel size, which the handhelds' 3D lines are one of
	opaque_items:[dynamic]Render_Item,
	transparent_items:[dynamic]Render_Item,
	queued_items:int, // how many draws this pass has queued: the order a screen pass paints equal depths in (render.odin)
	draw_count:int, // draws handed to the GPU since init, counted in render_item: what a check measures batching by, not for games
	render_statistics:Render_Statistics_State, // this frame's draws and items, and the last frame's for get_render_statistics (render.odin)
	clip:Clip_State, // clip_start's rectangles and what the screen pass is drawn through (clip.odin)
	pixel_scale:f32,
	screen_height:f32,
	bottom_screen_layout:Bottom_Screen_Layout,
	render_target_state:Render_Target_State, // the active render target and the internal resolution (render_target.odin)

	// Meshes every sprite and shape is drawn with, made in `init`
	sprite_mesh:Mesh,
	triangle_mesh:Mesh,
	circle_mesh:Mesh,
	fade_mesh:Mesh, // clear at one side, solid at the other: render_gradient_rectangle's second colour
	line_mesh:Mesh, // the PC's 3D lines (lines_nri.odin); the handhelds batch quads instead (mbi.line_batch), so theirs stays empty

	draw_state:Draw_State, // set_blend_mode, set_depth_mode and set_stencil: what everything queued next is drawn with (render.odin)
	shader_state:Shader_State, // set_shader: the game shader everything queued next is drawn with (shader.odin)
	lighting:Lighting_State, // set_lights and set_lighting; off and empty until a game calls them (light.odin)
	model_settings:Model_Settings,
	skin_state:Skin_State, // the frame's joint palettes (skin.odin); the limit is mbi.skin_settings, a backend's

	font_settings:Font_Settings,
	screen_settings:Screen_Settings,
	thumbstick_settings:Thumbstick_Settings, // read by the PC's and the 3DS's poll_events (thumbstick.odin)
	mouse_motion:Mouse_Motion, // pointer drag between frames, sampled by poll_events (camera_input.odin)
	touch_input:Touch_Input, // every finger on the screen, fed by each target's poll_events (touch.odin)
	touch_gamepad:Touch_Gamepad, // what the on-screen controls hold this frame, added to pad 0 (ui.odin)
	ui:UI_State, // the UI toolkit's pointer, scale, fonts and frame (ui.odin)
	save_folder:string, // where save_bytes writes, ending in a slash; set by init from its title, empty before (save.odin)
	clock:Clock, // frame timing, sampled by poll_events (clock.odin)
	physics:Physics_State, // the world bodies live in; empty until create_physics (physics.odin)
	physics_settings:Physics_Settings,
	graphics_api:Maybe(Graphics_Api), // what set_graphics_api forced; nil for the default, D3D12 then D3D11 (graphics_api.odin)
	// The logger init used: the game's own if its context had one, otherwise one init made (logger.odin). Matchbox's own
	// messages fall back to it; a game takes it with `context.logger = mb.mbi.logger` for its own `log` calls
	logger:runtime.Logger,

	using backend:Backend_State, // so PC code that wrote `mbi.device` still does
}

mbi := Matchbox_Info {
	font_settings = {
		atlas_min_size = 256,
		atlas_max_size = 4096,
		first_glyph = 32,
		line_spacing = 0.15,
	},
	model_settings = {
		default_material = {shininess = 16, specular_strength = 0.5}, // a soft highlight, neither matte nor glossy
		max_shininess = 128,
		default_toon = {shade_color = {0.8, 0.75, 0.82}, toony = 0.9, evenness = 0.9}, // a shade a little cooler than the surface, its edge as hard as VRoid's
	},
	thumbstick_settings = {
		dead_zone = 0.15, // above the 3DS circle pad's rest offset (about 0.1); a stick is not worth feeling for below it
	},
	ui = {
		scale = 1,
		font_settings = {
			bytes = DEFAULT_FONT_BYTES,
			size = 26, // units: a comfortable reading size for a tool at a UI scale of 1
			line_spacing = 0.15,
		},
	},
	physics_settings = {longest_step = 1.0 / 30, most_steps = 4},
	screen_settings = {
		default_height = 12,
		bottom_screen_aspect = 320.0 / 240.0,
	},
	/*
		Here rather than in init, so a game's `odin test`, where init never runs, finds its models and textures where the game does:
		set in init they were empty there, and every model loaded in a test was a missing-file box. PC's are relative to where the
		game runs from, as `odin test` from the game's folder is; the Vita's is where vita_build.bat packs assets\, the 3DS's its romfs
	*/
	// Android's are the APK's assets, which core:os reads under /android_asset; android_build.bat packs the game's assets folder there
	asset_path = "assets/" when ODIN_OS == .Windows else ("/android_asset/" when ODIN_PLATFORM_SUBTARGET == .Android else ("app0:/assets/" when VITA else "romfs:/")),
	target_asset_path = "assets/pc/" when ODIN_OS == .Windows else ("/android_asset/android/" when ODIN_PLATFORM_SUBTARGET == .Android else ""),
	backend = BACKEND_DEFAULTS, // the backend's values, from backend_<target>.odin
}
