#+build windows

package matchbox

/*
	Events
	======
	Handles the events that trigger window callback procedure in window.odin
*/

import win "core:sys/windows"
import "base:runtime"
import "core:reflect"


/*The window callback procedure for processing events (a win32 requirement)*/
@(private)
window_event_proc :: proc "stdcall" (window: win.HWND, message: win.UINT, wParam: win.WPARAM, lParam: win.LPARAM) -> win.LRESULT {
	context = runtime.default_context()
	switch message {
		case win.WM_ERASEBKGND:
			return 1
		// Off by default, so a game that never heard of this still closes: DefWindowProc destroys the window. With
		// set_close_confirmation on, nothing is destroyed here and the game decides (is_close_requested, stop_running)
		case win.WM_CLOSE:
			if mbi.close_confirmation {
				mbi.close_requested = true
				return 0
			}
		case win.WM_QUIT:
			stop_running()
		case win.WM_DESTROY:
			stop_running()
		case win.WM_SETFOCUS:
			mbi.window_status.focused = true
		case win.WM_KILLFOCUS:
			mbi.window_status.focused = false
			mbi.keys_pressed = {}
			mbi.keys_released = {}
			mbi.keys_held = {}
			mbi.keys_repeated = {}
			mbi.typed_high_surrogate = 0
			if win.GetCapture() == window do win.ReleaseCapture()
	
			for &pad in mbi.gamepads {
				pad.pressed = {}
				pad.released = {}
				pad.held = {}
			}

			mbi.mouse_pressed = {}
			mbi.mouse_released = {}
			mbi.mouse_held = {}
			release_all_touches()

		case win.WM_GETMINMAXINFO:
			if mbi.minimum_window_size[0] > 0 || mbi.minimum_window_size[1] > 0 {
				info := (^win.MINMAXINFO)(uintptr(lParam))
				info.ptMinTrackSize = calculate_minimum_tracking_size(mbi.minimum_window_size, win.GetWindowLongW(window, win.GWL_STYLE))
				return 0
			}
		case win.WM_SIZE:
			mbi.did_resize = true
			mbi.window_status.minimized = wParam == win.SIZE_MINIMIZED
			if wParam != win.SIZE_MINIMIZED {
				size := [2]i32{i32(win.LOWORD(lParam)), i32(win.HIWORD(lParam))}
				// Compared, since a restore from the taskbar sends the size the window already had
				if size != mbi.window_size do mbi.window_status.resize_pending = true
				mbi.window_size = size
			}
		// Alt, F10 and keys held with Alt arrive as WM_SYSKEY*: the same keys to a game. DefWindowProc still sees them after,
		// which is what keeps Alt+F4 closing the window
		case win.WM_KEYDOWN, win.WM_SYSKEYDOWN:
			if key, ok := get_key_from_message(wParam, lParam); ok {
				// Bit 30 of lParam is the key's state before this message: set means it was already down, so this is the
				// keyboard's auto-repeat. Only a first press counts as pressed, so a shortcut fires once however long it is held
				is_repeat := (lParam & (1 << 30)) != 0
				press_key(key, is_repeat)
				// The keypad's Enter is RETURN to Windows, so it answers as RETURN as well as KEYPAD_ENTER
				if key == .KEYPAD_ENTER do press_key(.RETURN, is_repeat)
				// Bit 30 belongs to SHIFT, not to the side: with one Shift held, the other's first press would read as a repeat
				side, has_side := get_side_key(wParam, lParam)
				if has_side do press_key(side, mbi.keys_held[side])
				// Rebinding wants the exact key the player pressed: LEFT_SHIFT, not SHIFT
				if is_repeat == false && mbi.pressed_key == nil do mbi.pressed_key = side if has_side else key
			}
		case win.WM_KEYUP, win.WM_SYSKEYUP:
			if key, ok := get_key_from_message(wParam, lParam); ok {
				release_key(key)
				if key == .KEYPAD_ENTER do release_key(.RETURN)
				if side, has_side := get_side_key(wParam, lParam); has_side do release_key(side)
			}

		// A tap of Alt or F10 opens the window's menu bar, and Alt with a letter looks for a menu item and beeps. The game
		// has no menu, and while Windows waits in that mode the game's loop stops. Alt+Space (the window menu) is left alone
		case win.WM_SYSCOMMAND:
			if wParam & 0xFFF0 == win.SC_KEYMENU && lParam != ' ' do return 0

		// The text the layout made of the keys, one UTF-16 unit at a time: a character outside the BMP arrives as two
		case win.WM_CHAR:
			add_typed_unit(u16(wParam))

		case win.WM_MOUSEMOVE:
			mbi.mouse_position = {win.GET_X_LPARAM(lParam),win.GET_Y_LPARAM(lParam)}
			if !is_mouse_message_from_touch() do set_touch_inactive()

		// A touch screen's fingers (touch.odin). Carried over from main and untested: the user has no touch screen to check
		// them on. Not returned from: DefWindowProc still turns the first finger into the mouse messages above
		case win.WM_POINTERDOWN, win.WM_POINTERUPDATE, win.WM_POINTERUP, win.WM_POINTERCAPTURECHANGED:
			update_touch_from_pointer(window, message, wParam)
			
		// Added, not assigned: two wheel messages in one frame are both the player's, and the sum saturates rather than wraps
		case win.WM_MOUSEWHEEL:
			mbi.mouse_wheel_value = add_wheel_delta(mbi.mouse_wheel_value, win.GET_WHEEL_DELTA_WPARAM(wParam))
		case win.WM_MOUSEHWHEEL:
			mbi.mouse_wheel_horizontal_value = add_wheel_delta(mbi.mouse_wheel_horizontal_value, win.GET_WHEEL_DELTA_WPARAM(wParam))

		// The cursor over the window's own area is the one the game chose. Elsewhere (the title bar, the borders) Windows chooses
		case win.WM_SETCURSOR:
			if win.LOWORD(lParam) == win.HTCLIENT && mbi.mouse_capture.applied == false {
				if mbi.cursor_hidden {
					win.SetCursor(nil)
					return 1
				}
				cursor := mbi.cursors[mbi.cursor_shape]
				if cursor != nil {
					win.SetCursor(cursor)
					return 1
				}
			}

		case win.WM_DROPFILES:
			add_dropped_files(win.HDROP(wParam))

		case win.WM_LBUTTONDOWN:
			mbi.mouse_pressed[.LEFT] = true
			mbi.mouse_held[.LEFT] = true
		case win.WM_RBUTTONDOWN:
			mbi.mouse_pressed[.RIGHT] = true
			mbi.mouse_held[.RIGHT] = true
		case win.WM_MBUTTONDOWN:
			mbi.mouse_pressed[.MIDDLE] = true
			mbi.mouse_held[.MIDDLE] = true
		
		case win.WM_XBUTTONDOWN: // The two side buttons on some mice
			switch win.GET_XBUTTON_WPARAM(wParam) {
				case win.XBUTTON1:
					mbi.mouse_pressed[.SIDE_1] = true
					mbi.mouse_held[.SIDE_1] = true
				case win.XBUTTON2:
					mbi.mouse_pressed[.SIDE_2] = true
					mbi.mouse_held[.SIDE_2] = true
					
			}

		case win.WM_LBUTTONUP:
			mbi.mouse_held[.LEFT] = false
			mbi.mouse_released[.LEFT] = true
		case win.WM_RBUTTONUP:
			mbi.mouse_held[.RIGHT] = false
			mbi.mouse_released[.RIGHT] = true
		case win.WM_MBUTTONUP:
			mbi.mouse_held[.MIDDLE] = false
			mbi.mouse_released[.MIDDLE] = true
		
		case win.WM_XBUTTONUP: // The two side buttons on some mice
			switch win.GET_XBUTTON_WPARAM(wParam){
				case win.XBUTTON1:
					mbi.mouse_held[.SIDE_1] = false
					mbi.mouse_released[.SIDE_1] = true
				case win.XBUTTON2:
					mbi.mouse_held[.SIDE_2] = false
					mbi.mouse_released[.SIDE_2] = true
			}
		}

	// A drag that leaves the window still has to end in the window's hands: while any button is down the window owns the
	// pointer (SetCapture), so the move and the release are seen however far outside it goes, and `held` cannot stick
	switch message {
	case win.WM_LBUTTONDOWN, win.WM_RBUTTONDOWN, win.WM_MBUTTONDOWN, win.WM_XBUTTONDOWN,
	     win.WM_LBUTTONUP, win.WM_RBUTTONUP, win.WM_MBUTTONUP, win.WM_XBUTTONUP:
		update_pointer_capture(window)
	}

	return win.DefWindowProcW(window, message, wParam, lParam)
}

