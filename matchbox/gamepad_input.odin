package matchbox

/*
	Gamepad input that is the same on every target, written once over each target's own Button and is_gamepad_pressed
*/

/*
	A button that went down this frame, for a rebinding screen that waits for "press a button". ok is false on a frame
	nothing was pressed. With two pressed on one frame it is the first in Button's order: the pad is read once a frame,
	so which came first is not known
*/
get_pressed_gamepad_button :: proc(id:i32 = 0) -> (button:Button, ok:bool) {
	for candidate in Button {
		if is_gamepad_pressed(candidate, id) do return candidate, true
	}
	return {}, false
}
