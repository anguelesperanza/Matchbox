#+build freestanding arm32

package matchbox

/*
	Events -- Vita
	==============
	Reads the controller and the front touch panel once a frame: the panel's first finger is the mouse, and every
	finger (up to six) is a Touch (touch.odin). Inside `when VITA` for the reason in
	backend_vita_freestanding_arm32.odin
*/

import "vito/vito"

when VITA {

	/*Process the events for this frame: the controller, and the temp allocator's reset*/
	poll_events :: proc() {
		tick_clock(&mbi.clock, vito.time_us())

		// The handhelds have no event loop that would free it, so the frame's start does
		free_all(context.temp_allocator)

		vito.input_update(&mbi.input)
		update_touch_state(&mbi.touch, mbi.input.front)
		update_touches_from_panel(&mbi.input.front)
		update_mouse_motion(&mbi.mouse_motion, mbi.touch.position, mbi.touch.held)
	}

	/*
		The front panel's fingers into the touches. vito names each finger with an id that holds while it is down, so one
		already in a slot moves and a new one lands; a held finger the panel no longer lists has lifted, where it last was.
		Pressure stays 0: the panel reports force only when it is turned on, and Matchbox does not turn it on
	*/
	@(private = "file")
	update_touches_from_panel :: proc(panel:^vito.Touch_Panel) {
		start_touch_frame()
		for finger in vito.touches(panel) {
			id := i64(finger.id)
			if find_touch_slot(id) >= 0 do move_touch(id, finger.pos)
			else do press_touch(id, finger.pos)
		}
		for touch in mbi.touch_input.touches {
			if !touch.held do continue
			listed := false
			for finger in vito.touches(panel) {
				if i64(finger.id) == touch.id do listed = true
			}
			if !listed do release_touch(touch.id, touch.position)
		}
	}
}
