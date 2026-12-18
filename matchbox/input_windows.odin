#+build windows

package matchbox

/*
	Input (PC): what talks to Windows itself -- the cursor, the clipboard, the display scale and the mouse lock. The keys,
	buttons and the answers a game polls are shared with Android (input_nri.odin)
*/

import win "core:sys/windows"

/*
	The size of the whole window, borders and title bar included, that has a drawing area of `area` pixels. Windows'
	WM_GETMINMAXINFO limits the outer size, so the game's inner size has to be grown by the frame first
*/
@(private)
calculate_minimum_tracking_size :: proc(area:[2]i32, style:i32) -> win.POINT {
	frame := win.RECT{0, 0, area[0], area[1]}
	win.AdjustWindowRect(&frame, win.DWORD(style), win.FALSE)
	return {frame.right - frame.left, frame.bottom - frame.top}
}

/*
	Whether pad `id` is plugged in and was read this frame. A pad gets its id from the first reading GameInput has of it,
	so one plugged in but not yet touched may not be connected until it is
*/
is_gamepad_connected :: proc(id:i32 = 0) -> bool {
	pad := get_gamepad_state(id)
	return (pad != nil && pad.device != nil) || (id == 0 && mbi.touch_gamepad.is_used) // the on-screen controls are pad 0 (ui.odin)
}

/*
	Hides or shows the pointer while it is over the window's drawing area; over the title bar and borders it is Windows'.
	Stays as set until set again. A locked mouse (set_mouse_capture) hides it either way
*/
set_cursor_visible :: proc(visible:bool) {
	mbi.cursor_hidden = visible == false
	if mbi.mouse_capture.applied do return
	// Now, and not only at the next WM_SETCURSOR, which only comes when the pointer moves. Only while it is over the
	// drawing area, or a pointer over another window would vanish
	if is_cursor_over_window() == false do return
	if mbi.cursor_hidden {
		win.SetCursor(nil)
	} else if mbi.cursors[mbi.cursor_shape] != nil {
		win.SetCursor(mbi.cursors[mbi.cursor_shape])
	}
}

/*
	Moves the pointer to `position`, in the window's pixels as get_mouse_position gives them, for a game that draws its own
	pointer for the pad and hands it back to the mouse. The move is not a movement of the mouse: get_mouse_delta does not
	see it, so a camera that follows the mouse does not jump. Does nothing while the window is not in front
*/
set_mouse_position :: proc(position:[2]i32) {
	if win.GetForegroundWindow() != mbi.window do return
	point := win.POINT{position.x, position.y}
	win.ClientToScreen(mbi.window, &point)
	win.SetCursorPos(point.x, point.y)
	mbi.mouse_position = position
	mbi.mouse_motion.tracking = false
}

/*Whether the pointer is over the window's drawing area and not over another window in front of it*/
@(private)
is_cursor_over_window :: proc() -> bool {
	cursor:win.POINT
	win.GetCursorPos(&cursor)
	if win.WindowFromPoint(cursor) != mbi.window do return false
	win.ScreenToClient(mbi.window, &cursor)
	client:win.RECT
	win.GetClientRect(mbi.window, &client)
	return cursor.x >= client.left && cursor.x < client.right && cursor.y >= client.top && cursor.y < client.bottom
}

/*
	Shows or hides the on-screen keyboard, for a text field taking or losing focus (a Text_Field does this by itself, at ui_frame_end).
	Does nothing on PC, which has a keyboard of its own
*/
set_soft_keyboard_visible :: proc(visible:bool) {}

/*
	Sets the picture the pointer has over the window, and keeps it until it is set again (set .ARROW to put it back). Only
	over the window's own area: the title bar and borders are Windows'. Leaves a locked mouse (set_mouse_capture) that has
	hidden the pointer alone
*/
set_cursor_shape :: proc(shape:Cursor_Shape) {
	mbi.cursor_shape = shape
	cursor := mbi.cursors[shape]
	// Now, and not only at the next WM_SETCURSOR, which only comes when the pointer moves
	if cursor != nil && mbi.mouse_capture.applied == false && mbi.cursor_hidden == false do win.SetCursor(cursor)
}

/*Loads the system pointers set_cursor_shape picks from; once, at init*/
@(private)
load_cursors :: proc() {
	mbi.cursors[.ARROW] = win.LoadCursorA(nil, win.IDC_ARROW)
	mbi.cursors[.TEXT] = win.LoadCursorA(nil, win.IDC_IBEAM)
	mbi.cursors[.RESIZE_HORIZONTAL] = win.LoadCursorA(nil, win.IDC_SIZEWE)
	mbi.cursors[.RESIZE_VERTICAL] = win.LoadCursorA(nil, win.IDC_SIZENS)
	mbi.cursors[.HAND] = win.LoadCursorA(nil, win.IDC_HAND)
	mbi.cursors[.CROSSHAIR] = win.LoadCursorA(nil, win.IDC_CROSS)
	mbi.cursors[.RESIZE_DIAGONAL_DOWN] = win.LoadCursorA(nil, win.IDC_SIZENWSE)
	mbi.cursors[.RESIZE_DIAGONAL_UP] = win.LoadCursorA(nil, win.IDC_SIZENESW)
	mbi.cursors[.MOVE] = win.LoadCursorA(nil, win.IDC_SIZEALL)
	mbi.cursors[.NOT_ALLOWED] = win.LoadCursorA(nil, win.IDC_NO)
}

