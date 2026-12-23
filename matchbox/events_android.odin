#+build linux:android

package matchbox

/*
	Events (Android)
	================
	Android's input arrives on the app's looper, and native_app_glue hands each event to on_input_event while
	poll_events drains the looper. The answers land in the same fields the PC's messages fill (input_nri.odin), so
	is_key_pressed and get_mouse_position mean the same on both:
	- every finger is a Touch (touch.odin), and the first finger down is also the mouse's LEFT, as on the 3DS and the
	  Vita. The mouse ignores a second finger until the first lifts: a game polling one pointer would otherwise see it
	  jump between fingers
	- a mouse (a phone takes one over USB or Bluetooth) is the mouse, its buttons and its wheel
	- a keyboard's keys map onto Key (the PC's virtual-key values); Back is ESCAPE
	- a pad's buttons and sticks are the pad's (gamepad_android.odin)
*/

import "core:c"
import "core:sys/android"
import glue "core:sys/android/native_app_glue"
import java "vendor:android/java"

/*
	Called once at the start of every frame. Drains the looper; while Android has the window, sleeps in it until the
	window comes back or the app is closed, so a game in the background neither draws nor spins
*/
poll_events :: proc() {
	wait_for_next_frame() // set_target_frame_rate's cap, before the clock is read so delta time includes the wait

	free_all(context.allocator)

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

	process_looper_events(wait = false)
	if mbi.window == nil && mbi.app.destroyRequested == 0 {
		set_audio_output_paused(true)
		for mbi.window == nil && mbi.app.destroyRequested == 0 do process_looper_events(wait = true)
		set_audio_output_paused(false)
		// The time away is not a frame: without this the first frame back would move everything by minutes
		mbi.clock.ticked = false
		mbi.frame_pacing.next_deadline = 0
	}
	if mbi.app.destroyRequested != 0 do stop_running()
	tick_clock(&mbi.clock, read_performance_counter())

	// A turned phone gives the window a new size without a new window: the swapchain follows (begin_gpu_frame compares
	// sizes); the game hears of it through is_window_resized as it does on PC
	if size := get_android_window_size(); size != {0, 0} && size != mbi.window_size {
		mbi.window_size = size
		mbi.window_status.resize_pending = true
	}
	update_window_status()

	_, touching := mbi.touch_pointer.?
	update_mouse_motion(&mbi.mouse_motion, {f32(mbi.mouse_position.x), f32(mbi.mouse_position.y)}, touching || mbi.mouse_held[.LEFT] || mbi.mouse_held[.RIGHT] || mbi.mouse_held[.MIDDLE])
	update_gamepads()
	update_input_script() // last: a script's holds are set again over what the events said
}

/*native_app_glue's input handler. 1 keeps an event from Android; 0 lets it have it (the volume keys, the home gesture)*/
@(private)
on_input_event :: proc(app:^glue.android_app, event:^android.AInputEvent) -> i32 {
	source := android.AInputEvent_getSource(event)
	#partial switch android.AInputEvent_getType(event) {
	case .KEY:
		if is_gamepad_source(source) && handle_gamepad_key(event) do return 1
		return handle_key_event(event)
	case .MOTION:
		if .JOYSTICK in source do return handle_gamepad_motion(event)
		if .MOUSE in source do return handle_mouse_motion(event)
		if .CLASS_POINTER in source do return handle_touch(event)
	}
	return 0
}

@(private = "file")
handle_key_event :: proc(event:^android.AInputEvent) -> i32 {
	// The character first, and for every key: the soft keyboard's "@" or "," has no Key of its own but is still typed
	typed := false
	if android.AKeyEvent_getAction(event) == .DOWN {
		if character, has_character := get_key_character(event); has_character {
			add_typed_rune(character)
			typed = true
		}
	}
	key, known := get_key_from_android(android.AKeyEvent_getKeyCode(event))
	if !known do return 1 if typed else 0
	#partial switch android.AKeyEvent_getAction(event) {
	case .DOWN:
		if _, has := mbi.pressed_key.?; !has do mbi.pressed_key = key
		press_key(key, android.AKeyEvent_getRepeatCount(event) > 0)
		if side, has_side := get_either_side_key(key); has_side do press_key(side, mbi.keys_held[side])
	case .UP:
		release_key(key)
		if side, has_side := get_either_side_key(key); has_side do release_key(side)
	}
	return 1
}

/*
	The character a key event types, from the device's key map with the event's Shift and Alt. A native event carries only
	the key code, and the map that turns it into a character is Java's (KeyCharacterMap), so this is a Java call a key
	press; a person types a few a second. Text the soft keyboard sends whole (an emoji, a word from its suggestions) comes
	as one event with no key code and does not arrive: NativeActivity's view has no editor for it to write into
*/
@(private = "file")
get_key_character :: proc(event:^android.AInputEvent) -> (character:rune, ok:bool) {
	if java.push_local_frame() != nil do return
	defer java.pop_local_frame_all()
	key_map, exception := java.KeyCharacterMap_load(android.AInputEvent_getDeviceId(event))
	value:i32
	if exception == nil {
		code := java.KeyEvent_KeyCode(android.AKeyEvent_getKeyCode(event))
		meta := transmute(java.KeyEvent_MetaState)android.AKeyEvent_getMetaState(event)
		value, exception = java.KeyCharacterMap_get(key_map, code, meta)
	}
	if exception != nil {
		log_java_exception("reading a key's character", exception)
		return
	}
	// 0 is a key with no character, and a negative value an accent waiting for the next key: neither is text yet
	if value <= 0 do return
	character = rune(value)
	// Enter, Tab and Backspace are read as keys, the same as the PC's WM_CHAR skips them
	if character < 0x20 || character == 0x7F do return
	return character, true
}

