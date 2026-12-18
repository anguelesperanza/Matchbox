#+build windows, linux:android

package matchbox

/*
	Input (PC and Android)
	======================
	The enums and the answers a game polls, filled by each platform's poll_events: events_windows.odin from Win32 messages,
	events_android.odin from the input queue. What talks to the OS itself (the cursor, the clipboard, the mouse lock) is in
	input_windows.odin and input_android.odin
*/

import "base:runtime"
import "core:unicode/utf8"

Button :: enum u32 {
	// Misc.
    START,
	SELECT,
	
	// Face Buttons
    FACE_DOWN,
    FACE_RIGHT,
    FACE_LEFT,
    FACE_UP,

    // DPAD
    DPAD_UP,
    DPAD_DOWN,
    DPAD_LEFT,
    DPAD_RIGHT,

	// Shoulder Buttons
    LEFT_SHOULDER,
    RIGHT_SHOULDER,

    // Thumstricks
    LEFT_THUMBSTICK,
    RIGHT_THUMBSTICK,

	// Triggers
    LEFT_TRIGGER,
    RIGHT_TRIGGER,
}

/*
	A keyboard key. The values are Windows' virtual-key codes, written as numbers so Android, which has no core:sys/windows,
	shares the one list: the PC's WM_KEYDOWN hands over these codes as they are, and events_android.odin maps Android's key
	codes onto them. Not read through GameInput: keyboard input was done before GameInput came in.
	Indexes `#sparse` arrays, as there are gaps between the values
*/
Key :: enum {
	BACK = 0x08, 
	TAB = 0x09, 
	CLEAR = 0x0C,
	RETURN = 0x0D,
	SHIFT = 0x10,
	CONTROL = 0x11,
	MENU = 0x12,
	PAUSE = 0x13,
	CAPITAL = 0x14,
	KANA = 0x15,
	HANGUEL = 0x15,
	HANGUL = 0x15,
	IME_ON = 0x16,
	JUNJA = 0x17,
	FINAL = 0x18,
	HANJA = 0x19,
	KANJI = 0x19,
	IME_OFF = 0x1A,
	ESCAPE = 0x1B,
	CONVERT = 0x1C,
	NONCONVERT = 0x1D,
	ACCEPT = 0x1E,
	MODECHANGE = 0x1F,
	SPACE = 0x20,
	PRIOR = 0x21,
	NEXT = 0x22,
	END = 0x23,
	HOME = 0x24,
	LEFT = 0x25,
	UP = 0x26,
	RIGHT = 0x27,
	DOWN = 0x28,
	SELECT = 0x29,
	PRINT = 0x2A,
	EXECUTE = 0x2B,
	SNAPSHOT = 0x2C,
	INSERT = 0x2D,
	DELETE = 0x2E,
	HELP = 0x2F,
    _0 = 0x30,
    _1 = 0x31,
    _2 = 0x32,
    _3 = 0x33,
    _4 = 0x34,
    _5 = 0x35,
    _6 = 0x36,
    _7 = 0x37,
    _8 = 0x38,
    _9 = 0x39,
	A = 0x41,
	B = 0x42,
	C = 0x43,
	D = 0x44,
	E = 0x45,
	F = 0x46,
	G = 0x47,
	H = 0x48,
	I = 0x49,
	J = 0x4A,
	K = 0x4B,
	L = 0x4C,
	M = 0x4D,
	N = 0x4E,
	O = 0x4F,
	P = 0x50,
	Q = 0x51,
	R = 0x52,
	S = 0x53,
	T = 0x54,
	U = 0x55,
	V = 0x56,
	W = 0x57,
	X = 0x58,
	Y = 0x59,
	Z = 0x5A,

	// The keypad. Numbers only arrive with NumLock on; with it off Windows sends the arrows, Home, End and so on instead
	NUMPAD_0 = 0x60,
	NUMPAD_1 = 0x61,
	NUMPAD_2 = 0x62,
	NUMPAD_3 = 0x63,
	NUMPAD_4 = 0x64,
	NUMPAD_5 = 0x65,
	NUMPAD_6 = 0x66,
	NUMPAD_7 = 0x67,
	NUMPAD_8 = 0x68,
	NUMPAD_9 = 0x69,
	MULTIPLY = 0x6A,
	ADD = 0x6B,
	SEPARATOR = 0x6C,
	SUBTRACT = 0x6D,
	DECIMAL = 0x6E,
	DIVIDE = 0x6F,
	// Windows has no virtual key for the keypad's Enter: it is RETURN with the extended-key bit set. RETURN answers for both
	// Enter keys, and KEYPAD_ENTER only for the keypad's, so a game that cares which one can tell. The value is an unused one
	KEYPAD_ENTER = 0x0E,

	F1 = 0x70,
	F2 = 0x71,
	F3 = 0x72,
	F4 = 0x73,
	F5 = 0x74,
	F6 = 0x75,
	F7 = 0x76,
	F8 = 0x77,
	F9 = 0x78,
	F10 = 0x79,
	F11 = 0x7A,
	F12 = 0x7B,
	NUMLOCK = 0x90,
	SCROLL_LOCK = 0x91,

	// Each side's Shift, Ctrl and Alt. SHIFT, CONTROL and MENU (Alt) answer for either side, as RETURN does for both Enters
	LEFT_SHIFT = 0xA0,
	RIGHT_SHIFT = 0xA1,
	LEFT_CONTROL = 0xA2,
	RIGHT_CONTROL = 0xA3,
	LEFT_ALT = 0xA4,
	RIGHT_ALT = 0xA5,

	// The punctuation keys, named for the character on a US layout. Windows reports the key's place, not what it types, so on
	// another layout these are the same physical keys with other characters (use the typed text for what was written)
	SEMICOLON = 0xBA,
	EQUALS = 0xBB,
	COMMA = 0xBC,
	MINUS = 0xBD,
	PERIOD = 0xBE,
	SLASH = 0xBF,
	GRAVE = 0xC0,
	LEFT_BRACKET = 0xDB,
	BACKSLASH = 0xDC,
	RIGHT_BRACKET = 0xDD,
	APOSTROPHE = 0xDE,
	
}

