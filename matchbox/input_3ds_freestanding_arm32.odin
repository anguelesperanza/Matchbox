#+build freestanding arm32

package matchbox

/*
	Input
	=====
	Handles the input mapping

	On 3DS -> Mapes to u32 values

	Button -> This is where the buttons are mapped for the 3DS

	Key and Mouse, and the is_key_* procs that always answer false, are in
	input_handheld_freestanding_arm32.odin: the Vita has neither either.

	The stylus is the mouse's LEFT button, and where it touches is the mouse position, as the
	render plan has it (F3): a game written for the PC's mouse on the bottom screen works with
	no change. The alternative was touch procedures of its own, which every game would need a
	second code path for, to get the same three answers

*/

import "o3dx/ctru"

when !VITA {

	Button :: enum u32 {

		// Face Buttons
	    FACE_UP = ctru.KEY_X,
	    FACE_DOWN = ctru.KEY_B,
	    FACE_LEFT = ctru.KEY_Y,
	    FACE_RIGHT = ctru.KEY_A,

	    // DPAD
	    DPAD_UP = ctru.KEY_DUP,
	    DPAD_DOWN = ctru.KEY_DDOWN,
	    DPAD_LEFT = ctru.KEY_DLEFT,
	    DPAD_RIGHT = ctru.KEY_DRIGHT,

		// Shoulder Buttons
	    LEFT_SHOULDER = ctru.KEY_L,
	    RIGHT_SHOULDER = ctru.KEY_R,
	    LEFT_TRIGGER = ctru.KEY_ZL,
	    RIGHT_TRIGGER  = ctru.KEY_ZR,

		// Misc.
	    START = ctru.KEY_START,
		SELECT = ctru.KEY_SELECT,

		// Fake -- While these exist (circle pad and cstick), these are for buttons you can press in (R3/L3).
		// On the 3DS, that doesn't exist
		LEFT_THUMBSTICK = 101,
		RIGHT_THUMBSTICK = 102,


		// Circle Pad

		// C-Stick
	}


	/*
		On the 3DS this will check if a gamepad button is pressed
		button -> value from the Gamepad_Button enum
		id -> Useless; used to track the gamepad id however there's only
			  one gamepad on the 3DS, so it's default is 0
	*/
	is_gamepad_pressed :: proc (button:Button, id:i32 = 0) -> bool {

		if id != 0 do return false // the console is the one pad, as get_thumbstick_value answers
		if button == .LEFT_THUMBSTICK || button == .RIGHT_THUMBSTICK do return false

		return mbi.gamepad_pressed & u32(button) != 0 || is_touch_gamepad_button(mbi.touch_gamepad.pressed, button, id)

	}
	is_gamepad_held :: proc (button:Button, id:i32 = 0) -> bool {

		if id != 0 do return false // the console is the one pad, as get_thumbstick_value answers
		if button == .LEFT_THUMBSTICK || button == .RIGHT_THUMBSTICK do return false

		return mbi.gamepad_held & u32(button) != 0 || is_touch_gamepad_button(mbi.touch_gamepad.held, button, id)

	}

	is_gamepad_released :: proc (button:Button, id:i32 = 0) -> bool {

		if id != 0 do return false // the console is the one pad, as get_thumbstick_value answers
		if button == .LEFT_THUMBSTICK || button == .RIGHT_THUMBSTICK do return false

		return mbi.gamepad_released & u32(button) != 0 || is_touch_gamepad_button(mbi.touch_gamepad.released, button, id)

	}
	/*The circle pad's (LEFT) or C-stick's (RIGHT) x and y, each -1..1, +y up. id: only 0, the console's own; others are 0, 0*/
	get_thumbstick_value :: proc(thumbstick:Button, id:i32 = 0) -> (axis:[2]f32) {
		if id != 0 do return {}
		#partial switch thumbstick {
			case .LEFT_THUMBSTICK:
				axis = mbi.left_thumbstick_axis
			case .RIGHT_THUMBSTICK:
				axis = mbi.right_thumbstick_axis
		}
		return add_touch_gamepad_thumbstick(axis, thumbstick, id) // the on-screen stick's (ui.odin)
	}
	/*ZL or ZR: 0 or 1, as they are buttons here, where the PC's triggers go 0..1. id: only 0*/
	get_trigger_value :: proc(trigger:Button, id:i32 = 0) -> f32 {
		if id != 0 do return 0
		#partial switch trigger {
			case .LEFT_TRIGGER, .RIGHT_TRIGGER:
				if mbi.gamepad_held & u32(trigger) != 0 || is_touch_gamepad_button(mbi.touch_gamepad.held, trigger, id) do return 1
		}
		return 0
	}

	/*
		Where the stylus is, in bottom screen pixels (top left, y down), or where it last was
		after it lifts. calculate_mouse_bottom_screen_position gives it in the screen's units
	*/
	get_mouse_position :: proc() -> [2]i32 {
		return {i32(mbi.touch_position.x), i32(mbi.touch_position.y)}
	}

	/*True on the frame the stylus touched the screen, for LEFT; never for the other buttons*/
	is_mouse_pressed :: proc(mouse:Mouse) -> bool {
		return mouse == .LEFT && mbi.gamepad_pressed & ctru.KEY_TOUCH != 0
	}

	/*True while the stylus is on the screen, for LEFT*/
	is_mouse_held :: proc(mouse:Mouse) -> bool {
		return mouse == .LEFT && mbi.gamepad_held & ctru.KEY_TOUCH != 0
	}

	/*True on the frame the stylus lifted, for LEFT*/
	is_mouse_released :: proc(mouse:Mouse) -> bool {
		return mouse == .LEFT && mbi.gamepad_released & ctru.KEY_TOUCH != 0
	}
}
