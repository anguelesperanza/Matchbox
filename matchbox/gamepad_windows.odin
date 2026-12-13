#+build windows

package matchbox

/*
	Gamepads (PC)
	=============
	Up to MAX_GAMEPADS pads through GameInput, each with the id the is_gamepad_ procedures take.

	A pad gets an id the first time GameInput hands Matchbox a reading from it, and keeps it until it is unplugged; the
	lowest free id goes first. Ids are found by asking for the newest reading from any pad each frame, not by GameInput's
	device callback: that runs on GameInput's own thread, which would need a lock around every pad, and a pad that has
	sent nothing yet has nothing to read anyway. The cost is that two pads plugged in on one frame take one frame each.
*/

import win "core:sys/windows"
import gi "vendor:windows/GameInput"

// How many pads are told apart: a fixed array bound, so a constant. Four is where XInput and most couch games stop
MAX_GAMEPADS :: 4

/*One pad's state for this frame. Lives in `mbi.gamepads`, at the id it was given*/
Gamepad_State :: struct {
	device:^gi.IDevice, // nil while no pad has this id
	pressed:bit_set[Button],
	released:bit_set[Button],
	held:bit_set[Button],
	left_thumbstick:[2]f32, // -1..1 each, +y up, with mbi.thumbstick_settings' dead zone taken out
	right_thumbstick:[2]f32,
	left_trigger:f32, // 0..1, not pressed to fully pressed
	right_trigger:f32,
	rumble_end_time:Maybe(f64), // get_time at which the rumble set_gamepad_rumble started is stopped; nil when none is
}

/*The pad with `id`, or nil when id is out of range*/
@(private)
get_gamepad_state :: proc(id:i32) -> ^Gamepad_State {
	if id < 0 || id >= MAX_GAMEPADS do return nil
	return &mbi.gamepads[id]
}

/*
	Shakes pad `id`: `low_frequency` is the heavy motor in the left grip and `high_frequency` the light one in the right,
	each 0..1. It stops by itself after `duration` seconds (checked once a frame, so to the frame), or never with a
	duration of 0. A new call replaces the one before, and zero strengths stop it now. Does nothing for an id with no pad
*/
set_gamepad_rumble :: proc(low_frequency, high_frequency:f32, duration:f32, id:i32 = 0) {
	pad := get_gamepad_state(id)
	if pad == nil || pad.device == nil do return
	strengths := gi.RumbleParams{lowFrequency = clamp(low_frequency, 0, 1), highFrequency = clamp(high_frequency, 0, 1)}
	pad.device->SetRumbleState(&strengths)
	pad.rumble_end_time = nil
	if (strengths.lowFrequency > 0 || strengths.highFrequency > 0) && duration > 0 do pad.rumble_end_time = get_time() + f64(duration)
}

/*Called by poll_events: finds a newly plugged pad, then reads every pad that has an id*/
@(private)
update_gamepads :: proc() {
	if mbi.input == nil do return // init has not run (odin test), or GameInput is not installed
	add_new_gamepad()
	for &pad in mbi.gamepads {
		if pad.device == nil {
			pad = {} // the frame after an unplug: its `released` has been seen
			continue
		}
		read_gamepad(&pad)
	}
	stop_finished_rumbles(get_time())
}

/*Gives the pad behind GameInput's newest reading an id, if it has none yet. A fifth pad is left out*/
@(private)
add_new_gamepad :: proc() {
	reading:^gi.IReading
	if win.SUCCEEDED(mbi.input->GetCurrentReading({.Gamepad}, nil, &reading)) == false do return
	device:^gi.IDevice
	reading->GetDevice(&device) // a reference of our own, released if the pad is already known
	reading->Release()
	if device == nil do return

	for pad in mbi.gamepads {
		if pad.device == device {
			device->Release()
			return
		}
	}
	for &pad in mbi.gamepads {
		if pad.device == nil {
			pad.device = device
			return
		}
	}
	device->Release()
}

/*Reads one pad. A pad with no reading (unplugged, or the read failed) gives up its id, with everything released*/
@(private)
read_gamepad :: proc(pad:^Gamepad_State) {
	reading:^gi.IReading
	state:gi.GamepadState
	connected := false
	if win.SUCCEEDED(mbi.input->GetCurrentReading({.Gamepad}, pad.device, &reading)) {
		connected = reading->GetGamepadState(&state)
		reading->Release()
	}
	if connected == false {
		pad.device->Release()
		pad^ = {released = pad.held}
		return
	}
	update_gamepad_from_state(pad, state)
}

/*Turns a GameInput reading into Matchbox's buttons and values; apart from read_gamepad so a test can hand it one*/
@(private)
update_gamepad_from_state :: proc(pad:^Gamepad_State, state:gi.GamepadState) {
	current:bit_set[Button]
	if .A in state.buttons do current += {.FACE_DOWN}
	if .X in state.buttons do current += {.FACE_LEFT}
	if .Y in state.buttons do current += {.FACE_UP}
	if .B in state.buttons do current += {.FACE_RIGHT}
	if .DPadUp in state.buttons do current += {.DPAD_UP}
	if .DPadDown in state.buttons do current += {.DPAD_DOWN}
	if .DPadLeft in state.buttons do current += {.DPAD_LEFT}
	if .DPadRight in state.buttons do current += {.DPAD_RIGHT}
	if .LeftShoulder in state.buttons do current += {.LEFT_SHOULDER}
	if .RightShoulder in state.buttons do current += {.RIGHT_SHOULDER}
	if .LeftThumbstick in state.buttons do current += {.LEFT_THUMBSTICK}
	if .RightThumbstick in state.buttons do current += {.RIGHT_THUMBSTICK}
	if .Menu in state.buttons do current += {.START}
	if .View in state.buttons do current += {.SELECT}
	// A trigger is a button too, past a point, as the 3DS's ZL and ZR are
	if state.leftTrigger > mbi.left_trigger_as_button_value do current += {.LEFT_TRIGGER}
	if state.rightTrigger > mbi.right_trigger_as_button_value do current += {.RIGHT_TRIGGER}

	// GameInput gives a stick as the hardware reports it, and a worn Xbox stick rests a few percent off centre: the same
	// dead zone as the 3DS's, so a character does not creep on either
	pad.left_thumbstick = calculate_thumbstick_dead_zone({state.leftThumbstickX, state.leftThumbstickY})
	pad.right_thumbstick = calculate_thumbstick_dead_zone({state.rightThumbstickX, state.rightThumbstickY})
	pad.left_trigger = state.leftTrigger
	pad.right_trigger = state.rightTrigger

	pad.pressed = current - pad.held
	pad.released = pad.held - current
	pad.held = current
}

/*Stops each rumble whose time is up at `time` (get_time's seconds)*/
@(private)
stop_finished_rumbles :: proc(time:f64) {
	for &pad in mbi.gamepads {
		end_time, rumbling := pad.rumble_end_time.?
		if rumbling == false || time < end_time do continue
		pad.rumble_end_time = nil
		if pad.device != nil do pad.device->SetRumbleState(&gi.RumbleParams{})
	}
}

/*Called by shutdown: stops every rumble, which would otherwise outlast the game, and lets go of the pads*/
@(private)
release_gamepads :: proc() {
	for &pad in mbi.gamepads {
		if pad.device == nil do continue
		pad.device->SetRumbleState(&gi.RumbleParams{})
		pad.device->Release()
		pad = {}
	}
}
