package data_check

/*
	The check for data files (matchbox/data.odin) on every target: a text file one folder down with a
	byte-order mark and CRLF line endings, a JSON file unmarshalled by the game, a file whose copy in
	assets/<target>/data must win over the shared one, and a missing file that _checked must say no to.

	Bare names find files in subfolders (Intro.txt, dup.txt, the image dot.png), the shorter path winning a tie.

	The file is `dialogue/Intro.txt`, with a capital I. Asking for `dialogue/intro.txt` is reported,
	not failed: PC finds it whatever the case, and this is where a console's answer is found out.

	Results are drawn on the top screen, with a last line of "failures 0", and printed (the 3DS's
	bottom screen, the Vita's log). PC: run from this folder, so assets/ is its own:
	`odin build . -out:../../build/data_check.exe`. 3DS and Vita: the build scripts with
	examples\data-check
*/

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import mb "../../matchbox"

Item :: struct {
	name:string,
	cost:int,
	weight:f32,
	tags:[]string,
}

Result :: struct {
	line:string,
	passed:bool,
}

main :: proc() {
	mb.init("data-check", 960, 544)
	defer mb.shutdown()

	window := mb.get_window_size()
	scale := f32(window[1]) / 240 // the layout is in 3DS top-screen pixels, scaled to the window's height
	mb.set_screen_height(f32(window[1]))
	font := mb.create_font(mb.DEFAULT_FONT_BYTES, 8 * scale, 1)
	defer mb.destroy(font)

	expected_target := "pc"
	when ODIN_OS != .Windows do expected_target = "vita" when mb.VITA else "3ds"

	// The lines are drawn every frame, so each is a copy the check owns: a tprintf'd one is gone after the first frame's free_all
	results := make([dynamic]Result)
	defer {
		for result in results do delete(result.line)
		delete(results)
	}
	check :: proc(results:^[dynamic]Result, passed:bool, line:string) {
		append(results, Result{line = strings.clone(line), passed = passed})
		mb.print("data-check:", "ok  " if passed else "FAIL", line)
	}

	// Text: one folder down, the mark dropped, the line endings kept
	intro := mb.load_data_text("dialogue/Intro.txt")
	defer mb.destroy(intro)
	lines := strings.split_lines(intro, context.temp_allocator)
	check(&results, len(lines) >= 2 && lines[0] == "Wake up, traveller.", fmt.tprintf("text first line %q", lines[0] if len(lines) > 0 else ""))
	check(&results, intro[0] == 'W', "text has no byte-order mark")
	check(&results, strings.contains(intro, "\r\n"), "text keeps its CRLF")

	// Bytes are the file as it is: the mark is still there
	intro_bytes := mb.load_data_bytes("dialogue/Intro.txt")
	defer mb.destroy(intro_bytes)
	check(&results, len(intro_bytes) == len(intro) + 3, fmt.tprintf("bytes %d = text %d + 3", len(intro_bytes), len(intro)))

	// JSON, unmarshalled by the game
	item: Item
	item_bytes := mb.load_data_bytes("items.json")
	defer mb.destroy(item_bytes)
	json_error := json.unmarshal(item_bytes, &item)
	defer {
		delete(item.name)
		for tag in item.tags do delete(tag)
		delete(item.tags)
	}
	check(&results, json_error == nil && item.name == "Lantern" && item.cost == 12 && item.weight == 1.5 && len(item.tags) == 2,
		fmt.tprintf("json %s cost %d weight %.1f tags %d", item.name, item.cost, item.weight, len(item.tags)))

	// The target's own copy wins
	override := mb.load_data_text("override.txt")
	defer mb.destroy(override)
	check(&results, override == expected_target, fmt.tprintf("override %q, want %q", override, expected_target))

	// A bare name finds the file in a subfolder; of two with one name, the shorter path, with a warning
	nested := mb.load_data_text("Intro.txt")
	defer mb.destroy(nested)
	check(&results, nested == intro, "bare name finds dialogue/Intro.txt")
	duplicate := mb.load_data_text("dup.txt")
	defer mb.destroy(duplicate)
	check(&results, duplicate == "short", fmt.tprintf("dup.txt %q, want the shorter path's %q", duplicate, "short"))
	// A shorter shared path loses to the target's own copy further down (#47)
	target_copy := mb.load_data_text("dup2.txt")
	defer mb.destroy(target_copy)
	check(&results, target_copy == "target", fmt.tprintf("dup2.txt %q, want the target folder's %q", target_copy, "target"))
	// An image too: on the 3DS the name searched for is the build's .t3x
	dot, dot_ok := mb.load_texture_checked("dot.png")
	defer if dot_ok do mb.destroy(dot)
	check(&results, dot_ok && dot.width == 8, fmt.tprintf("bare name finds images/sprites/dot.png, %d wide", dot.width))

	// A missing file is a no, not a stop
	_, missing_ok := mb.load_data_bytes_checked("missing.txt")
	check(&results, !missing_ok, "missing file is ok = false")

	failures := 0
	for result in results do if !result.passed do failures += 1

	// Reported, not counted: whether this target finds a name spelled in another case
	_, case_ok := mb.load_data_bytes_checked("dialogue/intro.txt")
	case_line := fmt.aprintf("fact: wrong case %s", "found" if case_ok else "not found")
	defer delete(case_line)
	mb.print("data-check:", case_line)

	summary := fmt.aprintf("data-check: %d checks, failures %d", len(results), failures)
	defer delete(summary)
	mb.print(summary)

	for mb.is_running() {
		mb.poll_events()
		mb.render_start()
		mb.clear_background({0, 0, 0, 1})

		mb.screen_start()
		low, high := mb.calculate_visible_rectangle()
		line_height := mb.calculate_line_height(font)
		row := 0
		for result in results {
			row += 1
			color := [4]f32{0.6, 1, 0.6, 1} if result.passed else {1, 0.4, 0.4, 1}
			mb.render_text(font, result.line, {low.x + 4 * scale, high.y - line_height * f32(row), 0}, color)
		}
		row += 1
		mb.render_text(font, case_line, {low.x + 4 * scale, high.y - line_height * f32(row), 0}, {0.8, 0.8, 1, 1})
		row += 1
		mb.render_text(font, summary, {low.x + 4 * scale, high.y - line_height * f32(row), 0})
		mb.screen_end()

		mb.render_end()
		if mb.is_gamepad_pressed(.START) || mb.is_gamepad_pressed(.SELECT) do mb.stop_running()
	}
}
