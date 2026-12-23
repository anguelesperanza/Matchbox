#+build freestanding arm32

package matchbox

/*
	Backend (Vita)
	==============
	What only the Vita has: vito's input state and the frame clock. Embedded in Matchbox_Info
	with `using`, like the PC's and the 3DS's. See matchbox_info.odin for the contract this
	file fills in.

	Everything is inside `when VITA`: the 3DS is freestanding_arm32 too, so the file suffix
	alone would compile it into the 3DS build as well (target.odin). The imports stay outside,
	because Odin does not allow `import` inside `when`, and an import whose procedures are
	never called adds nothing to the build.

	The GPU's context and display queue are not here: vito's gfx package keeps its own, and the
	backend calls it. The shader and its programs are (mbi.pipeline), and meshes and the
	pipeline are in render_vita_freestanding_arm32.odin, textures in texture_vita_freestanding_arm32.odin.
*/

import "base:runtime"

import "vito/gfx"
import "vito/sce"
import "vito/vito"

when VITA {

	@(private)
	Backend_State :: struct {
		input:vito.Input, // buttons, sticks and touch panels for this frame, from vito.input_update
		touch:Touch_State, // the front panel's first finger, as the mouse (input_vita_freestanding_arm32.odin)
		// The three shaders, their programs and uniforms (render_vita_freestanding_arm32.odin): `pipeline` draws
		// everything unlit; while lighting is on, `lit_pipeline` draws lit meshes per pixel and `vertex_lit_pipeline`
		// per vertex, as each part's material says
		pipeline:Render_Pipeline,
		lit_pipeline:Render_Pipeline,
		lit_opaque_pipeline:Render_Pipeline, // lit_pipeline without the alpha test, for parts with no cut-out (shaders/mesh_lit_opaque.mbs)
		vertex_lit_pipeline:Render_Pipeline,
		// Skinned meshes (G6): `skinned_pipeline` unlit, `skinned_lit_pipeline` per pixel. A skinned part asking for per-vertex
		// lighting is drawn per pixel (no per-vertex skinned shader), as on every target
		skinned_pipeline:Render_Pipeline,
		skinned_lit_pipeline:Render_Pipeline,
		// GXM has no uniforms that outlive a draw: each draw gets a fresh default uniform buffer, so
		// the camera's matrix and lights are kept here and written into every one
		camera_view_projection:matrix[4, 4]f32,
		camera_lights:Lights_Block,
		print_log:Print_Log, // the file print writes to (util_vita_freestanding_arm32.odin)
		warned_gaps:bit_set[Target_Gap], // which gaps have logged their one warning (gaps_handheld_freestanding_arm32.odin)
		line_batch:Line_Batch, // this pass's 3D lines (lines_handheld_freestanding_arm32.odin)
		quad_batch:Quad_Batch, // this frame's memory for batched lines and sprites (batch_handheld_freestanding_arm32.odin)
		// GXM scenes cannot interleave, so the screen's scene opens at the first thing drawn to the screen, after
		// every render target (render_vita_freestanding_arm32.odin: ensure_screen_scene)
		screen_scene_open:bool,
		pending_clear:Maybe([4]f32), // a clear_background asked for before the screen's scene opened
		clip_stencil_reference:u32, // the stencil value the current clip's pixels were last marked with; a new clip takes the next (render_vita_freestanding_arm32.odin: set_scissor)
		audio_mixer:Audio_Mixer, // what is playing (audio.odin)
		audio_output:Audio_Output, // the port and the thread that feeds it (audio_vita_freestanding_arm32.odin)
		skin_settings:Skin_Settings,
		line_settings:Line_Settings,
		quad_batch_settings:Quad_Batch_Settings,
	}

	/*The backend's fixed values, which matchbox_info.odin puts in `mbi` where it is declared*/
	BACKEND_DEFAULTS :: Backend_State {
		// A float4 array in the vertex uniform buffer, 3 a joint. **Revisit later:** a target's number, not the engine's
		skin_settings = {joint_limit = 64, layer_limit = 2},
		line_settings = {width_pixels = 1},
		quad_batch_settings = {frame_quad_limit = 8192}, // 1.2 MiB a display buffer, once a game draws text, a sprite or a line; a full screen of small text is about 2000
		print_log = {path = "ux0:data/matchbox.log"},
	}

	/*The GXM texture, on the heap so every copy of a Texture names the same one (texture_vita_freestanding_arm32.odin)*/
	@(private)
	Backend_Texture :: struct {
		texture:^gfx.Texture,
	}

	/*What only a Vita render target has besides its texture: vito's target, whose colour `texture.texture` points into*/
	@(private)
	Backend_Render_Target :: struct {
		gfx_target:^gfx.Target,
	}

	/*
		Geometry in GPU-mapped memory: vertices, then indices, in one gfx.alloc block.
		`create_mesh` makes one, `destroy_mesh` frees it
	*/
	Mesh :: struct {
		vertices:rawptr,
		indices:rawptr, // inside the same block, just after the vertices
		index_count:u32,
		uid:sce.UID, // the block, for gfx.free
		lit:bool, // made by create_lit_mesh: Lit_Vertex, 48 bytes a vertex, with normals
		skinned:bool, // made by create_skinned_mesh: Skinned_Vertex, 56 bytes a vertex (also lit)
		line_ends:[]Vertex, // made by create_line_mesh: each line's two ends, on the CPU, faced into quads at each draw (lines_handheld_freestanding_arm32.odin)
	}

	/*
		Sets up the Odin runtime on the Vita and returns the context the game runs in. Called
		from matchbox/handheld_entry, before the game's `main`: Matchbox can't run it
		itself, because `context` belongs to the caller and nothing calls Odin before odin_main
	*/
	start_runtime :: proc "contextless" () -> runtime.Context {
		context = vito.init()
		context.logger = create_handheld_logger()
		return context
	}

	/*Undoes start_runtime. Called after `main` returns*/
	stop_runtime :: proc "contextless" () {
		vito.shutdown()
	}

	/*The screen's width and height in pixels: 960 x 544*/
	get_window_size :: proc() -> [2]i32 {
		return mbi.window_size
	}

	/*
		Where the finger on the front panel is, in `camera`'s world units, or where it last was.
		The panel covers the whole 960 x 544 screen, so this is the PC's sum with the touch in
		place of the mouse
	*/
	calculate_mouse_world_position :: proc(camera:Camera) -> [2]f32 {
		return calculate_screen_to_world_2d(camera, calculate_pointer_draw_position(mbi.touch.position), get_pointer_draw_size())
	}
}