Mouse :: enum {
	LEFT,
	RIGHT,
	MIDDLE,
	SIDE_1, // Side button on some mice 
	SIDE_2, // Side button on some mice
}

/*
	True on the frame `button` went down on pad `id`. Ids are 0 to MAX_GAMEPADS - 1, given to pads in the order they are
	first used (gamepad_windows.odin); an id with no pad answers false
*/
is_gamepad_pressed :: proc (button:Button, id:i32 = 0) -> bool {
	pad := get_gamepad_state(id)
	return (pad != nil && button in pad.pressed) || is_touch_gamepad_button(mbi.touch_gamepad.pressed, button, id)
}

is_gamepad_held :: proc (button:Button, id:i32 = 0) -> bool {
	pad := get_gamepad_state(id)
	return (pad != nil && button in pad.held) || is_touch_gamepad_button(mbi.touch_gamepad.held, button, id)
}

is_gamepad_released :: proc (button:Button, id:i32 = 0) -> bool {
	pad := get_gamepad_state(id)
	return (pad != nil && button in pad.released) || is_touch_gamepad_button(mbi.touch_gamepad.released, button, id)
}

/*
	A stick's x and y on pad `id`, each -1..1, +y up, with mbi.thumbstick_settings' dead zone taken out. `thumbstick` is
	.LEFT_THUMBSTICK or .RIGHT_THUMBSTICK; anything else, or an id with no pad, is 0, 0
*/
get_thumbstick_value :: proc(thumbstick:Button, id:i32 = 0) -> (axis:[2]f32) {
	pad := get_gamepad_state(id)
	if pad == nil do return {}
	#partial switch thumbstick {
		case .LEFT_THUMBSTICK:
			axis = pad.left_thumbstick
		case .RIGHT_THUMBSTICK:
			axis = pad.right_thumbstick
	}
	return add_touch_gamepad_thumbstick(axis, thumbstick, id) // the on-screen stick's (ui.odin)
}

