package matchbox

/*
	Touch
	=====
	Every finger on the screen, for the targets that have one: Android, the Vita's front panel, the 3DS's stylus (one
	point only) and a PC's touch screen.

	A tap already works without any of this: on every target the first finger down is also the mouse's LEFT, so
	get_mouse_position, is_mouse_pressed and every matchbox/ui control answer a finger as they answer a click. This file
	is for what one pointer cannot say: two thumbs at once (a stick and a button), a pinch, and whether input is coming
	from a finger at all, so a screen can stop offering things that need a pointer resting somewhere (a hover preview, a
	tooltip on dwell).

	Ported from `main`'s touch.odin, which read SDL3's finger events. The names are main's, except `is_touch_down`,
	now is_touch_held, and Touch's `down`, now `held`, as the keys and the mouse say it; and `get_pinch`, now
	calculate_pinch, because it works the answer out each call.

	**The PC's touch screen is carried over from main and untested**: the user no longer has one to check it on
	(events_windows.odin feeds it from WM_POINTER).

	Each target's poll_events feeds the fingers through press_touch, move_touch and release_touch, after
	start_touch_frame, so the bookkeeping here is the same everywhere and the tests drive it with no screen.
*/

import "core:math/linalg"

// Ten, as many fingers as anybody has. Fixed, so the slots cost no allocation and a game can loop over them
MAX_TOUCHES :: 10

/*
	One finger, held in a fixed slot for as long as it is down: a gesture follows one across frames by its slot, as the
	gamepads are followed by theirs. A slot whose `active` is false holds nothing and the rest of it means nothing
*/
Touch :: struct {
	id:i64, // the target's own name for the finger; the same while it is down, and reused by another after it lifts
	position:[2]f32, // window pixels, top left, y down: the space get_mouse_position answers in
	delta:[2]f32, // movement since the last frame, in the same space
	pressure:f32, // 0..1; 0 where the hardware or Matchbox does not read it (the 3DS, the Vita, the PC)

	held:bool, // on the glass now
	pressed:bool, // went down this frame
	released:bool, // came up this frame
	active:bool, // this slot holds a finger: one on the glass, or one that lifted this frame
}

/*The fingers, in `mbi.touch_input`*/
Touch_Input :: struct {
	touches:[MAX_TOUCHES]Touch,
	is_active:bool, // a finger was the last thing used; cleared by a real mouse moving (is_touch_active)
}

/*
	Whether input is coming from touch: set by a finger and cleared by a real mouse moving, so a laptop with a touch
	screen, or a phone with a mouse plugged in, follows whichever was used last rather than being decided at start up.
	The thing to ask before offering what needs a pointer to rest somewhere while nothing is pressed. On the handhelds,
	true from the first touch on
*/
is_touch_active :: proc() -> bool {
	return mbi.touch_input.is_active
}

/*How many fingers are down, counting one that lifted this frame. Zero most of the time*/
get_touch_count :: proc() -> int {
	count := 0
	for touch in mbi.touch_input.touches {
		if touch.active do count += 1
	}
	return count
}

/*A finger by slot, 0 to MAX_TOUCHES - 1; an empty Touch (active false) for a slot nobody is touching or one out of range*/
get_touch :: proc(slot:int) -> Touch {
	if slot < 0 || slot >= MAX_TOUCHES do return {}
	return mbi.touch_input.touches[slot]
}

/*The first finger down, whichever slot it landed in, for a game that wants one finger. `ok` is false when nothing is touched*/
get_primary_touch :: proc() -> (touch:Touch, ok:bool) {
	for candidate in mbi.touch_input.touches {
		if candidate.active do return candidate, true
	}
	return {}, false
}

/*Whether a slot's finger went down this frame*/
is_touch_pressed :: proc(slot:int) -> bool {
	return get_touch(slot).pressed
}

/*Whether a slot's finger is on the glass*/
is_touch_held :: proc(slot:int) -> bool {
	return get_touch(slot).held
}

