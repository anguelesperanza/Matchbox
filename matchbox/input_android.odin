#+build linux:android

package matchbox

/*
	Input (Android): what the PC's input_windows.odin asks of Windows itself. A phone has no cursor to shape, hide, move or
	lock, and its clipboard is a Java service reached through JNI, not written yet. Each warns once and does the nearest
	thing: the shape and visibility are remembered, the lock is reported as asked for, the clipboard is empty
*/

import "core:sys/android"

set_cursor_visible :: proc(visible:bool) {
	warn_android_gap(.CURSOR, "Android has no cursor: set_cursor_visible, set_cursor_shape and set_mouse_position do nothing")
	mbi.cursor_hidden = visible == false
}

set_cursor_shape :: proc(shape:Cursor_Shape) {
	warn_android_gap(.CURSOR, "Android has no cursor: set_cursor_visible, set_cursor_shape and set_mouse_position do nothing")
	mbi.cursor_shape = shape
}

/*Moves where get_mouse_position says the pointer is, and nothing on the screen*/
set_mouse_position :: proc(position:[2]i32) {
	warn_android_gap(.CURSOR, "Android has no cursor: set_cursor_visible, set_cursor_shape and set_mouse_position do nothing")
	mbi.mouse_position = position
	mbi.mouse_motion.tracking = false
}

/*"" on Android yet, and warns once*/
get_clipboard_text :: proc(allocator := context.temp_allocator) -> string {
	warn_android_gap(.CLIPBOARD, "get_clipboard_text and set_clipboard_text do nothing on Android yet")
	return ""
}

/*False on Android yet, and warns once*/
set_clipboard_text :: proc(text:string) -> bool {
	warn_android_gap(.CLIPBOARD, "get_clipboard_text and set_clipboard_text do nothing on Android yet")
	return false
}

/*
	The screen's density against Android's baseline of 160 dots an inch: 1 on a 160 dpi screen, 3 on a 480 dpi phone. The
	same meaning as the PC's (1 at 96 dpi): a UI multiplies its sizes by this to stay the same size to the eye
*/
get_display_scale :: proc() -> f32 {
	if mbi.app == nil || mbi.app.config == nil do return 1
	density := android.AConfiguration_getDensity(mbi.app.config)
	if density <= 0 do return 1
	return f32(density) / 160
}

// set_mouse_capture's half that talks to the OS: a phone has no cursor to lock, so the game's ask is all there is
@(private)
apply_mouse_capture :: proc() {}

@(private)
undo_mouse_capture :: proc() {}
