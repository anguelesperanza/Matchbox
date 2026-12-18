package touch_controls

/*
	The check for the on-screen controls (ui.odin, #125): a stick or a d-pad, four face buttons and START and SELECT,
	all read back through the gamepad calls only. `play_with_gamepad` is ordinary pad code, written as for a real pad, so
	a real pad plugged in moves the dot the same way, and both work at once.

	On screen: a dot that the left stick or the d-pad moves, which grows while A (the bottom face button) is held and
	changes colour on B, X and Y; a line of text with what pad 0 says. SELECT swaps the stick for the d-pad and back,
	START swaps the stick between floating (it appears under the thumb, the default) and fixed. Back (ESCAPE) quits.

	Things to try on the phone:
	- left thumb down anywhere in the lower left: the stick appears under it; push, and the dot moves
	- keep steering while the right thumb holds A: the dot grows and keeps moving
	- slide the steering thumb far across the screen: it keeps the stick until it lifts
	- right thumb down in the lower right, below the face buttons: a second stick turns the small white dot round the big one
	- SELECT for the d-pad: a diagonal moves the dot diagonally
	- turn the phone: the controls stay at their corners

	android_build.bat examples\touch-controls install, then the log:
	adb shell cat /sdcard/Android/data/org.matchbox.touchcontrols/files/matchbox_log.txt
*/

import "core:fmt"
import "core:math/linalg"

import mb "../../matchbox"

Player :: struct {
	position:[2]f32, // screen units: one a pixel, the origin in the middle, y up
	color:[4]f32,
	radius:f32,
	facing:[2]f32, // the way the right stick last pointed, shown as a small dot beside it
}

Controls :: struct {
	stick:mb.Touch_Stick,
	right_stick:mb.Touch_Stick, // the right half's lower part, under the face buttons: turns the dot's pointer
	dpad:mb.Touch_Dpad,
	// Close enough together for one thumb, and clear of the d-pad on a phone held upright (about 370 points wide)
	buttons:[6]mb.Touch_Button,
	is_using_dpad:bool,
}

main :: proc() {
	mb.init("touch-controls", 960, 540)
	defer mb.shutdown()

	font := mb.create_font(mb.DEFAULT_FONT_BYTES, 16 * max(mb.get_display_scale(), 1), 1)
	defer mb.destroy_font(font)

	controls := Controls{
		stick = mb.create_touch_stick(),
		right_stick = mb.create_touch_stick(anchor = .BOTTOM_RIGHT, offset = {95, 95}, thumbstick = .RIGHT_THUMBSTICK),
		dpad = mb.create_touch_dpad(),
		buttons = {
			mb.create_touch_button(.FACE_DOWN, offset = {95, 230}, radius = 30, label = "A"),
			mb.create_touch_button(.FACE_RIGHT, offset = {40, 285}, radius = 30, label = "B"),
			mb.create_touch_button(.FACE_LEFT, offset = {150, 285}, radius = 30, label = "X"),
			mb.create_touch_button(.FACE_UP, offset = {95, 340}, radius = 30, label = "Y"),
			mb.create_touch_button(.START, anchor = .TOP_RIGHT, offset = {70, 60}, radius = 26, label = "START"),
			mb.create_touch_button(.SELECT, anchor = .TOP_LEFT, offset = {70, 60}, radius = 26, label = "SELECT"),
		},
	}
	player := Player{color = {0.95, 0.75, 0.3, 1}, radius = 30, facing = {0, 1}}
	mb.print("check: started, window", mb.get_window_size(), "display scale", mb.get_display_scale())

	for mb.is_running() {
		mb.poll_events()
		if mb.is_key_pressed(.ESCAPE) do mb.stop_running()

		// The controls first, so pad 0 holds this frame's touches before anything reads it
		// The buttons before the right stick, whose zone they sit in, so a thumb on a button is the button's
		for &button in controls.buttons do mb.update_touch_button(&button)
		if controls.is_using_dpad do mb.update_touch_dpad(&controls.dpad)
		else do mb.update_touch_stick(&controls.stick)
		mb.update_touch_stick(&controls.right_stick)

		if mb.is_gamepad_pressed(.SELECT) {
			controls.is_using_dpad = !controls.is_using_dpad
			mb.print("check: d-pad", controls.is_using_dpad)
		}
		if mb.is_gamepad_pressed(.START) {
			controls.stick.is_floating = !controls.stick.is_floating
			mb.print("check: floating stick", controls.stick.is_floating)
		}
		play_with_gamepad(&player, mb.get_delta_time())

		size := mb.get_window_size()
		width, height := f32(size.x), f32(size.y)
		player.position.x = clamp(player.position.x, -width / 2, width / 2)
		player.position.y = clamp(player.position.y, -height / 2, height / 2)

		mb.render_start()
		mb.clear_background({0.1, 0.12, 0.18, 1})
		mb.set_screen_height(height)
		mb.screen_start()

		mb.render_circle({player.position.x, player.position.y, 0}, player.radius, player.color)
		pointer := player.position + player.facing * (player.radius + 25)
		mb.render_circle({pointer.x, pointer.y, 0}, 10, mb.WHITE)

		if controls.is_using_dpad do mb.render_touch_dpad(controls.dpad)
		else do mb.render_touch_stick(controls.stick)
		mb.render_touch_stick(controls.right_stick)
		for button in controls.buttons do mb.render_touch_button(button, font = &font)

		// Two short lines under SELECT and START, so they fit a phone held upright
		scale := mb.get_display_scale()
		stick := mb.get_thumbstick_value(.LEFT_THUMBSTICK)
		mode := "d-pad" if controls.is_using_dpad else ("floating" if controls.stick.is_floating else "fixed")
		left := -width / 2 + 30 * scale
		mb.render_text(font, fmt.tprintf("stick %.2f %.2f", stick.x, stick.y), {left, height / 2 - 140 * scale, 0}, mb.WHITE)
		mb.render_text(font, fmt.tprintf("A %v  pad %v  %s", mb.is_gamepad_held(.FACE_DOWN), mb.is_gamepad_connected(0), mode), {left, height / 2 - 165 * scale, 0}, mb.WHITE)

		mb.screen_end()
		mb.render_end()
	}
}

/*
	Plain gamepad code: nothing here knows the controls are on a screen. The stick and the d-pad both steer; A grows the
	dot while held; B, X and Y each give it a colour
*/
play_with_gamepad :: proc(player:^Player, delta_time:f32) {
	direction := mb.get_thumbstick_value(.LEFT_THUMBSTICK)
	if mb.is_gamepad_held(.DPAD_UP) do direction.y += 1
	if mb.is_gamepad_held(.DPAD_DOWN) do direction.y -= 1
	if mb.is_gamepad_held(.DPAD_LEFT) do direction.x -= 1
	if mb.is_gamepad_held(.DPAD_RIGHT) do direction.x += 1
	player.position += direction * 500 * delta_time
	if aim := mb.get_thumbstick_value(.RIGHT_THUMBSTICK); aim != {} do player.facing = linalg.normalize(aim)

	player.radius = 45 if mb.is_gamepad_held(.FACE_DOWN) else 30
	if mb.is_gamepad_pressed(.FACE_RIGHT) do player.color = {0.95, 0.4, 0.4, 1}
	if mb.is_gamepad_pressed(.FACE_LEFT) do player.color = {0.4, 0.6, 0.95, 1}
	if mb.is_gamepad_pressed(.FACE_UP) do player.color = {0.4, 0.85, 0.5, 1}
	if mb.is_gamepad_pressed(.FACE_DOWN) do mb.print("check: A pressed at", player.position)
}
