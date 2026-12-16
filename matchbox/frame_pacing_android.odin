#+build linux:android

package matchbox

/*
	Frame pacing (Android)
	======================
	The PC's rule (frame_pacing_windows.odin): each frame is due one period after the one before was due, and a frame a
	whole period late starts the count again. The wait is a plain sleep: Linux's sleep wakes within tens of microseconds,
	not on a 15.6 ms tick as Windows' Sleep does, so there is no timer to make and no spin to burn a core on
*/

import "core:time"

// The clock counts nanoseconds (time.tick_now), so the counter's frequency is a billion
@(private)
PERFORMANCE_COUNTER_FREQUENCY :: 1_000_000_000

/*Lives in mbi.frame_pacing*/
Frame_Pacing :: struct {
	target_frame_rate:i32, // set_target_frame_rate; 0 is no cap
	next_deadline:u64, // the counter value the next frame is due at; 0 to start the count again
}

/*
	Caps the frame rate: poll_events waits until 1 / `frames_per_second` has passed since the frame before. 0 (the default)
	is no cap. With vsync (always on on Android) the slower of the two wins
*/
set_target_frame_rate :: proc(frames_per_second:i32) {
	mbi.frame_pacing.target_frame_rate = max(frames_per_second, 0)
	mbi.frame_pacing.next_deadline = 0
}

/*Called at the top of poll_events, before the clock is read*/
@(private)
wait_for_next_frame :: proc() {
	pacing := &mbi.frame_pacing
	if pacing.target_frame_rate <= 0 do return
	period := u64(PERFORMANCE_COUNTER_FREQUENCY) / u64(pacing.target_frame_rate)
	now := read_performance_counter()
	if pacing.next_deadline == 0 || now >= pacing.next_deadline + period {
		pacing.next_deadline = now + period
		return
	}
	if now < pacing.next_deadline do time.sleep(time.Duration(pacing.next_deadline - now))
	pacing.next_deadline += period
}

@(private)
read_performance_counter :: proc() -> u64 {
	return u64(time.tick_now()._nsec)
}
