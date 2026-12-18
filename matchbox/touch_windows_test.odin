#+build windows

package matchbox

/*
	The finger bookkeeping in touch.odin, driven through press_touch, move_touch and release_touch as each target's
	poll_events drives it, so none of it needs a touch screen. Ported from main's touch_test.odin, which fed SDL events.
	Each test writes mbi.touch_input, so it takes mbi_lock and puts the fingers back
*/

import "core:sync"
import "core:testing"

@(private = "file")
start_touch_test :: proc() -> Touch_Input {
	sync.mutex_lock(&mbi_lock)
	saved := mbi.touch_input
	mbi.touch_input = {}
	return saved
}

@(private = "file")
end_touch_test :: proc(saved:Touch_Input) {
	mbi.touch_input = saved
	sync.mutex_unlock(&mbi_lock)
}

@(test)
a_finger_lands_where_it_was_reported :: proc(t:^testing.T) {
	saved := start_touch_test()
	defer end_touch_test(saved)

	testing.expect(t, get_touch_count() == 0, "nothing should be touching yet")
	testing.expect(t, !is_touch_active(), "is_touch_active should start false")

	start_touch_frame()
	press_touch(1, {400, 300}, 0.5)

	touch, ok := get_primary_touch()
	testing.expect(t, ok && get_touch_count() == 1, "one finger should be down")
	testing.expect_value(t, touch.position, [2]f32{400, 300})
	testing.expect_value(t, touch.pressure, 0.5)
	testing.expect(t, touch.pressed && touch.held && !touch.released, "a finger is pressed and held on the frame it lands")
	testing.expect(t, is_touch_active(), "is_touch_active should follow a finger")
}

@(test)
slots_stay_put_and_free_the_frame_after_a_lift :: proc(t:^testing.T) {
	saved := start_touch_test()
	defer end_touch_test(saved)

	start_touch_frame()
	press_touch(1, {200, 300})
	press_touch(2, {600, 300})
	testing.expect(t, get_touch_count() == 2, "two fingers should take two slots")

	start_touch_frame()
	testing.expect(t, !is_touch_pressed(0) && is_touch_held(0), "pressed clears the next frame while held stays")

	release_touch(1, {210, 300})
	lifted := get_touch(0)
	testing.expect(t, lifted.active && lifted.released && !lifted.held, "a lifted finger is still readable the frame it lifted")
	testing.expect_value(t, lifted.position, [2]f32{210, 300})
	testing.expect(t, is_touch_held(1), "the other finger is untouched")

	start_touch_frame()
	testing.expect(t, get_touch_count() == 1, "the lifted finger's slot is free the next frame")
	testing.expect(t, is_touch_held(1), "the other finger keeps its slot")
}

@(test)
a_tap_inside_one_frame_is_seen :: proc(t:^testing.T) {
	saved := start_touch_test()
	defer end_touch_test(saved)

	// Down and up between two poll_events: freeing the slot as the finger lifted would lose the tap entirely
	start_touch_frame()
	press_touch(9, {100, 100})
	release_touch(9, {100, 100})

	touch, ok := get_primary_touch()
	testing.expect(t, ok && touch.pressed && touch.released, "a tap inside one frame should still be seen")
}

@(test)
an_id_reused_in_the_same_frame_takes_a_new_slot :: proc(t:^testing.T) {
	saved := start_touch_test()
	defer end_touch_test(saved)

	// Android hands a lifted finger's id to the next one at once
	start_touch_frame()
	press_touch(0, {100, 100})
	start_touch_frame()
	release_touch(0, {100, 100})
	press_touch(0, {500, 500})

	testing.expect(t, get_touch(0).released && !get_touch(0).held, "the lifted finger keeps its release")
	testing.expect(t, get_touch(1).pressed && get_touch(1).position == {500, 500}, "the new finger lands in its own slot")

	move_touch(0, {510, 500})
	testing.expect_value(t, get_touch(0).position, [2]f32{100, 100})
	testing.expect_value(t, get_touch(1).position, [2]f32{510, 500})
}

@(test)
movement_adds_up_within_a_frame :: proc(t:^testing.T) {
	saved := start_touch_test()
	defer end_touch_test(saved)

	start_touch_frame()
	press_touch(3, {100, 100})
	start_touch_frame()
	move_touch(3, {110, 100})
	move_touch(3, {130, 90})
	testing.expect_value(t, get_touch(0).delta, [2]f32{30, -10})

	start_touch_frame()
	testing.expect_value(t, get_touch(0).delta, [2]f32{0, 0})
}

@(test)
the_pinch_follows_the_first_two_fingers :: proc(t:^testing.T) {
	saved := start_touch_test()
	defer end_touch_test(saved)

	start_touch_frame()
	press_touch(1, {200, 300})
	_, _, ok := calculate_pinch()
	testing.expect(t, !ok, "one finger is no pinch")

	press_touch(2, {400, 300})
	distance, _, two := calculate_pinch()
	testing.expect(t, two, "two fingers make a pinch")
	testing.expectf(t, abs(distance - 200) < 0.01, "gap should be 200, got %v", distance)

	start_touch_frame()
	move_touch(2, {500, 300})
	wider, change, _ := calculate_pinch()
	testing.expectf(t, abs(wider - 300) < 0.01, "gap should be 300, got %v", wider)
	testing.expectf(t, abs(change - 100) < 0.01, "change should be 100, got %v", change)
}

@(test)
releasing_everything_lifts_every_finger :: proc(t:^testing.T) {
	saved := start_touch_test()
	defer end_touch_test(saved)

	start_touch_frame()
	press_touch(1, {1, 1})
	press_touch(2, {2, 2})
	release_all_touches()
	testing.expect(t, get_touch(0).released && get_touch(1).released, "both fingers lift")
	testing.expect(t, !is_touch_held(0) && !is_touch_held(1), "neither is held")

	start_touch_frame()
	testing.expect(t, get_touch_count() == 0, "both slots are free the next frame")
}

@(test)
a_real_mouse_ends_touch_and_extra_fingers_are_ignored :: proc(t:^testing.T) {
	saved := start_touch_test()
	defer end_touch_test(saved)

	start_touch_frame()
	for finger in 0 ..< MAX_TOUCHES + 2 do press_touch(i64(finger), {f32(finger), 0})
	testing.expect(t, get_touch_count() == MAX_TOUCHES, "fingers past MAX_TOUCHES are ignored")

	set_touch_inactive()
	testing.expect(t, !is_touch_active(), "a real mouse moving clears is_touch_active")
}

@(test)
slots_out_of_range_are_empty :: proc(t:^testing.T) {
	saved := start_touch_test()
	defer end_touch_test(saved)

	// Callers loop over MAX_TOUCHES without checking first
	testing.expect(t, !get_touch(-1).active && !get_touch(MAX_TOUCHES).active, "a slot that does not exist is empty")
	testing.expect(t, !is_touch_pressed(-1) && !is_touch_held(99) && !is_touch_released(-5), "and answers false")
}