/*Android names each side of Shift, Ctrl and Alt; the PC's SHIFT, CONTROL and MENU answer for either, so they go down too*/
@(private = "file")
get_either_side_key :: proc(key:Key) -> (either:Key, ok:bool) {
	#partial switch key {
	case .LEFT_SHIFT, .RIGHT_SHIFT: return .SHIFT, true
	case .LEFT_CONTROL, .RIGHT_CONTROL: return .CONTROL, true
	case .LEFT_ALT, .RIGHT_ALT: return .MENU, true
	}
	return {}, false
}

/*
	Every finger goes to the touches; the finger first down is also the mouse's LEFT until it lifts. Positions are the
	window's pixels, top left, as the PC's. CANCEL is Android taking the gesture (a system swipe): every press ends as a
	release, so nothing stays held
*/
@(private = "file")
handle_touch :: proc(event:^android.AInputEvent) -> i32 {
	update_touches_from_event(event)

	packed := android.AMotionEvent_getAction(event)
	index := c.size_t(packed.pointer_index)
	id := android.AMotionEvent_getPointerId(event, index)
	switch packed.action {
	case .DOWN, .POINTER_DOWN:
		if _, touching := mbi.touch_pointer.?; touching do return 1
		mbi.touch_pointer = id
		set_mouse_position_from_event(event, index)
		mbi.mouse_motion.tracking = false // a new touch starts a drag; it does not jump from where the last one lifted
		mbi.mouse_pressed[.LEFT] = true
		mbi.mouse_held[.LEFT] = true
	case .MOVE:
		pointer, touching := mbi.touch_pointer.?
		if !touching do return 1
		for i in 0 ..< android.AMotionEvent_getPointerCount(event) {
			if android.AMotionEvent_getPointerId(event, i) == pointer do set_mouse_position_from_event(event, i)
		}
	case .UP, .POINTER_UP, .CANCEL:
		pointer, touching := mbi.touch_pointer.?
		if !touching || (packed.action != .CANCEL && pointer != id) do return 1
		if packed.action != .CANCEL do set_mouse_position_from_event(event, index)
		mbi.touch_pointer = nil
		mbi.mouse_held[.LEFT] = false
		mbi.mouse_released[.LEFT] = true
	case .HOVER_ENTER, .HOVER_MOVE, .HOVER_EXIT, .SCROLL, .BUTTON_PRESS, .BUTTON_RELEASE, .OUTSIDE:
	}
	return 1
}

/*
	One motion event into the touches. DOWN and POINTER_DOWN name the finger that landed, UP and POINTER_UP the one that
	lifted, by `pointer_index`; every other finger in the event is where it is now, so each is moved as well, MOVE
	carrying only positions. Pressure is Android's own, which a phone can report above 1, so it is clamped
*/
@(private = "file")
update_touches_from_event :: proc(event:^android.AInputEvent) {
	packed := android.AMotionEvent_getAction(event)
	if packed.action == .CANCEL {
		release_all_touches()
		return
	}
	changed := c.size_t(packed.pointer_index)
	for i in 0 ..< android.AMotionEvent_getPointerCount(event) {
		id := i64(android.AMotionEvent_getPointerId(event, i))
		position := [2]f32{android.AMotionEvent_getX(event, i), android.AMotionEvent_getY(event, i)}
		pressure := clamp(android.AMotionEvent_getPressure(event, i), 0, 1)
		is_changed := i == changed
		#partial switch packed.action {
		case .DOWN, .POINTER_DOWN:
			if is_changed do press_touch(id, position, pressure)
			else do move_touch(id, position, pressure)
		case .UP, .POINTER_UP:
			if is_changed do release_touch(id, position)
			else do move_touch(id, position, pressure)
		case .MOVE:
			move_touch(id, position, pressure)
		}
	}
}

/*A mouse: the pointer, its buttons as the PC's, and the wheel in the PC's steps of 120*/
@(private = "file")
handle_mouse_motion :: proc(event:^android.AInputEvent) -> i32 {
	set_touch_inactive()
	packed := android.AMotionEvent_getAction(event)
	set_mouse_position_from_event(event, 0)
	if packed.action == .SCROLL {
		mbi.mouse_wheel_value = add_wheel_delta(mbi.mouse_wheel_value, i16(android.AMotionEvent_getAxisValue(event, .VSCROLL, 0) * 120))
		mbi.mouse_wheel_horizontal_value = add_wheel_delta(mbi.mouse_wheel_horizontal_value, i16(android.AMotionEvent_getAxisValue(event, .HSCROLL, 0) * 120))
		return 1
	}
	buttons := android.AMotionEvent_getButtonState(event)
	set_mouse_button(.LEFT, .PRIMARY in buttons)
	set_mouse_button(.RIGHT, .SECONDARY in buttons)
	set_mouse_button(.MIDDLE, .TERTIARY in buttons)
	set_mouse_button(.SIDE_1, .BACK in buttons)
	set_mouse_button(.SIDE_2, .FORWARD in buttons)
	return 1
}

