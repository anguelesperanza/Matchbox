package matchbox

import "base:runtime"
import "core:log"

/*
	Logging
	=======
	`log.info`, `log.errorf` and the rest of core:log write to `context.logger`, and Matchbox's own code uses them (a
	full animation queue, a missing animation name, a font that does not fit its atlas). On PC, init uses the game's
	logger if its context has one and otherwise makes core:log's console logger; either way it is mbi.logger, and Matchbox's
	messages reach it with no line in the game (log_message below). A game's own `log` calls go to its own context, so to
	send them there too it writes `context.logger = mb.mbi.logger` after init: the same line on every target. On the 3DS and Vita there is none to install (`create_console_logger` is not in core:log
	for the handhelds: it needs an operating system's standard output), so without one every message is dropped. The
	handhelds therefore give the game a logger already installed on its `context` (start_runtime in each backend,
	logger_handheld_freestanding_arm32.odin) that sends each message to `print`, which is where those targets show
	text: the 3DS's bottom screen and the emulator's log, the Vita's log window and its log file.
*/

/*The word a line is tagged with: "[ERROR] text". Shared so the format is tested on PC, though only the handhelds log this way*/
get_log_level_tag :: proc(level: runtime.Logger_Level) -> string {
	switch {
	case level >= .Fatal: return "[FATAL]"
	case level >= .Error: return "[ERROR]"
	case level >= .Warning: return "[WARN]"
	case level >= .Info: return "[INFO]"
	}
	return "[DEBUG]"
}

/*
	Every message Matchbox logs goes through here, to the caller's logger when it has one and to mbi.logger when it has
	none. A PC game's `main` runs on Odin's default context, whose logger drops everything, and init cannot change its
	caller's context: without this, Matchbox's messages on PC reached a game only after `context.logger = mb.mbi.logger`,
	a line the handhelds never need. A game that sets its own logger, and the test runner's, still gets them
*/
@(private)
log_message :: proc(level:runtime.Logger_Level, format:string, args:..any, location := #caller_location) {
	context.logger = get_engine_logger()
	log.logf(level, format, ..args, location = location)
}

/*The caller's logger, or mbi.logger when the caller's drops everything (Odin's default) and init has made one*/
@(private)
get_engine_logger :: proc() -> runtime.Logger {
	dropping := context.logger.procedure == nil || context.logger.procedure == runtime.default_logger_proc || context.logger.procedure == log.nil_logger_proc
	return mbi.logger if dropping && mbi.logger.procedure != nil else context.logger
}
