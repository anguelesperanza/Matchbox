#+build freestanding arm32

package matchbox

/*
	Input -- handhelds
	==================
	The keyboard and mouse half of the input API, for the 3DS and the Vita alike. Neither
	has a keyboard or a mouse, so every query answers false or zero, and a game that reads
	them still compiles and runs. The mouse's position and buttons are the exception: the
	3DS answers them from the stylus, so each target has its own (input_3ds_ and input_vita_).

	Not inside `when !VITA` / `when VITA` like the other handheld files: it is the same on
	both, and one copy cannot drift from a second
*/

Key :: enum {
	BACK, 
	TAB, 
	CLEAR,
	RETURN,
	SHIFT,
	CONTROL,
	MENU,
	PAUSE,
	CAPITAL,
	KANA,
	HANGUEL,
	HANGUL,
	IME_ON,
	JUNJA,
	FINAL,
	HANJA,
	KANJI,
	IME_OFF,
	ESCAPE,
	CONVERT,
	NONCONVERT,
	ACCEPT,
	MODECHANGE,
	SPACE,
	PRIOR,
	NEXT,
	END,
	HOME,
	LEFT,
	UP,
	RIGHT,
	DOWN,
	SELECT,
	PRINT,
	EXECUTE,
	SNAPSHOT,
	INSERT,
	DELETE,
	HELP,
    _0,
    _1,
    _2,
    _3,
    _4,
    _5,
    _6,
    _7,
    _8,
    _9,
	A,
	B,
	C,
	D,
	E,
	F,
	G,
	H,
	I,
	J,
	K,
	L,
	M,
	N,
	O,
	P,
	Q,
	R,
	S,
	T,
	U,
	V,
	W,
	X,
	Y,
	Z,

	// The same names as the PC's keypad, function and punctuation keys, so a game written for the PC builds
	NUMPAD_0,
	NUMPAD_1,
	NUMPAD_2,
	NUMPAD_3,
	NUMPAD_4,
	NUMPAD_5,
	NUMPAD_6,
	NUMPAD_7,
	NUMPAD_8,
	NUMPAD_9,
	MULTIPLY,
	ADD,
	SEPARATOR,
	SUBTRACT,
	DECIMAL,
	DIVIDE,
	KEYPAD_ENTER,
	F1,
	F2,
	F3,
	F4,
	F5,
	F6,
	F7,
	F8,
	F9,
	F10,
	F11,
	F12,
	NUMLOCK,
	SCROLL_LOCK,
	LEFT_SHIFT,
	RIGHT_SHIFT,
	LEFT_CONTROL,
	RIGHT_CONTROL,
	LEFT_ALT,
	RIGHT_ALT,
	SEMICOLON,
	EQUALS,
	COMMA,
	MINUS,
	PERIOD,
	SLASH,
	GRAVE,
	LEFT_BRACKET,
	BACKSLASH,
	RIGHT_BRACKET,
	APOSTROPHE,
}

/*
	Neither handheld has a mouse. The touch screen is LEFT: the 3DS's stylus and the Vita's front
	panel (input_3ds_ and input_vita_freestanding_arm32.odin). The rest are never down
*/
Mouse :: enum {
	LEFT,
	RIGHT,
	MIDDLE,
	SIDE_1, // Side button on some mice
	SIDE_2, // Side button on some mice
}

/*Always 0 on the handhelds*/
get_mouse_wheel_value :: proc() -> i16 {
	return 0
}

/*Always false on the handhelds*/
is_key_pressed :: proc(key:Key) -> bool {
	return false
}

/*Always false on the handhelds*/
is_key_held :: proc(key:Key) -> bool {
	return false
}

is_key_released :: proc(key:Key) -> bool {
	return false
}

/*Always false on the handhelds*/
is_key_repeated :: proc(key:Key) -> bool {
	return false
}

/*Always empty on the handhelds: there is no keyboard to type on*/
get_typed_text :: proc() -> string {
	return ""
}

/*Always zero on the handhelds*/
get_mouse_wheel_horizontal_value :: proc() -> i16 {
	return 0
}

/*
	Shows or hides the on-screen keyboard, for a text field taking or losing focus (a Text_Field does this by itself, at ui_frame_end).
	Does nothing on the handhelds: their keyboards are the system's own text-entry screens, which take over the game and are not this
*/
set_soft_keyboard_visible :: proc(visible:bool) {}

/*Does nothing on the handhelds: there is no pointer to change*/
set_cursor_shape :: proc(shape:Cursor_Shape) {
}