@(private = "file")
set_mouse_button :: proc(mouse:Mouse, down:bool) {
	if down == mbi.mouse_held[mouse] do return
	mbi.mouse_held[mouse] = down
	if down do mbi.mouse_pressed[mouse] = true
	else do mbi.mouse_released[mouse] = true
}

@(private = "file")
set_mouse_position_from_event :: proc(event:^android.AInputEvent, index:c.size_t) {
	mbi.mouse_position = {i32(android.AMotionEvent_getX(event, index)), i32(android.AMotionEvent_getY(event, index))}
}

/*Lets go of every key, button and finger; for focus going to another app, which takes the lifts with it*/
@(private)
release_all_input :: proc() {
	mbi.keys_pressed = {}
	mbi.keys_released = {}
	mbi.keys_held = {}
	mbi.keys_repeated = {}
	mbi.mouse_pressed = {}
	mbi.mouse_released = {}
	mbi.mouse_held = {}
	mbi.touch_pointer = nil
	release_all_touches()
	for &pad in mbi.gamepads {
		pad.current = {}
		pad.pressed = {}
		pad.released = {}
		pad.held = {}
	}
}

/*
	The Key for an Android key code, or false for one Key has no name for. Back is ESCAPE: it is the phone's way out of
	a screen, as Escape is a PC game's, and a game that quits on ESCAPE quits on Back. Handled here, Back no longer closes
	the app by itself, so a game decides what it means
*/
@(private)
get_key_from_android :: proc(code:android.AKeyCode) -> (key:Key, ok:bool) {
	#partial switch code {
	case .A ..= .Z: return Key(int(Key.A) + int(code - .A)), true
	case .NUM0 ..= .NUM9: return Key(int(Key._0) + int(code - .NUM0)), true
	case .NUMPAD_0 ..= .NUMPAD_9: return Key(int(Key.NUMPAD_0) + int(code - .NUMPAD_0)), true
	case .F1 ..= .F12: return Key(int(Key.F1) + int(code - .F1)), true
	case .BACK, .ESCAPE: return .ESCAPE, true
	case .DEL: return .BACK, true // Android's DEL is the backspace key; FORWARD_DEL is Delete
	case .FORWARD_DEL: return .DELETE, true
	case .TAB: return .TAB, true
	case .ENTER: return .RETURN, true
	case .NUMPAD_ENTER: return .KEYPAD_ENTER, true
	case .SPACE: return .SPACE, true
	case .SHIFT_LEFT: return .LEFT_SHIFT, true
	case .SHIFT_RIGHT: return .RIGHT_SHIFT, true
	case .CTRL_LEFT: return .LEFT_CONTROL, true
	case .CTRL_RIGHT: return .RIGHT_CONTROL, true
	case .ALT_LEFT: return .LEFT_ALT, true
	case .ALT_RIGHT: return .RIGHT_ALT, true
	case .CAPS_LOCK: return .CAPITAL, true
	case .NUM_LOCK: return .NUMLOCK, true
	case .SCROLL_LOCK: return .SCROLL_LOCK, true
	case .BREAK: return .PAUSE, true
	case .SYSRQ: return .SNAPSHOT, true
	case .INSERT: return .INSERT, true
	case .MOVE_HOME: return .HOME, true
	case .MOVE_END: return .END, true
	case .PAGE_UP: return .PRIOR, true
	case .PAGE_DOWN: return .NEXT, true
	case .DPAD_UP: return .UP, true
	case .DPAD_DOWN: return .DOWN, true
	case .DPAD_LEFT: return .LEFT, true
	case .DPAD_RIGHT: return .RIGHT, true
	case .NUMPAD_MULTIPLY: return .MULTIPLY, true
	case .NUMPAD_ADD: return .ADD, true
	case .NUMPAD_SUBTRACT: return .SUBTRACT, true
	case .NUMPAD_DOT: return .DECIMAL, true
	case .NUMPAD_DIVIDE: return .DIVIDE, true
	case .SEMICOLON: return .SEMICOLON, true
	case .EQUALS: return .EQUALS, true
	case .COMMA: return .COMMA, true
	case .MINUS: return .MINUS, true
	case .PERIOD: return .PERIOD, true
	case .SLASH: return .SLASH, true
	case .GRAVE: return .GRAVE, true
	case .LEFT_BRACKET: return .LEFT_BRACKET, true
	case .BACKSLASH: return .BACKSLASH, true
	case .RIGHT_BRACKET: return .RIGHT_BRACKET, true
	case .APOSTROPHE: return .APOSTROPHE, true
	}
	return {}, false
}
