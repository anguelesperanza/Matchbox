#+build windows

package matchbox

import "core:sync"
import "core:testing"
import win "core:sys/windows"

/*
	Each side's Shift, Ctrl and Alt, the key and button a rebinding screen waits for, the hidden pointer, vsync, and the
	window's mode, size and position. Keys are driven by sending window_event_proc the messages Windows would; the window
	tests use a hidden window of their own, so nothing appears on the screen. They write to the one shared `mbi`, so each
	takes the lock and puts back what it touched
*/

@(private = "file")
Saved_State :: struct {
	keys_pressed, keys_released, keys_held, keys_repeated: #sparse [Key]bool,
	pressed_key:                                           Maybe(Key),
	gamepad_pressed:                                       bit_set[Button],
	gamepad:                                               type_of(mbi.gamepad),
	cursor_hidden:                                         bool,
	cursor_shape:                                          Cursor_Shape,
	cursors:                                               [Cursor_Shape]win.HCURSOR,
	window:                                                win.HWND,
	window_mode:                                           Window_Mode,
	windowed_area:                                         win.RECT,
	window_size:                                           [4]i32,
	vsync_off, did_resize:                                 bool,
}

@(private = "file")
save_state :: proc() -> Saved_State {
	sync.mutex_lock(&mbi_lock)
	saved := Saved_State{
		mbi.keys_pressed, mbi.keys_released, mbi.keys_held, mbi.keys_repeated, mbi.pressed_key, mbi.gamepad_pressed,
		mbi.gamepad, mbi.cursor_hidden, mbi.cursor_shape, mbi.cursors, mbi.window, mbi.window_mode, mbi.windowed_area,
		mbi.window_size, mbi.vsync_off, mbi.did_resize,
	}
	mbi.keys_pressed = {}
	mbi.keys_released = {}
	mbi.keys_held = {}
	mbi.keys_repeated = {}
	mbi.pressed_key = nil
	mbi.gamepad_pressed = {}
	mbi.gamepad = nil
	mbi.cursor_hidden = false
	mbi.cursor_shape = .ARROW
	mbi.window_mode = .WINDOWED
	return saved
}

@(private = "file")
restore_state :: proc(saved: Saved_State) {
	mbi.keys_pressed = saved.keys_pressed
	mbi.keys_released = saved.keys_released
	mbi.keys_held = saved.keys_held
	mbi.keys_repeated = saved.keys_repeated
	mbi.pressed_key = saved.pressed_key
	mbi.gamepad_pressed = saved.gamepad_pressed
	mbi.gamepad = saved.gamepad
	mbi.cursor_hidden = saved.cursor_hidden
	mbi.cursor_shape = saved.cursor_shape
	mbi.cursors = saved.cursors
	mbi.window = saved.window
	mbi.window_mode = saved.window_mode
	mbi.windowed_area = saved.windowed_area
	mbi.window_size = saved.window_size
	mbi.vsync_off = saved.vsync_off
	mbi.did_resize = saved.did_resize
	sync.mutex_unlock(&mbi_lock)
}

// lParam: the scan code is bits 16..23, 24 the extended-key flag, 30 "the key was already down"
@(private = "file")
key_lparam :: proc(scan_code: int, extended := false, repeat := false) -> win.LPARAM {
	lparam := win.LPARAM(scan_code) << 16
	if extended do lparam |= 1 << 24
	if repeat do lparam |= 1 << 30
	return lparam
}

// The left and right Shift's scan codes on every PC keyboard
@(private = "file")
Shift_Scan_Codes :: struct {
	left, right: int,
}

@(private = "file")
SHIFT_SCAN_CODES :: Shift_Scan_Codes{left = 0x2A, right = 0x36}

// What poll_events clears at the start of a frame
@(private = "file")
start_frame :: proc() {
	mbi.keys_pressed = {}
	mbi.keys_released = {}
	mbi.keys_repeated = {}
	mbi.pressed_key = nil
}