/*Holds the pointer for the window while a mouse button is down and gives it back when the last one is released*/
@(private)
update_pointer_capture :: proc(window: win.HWND) {
	any_held := false
	for held in mbi.mouse_held do any_held ||= held
	if any_held {
		if win.GetCapture() != window do win.SetCapture(window)
	} else if win.GetCapture() == window {
		win.ReleaseCapture()
	}
}

/*Reads the files of a drop into this frame's list, with the window position they landed at, and gives the drop back to the shell*/
@(private)
add_dropped_files :: proc(drop: win.HDROP) {
	defer win.DragFinish(drop)
	heap := runtime.heap_allocator()

	point: win.POINT
	win.DragQueryPoint(drop, &point)

	count := win.DragQueryFileW(drop, 0xFFFFFFFF, nil, 0)
	for index in 0 ..< count {
		length := win.DragQueryFileW(drop, index, nil, 0)
		units := make([]u16, length + 1, heap)
		defer delete(units, heap)
		win.DragQueryFileW(drop, index, raw_data(units), length + 1)
		path, error := win.utf16_to_utf8(units[:length], heap)
		if error != nil do continue
		append(&mbi.dropped_files, Dropped_File{path = path, position = {point.x, point.y}})
	}
}

/*
	The Key a key message is for. Windows' virtual keys are what Key is made of, so most pass straight through; the keypad's
	Enter is the one a virtual key cannot tell from the main Enter, and is told by the extended-key bit (lParam bit 24).
	`ok` is false for a key Key has no name for
*/
@(private)
get_key_from_message :: proc(wParam: win.WPARAM, lParam: win.LPARAM) -> (key: Key, ok: bool) {
	if wParam == win.VK_RETURN && (lParam & (1 << 24)) != 0 do return .KEYPAD_ENTER, true
	key = Key(wParam)
	return key, reflect.enum_value_has_name(key)
}

