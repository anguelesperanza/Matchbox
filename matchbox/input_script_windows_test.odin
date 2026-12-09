#+build windows

package matchbox

import "core:sync"
import "core:testing"

/*
	An input script played frame by frame, the way poll_events plays it: each frame clears this frame's presses and releases, as poll_events
	does before the window's messages, then plays the script. Writes the shared `mbi`, so it takes the lock and puts back what it touched
*/

@(private = "file")
step_frame :: proc() {
	mbi.keys_pressed, mbi.keys_released, mbi.keys_repeated = {}, {}, {}
	mbi.mouse_pressed, mbi.mouse_released = {}, {}
	update_input_script()
}

@(test)
an_input_script_holds_presses_and_quits_on_its_frames :: proc(t:^testing.T) {
	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved_pressed, saved_released, saved_held, saved_repeated := mbi.keys_pressed, mbi.keys_released, mbi.keys_held, mbi.keys_repeated
	saved_mouse_pressed, saved_mouse_released, saved_mouse_held := mbi.mouse_pressed, mbi.mouse_released, mbi.mouse_held
	saved_running := mbi.is_running
	defer {
		stop_input_script()
		mbi.keys_pressed, mbi.keys_released, mbi.keys_held, mbi.keys_repeated = saved_pressed, saved_released, saved_held, saved_repeated
		mbi.mouse_pressed, mbi.mouse_released, mbi.mouse_held = saved_mouse_pressed, saved_mouse_released, saved_mouse_held
		mbi.is_running = saved_running
	}
	mbi.keys_held, mbi.mouse_held = {}, {}
	mbi.is_running = true

	script := `
# walk, tap, click, quit
1 hold W        # held from frame 1
3 release w     # names are Key's: lower case is not one, so this line is refused
`
	testing.expect(t, !play_input_script_text(script, "bad"), "a lower-case key name was taken")
	testing.expect(t, !play_input_script_text("5 hold W\n2 release W", "backwards"), "steps out of frame order were taken")
	testing.expect(t, !is_input_script_playing(), "a refused script is playing")

	script = `
1 hold W
2 press SPACE   # down on 2, up on 3
2 HOLD MOUSE_LEFT
4 release W
4 release MOUSE_LEFT
5 quit
`
	testing.expect(t, play_input_script_text(script, "good"), "the script was refused")

	step_frame() // frame 0: nothing yet
	testing.expect(t, !is_key_held(.W), "W was held on frame 0")

	step_frame() // 1
	testing.expect(t, is_key_pressed(.W) && is_key_held(.W), "W did not go down on frame 1")

	step_frame() // 2
	testing.expect(t, is_key_held(.W) && !is_key_pressed(.W), "W was not held, or was pressed again, on frame 2")
	testing.expect(t, is_key_pressed(.SPACE), "SPACE was not pressed on frame 2")
	testing.expect(t, is_mouse_pressed(.LEFT) && is_mouse_held(.LEFT), "the left button did not go down on frame 2")

	// A real key's release does not let go of the script's hold: the next frame sets it again
	mbi.keys_held[.W] = false
	step_frame() // 3
	testing.expect(t, is_key_held(.W), "the script's W did not outlast a release")
	testing.expect(t, is_key_released(.SPACE) && !is_key_held(.SPACE), "SPACE was not let go on frame 3")

	step_frame() // 4
	testing.expect(t, is_key_released(.W) && !is_key_held(.W), "W was not let go on frame 4")
	testing.expect(t, is_mouse_released(.LEFT), "the left button was not let go on frame 4")
	testing.expect(t, mbi.is_running, "quit came early")

	step_frame() // 5
	testing.expect(t, !mbi.is_running, "quit did not stop the game")
	testing.expect(t, !is_input_script_playing(), "a finished script still plays")
}
