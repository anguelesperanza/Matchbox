#+build linux:android

package matchbox

/*
	Gamepads (Android)
	==================
	A pad's buttons come as key events (BUTTON_A, DPAD_UP...) and its sticks and triggers as joystick motion, each with
	the id of the device it came from. A device gets a pad id the first time it is heard from, in that order, as GameInput
	does it on PC. Android reports a pad's face buttons by position on an Xbox-style pad: BUTTON_A is the bottom one,
	FACE_DOWN. Its d-pad comes either as keys or as the HAT axes, depending on the pad; both are read
*/

import "core:c"
import "core:sys/android"
import java "vendor:android/java"

// How many pads are told apart: a fixed array bound, so a constant. The same four as the PC
MAX_GAMEPADS :: 4

/*One pad's state for this frame. Lives in `mbi.gamepads`, at the id it was given*/
Gamepad_State :: struct {
	device_id:i32, // Android's id for the device; meaningless while `connected` is false
	connected:bool, // has been heard from. Android does not say when a pad goes, so a pad keeps its id for the run
	current:bit_set[Button], // what the events so far have said is down, which update_gamepads turns into the three below
	hat:bit_set[Button], // the d-pad from the HAT axes, kept apart so a pad that also sends d-pad keys does not fight itself
	pressed:bit_set[Button],
	released:bit_set[Button],
	held:bit_set[Button],
	left_thumbstick:[2]f32, // -1..1 each, +y up, with mbi.thumbstick_settings' dead zone taken out
	right_thumbstick:[2]f32,
	left_trigger:f32, // 0..1, not pressed to fully pressed
	right_trigger:f32,
}

/*The pad with `id`, or nil when id is out of range*/
@(private)
get_gamepad_state :: proc(id:i32) -> ^Gamepad_State {
	if id < 0 || id >= MAX_GAMEPADS do return nil
	return &mbi.gamepads[id]
}

/*Whether pad `id` has been heard from. A pad not yet pressed or moved is not connected until it is*/
is_gamepad_connected :: proc(id:i32 = 0) -> bool {
	pad := get_gamepad_state(id)
	return (pad != nil && pad.connected) || (id == 0 && mbi.touch_gamepad.is_used) // the on-screen controls are pad 0 (ui.odin)
}

/*
	Shakes pad `id` for `duration` seconds, or until the next call with a duration of 0. Android drives a pad's motors as one
	vibrator, so the stronger of `low_frequency` and `high_frequency` (each 0..1) is its strength; zero strengths stop it.
	Does nothing for a pad Android has no vibrator for, or an id with no pad
*/
set_gamepad_rumble :: proc(low_frequency, high_frequency:f32, duration:f32, id:i32 = 0) {
	pad := get_gamepad_state(id)
	if pad == nil || !pad.connected do return
	if java.push_local_frame() != nil do return
	defer java.pop_local_frame_all()
	exception := vibrate_gamepad(pad.device_id, max(low_frequency, high_frequency), duration)
	if exception != nil do log_java_exception("rumbling a pad", exception)
}

@(private = "file")
vibrate_gamepad :: proc(device_id:i32, strength:f32, duration:f32) -> (exception:^java.Throwable) {
	// The PC's "never stops" for a duration of 0. A one-shot needs a length, and an hour outlasts any rumble a game means
	FOREVER_MILLISECONDS :: 60 * 60 * 1000

	device := java.InputDevice_getDevice(device_id) or_return
	if device == nil do return // unplugged since it was last heard from
	vibrator := java.InputDevice_getVibrator(device) or_return
	has_vibrator := java.Vibrator_hasVibrator(vibrator) or_return
	if !has_vibrator do return

	strength := clamp(strength, 0, 1)
	if strength == 0 do return java.Vibrator_cancel(vibrator)
	milliseconds := i64(duration * 1000) if duration > 0 else FOREVER_MILLISECONDS
	// Android's amplitudes run 1..255; 0 would mean off, which a small but non-zero strength must not round to
	effect := java.VibrationEffect_createOneShot(max(milliseconds, 1), i32(max(strength * 255, 1))) or_return
	return java.Vibrator_vibrate_VibrationEffect(vibrator, effect)
}