/*Whether a slot's finger came up this frame*/
is_touch_released :: proc(slot:int) -> bool {
	return get_touch(slot).released
}

/*
	The distance between the first two fingers, and how much it changed this frame; `ok` is false with fewer than two.
	`change` is what a zoom follows, `distance` is there for anything wanting the absolute. The first two by slot, so the
	pair stays the same while both are down
*/
calculate_pinch :: proc() -> (distance:f32, change:f32, ok:bool) {
	first, second:Touch
	found := 0
	for touch in mbi.touch_input.touches {
		if !touch.active do continue
		if found == 0 do first = touch
		if found == 1 do second = touch
		found += 1
		if found == 2 do break
	}
	if found < 2 do return 0, 0, false

	distance = linalg.length(second.position - first.position)
	before := linalg.length((second.position - second.delta) - (first.position - first.delta))
	return distance, distance - before, true
}

/*
	Called at the start of each target's poll_events, before its events. Frees the slots of fingers that lifted last
	frame and clears the per-frame flags. A lifted finger keeps its slot until here rather than losing it as it lifts,
	so the frame it lifted on still sees where it was, and a tap that lands and lifts inside one frame is not lost
*/
@(private)
start_touch_frame :: proc() {
	for &touch in mbi.touch_input.touches {
		if touch.active && !touch.held do touch = {}
		touch.pressed = false
		touch.released = false
		touch.delta = {}
	}
	start_touch_gamepad_frame()
}

/*A finger landed. Ignored past MAX_TOUCHES fingers*/
@(private)
press_touch :: proc(id:i64, position:[2]f32, pressure:f32 = 0) {
	slot := find_touch_slot(id)
	if slot < 0 {
		slot = find_free_touch_slot()
		if slot < 0 do return
	}
	mbi.touch_input.touches[slot] = Touch{
		id = id,
		position = position,
		pressure = pressure,
		held = true,
		pressed = true,
		active = true,
	}
	mbi.touch_input.is_active = true
}

/*A finger on the glass is now at `position`. Movement adds up, so two moves in one frame are both in `delta`*/
@(private)
move_touch :: proc(id:i64, position:[2]f32, pressure:f32 = 0) {
	slot := find_touch_slot(id)
	if slot < 0 do return
	touch := &mbi.touch_input.touches[slot]
	touch.delta += position - touch.position
	touch.position = position
	touch.pressure = pressure
	mbi.touch_input.is_active = true
}

/*A finger lifted at `position`. Its slot stays active until the next start_touch_frame*/
@(private)
release_touch :: proc(id:i64, position:[2]f32) {
	slot := find_touch_slot(id)
	if slot < 0 do return
	touch := &mbi.touch_input.touches[slot]
	touch.delta += position - touch.position
	touch.position = position
	touch.held = false
	touch.released = true
}

/*
	Lifts every finger where it last was: for the system taking a gesture (Android's CANCEL) and the window losing
	focus, which takes the real lifts with it. Without this a finger would stay held for good
*/
@(private)
release_all_touches :: proc() {
	for &touch in mbi.touch_input.touches {
		if !touch.held do continue
		touch.held = false
		touch.released = true
	}
}

/*A real mouse moved: input is no longer coming from a finger (is_touch_active)*/
@(private)
set_touch_inactive :: proc() {
	mbi.touch_input.is_active = false
}

/*
	The slot of the finger on the glass named `id`, or -1. Only held ones: an id lifted this frame and already reused by
	a new finger (Android reuses them at once) must not land on the lifted one's slot, whose release the frame still shows
*/
@(private)
find_touch_slot :: proc(id:i64) -> int {
	for touch, slot in mbi.touch_input.touches {
		if touch.held && touch.id == id do return slot
	}
	return -1
}

/*The first slot holding nothing, or -1 with all of them taken*/
@(private = "file")
find_free_touch_slot :: proc() -> int {
	for touch, slot in mbi.touch_input.touches {
		if !touch.active do return slot
	}
	return -1
}
