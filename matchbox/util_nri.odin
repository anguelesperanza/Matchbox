#+build windows, linux:android

package matchbox

/*
	Util
	====
	This file contains utility procedures +
	procedures I couldn't thematically find a spot for
*/

import "core:fmt"
import "core:strings"
import "core:os"

Asset_Type :: enum {
	IMAGE,
	AUDIO,
	MODEL,
	SHADER,
	DATA, // the game's own files: text, JSON, anything (load_data_bytes)
}


/*
	prints a line to the console
		- Needed as fmt does not work on freestanding
	On PC, fmt.println. On Android the line also goes to the log file (window_android.odin), as stdout there is logcat,
	which some phones will not let adb read
*/
print :: proc(args: ..any) {
	fmt.println(..args)
	when ODIN_PLATFORM_SUBTARGET == .Android do write_log_file_line(..args)
}

/*
	The window's drawing area, width and height in pixels (the title bar and borders are not in it). The same shape on
	every target: the Vita's screen, the 3DS's top screen. The 3DS's bottom screen is get_bottom_screen_size
*/
get_window_size :: proc() -> [2]i32 {
	return mbi.window_size
}


/*
	Find the correct asset path and returns it
	Checks target specific assets first, then shared assets

	The caller owns the returned string and should delete it
*/
get_asset :: proc(filename:string, asset_type:Asset_Type) -> string {
	path, found := find_asset(filename, asset_type)
	if found == false {
		print("Asset not found")
		panic("Asset not found")
	}
	return path
}

/*Reads the whole file at `path` as given, not looked up in the asset folders, into memory the caller deletes; the same name and shape on every target, so `level` needs no core:os*/
read_file_bytes :: proc(path:string, allocator := context.allocator) -> (bytes:[]u8, ok:bool) {
	data, err := os.read_entire_file(path, allocator)
	return data, err == nil
}

/*
	The same lookup as get_asset, but a file that is not there is `found` = false and not a stop. `filename` is a path under
	the kind's folder; a bare name, or the end of a path, also finds a file in a subfolder (asset_search.odin)
*/
find_asset :: proc(filename:string, asset_type:Asset_Type) -> (path:string, found:bool) {
	folder := get_asset_folder_name(asset_type)
	// The PC's folder before the shared one, a subfolder's file included: the user's rule is that the target's copy wins
	for root in ([2]string{mbi.target_asset_path, mbi.asset_path}) {
		directory := strings.concatenate({root, folder}, context.temp_allocator)
		file := strings.concatenate({directory, filename})
		if os.is_file(file) do return file, true // the name as a path: one check, and never ambiguous
		delete(file)
		matches := make([dynamic]string, context.temp_allocator)
		collect_asset_matches(directory, "", filename, &matches)
		if relative, ok := choose_asset_match(matches[:], filename); ok do return strings.concatenate({directory, relative}), true
	}
	return "", false
}

/*save_bytes' folder, made with any folders above it that are missing; true when it is there afterwards*/
@(private)
make_save_folder :: proc(folder:string) -> bool {
	os.make_directory_all(folder) // .Exist when it was there already, which is what is wanted
	return os.is_dir(folder)
}

@(private)
write_whole_file :: proc(path:string, bytes:[]u8) -> bool {
	return os.write_entire_file(path, bytes) == nil
}

/*
	Puts `unfinished` where `path` is in one step: a POSIX rename replaces the target, and Odin's Windows rename is
	MoveFileExW with MOVEFILE_REPLACE_EXISTING, so there is no moment without a file at `path` and `old` is not needed
*/
@(private)
replace_with_file :: proc(unfinished, path, old:string) -> bool {
	return os.rename(unfinished, path) == nil
}

