#+build windows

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
	On windows, called fmt.println()
*/
print :: proc(args: ..any) {
	fmt.println(..args)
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

// The folder under assets/ that holds a kind of asset, with its trailing slash
@(private)
get_asset_folder_name :: proc(asset_type:Asset_Type) -> string {
	switch asset_type {
	case .AUDIO: return "audio/"
	case .MODEL: return "models/"
	case .SHADER: return "shaders/"
	case .DATA: return "data/"
	case .IMAGE: return "images/"
	}
	return "images/"
}

/*Reads the whole file at `path` as given, not looked up in the asset folders, into memory the caller deletes; the same name and shape on every target, so `level` needs no core:os*/
read_file_bytes :: proc(path:string, allocator := context.allocator) -> (bytes:[]u8, ok:bool) {
	data, err := os.read_entire_file(path, allocator)
	return data, err == nil
}

/*The same lookup as get_asset, but a file that is not there is `found` = false and not a stop*/
find_asset :: proc(filename:string, asset_type:Asset_Type) -> (path:string, found:bool) {

	folder := get_asset_folder_name(asset_type)

	// Target-specific first
	dir := strings.concatenate({mbi.target_asset_path, folder})
	file := strings.concatenate({dir, filename})
	delete(dir)
	if os.is_file(file) do return file, true
	delete(file)

	// Then shared
	dir = strings.concatenate({mbi.asset_path, folder})
	file = strings.concatenate({dir, filename})
	delete(dir)
	if os.is_file(file) do return file, true
	delete(file)
	return "", false
}