@(test)
each_side_of_shift_ctrl_and_alt_is_told_apart :: proc(t: ^testing.T) {
	saved := save_state()
	defer restore_state(saved)

	window_event_proc(nil, win.WM_KEYDOWN, win.VK_SHIFT, key_lparam(SHIFT_SCAN_CODES.right))
	testing.expect(t, is_key_pressed(.RIGHT_SHIFT))
	testing.expect(t, is_key_pressed(.SHIFT), "SHIFT answers for either side")
	testing.expect(t, is_key_pressed(.LEFT_SHIFT) == false)
	window_event_proc(nil, win.WM_KEYUP, win.VK_SHIFT, key_lparam(SHIFT_SCAN_CODES.right))
	testing.expect(t, is_key_released(.RIGHT_SHIFT))

	// The right Ctrl and Alt are the extended keys; Alt comes as WM_SYSKEYDOWN, which went unread before
	start_frame()
	window_event_proc(nil, win.WM_KEYDOWN, win.VK_CONTROL, key_lparam(0x1D, extended = true))
	testing.expect(t, is_key_pressed(.RIGHT_CONTROL))
	testing.expect(t, is_key_pressed(.CONTROL))
	testing.expect(t, is_key_pressed(.LEFT_CONTROL) == false)
	window_event_proc(nil, win.WM_SYSKEYDOWN, win.VK_MENU, key_lparam(0x38))
	testing.expect(t, is_key_pressed(.LEFT_ALT))
	testing.expect(t, is_key_pressed(.MENU))
	window_event_proc(nil, win.WM_SYSKEYUP, win.VK_MENU, key_lparam(0x38))
	testing.expect(t, is_key_held(.LEFT_ALT) == false)
	testing.expect(t, is_key_held(.MENU) == false)
	window_event_proc(nil, win.WM_KEYUP, win.VK_CONTROL, key_lparam(0x1D, extended = true))
}

@(test)
the_second_shift_down_is_a_press_of_its_own :: proc(t: ^testing.T) {
	saved := save_state()
	defer restore_state(saved)

	window_event_proc(nil, win.WM_KEYDOWN, win.VK_SHIFT, key_lparam(SHIFT_SCAN_CODES.left))
	start_frame()
	// Windows marks it a repeat, as SHIFT was already down; for RIGHT_SHIFT it is the first press
	window_event_proc(nil, win.WM_KEYDOWN, win.VK_SHIFT, key_lparam(SHIFT_SCAN_CODES.right, repeat = true))
	testing.expect(t, is_key_pressed(.RIGHT_SHIFT))
	testing.expect(t, is_key_pressed(.SHIFT) == false)
	testing.expect(t, is_key_held(.LEFT_SHIFT))
}

@(test)
a_side_windows_says_is_up_is_let_go :: proc(t: ^testing.T) {
	saved := save_state()
	defer restore_state(saved)

	// Both Shifts down, and letting one go sends nothing. The real keyboard has neither held, which GetKeyState reports
	window_event_proc(nil, win.WM_KEYDOWN, win.VK_SHIFT, key_lparam(SHIFT_SCAN_CODES.left))
	window_event_proc(nil, win.WM_KEYDOWN, win.VK_SHIFT, key_lparam(SHIFT_SCAN_CODES.right))
	start_frame()
	release_stuck_side_keys()
	testing.expect(t, is_key_released(.LEFT_SHIFT))
	testing.expect(t, is_key_released(.RIGHT_SHIFT))
	testing.expect(t, is_key_released(.SHIFT), "with neither side down, SHIFT is let go too")
	testing.expect(t, is_key_held(.SHIFT) == false)
}

@(test)
the_pressed_key_is_the_first_and_most_exact :: proc(t: ^testing.T) {
	saved := save_state()
	defer restore_state(saved)

	_, ok := get_pressed_key()
	testing.expect(t, ok == false, "nothing pressed yet")

	window_event_proc(nil, win.WM_KEYDOWN, win.VK_SHIFT, key_lparam(SHIFT_SCAN_CODES.left))
	window_event_proc(nil, win.WM_KEYDOWN, win.VK_Q, key_lparam(0x10))
	key, pressed := get_pressed_key()
	testing.expect(t, pressed)
	testing.expect_value(t, key, Key.LEFT_SHIFT)

	// A held key's auto-repeat is not a press
	start_frame()
	window_event_proc(nil, win.WM_KEYDOWN, win.VK_Q, key_lparam(0x10, repeat = true))
	_, ok = get_pressed_key()
	testing.expect(t, ok == false)

	start_frame()
	window_event_proc(nil, win.WM_KEYDOWN, win.VK_RETURN, key_lparam(0x1C, extended = true))
	key, _ = get_pressed_key()
	testing.expect_value(t, key, Key.KEYPAD_ENTER)
}

