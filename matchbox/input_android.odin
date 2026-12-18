#+build linux:android

package matchbox

/*
	Input (Android): what the PC's input_windows.odin asks of Windows itself. A phone has no cursor to shape, hide, move or
	lock: each of those warns once and does the nearest thing (the shape and visibility are remembered, the lock is reported
	as asked for). The clipboard is Android's ClipboardManager and the soft keyboard its input method, both reached through
	Java (java_android.odin)
*/

import "base:runtime"
import "core:sys/android"
import java "vendor:android/java"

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

/*
	The text on the clipboard, or "" when it holds none. Android 10 and later answer only the app in front, so a game asking
	from the background gets ""
*/
get_clipboard_text :: proc(allocator := context.temp_allocator) -> string {
	if java.push_local_frame() != nil do return ""
	defer java.pop_local_frame_all()
	text, exception := read_clipboard_text(allocator)
	if exception != nil do log_java_exception("reading the clipboard", exception)
	return text
}

/*Puts `text` on the clipboard. False when Android refused it*/
set_clipboard_text :: proc(text:string) -> bool {
	if java.push_local_frame() != nil do return false
	defer java.pop_local_frame_all()
	exception := write_clipboard_text(text)
	if exception != nil do log_java_exception("writing the clipboard", exception)
	return exception == nil
}

/*
	Shows or hides the on-screen keyboard, for a text field taking or losing focus (a Text_Field does this by itself, at ui_frame_end). What
	is typed on it arrives as keys and as get_typed_text, as a hardware keyboard's would.

	Not ANativeActivity_showSoftInput: that asks for NativeActivity's own content view, and Android serves the keyboard to
	the window's root view (the decor view), so it drops the request as from a view it is not serving. This asks for the
	decor view, through the input method service, on the UI thread where the service expects it
*/
set_soft_keyboard_visible :: proc(visible:bool) {
	if mbi.app == nil do return
	run_on_ui_thread(set_soft_keyboard_visible_now, rawptr(uintptr(1 if visible else 0)), "showing or hiding the keyboard")
}

@(private = "file")
set_soft_keyboard_visible_now :: proc(visible:rawptr) {
	if exception := apply_soft_keyboard_visible(visible != nil); exception != nil {
		log_java_exception("showing or hiding the keyboard", exception)
	}
}

@(private = "file")
apply_soft_keyboard_visible :: proc(visible:bool) -> (exception:^java.Throwable) {
	activity := get_java_activity()
	name := java.string_from(java.Context_INPUT_METHOD_SERVICE) or_return
	service := java.Context_getSystemService_String(activity, name) or_return
	input_method := (^java.InputMethodManager)(service)
	window := java.Activity_getWindow(activity) or_return
	decor := java.Window_getDecorView(window) or_return
	if visible {
		_ = java.InputMethodManager_showSoftInput_View_int(input_method, decor, {}) or_return
	} else {
		token := java.View_getWindowToken(decor) or_return
		_ = java.InputMethodManager_hideSoftInputFromWindow_IBinder_int(input_method, token, {}) or_return
	}
	return
}

@(private = "file")
get_clipboard_manager :: proc() -> (clipboard:^java.ClipboardManager, exception:^java.Throwable) {
	name := java.string_from(java.Context_CLIPBOARD_SERVICE) or_return
	service := java.Context_getSystemService_String(get_java_activity(), name) or_return
	return (^java.ClipboardManager)(service), nil
}

@(private = "file")
read_clipboard_text :: proc(allocator:runtime.Allocator) -> (text:string, exception:^java.Throwable) {
	clipboard := get_clipboard_manager() or_return
	clip := java.ClipboardManager_getPrimaryClip(clipboard) or_return
	if clip == nil do return
	count := java.ClipData_getItemCount(clip) or_return
	if count == 0 do return
	item := java.ClipData_getItemAt(clip, 0) or_return
	// coerceToText rather than getText: a copied link or rich text has no plain text of its own, and this makes one
	characters := java.ClipData_Item_coerceToText(item, get_java_activity()) or_return
	if characters == nil do return
	written := java.CharSequence_toString(characters) or_return
	return java.string_to(written, allocator)
}

@(private = "file")
write_clipboard_text :: proc(text:string) -> (exception:^java.Throwable) {
	clipboard := get_clipboard_manager() or_return
	label := java.string_from("") or_return // what Android shows a person about the copy; a game has nothing to say
	value := java.string_from(text) or_return
	clip := java.ClipData_newPlainText(&label.CharSequence, &value.CharSequence) or_return
	return java.ClipboardManager_setPrimaryClip(clipboard, clip)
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