/*
	Which side's Shift, Ctrl or Alt a key message is for. Windows sends SHIFT, CONTROL and MENU; the side is in the scan
	code for Shift (both Shifts are ordinary keys) and in the extended-key bit (lParam bit 24) for Ctrl and Alt, whose right
	ones are the extended keys
*/
@(private)
get_side_key :: proc(wParam: win.WPARAM, lParam: win.LPARAM) -> (key: Key, ok: bool) {
	extended := (lParam & (1 << 24)) != 0
	switch wParam {
	case win.VK_SHIFT:
		scan_code := win.UINT((lParam >> 16) & 0xFF)
		if win.MapVirtualKeyW(scan_code, win.MAPVK_VSC_TO_VK_EX) == win.VK_RSHIFT do return .RIGHT_SHIFT, true
		return .LEFT_SHIFT, true
	case win.VK_CONTROL:
		return .RIGHT_CONTROL if extended else .LEFT_CONTROL, true
	case win.VK_MENU:
		return .RIGHT_ALT if extended else .LEFT_ALT, true
	}
	return {}, false
}

/*
	Called by poll_events after the messages. With both Shifts held, letting one go sends no WM_KEYUP (Windows reports
	SHIFT, which is still down), so a side that Windows says is up is let go here, and the either-side key with it once
	neither side is down
*/
@(private)
release_stuck_side_keys :: proc() {
	Side_Pair :: struct {
		either, left, right: Key,
	}
	pairs := [?]Side_Pair{{.SHIFT, .LEFT_SHIFT, .RIGHT_SHIFT}, {.CONTROL, .LEFT_CONTROL, .RIGHT_CONTROL}, {.MENU, .LEFT_ALT, .RIGHT_ALT}}
	for pair in pairs {
		for side in ([2]Key{pair.left, pair.right}) {
			if mbi.keys_held[side] && win.GetKeyState(i32(side)) >= 0 do release_key(side)
		}
		if mbi.keys_held[pair.either] && mbi.keys_held[pair.left] == false && mbi.keys_held[pair.right] == false {
			release_key(pair.either)
		}
	}
}