/*
	How far a trigger on pad `id` is pulled, 0..1. `trigger` is .LEFT_TRIGGER or .RIGHT_TRIGGER. The 3DS's ZL and ZR are
	buttons, so there it is only ever 0 or 1; the Vita has none, and it is 0
*/
get_trigger_value :: proc(trigger:Button, id:i32 = 0) -> f32 {
	pad := get_gamepad_state(id)
	if pad == nil do return 0
	// An on-screen button holding a trigger pulls it all the way (ui.odin)
	if is_touch_gamepad_button(mbi.touch_gamepad.held, trigger, id) do return 1
	#partial switch trigger {
		case .LEFT_TRIGGER:
			return pad.left_trigger
		case .RIGHT_TRIGGER:
			return pad.right_trigger
	}
	return 0
}

/*Checks if a key is pressed*/
is_key_pressed :: proc(key:Key) -> bool {
	return mbi.keys_pressed[key]
}

/*Checks if a key is held*/
is_key_held :: proc(key:Key) -> bool {
	return mbi.keys_held[key]
}

is_key_released :: proc(key:Key) -> bool {
	return mbi.keys_released[key]
}

/*
	Checks if a key went down this frame or is auto-repeating while it is held. `is_key_pressed` is true once per press (a
	shortcut such as Ctrl+Z fires once however long it is held); this one also fires at the keyboard's repeat rate, which is
	what moving a text caret or deleting with backspace wants
*/
is_key_repeated :: proc(key:Key) -> bool {
	return mbi.keys_repeated[key]
}

/*
	The text typed this frame, as UTF-8, for filling a text field. It is what the keyboard layout produced (so shifted
	letters, other layouts and dead keys come out right), not key presses. Control characters are left out: Backspace,
	Tab and Enter arrive as keys. Valid until the next poll_events. If more than MAX_TEXT_INPUT bytes are typed in one
	frame the rest are dropped
*/
get_typed_text :: proc() -> string {
	return string(mbi.typed_text[:mbi.typed_text_length])
}

/*Adds one character to this frame's typed text, from WM_CHAR on PC and a key's character on Android*/
@(private)
add_typed_rune :: proc(character:rune) {
	encoded, width := utf8.encode_rune(character)
	// A character that does not fit is dropped whole, never cut in the middle
	if mbi.typed_text_length + width > MAX_TEXT_INPUT do return
	copy(mbi.typed_text[mbi.typed_text_length:], encoded[:width])
	mbi.typed_text_length += width
}

/*
	When on, the window's close button (and Alt+F4, the taskbar) no longer closes the window: it is reported by
	is_close_requested and the game decides, usually by asking "save changes?" and then calling stop_running. Off by
	default, which is how every game closed before this existed
*/
set_close_confirmation :: proc(enabled:bool = true) {
	mbi.close_confirmation = enabled
}

/*
	Stops the user dragging the window smaller than `width` by `height` pixels of drawing area (the part inside the
	title bar and borders, which is what get_window_size reports). Zero for either is no limit on that side. The
	limit is in force from the next time the user drags an edge, so set it right after init
*/
set_minimum_window_size :: proc(width:i32, height:i32) {
	mbi.minimum_window_size = {width, height}
}

/*
	Whether the user asked to close the window this frame (its close button, Alt+F4, the taskbar). Only ever true after
	set_close_confirmation, and then the window is not closed until the game calls stop_running. Resets every frame
*/
is_close_requested :: proc() -> bool {
	return mbi.close_requested
}

get_mouse_position :: proc() -> [2]i32 {
	return mbi.mouse_position
}

/*
	The wheel's turn this frame, in steps of 120 (one notch), positive away from the player. Every message of the frame is
	added up, so a quick spin is not lost to the last one
*/
get_mouse_wheel_value :: proc() -> i16 {
	return mbi.mouse_wheel_value
}

/*The tilt wheel's or touchpad's sideways scroll this frame, in the same steps, positive to the right. Zero on most mice*/
get_mouse_wheel_horizontal_value :: proc() -> i16 {
	return mbi.mouse_wheel_horizontal_value
}