/*Called by poll_events after the events: this frame's presses and releases from what the events left down*/
@(private)
update_gamepads :: proc() {
	for &pad in mbi.gamepads {
		if !pad.connected do continue
		current := pad.current + pad.hat
		if pad.left_trigger > mbi.left_trigger_as_button_value do current += {.LEFT_TRIGGER}
		if pad.right_trigger > mbi.right_trigger_as_button_value do current += {.RIGHT_TRIGGER}
		pad.pressed = current - pad.held
		pad.released = pad.held - current
		pad.held = current
	}
}

@(private)
is_gamepad_source :: proc(source:android.AInputSources) -> bool {
	return .GAMEPAD in source || .JOYSTICK in source || .DPAD in source
}

/*The pad that sent `event`, given the next free id if it is new; nil when four pads already have ids*/
@(private = "file")
get_gamepad_from_event :: proc(event:^android.AInputEvent) -> ^Gamepad_State {
	device := android.AInputEvent_getDeviceId(event)
	for &pad in mbi.gamepads do if pad.connected && pad.device_id == device do return &pad
	for &pad in mbi.gamepads {
		if pad.connected do continue
		pad = {device_id = device, connected = true}
		return &pad
	}
	return nil
}

/*A pad's button as a key event. False for a key that is not a pad button, which then goes to the keyboard's keys*/
@(private)
handle_gamepad_key :: proc(event:^android.AInputEvent) -> bool {
	button:Button
	#partial switch android.AKeyEvent_getKeyCode(event) {
	case .BUTTON_A: button = .FACE_DOWN
	case .BUTTON_B: button = .FACE_RIGHT
	case .BUTTON_X: button = .FACE_LEFT
	case .BUTTON_Y: button = .FACE_UP
	case .BUTTON_L1: button = .LEFT_SHOULDER
	case .BUTTON_R1: button = .RIGHT_SHOULDER
	case .BUTTON_THUMBL: button = .LEFT_THUMBSTICK
	case .BUTTON_THUMBR: button = .RIGHT_THUMBSTICK
	case .BUTTON_START: button = .START
	case .BUTTON_SELECT: button = .SELECT
	case .DPAD_UP: button = .DPAD_UP
	case .DPAD_DOWN: button = .DPAD_DOWN
	case .DPAD_LEFT: button = .DPAD_LEFT
	case .DPAD_RIGHT: button = .DPAD_RIGHT
	case: return false
	}
	pad := get_gamepad_from_event(event)
	if pad == nil do return true
	#partial switch android.AKeyEvent_getAction(event) {
	case .DOWN: pad.current += {button}
	case .UP: pad.current -= {button}
	}
	return true
}

/*A pad's sticks, triggers and hat. Android's y is down; Matchbox's sticks are +y up, as the PC's*/
@(private)
handle_gamepad_motion :: proc(event:^android.AInputEvent) -> i32 {
	pad := get_gamepad_from_event(event)
	if pad == nil do return 1
	axis :: proc(event:^android.AInputEvent, which:android.AMotionEventAxis) -> f32 {
		return android.AMotionEvent_getAxisValue(event, which, c.size_t(0))
	}
	pad.left_thumbstick = calculate_thumbstick_dead_zone({axis(event, .X), -axis(event, .Y)})
	pad.right_thumbstick = calculate_thumbstick_dead_zone({axis(event, .Z), -axis(event, .RZ)})
	// Pads disagree on which axes the triggers are: LTRIGGER and RTRIGGER on most, BRAKE and GAS on others
	pad.left_trigger = clamp(max(axis(event, .LTRIGGER), axis(event, .BRAKE)), 0, 1)
	pad.right_trigger = clamp(max(axis(event, .RTRIGGER), axis(event, .GAS)), 0, 1)
	hat_x, hat_y := axis(event, .HAT_X), axis(event, .HAT_Y)
	pad.hat = {}
	if hat_x < -0.5 do pad.hat += {.DPAD_LEFT}
	if hat_x > 0.5 do pad.hat += {.DPAD_RIGHT}
	if hat_y < -0.5 do pad.hat += {.DPAD_UP}
	if hat_y > 0.5 do pad.hat += {.DPAD_DOWN}
	return 1
}