@(test)
the_pressed_gamepad_button_and_whether_a_pad_is_there :: proc(t: ^testing.T) {
	saved := save_state()
	defer restore_state(saved)

	_, ok := get_pressed_gamepad_button()
	testing.expect(t, ok == false)
	mbi.gamepad_pressed = {.DPAD_UP, .FACE_RIGHT}
	button, pressed := get_pressed_gamepad_button()
	testing.expect(t, pressed)
	testing.expect_value(t, button, Button.FACE_RIGHT) // first in Button's order
	testing.expect(t, is_gamepad_connected() == false, "no pad was read")
}

@(test)
a_hidden_cursor_is_hidden_over_the_window :: proc(t: ^testing.T) {
	saved := save_state()
	defer restore_state(saved)
	load_cursors()

	client := win.LPARAM(win.HTCLIENT)
	set_cursor_visible(false)
	win.SetCursor(mbi.cursors[.ARROW])
	testing.expect_value(t, window_event_proc(nil, win.WM_SETCURSOR, 0, client), 1)
	testing.expect(t, win.GetCursor() == nil)

	set_cursor_visible(true)
	testing.expect_value(t, window_event_proc(nil, win.WM_SETCURSOR, 0, client), 1)
	testing.expect(t, win.GetCursor() == mbi.cursors[.ARROW])
}

@(test)
turning_vsync_off_remakes_the_swapchain :: proc(t: ^testing.T) {
	saved := save_state()
	defer restore_state(saved)

	mbi.vsync_off = false
	mbi.did_resize = false
	set_vsync(true)
	testing.expect(t, mbi.did_resize == false, "already on: nothing to remake")
	set_vsync(false)
	testing.expect(t, mbi.vsync_off)
	testing.expect(t, mbi.did_resize)
}

@(private = "file")
create_hidden_window :: proc() -> win.HWND {
	style := win.WS_OVERLAPPEDWINDOW
	return win.CreateWindowExW(0, win.L("STATIC"), nil, style, 100, 120, 300, 200, nil, nil, nil, nil)
}

@(private = "file")
get_client_area :: proc() -> [4]i32 {
	area := get_window_area()
	return {area.left, area.top, area.right - area.left, area.bottom - area.top}
}

@(test)
the_window_is_sized_moved_and_put_back_after_fullscreen :: proc(t: ^testing.T) {
	saved := save_state()
	defer restore_state(saved)
	mbi.window = create_hidden_window()
	defer win.DestroyWindow(mbi.window)

	set_window_size(320, 180)
	set_window_position({140, 160})
	testing.expect_value(t, get_client_area(), [4]i32{140, 160, 320, 180})
	testing.expect_value(t, get_window_position(), [2]i32{140, 160})

	// Borderless keeps the drawing area where it was, with no title bar
	set_window_mode(.BORDERLESS)
	testing.expect_value(t, get_client_area(), [4]i32{140, 160, 320, 180})
	style := u32(win.GetWindowLongW(mbi.window, win.GWL_STYLE))
	testing.expect(t, style & win.WS_CAPTION == 0)

	// Fullscreen covers the monitor; a size set meanwhile is for afterwards
	set_window_mode(.FULLSCREEN)
	monitor := get_monitor_size()
	testing.expect(t, monitor.x > 0 && monitor.y > 0)
	area := get_client_area()
	testing.expect_value(t, area.zw, monitor)
	set_window_size(400, 240)
	testing.expect_value(t, get_client_area().zw, monitor)

	set_window_mode(.WINDOWED)
	testing.expect_value(t, get_window_mode(), Window_Mode.WINDOWED)
	testing.expect_value(t, get_client_area(), [4]i32{140, 160, 400, 240})
	style = u32(win.GetWindowLongW(mbi.window, win.GWL_STYLE))
	testing.expect(t, style & win.WS_CAPTION == win.WS_CAPTION)
	testing.expect(t, win.IsWindowVisible(mbi.window) == false, "a hidden window stays hidden")

	testing.expect(t, get_monitor_refresh_rate() >= 0)
}
