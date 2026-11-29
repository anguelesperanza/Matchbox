#+build windows
package level

/*
	Saving, on PC only
	------------------
	Stargate writes levels and the games on every target only read them (parity_plan.md P-D6), so `core:os` is imported
	here and nowhere the handheld build reaches.
*/

import "core:log"
import "core:os"
import "core:strings"

/*
	Writes the level to `path`, by writing a temporary file beside it and
	renaming that over the old one, so a crash or a full disk halfway through
	leaves the previous file whole rather than half a level. The rename
	replaces an existing file on Windows as well as elsewhere.

	Through `core:os` rather than Matchbox, which reads files but has no reason
	to write into a game's own folder: saving a level is for the editor, on a
	desktop. Matchbox has no per-user save folder yet, so a game saving its players' progress picks its own.
*/
save_level :: proc(level: Level, path: string, instancing := true, allocator := context.allocator) -> Level_Error {
	data := marshal_level(level, instancing, allocator) or_return
	defer delete(data, allocator)

	temporary := strings.concatenate({path, ".tmp"}, allocator)
	defer delete(temporary, allocator)

	// The os error is logged rather than returned: Level_Error is the same on every target, and the handhelds have no core:os
	if err := os.write_entire_file(temporary, data); err != nil {
		log.errorf("could not write %q: %v", temporary, err)
		return .NOT_WRITTEN
	}
	if err := os.rename(temporary, path); err != nil {
		log.errorf("could not rename %q to %q: %v", temporary, path, err)
		return .NOT_WRITTEN
	}
	return nil
}
