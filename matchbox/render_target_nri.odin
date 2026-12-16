#+build windows, linux:android

package matchbox

/*
	Render targets (PC)
	===================
	The PC's half of render_target.odin; the work is in gpu_target_nri.odin. A target is a texture drawn into as a
	pass and sampled afterwards through `texture.gpu_view`, so every draw that takes a Texture takes it.

	**The colour is RGBA8 sRGB, not plain UNORM**, to match the frame. A draw writes linear colour and the hardware
	encodes it on the way in; sampling decodes it again, so a picture that goes through a target and then to the window
	comes out exactly as if it had been drawn there. With a plain UNORM target the picture would be encoded once on the
	way in, never decoded, and encoded again at the screen: lighter. An RGBA16F target holds the linear values
	themselves, so it samples the same way with no encoding at all, and keeps what is above 1.
*/

@(private)
allocate_render_target :: proc(target:^Render_Target, filter:Filter_Mode) {
	allocate_gpu_render_target(target, filter)
}

@(private)
free_render_target :: proc(target:^Render_Target) {
	free_gpu_render_target(target)
}

/*
	A target started outside a frame records on its own: returns true when it began a recording, which
	end_render_target_recording then sends. False inside a recording already (a frame, or a pixel test's windowless one)
*/
@(private)
begin_render_target_recording :: proc() -> bool {
	if mbi.gpu.recording.active do return false
	begin_gpu_target_recording()
	return true
}

@(private)
end_render_target_recording :: proc() {
	end_gpu_target_recording()
}

/*Ends the pass being drawn and begins the target's, cleared to `clear_color` unless it is nil*/
@(private)
bind_render_target :: proc(target:^Render_Target, clear_color:Maybe([4]f32)) {
	bind_gpu_render_target(target, clear_color)
	set_render_state(.OPAQUE, .NONE, .BACK)
}

/*Back to the frame. The target's picture is resolved if it is multisampled, and made ready to sample*/
@(private)
unbind_render_target :: proc(target:^Render_Target) {
	unbind_gpu_render_target(target)
	set_render_state(.OPAQUE, .NONE, .BACK)
}

/*
	The target's picture as RGBA bytes, `width * 4` a row, top row first. Copied through a read-back buffer, so it waits
	for the GPU: not for every frame. The sRGB colour is as stored (what the screen would show), not decoded. An RGBA16F
	target's values are clamped to 0..1 and encoded the same way, so both formats answer alike
*/
read_render_target_pixels :: proc(target:Render_Target, allocator := context.allocator) -> []u8 {
	return read_gpu_render_target_pixels(target, allocator)
}

/*
	What the window is showing, as RGBA bytes, `width * 4` a row, top row first, with the size in pixels. For a
	screenshot, and for checking a change to the picture from a script. Call it after the last draw of the frame and
	before render_end, which hands the picture to the window. It reads the frame's own target: a game drawing into an
	internal resolution target gets that target's picture only once end_internal_frame has stretched it to the window,
	which render_end does, so read the target itself instead. Waits for the GPU, like read_render_target_pixels
*/
read_window_pixels :: proc(allocator := context.allocator) -> (pixels:[]u8, size:[2]i32) {
	return read_gpu_frame_pixels(allocator)
}
