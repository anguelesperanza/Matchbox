package level

import "base:runtime"
import "core:log"

import mb ".."

/*
	The level's messages go to the caller's logger, or to Matchbox's (mb.mbi.logger) when the caller's drops everything:
	the same rule as Matchbox's own log_message, which is private to its package, so a PC game sees them without setting one
*/
@(private)
log_message :: proc(level:runtime.Logger_Level, format:string, args:..any, location := #caller_location) {
	dropping := context.logger.procedure == nil || context.logger.procedure == runtime.default_logger_proc || context.logger.procedure == log.nil_logger_proc
	if dropping && mb.mbi.logger.procedure != nil do context.logger = mb.mbi.logger
	log.logf(level, format, ..args, location = location)
}
