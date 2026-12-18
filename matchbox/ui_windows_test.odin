#+build windows

package matchbox

/*
	The touch controls (ui.odin), driven through the touch slots as poll_events fills them, and checked through the
	gamepad calls a game reads, so what is tested is that gamepad code sees them. An 800 x 600 window with no real
	window, so get_display_scale is 1 and a point is a pixel. Each test writes mbi, so it takes mbi_lock
*/

import "core:sync"
import "core:testing"

@(private = "file")
Saved_Touch_Controls :: struct {
	touch_input:Touch_Input,
	touch_gamepad:Touch_Gamepad,
	window_size:[2]i32,
}

@(private = "file")
start_controls_test :: proc() -> Saved_Touch_Controls {
	sync.mutex_lock(&mbi_lock)
	saved := Saved_Touch_Controls{mbi.touch_input, mbi.touch_gamepad, mbi.window_size}
	mbi.touch_input = {}
	mbi.touch_gamepad = {}
	mbi.window_size = {800, 600}
	return saved
}

@(private = "file")
end_controls_test :: proc(saved:Saved_Touch_Controls) {
	mbi.touch_input = saved.touch_input
	mbi.touch_gamepad = saved.touch_gamepad
	mbi.window_size = saved.window_size
	sync.mutex_unlock(&mbi_lock)
}

@(test)
a_floating_stick_appears_under_the_thumb_and_moves_pad_zero :: proc(t:^testing.T) {
	saved := start_controls_test()
	defer end_controls_test(saved)

	stick := create_touch_stick()
	start_touch_frame()
	press_touch(1, {200, 450})
	update_touch_stick(&stick)
	testing.expect_value(t, stick.centre, [2]f32{200, 450})
	testing.expect_value(t, get_thumbstick_value(.LEFT_THUMBSTICK), [2]f32{0, 0})

	// Pushed right and past the edge: full right, and the knob stops at the rim
	start_touch_frame()
	move_touch(1, {300, 450})
	value := update_touch_stick(&stick)
	testing.expectf(t, abs(value.x - 1) < 0.001 && abs(value.y) < 0.001, "full right, got %v", value)
	testing.expect_value(t, get_thumbstick_value(.LEFT_THUMBSTICK), value)
	testing.expect_value(t, stick.knob, [2]f32{255, 450})
	testing.expect(t, is_gamepad_connected(0), "the controls make pad 0 connected")

	// Up on the screen is +y on the stick
	start_touch_frame()
	move_touch(1, {200, 395})
	value = update_touch_stick(&stick)
	testing.expectf(t, abs(value.y - 1) < 0.001, "full up, got %v", value)

	start_touch_frame()
	release_touch(1, {200, 395})
	update_touch_stick(&stick)
	testing.expect_value(t, get_thumbstick_value(.LEFT_THUMBSTICK), [2]f32{0, 0})
	testing.expect_value(t, stick.slot, -1)
}

@(test)
a_floating_stick_ignores_a_thumb_outside_its_zone :: proc(t:^testing.T) {
	saved := start_controls_test()
	defer end_controls_test(saved)

	stick := create_touch_stick()
	start_touch_frame()
	press_touch(1, {600, 450}) // the right half
	press_touch(2, {100, 50}) // the left half, but the top
	update_touch_stick(&stick)
	testing.expect_value(t, stick.slot, -1)
}

@(test)
a_fixed_stick_needs_the_thumb_on_it :: proc(t:^testing.T) {
	saved := start_controls_test()
	defer end_controls_test(saved)

	stick := create_touch_stick(is_floating = false)
	// BOTTOM_LEFT and {110, 110} in: x 110, y 600 - 110
	start_touch_frame()
	press_touch(1, {250, 450})
	update_touch_stick(&stick)
	testing.expect_value(t, stick.slot, -1)

	start_touch_frame()
	press_touch(2, {120, 490})
	update_touch_stick(&stick)
	testing.expect(t, stick.slot >= 0, "a thumb on it takes it")
	testing.expect_value(t, stick.centre, [2]f32{110, 490})
}

@(test)
two_thumbs_hold_the_stick_and_a_button_at_once :: proc(t:^testing.T) {
	saved := start_controls_test()
	defer end_controls_test(saved)

	stick := create_touch_stick()
	jump := create_touch_button(.FACE_DOWN) // BOTTOM_RIGHT, {80, 80} in: 720, 520

	start_touch_frame()
	press_touch(1, {200, 450})
	press_touch(2, {722, 518})
	update_touch_stick(&stick)
	update_touch_button(&jump)
	testing.expect(t, stick.slot >= 0 && jump.slot >= 0 && stick.slot != jump.slot, "each control holds its own finger")
	testing.expect(t, is_gamepad_pressed(.FACE_DOWN) && is_gamepad_held(.FACE_DOWN), "A is pressed the frame the thumb lands")

	// The stick's thumb slides right across the button: it stays the stick's, and the button is not pressed again
	start_touch_frame()
	move_touch(1, {720, 520})
	update_touch_stick(&stick)
	update_touch_button(&jump)
	testing.expect(t, !is_gamepad_pressed(.FACE_DOWN) && is_gamepad_held(.FACE_DOWN), "A is held, not pressed again")
	testing.expect(t, get_thumbstick_value(.LEFT_THUMBSTICK).x > 0.99, "the stick is pushed right")

	start_touch_frame()
	release_touch(2, {722, 518})
	update_touch_stick(&stick)
	update_touch_button(&jump)
	testing.expect(t, is_gamepad_released(.FACE_DOWN) && !is_gamepad_held(.FACE_DOWN), "A is released when its thumb lifts")
	testing.expect(t, stick.slot >= 0, "the stick keeps its thumb")
}

