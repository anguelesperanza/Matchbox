#+build windows, linux:android

package matchbox

/*
	The window (PC and Android): what does not depend on whose window it is. window_windows.odin makes a Win32 window,
	window_android.odin takes the one Android hands the app; both start the GPU (gpu_nri.odin) and end in destroy_engine_state
*/

import "base:runtime"
import "core:log"

/*Returns true if the window is running; other returns fale -> Almost always will return true*/
is_running :: proc() -> bool {
	return mbi.is_running
}

/*Stops running the application*/
stop_running :: proc() {
	mbi.is_running = false
}

/*
	mbi.logger: the game's own when its context has one, so Matchbox's messages go where the game's do; otherwise the
	platform's (create_engine_logger: core:log's console logger on PC, a log file on Android), from Info up (Debug up in a
	-debug build). Odin's default logger writes nothing, which is why a game that never thought about logging used to miss
	everything init said, the graphics API it picked included
*/
@(private)
use_or_create_logger :: proc() {
	if context.logger.procedure != nil && context.logger.procedure != runtime.default_logger_proc {
		mbi.logger = context.logger
		return
	}
	lowest := log.Level.Debug when ODIN_DEBUG else log.Level.Info
	mbi.logger = create_engine_logger(lowest)
	mbi.logger_made = true
}

/*The quad, triangle, line and circle every render_ shape draws*/
@(private)
create_built_in_meshes :: proc() {
	sprite_vertices, sprite_indices := create_quad_geometry()
	mbi.sprite_mesh = create_mesh(sprite_vertices, sprite_indices)
	delete(sprite_vertices)
	delete(sprite_indices)

	triangle_vertices, triangle_indices := create_triangle_geometry()
	mbi.triangle_mesh = create_mesh(triangle_vertices, triangle_indices)
	delete(triangle_vertices)
	delete(triangle_indices)

	line_vertices, line_indices := create_line_geometry()
	mbi.line_mesh = create_line_mesh(line_vertices, line_indices)
	delete(line_vertices)
	delete(line_indices)

	circle_vertices, circle_indices := create_circle_geometry()
	mbi.circle_mesh = create_mesh(circle_vertices, circle_indices)
	delete(circle_vertices)
	delete(circle_indices)

	fade_vertices, fade_indices := create_fade_geometry()
	mbi.fade_mesh = create_mesh(fade_vertices, fade_indices)
	delete(fade_vertices)
	delete(fade_indices)
}

@(private)
destroy_built_in_meshes :: proc() {
	destroy_mesh(mbi.triangle_mesh)
	destroy_mesh(mbi.circle_mesh)
	destroy_mesh(mbi.fade_mesh)
	destroy_mesh(mbi.line_mesh)
	destroy_mesh(mbi.sprite_mesh)
}

/*
	Whether a frame waits for the monitor before it is shown. On by default. Off, the frame is shown as soon as it is drawn,
	tearing where the backend allows it, and a game runs as fast as it can draw. The swapchain is made again at the start of
	the next frame
*/
set_vsync :: proc(enabled:bool) {
	if mbi.vsync_off == (enabled == false) do return
	mbi.vsync_off = enabled == false
	mbi.did_resize = true
}

/*Does nothing here: only a New 3DS has a slower speed to choose*/
set_fast_processor :: proc(enabled:bool) {
}

/*Always false here: only a New 3DS has two speeds*/
is_fast_processor :: proc() -> bool {
	return false
}

get_window_mode :: proc() -> Window_Mode {
	return mbi.window_mode
}

/*What the window's messages have said about it. Lives in mbi.window_status*/
Window_Status :: struct {
	focused:bool, // WM_SETFOCUS until WM_KILLFOCUS: the keyboard's input comes here
	minimized:bool, // the last WM_SIZE was SIZE_MINIMIZED
	resized:bool, // the drawing area's size changed between the last two poll_events: is_window_resized's answer all frame
	resize_pending:bool, // a WM_SIZE changed it since the last poll_events, which moves this into `resized`
}

/*Whether the window is the one the keyboard types into. A game can pause, or quieten its sound, while it is not*/
is_window_focused :: proc() -> bool {
	return mbi.window_status.focused
}

/*Whether the window is minimised to the taskbar. Nothing drawn is seen, so a game can skip drawing until it is not*/
is_window_minimized :: proc() -> bool {
	return mbi.window_status.minimized
}

/*
	True for the one frame after the drawing area's size changed: the user dragged an edge, maximised it, or the game
	called set_window_size or set_window_mode. get_window_size has the new size. A minimise is not a resize, nor is the
	restore that puts back the size it had
*/
is_window_resized :: proc() -> bool {
	return mbi.window_status.resized
}

/*
	Called by poll_events after the messages. Latched there rather than cleared before them: a resize the game made
	itself since the last poll (set_window_size mid-frame sends WM_SIZE there and then) is still the next frame's news
*/
@(private)
update_window_status :: proc() {
	mbi.window_status.resized = mbi.window_status.resize_pending
	mbi.window_status.resize_pending = false
}

/*shutdown's second half on every NRI target: every GPU object, then the device, then what init allocated and the logger*/
@(private)
destroy_engine_state :: proc() {
	// Every GPU object goes before the device: D3D12 and Vulkan report what the process left
	if mbi.render_target_state.internal_target.width > 0 do destroy_render_target(&mbi.render_target_state.internal_target)
	destroy_post_state()
	destroy_shadow_map()
	destroy_ambient_occlusion_map(programs = true)
	destroy_skybox_state()
	destroy_built_in_meshes()
	destroy_gpu()
	delete(mbi.opaque_items)
	delete(mbi.transparent_items)
	delete(mbi.skin_state.rows)
	delete(mbi.instances)
	delete(mbi.shader_texture_sets)
	delete(mbi.shader_values.bytes)
	delete(mbi.shader_values.snapshots)

	if mbi.logger_made {
		destroy_engine_logger(mbi.logger)
		mbi.logger = {}
		mbi.logger_made = false
	}
}