/*Always "" on the handhelds*/
get_clipboard_text :: proc(allocator := context.temp_allocator) -> string {
	return ""
}

/*Always false on the handhelds*/
set_clipboard_text :: proc(text:string) -> bool {
	return false
}

/*Always empty on the handhelds: nothing can be dropped on a console's screen*/
get_dropped_files :: proc() -> []Dropped_File {
	return nil
}

/*Always 1 on the handhelds: the screen is the screen*/
get_display_scale :: proc() -> f32 {
	return 1
}

/*Always false on the handhelds: there is no window to close (a game quits on START)*/
is_close_requested :: proc() -> bool {
	return false
}

/*Does nothing on the handhelds, so that a game written for the PC builds*/
set_close_confirmation :: proc(enabled:bool = true) {
}

/*Does nothing on the handhelds: the screen has one size*/
set_minimum_window_size :: proc(width:i32, height:i32) {
}

/*There is no window to read on a handheld: no pixels and a zero size, so that a game written for the PC builds*/
read_window_pixels :: proc(allocator := context.allocator) -> (pixels:[]u8, size:[2]i32) {
	return nil, {}
}

/*There is no mouse on a handheld; so that a game written for the PC builds, this does nothing*/
set_mouse_capture :: proc() {
}

release_mouse_capture :: proc() {
}

/*Always false on a handheld*/
is_mouse_captured :: proc() -> bool {
	return false
}

/*The handhelds' screens are not multisampled: answers 1, so that a game written for the PC builds*/
set_window_samples :: proc(samples:i32) -> i32 {
	return 1
}

/*Always false on the handhelds: there are no keys*/
get_pressed_key :: proc() -> (key:Key, ok:bool) {
	return {}, false
}

/*True for id 0 on the handhelds: the buttons are part of the console, and there is no second pad*/
is_gamepad_connected :: proc(id:i32 = 0) -> bool {
	return id == 0
}

/*Does nothing on the handhelds: neither has a rumble motor*/
set_gamepad_rumble :: proc(low_frequency, high_frequency:f32, duration:f32, id:i32 = 0) {
}

/*Does nothing on the handhelds: a frame always waits for the screen, 60 a second*/
set_target_frame_rate :: proc(frames_per_second:i32) {
}

/*Does nothing on the handhelds: there is no title bar*/
set_window_title :: proc(title:string) {
}

/*Does nothing on the handhelds: the icon is the one packed with the game (the .3dsx's or the .vpk's)*/
set_window_icon :: proc(image:Image) {
}

/*Always true on the handhelds: the game has the screen*/
is_window_focused :: proc() -> bool {
	return true
}

/*Always false on the handhelds*/
is_window_minimized :: proc() -> bool {
	return false
}

/*Always false on the handhelds: the screen has one size*/
is_window_resized :: proc() -> bool {
	return false
}

/*Does nothing on the handhelds: there is no pointer to show*/
set_cursor_visible :: proc(visible:bool) {
}

/*Does nothing on the handhelds: a touch is where the finger is*/
set_mouse_position :: proc(position:[2]i32) {
}

/*Does nothing on the handhelds: the screen is always FULLSCREEN*/
set_window_mode :: proc(mode:Window_Mode) {
}

get_window_mode :: proc() -> Window_Mode {
	return .FULLSCREEN
}

/*Does nothing on the handhelds: the screen has one size*/
set_window_size :: proc(width:i32, height:i32) {
}

/*Does nothing on the handhelds*/
set_window_position :: proc(position:[2]i32) {
}

/*Always 0, 0 on the handhelds*/
get_window_position :: proc() -> [2]i32 {
	return {}
}

/*The screen's size, as get_window_size gives it*/
get_monitor_size :: proc() -> [2]i32 {
	return get_window_size()
}

/*Always 60 on the handhelds*/
get_monitor_refresh_rate :: proc() -> i32 {
	return 60
}

/*Does nothing on the handhelds: a frame always waits for the screen*/
set_vsync :: proc(enabled:bool) {
}

/*Always false on the handhelds: there is no file browser to show a folder in*/
open_folder :: proc(path:string) -> bool {
	return false
}

/*Always false on the handhelds: no browser is opened from a game*/
open_url :: proc(url:string) -> bool {
	return false
}

/*
	A Button as a bit of a u32, for the touch controls' pad (ui.odin). On the handhelds a Button's value is already the
	console's own bit mask (the 3DS's KEY_ and the Vita's SceCtrl bits); on the PC and Android it is a bit index
*/
@(private)
get_gamepad_button_mask :: proc(button:Button) -> u32 {
	return u32(button)
}
