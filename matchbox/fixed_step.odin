package matchbox

/*
	Fixed step
	==========
	Runs a game's update at a fixed rate, whatever the frame rate: physics and anything that must play out the same on
	a 30 and a 144 a second machine. Polled, like everything in Matchbox:

		step := mb.create_fixed_step(60)
		for mb.is_running() {
			mb.poll_events()
			for mb.is_fixed_step_due(&step) {
				previous = current
				update(&current, step.delta_time)
			}
			render(lerp(previous, current, step.interpolation))
		}

	The frame's time goes into an accumulator the first time it is asked on a frame, and each true answer takes one
	update's worth out. What is left over is `interpolation`: how far the frame is between the last update and the
	next, for drawing between the two states rather than snapping to the last one.

	A frame that took far too long (a hitch, a breakpoint, a dragged window) would owe dozens of updates, which take
	long enough to owe more the next frame, until the game stops. The accumulator holds at most max_updates updates,
	so a long frame runs that many and drops the rest: the game slows down for a moment instead.
*/

Fixed_Step :: struct {
	delta_time:f32, // seconds of game time each update moves by: pass it to the update, not get_delta_time
	max_updates:int, // the most updates one frame runs; time past them is dropped
	interpolation:f32, // 0..1 after the loop: how far this frame is from the last update towards the next
	accumulator:f64, // seconds owed to updates not yet run
	frame:u64, // the clock's frame_count when the accumulator last took a frame's time
}

/*A Fixed_Step running `updates_per_second` updates, at most `max_updates` in one frame*/
create_fixed_step :: proc(updates_per_second:f32 = 60, max_updates:int = 5) -> Fixed_Step {
	ensure(updates_per_second > 0, "A fixed step needs a rate above 0")
	return {delta_time = 1 / updates_per_second, max_updates = max(max_updates, 1)}
}

/*
	True while an update is owed this frame, so `for is_fixed_step_due(&step) { update(step.delta_time) }` runs as many
	as the frame's time pays for, possibly none. Takes the frame's time from get_delta_time the first time it is asked
	after poll_events; asking again on the same frame does not add it twice
*/
is_fixed_step_due :: proc(step:^Fixed_Step) -> bool {
	if step.frame != mbi.clock.frame_count {
		step.frame = mbi.clock.frame_count
		step.accumulator = min(step.accumulator + f64(get_delta_time()), f64(step.delta_time) * f64(step.max_updates))
	}
	due := step.accumulator >= f64(step.delta_time)
	if due do step.accumulator -= f64(step.delta_time)
	step.interpolation = clamp(f32(step.accumulator / f64(step.delta_time)), 0, 1)
	return due
}
