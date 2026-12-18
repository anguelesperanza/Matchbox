package matchbox

import "core:math"

/*
	Clipping the screen pass (the HUD) to a rectangle
	=================================================
	The types, shared by every target so a Render_Item can carry its clip. The stack is shared too; each backend's
	camera_end turns an item's pixels into its GPU's scissor (clip_nri.odin, render_3ds_ and render_vita_freestanding_arm32.odin)

		mb.screen_start()
		mb.clip_start({-4, -3}, {4, 3})      // the list's area, in HUD units: min bottom left, max top right
		for row in rows { ... render_text ... }
		mb.clip_end()
		mb.screen_end()

	A clip is in the units of the pass it is made in (the HUD's), measured like everything else there: +Y up, the origin at
	the middle. It is turned into pixels when it is made, and each draw queued while it is active carries the pixels, because
	the draws are made at screen_end, long after clip_end
*/

// How many clips can be open inside each other: a fixed array bound, so a constant
MAX_CLIP_DEPTH :: 16

// A clip in window (or render target) pixels, top left origin, `right` and `bottom` one past the last pixel: a D3D scissor rectangle
Clip_Rectangle :: struct {
	left:   i32,
	top:    i32,
	right:  i32,
	bottom: i32,
}

// What clip_start keeps. Lives in `mbi.clip`
Clip_State :: struct {
	// The pass being drawn: set by camera_start for a screen camera, so a clip can be turned into pixels
	units_to_pixels: f32, // pixels in one unit
	centre_units:    [2]f32, // the unit at the middle of the target
	target_pixels:   [2]i32, // the size of the target it draws to

	// The open clips in HUD units, each already cut down to the one below it
	stack_min:       [MAX_CLIP_DEPTH][2]f32,
	stack_max:       [MAX_CLIP_DEPTH][2]f32,
	depth:           int,

	// What a draw queued now carries: the pixels of the innermost clip. `active` is false when there is none
	current:         Clip_Rectangle,
	active:          bool,
}

/*
	Starts clipping the screen pass to a rectangle: until clip_end, what is drawn shows only inside it. `min` is the bottom
	left and `max` the top right, in the units of the pass (set_screen_height's, +Y up, the origin at the middle), so it is
	the corners calculate_visible_rectangle gives. It cuts the picture inside screen_start / screen_end; outside a screen
	pass it still keeps the rectangle, so is_point_in_clip answers, and a UI can lay out and hit test with nothing drawn
	(its tests do, with no window). Without that, the UI kept a second stack of its own just for the hit test.

	Clips nest: a clip inside a clip is cut down to the area both share, so a dropdown inside a scroll view cannot spill out
	of the scroll view. A clip made so small that nothing is left draws nothing. Each clip_start needs its clip_end before
	screen_end, and at most MAX_CLIP_DEPTH can be open at once

		mb.screen_start()
		mb.clip_start({-4, -3}, {4, 3})
		// ... a list that is taller than that, drawn in full ...
		mb.clip_end()
		mb.screen_end()
*/
clip_start :: proc(min, max: [2]f32) {
	clip := &mbi.clip
	ensure(clip.depth < MAX_CLIP_DEPTH, "clip_start: too many clips open at once (MAX_CLIP_DEPTH)")

	low := min
	high := max
	if clip.depth > 0 {
		// Cut down to what the clip below already allows
		low.x = math.max(low.x, clip.stack_min[clip.depth - 1].x)
		low.y = math.max(low.y, clip.stack_min[clip.depth - 1].y)
		high.x = math.min(high.x, clip.stack_max[clip.depth - 1].x)
		high.y = math.min(high.y, clip.stack_max[clip.depth - 1].y)
	}
	// Nothing left is an empty rectangle, not an upside-down one
	high.x = math.max(high.x, low.x)
	high.y = math.max(high.y, low.y)

	clip.stack_min[clip.depth] = low
	clip.stack_max[clip.depth] = high
	clip.depth += 1
	update_current_clip()
}

/*Ends the innermost clip_start: what is drawn next is clipped by the clip below it, or not at all if there is none*/
clip_end :: proc() {
	ensure(mbi.clip.depth > 0, "clip_end without a clip_start")
	mbi.clip.depth -= 1
	update_current_clip()
}

/*
	The area the screen pass is clipped to right now, in the same units clip_start takes, and whether there is one. A UI uses
	it to keep the pointer out of what is hidden: a button scrolled out of a list must not answer a click on the list's edge
*/
get_clip_rectangle :: proc() -> (min, max: [2]f32, active: bool) {
	clip := &mbi.clip
	if clip.depth == 0 do return {}, {}, false
	return clip.stack_min[clip.depth - 1], clip.stack_max[clip.depth - 1], true
}

/*
	Whether `point` (in the units clip_start takes) is inside the clip in force, or true when there is none. What a UI asks
	before a hit test, so a row scrolled out of a list does not answer the pointer through whatever is drawn there instead
*/
is_point_in_clip :: proc(point:[2]f32) -> bool {
	low, high, active := get_clip_rectangle()
	if !active do return true
	return is_point_in_rectangle(point, low, high)
}

/*Works out the pixels of the innermost clip, which is what every draw queued from now on carries*/
@(private)
update_current_clip :: proc() {
	clip := &mbi.clip
	if clip.depth == 0 {
		clip.current = {}
		clip.active = false
		return
	}

	low := clip.stack_min[clip.depth - 1]
	high := clip.stack_max[clip.depth - 1]
	width := f32(clip.target_pixels.x)
	height := f32(clip.target_pixels.y)
	scale := clip.units_to_pixels

	// Units to pixels: the target's middle is `centre_units`, x grows right the same way, y is flipped (pixels count down)
	left := math.round(width * 0.5 + (low.x - clip.centre_units.x) * scale)
	right := math.round(width * 0.5 + (high.x - clip.centre_units.x) * scale)
	top := math.round(height * 0.5 - (high.y - clip.centre_units.y) * scale)
	bottom := math.round(height * 0.5 - (low.y - clip.centre_units.y) * scale)

	clip.current = {
		left   = i32(clamp(left, 0, width)),
		top    = i32(clamp(top, 0, height)),
		right  = i32(clamp(right, 0, width)),
		bottom = i32(clamp(bottom, 0, height)),
	}
	clip.active = true
}

/*Whether an item is clipped to nothing, which the handhelds skip: their scissors cannot hold an empty rectangle*/
@(private)
is_clip_empty :: proc(item:Render_Item) -> bool {
	return item.clipped && (item.clip.right <= item.clip.left || item.clip.bottom <= item.clip.top)
}
