#+build windows

package matchbox

import "base:intrinsics"
import "core:sync"
import "core:testing"
import "core:time"
import win "core:sys/windows"

import nri "nri"

/*
	The wait for the monitor that poll_events starts with, against a WaitForPresent of the test's own, so no window is shown and
	no monitor is needed. They write to the one shared `mbi`, so each takes the lock and puts back what it touched
*/

@(private = "file")
Fake_Monitor :: struct {
	calls:int,
	result:nri.Result,
	delay:time.Duration, // how long each frame takes to be shown
	until_answered:bool, // shows nothing until the window below has answered a message, as Windows does while it is moved
	window:win.HWND,
}

@(private = "file")
fake_monitor:Fake_Monitor // the fake is called with nothing of the test's in reach; mbi_lock guards it too

@(private = "file")
wait_for_fake_monitor :: proc "c" (_:^nri.SwapChain, _:u64) -> nri.Result {
	intrinsics.atomic_add(&fake_monitor.calls, 1)
	if fake_monitor.delay > 0 do win.Sleep(win.DWORD(fake_monitor.delay / time.Millisecond))
	// SendMessageTimeoutW comes back only once the window's own thread, the one that is waiting, has answered
	if fake_monitor.until_answered {
		if win.SendMessageTimeoutW(fake_monitor.window, win.WM_NULL, 0, 0, win.SMTO_NORMAL, 2000, nil) == 0 do return .FAILURE
	}
	return fake_monitor.result
}

@(private = "file")
Saved_State :: struct {
	swapchain:Gpu_Swapchain,
	swapchain_interface:nri.SwapChainInterface,
	settings:Present_Wait_Settings,
}

@(private = "file")
save_state :: proc() -> Saved_State {
	// Both locks, this one first as the others take them: the graphics tests swap the whole of mbi.backend, this swapchain with it, holding only this one
	sync.mutex_lock(&render_queue_lock)
	sync.mutex_lock(&mbi_lock)
	saved := Saved_State{mbi.gpu.swapchain, mbi.gpu.swapchain_interface, mbi.present_wait_settings}
	fake_monitor = {result = .SUCCESS}
	mbi.gpu.swapchain = {waitable = true, present_id = 1}
	mbi.gpu.swapchain_interface.WaitForPresent = wait_for_fake_monitor
	mbi.present_wait_settings.timeout = 5 * time.Second // a busy machine must not be taken for a slow monitor
	return saved
}

@(private = "file")
restore_state :: proc(saved:Saved_State) {
	stop_present_wait_thread()
	mbi.gpu.swapchain = saved.swapchain
	mbi.gpu.swapchain_interface = saved.swapchain_interface
	mbi.present_wait_settings = saved.settings
	sync.mutex_unlock(&mbi_lock)
	sync.mutex_unlock(&render_queue_lock)
}

@(test)
polling_waits_once_for_each_frame_presented :: proc(t:^testing.T) {
	saved := save_state()
	defer restore_state(saved)

	wait_for_gpu_present()
	testing.expect_value(t, fake_monitor.calls, 0) // nothing presented

	mbi.gpu.swapchain.waits_owed = 2
	wait_for_gpu_present()
	testing.expect_value(t, fake_monitor.calls, 2)
	wait_for_gpu_present()
	testing.expect_value(t, fake_monitor.calls, 2) // polled again with nothing drawn between

	mbi.gpu.swapchain.waitable = false // vsync off
	mbi.gpu.swapchain.waits_owed = 1
	wait_for_gpu_present()
	testing.expect_value(t, fake_monitor.calls, 2)
}

@(test)
a_monitor_that_does_not_answer_does_not_hold_the_game :: proc(t:^testing.T) {
	saved := save_state()
	defer restore_state(saved)

	fake_monitor.delay = 400 * time.Millisecond
	mbi.present_wait_settings.timeout = 20 * time.Millisecond
	mbi.gpu.swapchain.waits_owed = 1
	started := time.tick_now()
	wait_for_gpu_present()
	testing.expect(t, time.tick_since(started) < 300 * time.Millisecond, "it should have given up at the timeout")
	testing.expect_value(t, mbi.gpu.swapchain.waits_owed, 1)

	// The next poll picks up the same wait rather than asking for another
	mbi.present_wait_settings.timeout = 5 * time.Second
	wait_for_gpu_present()
	testing.expect_value(t, mbi.gpu.swapchain.waits_owed, 0)
	testing.expect_value(t, fake_monitor.calls, 1)
}

@(test)
a_failed_present_wait_forgets_what_was_owed :: proc(t:^testing.T) {
	saved := save_state()
	defer restore_state(saved)

	fake_monitor.result = .FAILURE
	mbi.gpu.swapchain.waits_owed = 3
	wait_for_gpu_present()
	testing.expect_value(t, fake_monitor.calls, 1)
	testing.expect_value(t, mbi.gpu.swapchain.waits_owed, 0)
	testing.expect(t, mbi.gpu.swapchain.waitable, "one failure should not turn the wait off")

	fake_monitor.result = .UNSUPPORTED
	mbi.gpu.swapchain.waits_owed = 1
	wait_for_gpu_present()
	testing.expect(t, !mbi.gpu.swapchain.waitable)
}

@(test)
the_window_answers_messages_during_the_present_wait :: proc(t:^testing.T) {
	saved := save_state()
	defer restore_state(saved)

	fake_monitor.window = win.CreateWindowExW(0, win.L("STATIC"), nil, win.WS_OVERLAPPEDWINDOW, 100, 120, 300, 200, nil, nil, nil, nil)
	testing.expect(t, fake_monitor.window != nil)
	defer win.DestroyWindow(fake_monitor.window)
	fake_monitor.until_answered = true
	mbi.gpu.swapchain.waits_owed = 1
	started := time.tick_now()
	wait_for_gpu_present()
	testing.expect_value(t, mbi.present_wait.result, nri.Result.SUCCESS)
	testing.expect(t, time.tick_since(started) < 1500 * time.Millisecond, "the game waited for itself")
}
