package matchbox

/*
	Save files
	==========
	A game's own files -- a profile, its settings -- kept by name in a folder of its own, on every target:

		mb.save_bytes("profile.json", data)
		data, ok := mb.load_save_bytes("profile.json")   // ok is false when there is none yet

	The folder is named after the title given to init, so it is the same game's folder from one run to the next:

		PC        <the user's data folder>/<title>/     (%APPDATA% on Windows: what os.user_data_dir gives)
		Android   the app's internal files folder        (already the app's own, so no title under it)
		3DS       sdmc:/3ds/<title>/                     (SD card files, not a save archive)
		Vita      ux0:data/<title>/

	A title is turned into a folder name by replacing what a file system refuses (`:` and the rest, see
	calculate_save_folder_name), so "Dungeon Game" stays "Dungeon Game" and a PC game's existing saves are found.

	**A save never leaves half a file.** The bytes go to `<name>.new` first, and only a whole file takes the name. On PC
	and Android the rename replaces the old file in one step. The handhelds' rename refuses to overwrite, so there the old
	file is moved to `<name>.old` first, the new one renamed in, and the old one removed; a stop between the first two
	leaves no `<name>`, and load_save_bytes then reads `<name>.old`, the save before, rather than nothing. A `.new` alone is
	never read: it may be the half a crash left.

	A name is a file name, not a path: no folders, so nothing can be written outside the game's folder. Before init (and
	under `odin test`) there is no folder, so saving answers false; a test points `mbi.save_folder` at one of its own.
*/

import "core:strings"

/*
	Writes `bytes` to the save file `name`, replacing what was there; false when it could not, with the reason logged. On
	a false the save that was there before is still there whole
*/
save_bytes :: proc(name:string, bytes:[]u8) -> bool {
	folder := get_save_folder()
	if folder == "" {
		log_message(.Warning, "save_bytes(%q): there is no save folder (before init, or the system has none)", name)
		return false
	}
	if !is_save_name_allowed(name) {
		log_message(.Warning, "save_bytes(%q): a save's name is a file name, with no folders in it", name)
		return false
	}
	if !make_save_folder(folder) {
		log_message(.Warning, "save_bytes(%q): the folder %s could not be made", name, folder)
		return false
	}

	path := strings.concatenate({folder, name}, context.temp_allocator)
	unfinished := strings.concatenate({path, ".new"}, context.temp_allocator)
	if !write_whole_file(unfinished, bytes) {
		log_message(.Warning, "save_bytes(%q): %s could not be written", name, unfinished)
		return false
	}
	if !replace_with_file(unfinished, path, strings.concatenate({path, ".old"}, context.temp_allocator)) {
		log_message(.Warning, "save_bytes(%q): %s could not take the place of %s", name, unfinished, path)
		return false
	}
	return true
}

/*
	The save file `name`, in memory the caller deletes. `ok` is false when there is none (a first run), which is not an
	error. A file a stopped save left half-swapped (see the top of save.odin) comes back as the save before it
*/
load_save_bytes :: proc(name:string, allocator := context.allocator) -> (bytes:[]u8, ok:bool) {
	folder := get_save_folder()
	if folder == "" || !is_save_name_allowed(name) do return nil, false
	path := strings.concatenate({folder, name}, context.temp_allocator)
	if bytes, ok = read_file_bytes(path, allocator); ok do return
	return read_file_bytes(strings.concatenate({path, ".old"}, context.temp_allocator), allocator)
}

/*The folder saves go in, ending in a slash; empty before init. For showing a player where their saves are*/
get_save_folder :: proc() -> string {
	return mbi.save_folder
}

/*
	A title as a folder name: what Windows, the 3DS's FAT and the Vita's exFAT refuse becomes `_`, and a trailing dot or
	space (Windows drops them, so the folder would not be found again by its name) goes. An empty result is "Matchbox Game",
	so every game has a folder. In `allocator`
*/
@(private)
calculate_save_folder_name :: proc(title:string, allocator := context.allocator) -> string {
	name := strings.trim_right(title, ". ")
	if name == "" do return strings.clone("Matchbox Game", allocator)
	builder := strings.builder_make(allocator)
	for character in name {
		refused := character < ' ' || strings.contains_rune(`<>:"/\|?*`, character)
		strings.write_rune(&builder, '_' if refused else character)
	}
	return strings.to_string(builder)
}

/*Whether `name` is a plain file name: not empty, no folder separators or drive colon, and not `.` or `..`*/
@(private)
is_save_name_allowed :: proc(name:string) -> bool {
	if name == "" || name == "." || name == ".." do return false
	return !strings.contains_any(name, `/\:`)
}
