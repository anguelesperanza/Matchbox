#+build windows

package matchbox

/*
	Frame pacing (PC)
	=================
	set_target_frame_rate makes poll_events wait until the next frame is due, so delta time measures the cap too.

	Each frame is due one period after the one before was due, not after it started: a frame woken late is made up by
	the next, so the rate averages out exact instead of always running a little slow. A frame that runs a whole period
	over starts the count again rather than hurrying the frames after it.

	The wait sleeps on a high-resolution waitable timer and spins the last spin_seconds. Sleep() alone wakes on the
	system tick, 1 to 15.6 ms late, which at 144 a second is most of a frame; spinning alone burns a core all frame.
*/

import "base:intrinsics"
import win "core:sys/windows"

/*Lives in mbi.frame_pacing*/
Frame_Pacing :: struct {
	target_frame_rate:i32, // set_target_frame_rate; 0 is no cap
	next_deadline:u64, // the performance counter value the next frame is due at; 0 to start the count again
	timer:win.HANDLE, // the waitable timer, made by the first set_target_frame_rate; nil until then
}

/*Fixed values the wait works with. Lives in mbi.frame_pacing_settings, set in BACKEND_DEFAULTS*/
Frame_Pacing_Settings :: struct {
	spin_seconds:f64, // how long before a frame is due the timer wakes, to spin the rest: the timer's own lateness
}

/*
	Caps the frame rate: poll_events waits until 1 / `frames_per_second` has passed since the frame before. 0 (the default)
	is no cap. With vsync on as well the slower of the two wins, so a cap above the monitor's rate does nothing. The wait
	sleeps and spins the last millisecond, which keeps each frame within a fraction of a millisecond of its time
*/
set_target_frame_rate :: proc(frames_per_second:i32) {
	pacing := &mbi.frame_pacing
	pacing.target_frame_rate = max(frames_per_second, 0)
	pacing.next_deadline = 0
	if pacing.target_frame_rate == 0 || pacing.timer != nil do return
	// High resolution needs Windows 10 1803; on older ones the plain timer still saves most of the spin
	pacing.timer = win.CreateWaitableTimerExW(nil, nil, win.CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, win.TIMER_ALL_ACCESS)
	if pacing.timer == nil do pacing.timer = win.CreateWaitableTimerExW(nil, nil, 0, win.TIMER_ALL_ACCESS)
}

/*Called at the top of poll_events, before the clock is read*/
@(private)
wait_for_next_frame :: proc() {
	pacing := &mbi.frame_pacing
	frequency := mbi.clock.frequency
	if pacing.target_frame_rate <= 0 || frequency == 0 do return

	period := frequency / u64(pacing.target_frame_rate)
	now := read_performance_counter()
	if pacing.next_deadline == 0 || now >= pacing.next_deadline + period {
		pacing.next_deadline = now + period
		return
	}
	if now < pacing.next_deadline do wait_until_counter(pacing.next_deadline, frequency)
	pacing.next_deadline += period
}

/*Sleeps on the timer until spin_seconds before `deadline`, then spins to it*/
@(private)
wait_until_counter :: proc(deadline:u64, frequency:u64) {
	timer := mbi.frame_pacing.timer
	remaining := f64(deadline - read_performance_counter()) / f64(frequency)
	sleep := remaining - mbi.frame_pacing_settings.spin_seconds
	if timer != nil && sleep > 0 {
		due := win.LARGE_INTEGER(-i64(sleep * 10_000_000)) // negative is relative, in 100 ns steps
		if win.SetWaitableTimerEx(timer, &due, 0, nil, nil, nil, 0) do win.WaitForSingleObject(timer, win.INFINITE)
	}
	for read_performance_counter() < deadline do intrinsics.cpu_relax()
}

@(private)
read_performance_counter :: proc() -> u64 {
	counter:win.LARGE_INTEGER
	win.QueryPerformanceCounter(&counter)
	return u64(counter)
}

/*Called by shutdown*/
@(private)
destroy_frame_timer :: proc() {
	if mbi.frame_pacing.timer != nil do win.CloseHandle(mbi.frame_pacing.timer)
	mbi.frame_pacing.timer = nil
}