/*
	The text on the clipboard, or "" when there is none (or it is not text). UTF-8, in `allocator`, which is the temp
	allocator unless given another, so use it this frame or copy it
*/
get_clipboard_text :: proc(allocator := context.temp_allocator) -> string {
	if win.OpenClipboard(mbi.window) == false do return ""
	defer win.CloseClipboard()

	handle := win.GetClipboardData(win.CF_UNICODETEXT)
	if handle == nil do return ""
	memory := win.GlobalLock(win.HGLOBAL(handle))
	if memory == nil do return ""
	defer win.GlobalUnlock(win.HGLOBAL(handle))

	text, error := win.wstring_to_utf8(win.wstring(memory), -1, allocator)
	if error != nil do return ""
	return text
}

/*Puts text on the clipboard, replacing what was there. False if Windows would not take it (another program has it open)*/
set_clipboard_text :: proc(text:string) -> bool {
	units := win.utf8_to_utf16(text, context.temp_allocator)
	bytes := (len(units) + 1) * size_of(u16) // the terminating zero the format wants
	memory := win.GlobalAlloc(win.GMEM_MOVEABLE, uint(bytes))
	if memory == nil do return false

	destination := ([^]u16)(win.GlobalLock(win.HGLOBAL(memory)))
	if destination == nil {
		win.GlobalFree(memory)
		return false
	}
	copy(destination[:len(units)], units)
	destination[len(units)] = 0
	win.GlobalUnlock(win.HGLOBAL(memory))

	if win.OpenClipboard(mbi.window) == false {
		win.GlobalFree(memory)
		return false
	}
	defer win.CloseClipboard()
	win.EmptyClipboard()
	// On success the clipboard owns the memory; on failure it is still ours to free
	if win.SetClipboardData(win.CF_UNICODETEXT, win.HANDLE(memory)) == nil {
		win.GlobalFree(memory)
		return false
	}
	return true
}

/*
	How much bigger than 100% the window's monitor is scaled: 1 at 100%, 1.25 at 125%, 2 at 200%. Matchbox draws in real
	pixels, so a UI that wants to stay the same physical size multiplies its sizes by this
*/
get_display_scale :: proc() -> f32 {
	dots_per_inch := win.GetDpiForWindow(mbi.window)
	if dots_per_inch == 0 do return 1
	return f32(dots_per_inch) / 96
}

/*Confines the cursor to the window's drawing area and returns the middle of it in screen pixels, where it is kept*/
@(private)
confine_cursor_to_window :: proc() -> win.POINT {
	client:win.RECT
	win.GetClientRect(mbi.window, &client)

	top_left := win.POINT{client.left, client.top}
	bottom_right := win.POINT{client.right, client.bottom}
	win.ClientToScreen(mbi.window, &top_left)
	win.ClientToScreen(mbi.window, &bottom_right)
	area := win.RECT{top_left.x, top_left.y, bottom_right.x, bottom_right.y}
	win.ClipCursor(&area)

	return win.POINT{(top_left.x + bottom_right.x) / 2, (top_left.y + bottom_right.y) / 2}
}

@(private)
apply_mouse_capture :: proc() {
	capture := &mbi.mouse_capture
	if capture.active == false || capture.applied do return
	if win.GetForegroundWindow() != mbi.window do return

	centre := confine_cursor_to_window()
	win.SetCursorPos(centre.x, centre.y)
	win.ShowCursor(win.FALSE) // a counter, not a switch: balanced by the one in undo_mouse_capture
	capture.applied = true
	mbi.mouse_motion.tracking = false // the cursor was just moved by us: that is not a look
}

@(private)
undo_mouse_capture :: proc() {
	capture := &mbi.mouse_capture
	if capture.applied == false do return

	win.ClipCursor(nil)
	win.ShowCursor(win.TRUE)
	capture.applied = false
	mbi.mouse_motion.tracking = false
}

/*
	Called by poll_events. While captured the look is how far the cursor is from the middle of the window, which is then put
	back, rather than the difference between two positions: a position stops changing at the edge of the screen and this
	does not. Returns true when it has set `mbi.mouse_motion` itself
*/
@(private)
update_mouse_capture :: proc() -> bool {
	capture := &mbi.mouse_capture
	if capture.active == false || win.GetForegroundWindow() != mbi.window {
		undo_mouse_capture()
		return false
	}
	if capture.applied == false {
		apply_mouse_capture()
		mbi.mouse_motion = {}
		return true
	}

	centre := confine_cursor_to_window() // again each frame: the window may have moved or been resized
	cursor:win.POINT
	win.GetCursorPos(&cursor)
	mbi.mouse_motion.delta = {f32(cursor.x - centre.x), f32(cursor.y - centre.y)}
	mbi.mouse_motion.tracking = true
	win.SetCursorPos(centre.x, centre.y)
	return true
}

