#+build windows

package matchbox

/*
	Present wait (PC)
	=================
	With vsync on, poll_events waits here until the monitor has taken the last frame, before it reads any input. Without it
	the wait comes in render_start, once the input is read, with more frames queued behind it: at 60 Hz a turn of a stick took
	149 ms to reach the screen, and waiting first takes 18.

	The wait itself is NRI's WaitForPresent, which sleeps for up to a second and answers no messages. When another program
	moves or resizes the window, Windows holds the picture until the game has answered, so a game asleep in that call waits
	for itself: it froze for seconds. A thread of its own makes the call, and the game's thread waits for it or for a message,
	whichever comes first.
*/

import "core:time"
import win "core:sys/windows"

import nri "nri"

/*Lives in mbi.present_wait*/
@(private)
Present_Wait :: struct {
	thread:win.HANDLE, // made by the first wait; nil until then
	request:win.HANDLE, // an event: the thread is to wait for `present_id`
	done:win.HANDLE, // an event: it has, and `result` is set
	busy:bool, // between the two; the game's thread leaves `present_id` and `result` alone
	quit:bool,
	present_id:u64,
	result:nri.Result,
}

@(private)
Present_Wait_Settings :: struct {
	timeout:time.Duration, // how long poll_events waits at most. Past it the frame goes on, and the next poll_events waits for what is left
}

/*Called at the top of poll_events. Waits once for each frame presented, so a loop that polls without drawing does not wait*/
@(private)
wait_for_gpu_present :: proc() {
	swapchain := &mbi.gpu.swapchain
	wait := &mbi.present_wait
	if !swapchain.waitable || swapchain.waits_owed == 0 do return
	if wait.thread == nil && !start_present_wait_thread() {
		swapchain.waitable = false
		return
	}

	started := time.tick_now()
	for swapchain.waits_owed > 0 {
		if !wait.busy {
			wait.busy = true
			wait.present_id = swapchain.present_id
			win.SetEvent(wait.request)
		}
		if !wait_answering_messages(wait.done, started, mbi.present_wait_settings.timeout) do return
		wait.busy = false
		swapchain.waits_owed -= 1
		// A whole second without an answer: whatever is still owed may never come, and must not slow every frame after this
		if wait.result != .SUCCESS do swapchain.waits_owed = 0
		if wait.result == .UNSUPPORTED do swapchain.waitable = false
	}
}

/*Called before the swapchain is destroyed: the thread must not be waiting on it*/
@(private)
finish_present_wait :: proc() {
	wait := &mbi.present_wait
	if !wait.busy do return
	wait_answering_messages(wait.done, time.tick_now(), time.MAX_DURATION)
	wait.busy = false
}

/*Called by destroy_gpu*/
@(private)
stop_present_wait_thread :: proc() {
	wait := &mbi.present_wait
	if wait.thread != nil {
		finish_present_wait()
		wait.quit = true
		win.SetEvent(wait.request)
		win.WaitForSingleObject(wait.thread, win.INFINITE)
		win.CloseHandle(wait.thread)
	}
	if wait.request != nil do win.CloseHandle(wait.request)
	if wait.done != nil do win.CloseHandle(wait.done)
	wait^ = {}
}

@(private = "file")
start_present_wait_thread :: proc() -> bool {
	wait := &mbi.present_wait
	wait.request = win.CreateEventW(nil, false, false, nil) // both reset themselves when a wait on them ends
	wait.done = win.CreateEventW(nil, false, false, nil)
	if wait.request != nil && wait.done != nil do wait.thread = win.CreateThread(nil, 0, run_present_wait_thread, nil, 0, nil)
	if wait.thread != nil do return true
	stop_present_wait_thread()
	log_message(.Warning, "matchbox: the present wait could not start, so with vsync on input shows late")
	return false
}

@(private = "file")
run_present_wait_thread :: proc "system" (_:rawptr) -> win.DWORD {
	wait := &mbi.present_wait
	for {
		win.WaitForSingleObject(wait.request, win.INFINITE)
		if wait.quit do return 0
		wait.result = mbi.gpu.swapchain_interface.WaitForPresent(mbi.gpu.swapchain.handle, wait.present_id)
		win.SetEvent(wait.done)
	}
}

/*Waits for `event` until `timeout` after `started`, answering what other threads send the window; false when time ran out*/
@(private = "file")
wait_answering_messages :: proc(event:win.HANDLE, started:time.Tick, timeout:time.Duration) -> bool {
	event := event
	for {
		remaining := win.INFINITE
		if timeout != time.MAX_DURATION do remaining = win.DWORD(max(time.duration_milliseconds(timeout - time.tick_since(started)), 0))
		answer := win.MsgWaitForMultipleObjects(1, &event, false, remaining, win.QS_SENDMESSAGE)
		if answer == win.WAIT_OBJECT_0 do return true
		if answer != win.WAIT_OBJECT_0 + 1 do return false
		// Looking is enough: Windows delivers what was sent before it answers. Keys and clicks are posted, not sent, and stay queued
		message:win.MSG
		win.PeekMessageW(&message, nil, 0, 0, win.PM_NOREMOVE | win.PM_QS_SENDMESSAGE)
	}
}
