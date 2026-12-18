package save_check

/*
	Save check
	==========
	save.odin on whatever it runs on: loads a run counter it saved last time, saves the next one with 4 KiB of known bytes
	after it, and reads it straight back. Run it twice: the second run has to say "run 2", which is the one thing a test on
	PC cannot show for the 3DS, the Vita and a phone, that the file outlives the program.

		check: save-check, run 2, failures 0

	On screen (the 3DS's bottom screen shows the same lines through print) and in the log. START or SELECT quits; A saves
	again, as many times as it is pressed, so a save over a save is checked on the handhelds' swap too.
*/

import "core:fmt"
import "core:strconv"
import "core:strings"

import mb "../../matchbox"

SAVE_NAME :: "save-check.dat"

main :: proc() {
	mb.init("Matchbox save check", 960, 544)
	defer mb.shutdown()

	window := mb.get_window_size()
	scale := f32(window[1]) / 240 // the layout is in 3DS top-screen pixels, scaled to the window's height
	mb.set_screen_height(f32(window[1]))
	font := mb.create_font(mb.DEFAULT_FONT_BYTES, 8 * scale, 1)
	defer mb.destroy(font)

	lines := make([dynamic]string)
	defer {
		for line in lines do delete(line)
		delete(lines)
	}
	failures := 0
	report :: proc(lines:^[dynamic]string, failures:^int, passed:bool, line:string) {
		text := fmt.aprintf("%s %s", "ok  " if passed else "FAIL", line)
		append(lines, text)
		mb.print("save-check:", text)
		if !passed do failures^ += 1
	}

	append(&lines, fmt.aprintf("folder: %s", mb.get_save_folder()))
	mb.print("save-check: folder", mb.get_save_folder())

	// Last run's counter: the text before the first newline. None on a first run (or after the folder was cleared)
	run := 1
	if previous, found := mb.load_save_bytes(SAVE_NAME); found {
		counter, _, _ := strings.partition(string(previous), "\n")
		last, parsed := strconv.parse_int(counter)
		report(&lines, &failures, parsed && is_payload_whole(previous, len(counter) + 1), fmt.tprintf("last run's save loaded: run %v, %v bytes", counter, len(previous)))
		if parsed do run = last + 1
		delete(previous)
	} else {
		append(&lines, strings.clone("no save from a last run: this is run 1"))
	}

	saves := 0
	save_and_read_back :: proc(lines:^[dynamic]string, failures:^int, run:int) {
		bytes := make_save(run)
		defer delete(bytes)
		report(lines, failures, mb.save_bytes(SAVE_NAME, bytes), fmt.tprintf("saved run %v, %v bytes", run, len(bytes)))
		back, found := mb.load_save_bytes(SAVE_NAME)
		defer delete(back)
		report(lines, failures, found && string(back) == string(bytes), "read straight back, byte for byte")
	}
	save_and_read_back(&lines, &failures, run)
	_, missing := mb.load_save_bytes("never-saved.dat")
	report(&lines, &failures, !missing, "a file never saved is not found")

	for mb.is_running() {
		mb.poll_events()
		if mb.is_gamepad_pressed(.FACE_DOWN) || mb.is_key_pressed(.A) {
			saves += 1
			save_and_read_back(&lines, &failures, run) // the same run again: a save over a save
		}
		if mb.is_gamepad_pressed(.START) || mb.is_gamepad_pressed(.SELECT) do mb.stop_running()

		mb.render_start()
		mb.clear_background({0, 0, 0, 1})
		mb.screen_start()
		low, high := mb.calculate_visible_rectangle()
		line_height := mb.calculate_line_height(font)
		summary := fmt.tprintf("check: save-check, run %v, failures %v", run, failures)
		mb.render_text(font, summary, {low.x + 4 * scale, high.y - line_height, 0}, {0.6, 1, 0.6, 1} if failures == 0 else {1, 0.4, 0.4, 1})
		// The newest lines, as many as fit under the summary
		fit := max(int((high.y - low.y) / line_height) - 2, 1)
		first := max(len(lines) - fit, 0)
		for line, index in lines[first:] {
			mb.render_text(font, line, {low.x + 4 * scale, high.y - line_height * f32(index + 2), 0})
		}
		mb.screen_end()
		mb.render_end()
	}
	mb.print(fmt.tprintf("check: save-check, run %v, saves %v, failures %v", run, saves + 1, failures))
}

// The counter on its own line, then 4 KiB where byte i is i % 251: a prime, so a shifted or truncated copy does not match
make_save :: proc(run:int) -> []u8 {
	header := fmt.tprintf("%v\n", run)
	bytes := make([]u8, len(header) + 4096)
	copy(bytes, header)
	for index in 0..<4096 do bytes[len(header) + index] = u8(index % 251)
	return bytes
}

is_payload_whole :: proc(bytes:[]u8, start:int) -> bool {
	if len(bytes) - start != 4096 do return false
	for index in 0..<4096 do if bytes[start + index] != u8(index % 251) do return false
	return true
}