/*
	Adds one UTF-16 unit from WM_CHAR to this frame's typed text. Control characters are skipped (Backspace, Tab and Enter
	come in as keys). The first half of a surrogate pair is held until its second arrives; a lone half is dropped
*/
@(private)
add_typed_unit :: proc(unit: u16) {
	character: rune
	switch {
	case unit < 0x20 || unit == 0x7F:
		return
	case unit >= 0xD800 && unit <= 0xDBFF:
		mbi.typed_high_surrogate = unit
		return
	case unit >= 0xDC00 && unit <= 0xDFFF:
		high := mbi.typed_high_surrogate
		mbi.typed_high_surrogate = 0
		if high == 0 do return
		character = rune(0x10000) + (rune(high - 0xD800) << 10) + rune(unit - 0xDC00)
	case:
		mbi.typed_high_surrogate = 0
		character = rune(unit)
	}

	add_typed_rune(character)
}

/*Process the events sent to the window (events/inputs/etc)*/
poll_events :: proc() {

	wait_for_gpu_present() // vsync's wait, before anything is read so the frame shows the newest input
	wait_for_next_frame() // set_target_frame_rate's cap, before the clock is read so delta time includes the wait
	tick_clock(&mbi.clock, read_performance_counter())

	free_all(context.allocator)
	
	// Before processing messages clear the input for keys pressed
	mbi.keys_pressed = {}
	mbi.keys_released = {}
	mbi.keys_repeated = {}
	mbi.typed_text_length = 0
	mbi.close_requested = false
	mbi.pressed_key = nil
	
	mbi.mouse_pressed = {}
	mbi.mouse_released = {}

	
	mbi.mouse_wheel_value = 0
	mbi.mouse_wheel_horizontal_value = 0
	clear_dropped_files()
	start_touch_frame()

	event_message:win.MSG

	for win.PeekMessageW(lpMsg = &event_message, hWnd = mbi.window, wMsgFilterMin = 0,wMsgFilterMax = 0,wRemoveMsg = win.PM_REMOVE){
		win.TranslateMessage(lpMsg = &event_message)
		win.DispatchMessageW(lpMsg = &event_message)
	}

	release_stuck_side_keys()

	update_window_status()

	if update_mouse_capture() == false {
		update_mouse_motion(&mbi.mouse_motion, {f32(mbi.mouse_position.x), f32(mbi.mouse_position.y)}, true)
	}

	update_gamepads()
	update_input_script() // last: a script's holds are set again over what the messages said
}

/*
	One WM_POINTER message into the touches, for a finger only: a pen or a touchpad is left to the mouse messages
	Windows makes of it. Positions come in screen pixels and go to the window's, as WM_MOUSEMOVE's are. Pressure stays 0:
	it needs GetPointerTouchInfo, which Odin's bindings lack. Carried over from main's SDL3 version and untested
*/
@(private = "file")
update_touch_from_pointer :: proc(window:win.HWND, message:win.UINT, wParam:win.WPARAM) {
	pointer_id := win.UINT(win.LOWORD(wParam))
	// Capture lost means the pointer is gone, so GetPointerInfo may have nothing to say: lift it where it last was
	if message == win.WM_POINTERCAPTURECHANGED {
		if slot := find_touch_slot(i64(pointer_id)); slot >= 0 do release_touch(i64(pointer_id), mbi.touch_input.touches[slot].position)
		return
	}
	info:win.POINTER_INFO
	if !win.GetPointerInfo(pointer_id, &info) || info.pointerType != .PT_TOUCH do return

	point := info.ptPixelLocation
	win.ScreenToClient(window, &point)
	position := [2]f32{f32(point.x), f32(point.y)}
	id := i64(pointer_id)
	switch message {
	case win.WM_POINTERDOWN:
		press_touch(id, position)
	case win.WM_POINTERUPDATE:
		move_touch(id, position)
	case win.WM_POINTERUP:
		release_touch(id, position)
	}
}

/*
	Whether the mouse message being handled was made by Windows from a touch or a pen, which marks it with this signature
	in GetMessageExtraInfo. Such a move is a finger, not a real mouse, and must not clear is_touch_active
*/
@(private = "file")
is_mouse_message_from_touch :: proc() -> bool {
	extra := u32(uintptr(win.GetMessageExtraInfo()))
	return extra & 0xFFFFFF00 == 0xFF515700
}
