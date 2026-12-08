#+build windows

package matchbox

import "base:runtime"
import "core:log"
import "core:sync"
import "core:testing"

/*
	mbi.logger, the folder and link openers, and loading a model from a path. The openers are only tested where they
	refuse: one that succeeded would open Explorer or a browser on the desktop of whoever runs the tests
*/

@(private = "file")
Captured_Log :: struct {
	lines: int,
}

@(private = "file")
count_lines :: proc(data: rawptr, level: runtime.Logger_Level, text: string, options: runtime.Logger_Options, location := #caller_location) {
	(^Captured_Log)(data).lines += 1
}

@(test)
init_takes_the_games_logger_or_makes_one :: proc(t: ^testing.T) {
	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved_logger, saved_made := mbi.logger, mbi.logger_made
	defer mbi.logger, mbi.logger_made = saved_logger, saved_made

	// A game with a logger of its own: Matchbox's messages go there
	captured: Captured_Log
	context.logger = {procedure = count_lines, data = &captured, lowest_level = .Debug}
	mbi.logger, mbi.logger_made = {}, false
	use_or_create_logger()
	testing.expect(t, mbi.logger.procedure == count_lines)
	testing.expect(t, mbi.logger_made == false, "the game's logger is the game's to destroy")
	context.logger = mbi.logger
	log.info("seen")
	testing.expect_value(t, captured.lines, 1)

	// Odin's default writes nothing, so it counts as none and a console logger is made
	context.logger = runtime.default_logger()
	mbi.logger, mbi.logger_made = {}, false
	use_or_create_logger()
	testing.expect(t, mbi.logger_made)
	testing.expect(t, mbi.logger.procedure != nil && mbi.logger.procedure != runtime.default_logger_proc)
	testing.expect_value(t, mbi.logger.lowest_level, runtime.Logger_Level.Debug when ODIN_DEBUG else runtime.Logger_Level.Info)
	log.destroy_console_logger(mbi.logger, runtime.heap_allocator())
}

@(test)
only_folders_and_web_links_are_opened :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	testing.expect(t, open_folder("matchbox/no_such_folder") == false)
	testing.expect(t, open_folder("matchbox/logger.odin") == false, "a file is not a folder, and could be a program")
	testing.expect(t, open_url("C:/Windows/System32/calc.exe") == false)
	testing.expect(t, open_url("file:///C:/Windows") == false)
	testing.expect(t, open_url("javascript:alert(1)") == false)
	testing.expect(t, open_url("") == false)
}

@(test)
a_model_loads_from_a_path_outside_the_assets :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved_backend, saved_opaque, saved_transparent := mbi.backend, mbi.opaque_items, mbi.transparent_items
	defer mbi.backend, mbi.opaque_items, mbi.transparent_items = saved_backend, saved_opaque, saved_transparent
	mbi.opaque_items, mbi.transparent_items = {}, {}

	if !start_test_gpu({8, 8}) {
		log.info("D3D12 on WARP did not start, skipped")
		return
	}
	defer stop_test_gpu()

	// tools/testdata is not an asset folder: load_model would not find it there
	model, ok := load_model_from_path_checked("tools/testdata/models/test_crate.glb")
	testing.expect(t, ok)
	testing.expect(t, len(model.parts) > 0)
	if ok do destroy_model(model)

	_, ok = load_model_from_path_checked("tools/testdata/models/no_such_model.glb")
	testing.expect(t, ok == false)
}
