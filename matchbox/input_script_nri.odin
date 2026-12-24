#+build windows, linux:android

package matchbox

/*
	Input scripts: keys and mouse buttons played from a text file, a step on a numbered frame, so a build can be driven
	without a person at it. For automated checks of a game: walk a character, open a door, quit, then read the log or a
	capture. PC only.

	Why not send real key presses: Windows' SendKeys (development/capture_window.ps1 -keys) puts a key's down and up in the same
	message queue at once, so poll_events sees both in one frame and a key is never held, which a walk needs. A script sets
	the same state poll_events does, on frames it chooses, and keeps a held key held until it lets go.

	The file, one step a line, `#` to the end of a line is a comment:

		# frame  action   name
		30       hold     W           # down on frame 30, held until released
		90       release  W
		100      press    SPACE       # down on frame 100, up on 101: one is_key_pressed
		120      hold     MOUSE_LEFT  # a Mouse button: its name after MOUSE_
		200      quit                 # stop_running, as a game's own quit would

	Frames count the poll_events calls since the script started, from 0. Names are Key's and Mouse's own (W, SPACE,
	LEFT_SHIFT, MOUSE_RIGHT). Steps must be in frame order; a malformed line refuses the whole file, since a check that ran
	half a script would pass or fail for the wrong reason.

	A real key or button still works while a script runs, and a script's hold is not let go by the real one's release:
	the script's hold is set again every frame, after the window's messages.
*/

import "base:runtime"
import "core:os"
import "core:reflect"
import "core:strconv"
import "core:strings"

@(private)
Input_Script_Action :: enum {
	HOLD,
	RELEASE,
	PRESS,
	QUIT,
}

@(private)
Input_Script_Step :: struct {
	frame:int,
	action:Input_Script_Action,
	key:Maybe(Key), // one of key and mouse for every action but QUIT
	mouse:Maybe(Mouse),
}

/*What a playing script keeps, in mbi.input_script*/
@(private)
Input_Script :: struct {
	steps:[dynamic]Input_Script_Step, // on the heap allocator, not the game's: poll_events frees context.allocator every frame
	next:int, // the first step not yet played
	frame:int, // poll_events calls since the script started
	held_keys:#sparse [Key]bool, // held by the script, set again every frame
	held_mouse:[Mouse]bool,
	tapped_keys:#sparse [Key]bool, // PRESSed last frame, let go this one
	tapped_mouse:[Mouse]bool,
	active:bool,
}

/*
	play_input_script loads the script at `path` and plays it from the next poll_events. Answers false, and logs the line,
	when the file can't be read or a line is malformed; nothing is played then. A script already playing is replaced.
	init plays the file named by a `-input-script:<path>` argument, so the game's own build can be driven unchanged
*/
play_input_script :: proc(path:string) -> bool {
	data, error := os.read_entire_file(path, context.temp_allocator)
	if error != nil {
		log_message(.Warning, "Input script %v could not be read: %v", path, error)
		return false
	}
	return play_input_script_text(string(data), path)
}

/*play_input_script's work on the text itself, for tests*/
@(private)
play_input_script_text :: proc(text:string, name:string) -> bool {
	steps := make([dynamic]Input_Script_Step, runtime.heap_allocator())
	text := text
	line_number := 0
	last_frame := 0
	for line in strings.split_lines_iterator(&text) {
		line_number += 1
		content := line
		if comment := strings.index_byte(content, '#'); comment >= 0 do content = content[:comment]
		fields := strings.fields(content, context.temp_allocator)
		if len(fields) == 0 do continue

		step, ok := parse_input_script_step(fields)
		if ok && step.frame < last_frame {
			log_message(.Warning, "Input script %v, line %d: frame %d comes before the line above's %d", name, line_number, step.frame, last_frame)
			ok = false
		} else if !ok {
			log_message(.Warning, "Input script %v, line %d: %q is not `<frame> hold|release|press <Key or MOUSE_ name>` or `<frame> quit`", name, line_number, line)
		}
		if !ok {
			delete(steps)
			return false
		}
		last_frame = step.frame
		append(&steps, step)
	}
	stop_input_script()
	mbi.input_script = {steps = steps, active = true}
	return true
}