@(test)
a_dpad_holds_two_arms_on_a_diagonal_only_when_asked :: proc(t:^testing.T) {
	saved := start_controls_test()
	defer end_controls_test(saved)

	// BOTTOM_LEFT and {110, 110} in: centre 110, 490
	dpad := create_touch_dpad()
	start_touch_frame()
	press_touch(1, {150, 450}) // up and right at 45 degrees
	direction := update_touch_dpad(&dpad)
	testing.expect_value(t, direction, [2]f32{1, 1})
	testing.expect(t, is_gamepad_held(.DPAD_UP) && is_gamepad_held(.DPAD_RIGHT) && !is_gamepad_held(.DPAD_DOWN), "up and right")

	four := create_touch_dpad(diagonals = false)
	start_touch_frame()
	release_touch(1, {150, 450})
	start_touch_frame()
	press_touch(2, {150, 460}) // mostly right
	direction = update_touch_dpad(&four)
	testing.expect_value(t, direction, [2]f32{1, 0})

	start_touch_frame()
	move_touch(2, {112, 488}) // the middle: no direction
	direction = update_touch_dpad(&four)
	testing.expect_value(t, direction, [2]f32{0, 0})
	testing.expect(t, is_gamepad_released(.DPAD_RIGHT), "right lets go in the middle")
}

@(test)
a_button_can_hold_any_pad_button :: proc(t:^testing.T) {
	saved := start_controls_test()
	defer end_controls_test(saved)

	pause := create_touch_button(.START, anchor = .TOP_RIGHT, offset = {50, 50}) // 750, 50
	trigger := create_touch_button(.LEFT_TRIGGER, anchor = .TOP_LEFT, offset = {50, 50}) // 50, 50
	start_touch_frame()
	press_touch(1, {750, 50})
	press_touch(2, {50, 50})
	update_touch_button(&pause)
	update_touch_button(&trigger)
	testing.expect(t, is_gamepad_pressed(.START), "START from a button")
	testing.expect_value(t, get_trigger_value(.LEFT_TRIGGER), 1)
	testing.expect(t, !is_gamepad_held(.START, 1), "only pad 0 has the touch controls")
}

@(test)
two_controls_on_one_spot_do_not_share_a_finger :: proc(t:^testing.T) {
	saved := start_controls_test()
	defer end_controls_test(saved)

	first := create_touch_button(.FACE_DOWN)
	second := create_touch_button(.FACE_RIGHT)
	start_touch_frame()
	press_touch(1, {720, 520})
	update_touch_button(&first)
	update_touch_button(&second)
	testing.expect(t, first.held && !second.held, "the first control updated takes the finger")
}

@(test)
the_pad_is_empty_until_a_control_is_updated :: proc(t:^testing.T) {
	saved := start_controls_test()
	defer end_controls_test(saved)

	jump := create_touch_button(.FACE_DOWN)
	start_touch_frame()
	press_touch(1, {720, 520})
	update_touch_button(&jump)
	testing.expect(t, is_gamepad_held(.FACE_DOWN), "held after the update")

	// poll_events empties the pad; it holds A again only when the control is updated this frame
	start_touch_frame()
	testing.expect(t, !is_gamepad_held(.FACE_DOWN), "empty before the update")
	update_touch_button(&jump)
	testing.expect(t, is_gamepad_held(.FACE_DOWN), "held again after it")
}

@(test)
a_right_stick_takes_the_right_half_and_leaves_a_button_its_thumb :: proc(t:^testing.T) {
	saved := start_controls_test()
	defer end_controls_test(saved)

	left := create_touch_stick()
	right := create_touch_stick(anchor = .BOTTOM_RIGHT, thumbstick = .RIGHT_THUMBSTICK)
	jump := create_touch_button(.FACE_DOWN) // 720, 520: inside the right stick's zone
	start_touch_frame()
	press_touch(1, {200, 450})
	press_touch(2, {600, 450})
	press_touch(3, {720, 520})
	update_touch_button(&jump) // the buttons before the stick on their side
	update_touch_stick(&left)
	update_touch_stick(&right)
	testing.expect(t, jump.held, "the thumb on the button is the button's")
	testing.expect_value(t, right.centre, [2]f32{600, 450})
	testing.expect_value(t, left.centre, [2]f32{200, 450})

	start_touch_frame()
	move_touch(1, {150, 450})
	move_touch(2, {600, 395})
	update_touch_button(&jump)
	update_touch_stick(&left)
	update_touch_stick(&right)
	testing.expect(t, get_thumbstick_value(.LEFT_THUMBSTICK).x < -0.5, "the left stick is pushed left")
	testing.expect(t, get_thumbstick_value(.RIGHT_THUMBSTICK).y > 0.99, "the right stick is pushed up")
}