/*
	The key that went down first this frame, for a rebinding screen that waits for "press a key". ok is false on a frame
	nothing was pressed. Shift, Ctrl and Alt answer with their side (LEFT_SHIFT), the keypad's Enter as KEYPAD_ENTER
*/
get_pressed_key :: proc() -> (key:Key, ok:bool) {
	return mbi.pressed_key.?
}

/*
	The files dropped on the window this frame, each with where in the window it landed (pixels, top left, as
	get_mouse_position). Empty on most frames. The paths are valid until the next poll_events: copy one to keep it
*/
get_dropped_files :: proc() -> []Dropped_File {
	return mbi.dropped_files[:]
}

is_mouse_pressed :: proc(mouse:Mouse) -> bool {
	return mbi.mouse_pressed[mouse]
}

is_mouse_held :: proc(mouse:Mouse) -> bool {
	return mbi.mouse_held[mouse]
}

is_mouse_released :: proc(mouse:Mouse) -> bool {
	return mbi.mouse_released[mouse]
}

/*
	What set_mouse_capture has done. `active` is what the game asked for; `applied` is whether the OS has the cursor
	confined and hidden right now, which it does not while the window is in the background: the cursor is the player's
	to take back, and it is locked again by itself when the window returns
*/
Mouse_Capture :: struct {
	active:bool,
	applied:bool,
}

/*
	Locks the mouse to the window for looking around: the cursor is hidden, kept inside the window and put back in the
	middle every frame, so `get_mouse_delta` keeps measuring however far the hand moves and a camera never runs out of
	desk or screen. While captured, get_camera_look_input turns the view without a button held. Leaving the window (alt-tab)
	gives the cursor back and capturing again is automatic when it returns. release_mouse_capture undoes this, and a menu
	should call it. Handhelds have no mouse, so this does nothing there
*/
set_mouse_capture :: proc() {
	mbi.mouse_capture.active = true
	apply_mouse_capture()
}

/*Gives the cursor back: visible, free to leave the window*/
release_mouse_capture :: proc() {
	mbi.mouse_capture.active = false
	undo_mouse_capture()
}

/*Whether the game has asked for the mouse to be locked and not yet released*/
is_mouse_captured :: proc() -> bool {
	return mbi.mouse_capture.active
}

/*Where the mouse is pointing in world units, as seen by `camera`. Use for clicking things in the world*/
calculate_mouse_world_position :: proc(camera:Camera) -> [2]f32 {
	mouse := get_mouse_position()
	// In the pixels the game draws in: the window's, or the internal resolution's (set_internal_resolution)
	return calculate_screen_to_world_2d(camera, calculate_pointer_draw_position({f32(mouse.x), f32(mouse.y)}), get_pointer_draw_size())
}

/*Marks a key down this frame. A repeat is the keyboard's auto-repeat, which is not a new press*/
@(private)
press_key :: proc(key: Key, is_repeat: bool) {
	if is_repeat == false do mbi.keys_pressed[key] = true
	mbi.keys_repeated[key] = true
	mbi.keys_held[key] = true
}

@(private)
release_key :: proc(key: Key) {
	if mbi.keys_held[key] == false && mbi.keys_released[key] do return
	mbi.keys_held[key] = false
	mbi.keys_released[key] = true
}

// One wheel step is 120; the sum of a frame's steps stays inside an i16 by stopping at its ends
@(private)
add_wheel_delta :: proc(total: i16, delta: i16) -> i16 {
	return i16(clamp(i32(total) + i32(delta), i32(min(i16)), i32(max(i16))))
}

@(private)
clear_dropped_files :: proc() {
	heap := runtime.heap_allocator()
	for file in mbi.dropped_files do delete(file.path, heap)
	clear(&mbi.dropped_files)
}

/*
	A Button as a bit of a u32, for the touch controls' pad (ui.odin): here a Button is a bit index, on the handhelds it
	is already the mask
*/
@(private)
get_gamepad_button_mask :: proc(button:Button) -> u32 {
	return 1 << u32(button)
}