@(private = "file")
parse_input_script_step :: proc(fields:[]string) -> (step:Input_Script_Step, ok:bool) {
	if len(fields) < 2 do return
	frame, frame_ok := strconv.parse_int(fields[0], 10)
	if !frame_ok || frame < 0 do return
	step.frame = frame
	action, action_ok := reflect.enum_from_name(Input_Script_Action, strings.to_upper(fields[1], context.temp_allocator))
	if !action_ok do return
	step.action = action
	if action == .QUIT do return step, len(fields) == 2
	if len(fields) != 3 do return
	name := fields[2]
	if strings.has_prefix(name, "MOUSE_") {
		mouse, mouse_ok := reflect.enum_from_name(Mouse, name[len("MOUSE_"):])
		if !mouse_ok do return
		step.mouse = mouse
	} else {
		key, key_ok := reflect.enum_from_name(Key, name)
		if !key_ok do return
		step.key = key
	}
	return step, true
}

/*stop_input_script lets go of everything a script holds and stops it; the real keyboard and mouse are left as they are*/
stop_input_script :: proc() {
	script := &mbi.input_script
	for held, key in script.held_keys do if held do release_key(key)
	for held, mouse in script.held_mouse do if held do release_mouse_button(mouse)
	delete(script.steps)
	script^ = {}
}

/*is_input_script_playing answers whether a script still has steps to play or keys it holds*/
is_input_script_playing :: proc() -> bool {
	return mbi.input_script.active
}

/*Plays this frame's steps. poll_events calls it after the window's messages, so its holds outlast a real key's release*/
@(private)
update_input_script :: proc() {
	script := &mbi.input_script
	if !script.active do return

	for tapped, key in script.tapped_keys do if tapped do release_key(key)
	for tapped, mouse in script.tapped_mouse do if tapped do release_mouse_button(mouse)
	script.tapped_keys = {}
	script.tapped_mouse = {}

	for script.next < len(script.steps) && script.steps[script.next].frame <= script.frame {
		step := script.steps[script.next]
		script.next += 1
		switch step.action {
		case .QUIT:
			stop_running()
		case .HOLD, .PRESS:
			if key, is_key := step.key.?; is_key {
				if !mbi.keys_held[key] do press_key(key, false)
				if step.action == .HOLD do script.held_keys[key] = true
				else do script.tapped_keys[key] = true
			} else if mouse, is_mouse := step.mouse.?; is_mouse {
				if !mbi.mouse_held[mouse] do mbi.mouse_pressed[mouse] = true
				mbi.mouse_held[mouse] = true
				if step.action == .HOLD do script.held_mouse[mouse] = true
				else do script.tapped_mouse[mouse] = true
			}
		case .RELEASE:
			if key, is_key := step.key.?; is_key {
				script.held_keys[key] = false
				release_key(key)
			} else if mouse, is_mouse := step.mouse.?; is_mouse {
				script.held_mouse[mouse] = false
				release_mouse_button(mouse)
			}
		}
	}

	// Set again every frame: release_stuck_side_keys lets go of a Shift Windows says is up, which a script's always is
	for held, key in script.held_keys do if held do mbi.keys_held[key] = true
	for held, mouse in script.held_mouse do if held do mbi.mouse_held[mouse] = true
	script.frame += 1

	holding := false
	for held in script.held_keys do holding ||= held
	for held in script.held_mouse do holding ||= held
	for tapped in script.tapped_keys do holding ||= tapped
	for tapped in script.tapped_mouse do holding ||= tapped
	if script.next >= len(script.steps) && !holding {
		delete(script.steps)
		script^ = {}
	}
}

@(private = "file")
release_mouse_button :: proc(mouse:Mouse) {
	if !mbi.mouse_held[mouse] do return
	mbi.mouse_held[mouse] = false
	mbi.mouse_released[mouse] = true
}

/*The `-input-script:<path>` argument, which init passes to play_input_script*/
@(private)
play_input_script_from_arguments :: proc() {
	for argument in os.args[1:] {
		if strings.has_prefix(argument, "-input-script:") do play_input_script(argument[len("-input-script:"):])
	}
}
