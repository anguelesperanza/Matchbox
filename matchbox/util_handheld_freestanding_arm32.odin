#+build freestanding arm32

package matchbox

import "core:strings"

/*
	Util -- both handhelds
	======================
	Path helpers the 3DS and the Vita share. Outside `when`, unlike the rest of the handheld
	files: they touch nothing of either console, so one copy serves both.
	build_path does not use core:strings because a path is wanted as a cstring in a buffer the
	caller already has, with no allocation for something used once and dropped. get_asset's
	search does, in the temp allocator: it runs only when a name misses, at load time
*/

/*Joins the parts into buffer and returns a null-terminated path. The caller owns buffer, so it must outlive the returned cstring*/
build_path :: proc(buffer: []u8, parts: ..string) -> (path: cstring, ok: bool) {
	n := 0
	for part in parts {
		if n + len(part) >= len(buffer) do return nil, false // leave room for the terminator
		for i in 0..<len(part) do buffer[n + i] = part[i]
		n += len(part)
	}
	buffer[n] = 0
	return cstring(raw_data(buffer)), true
}

/* "toyota.png" -> "toyota". Cuts at the LAST '.', and a name without a dot is returned unchanged */
strip_extension :: proc(name: string) -> string {
	for i := len(name) - 1; i >= 0; i -= 1 {
		if name[i] == '.' do return name[:i]
	}
	return name
}

/*Reads the whole file at `path` as given (romfs:/..., app0:/...) into memory the caller deletes; a string rather than a cstring so the signature is PC's*/
read_file_bytes :: proc(path:string, allocator := context.allocator) -> (bytes:[]u8, ok:bool) {
	buffer:[512]u8
	terminated, fits := build_path(buffer[:], path)
	if fits == false do return nil, false
	return read_terminated_file(terminated, allocator)
}

/*
	The path of an asset as the build packed it, in `buffer`. When nothing is at the name as a path, a file in a subfolder
	whose path ends in it, as find_asset on PC (asset_search.odin); when there is none either, the name as a path, so the
	caller's "no such file" names it. `ok` is false only when the path does not fit `buffer`. The build has already put the
	target's own copy in place of the shared one at the same path, so there is one folder to search, not PC's two; a tie
	between paths that differ goes to the target's copy by the build's list
*/
get_asset :: proc(buffer: []u8, filename: string, asset_type: Asset_Type) -> (path: cstring, ok: bool) {
	path, ok = get_packed_asset_path(buffer, filename, asset_type)
	if ok == false || file_exists(path) do return
	// Search for the packed name (the 3DS's .t3x, a model's .mbm) under its folder
	directory := strings.concatenate({mbi.asset_path, get_packed_asset_folder(asset_type)}, context.temp_allocator)
	wanted := strings.clone(string(path)[len(directory):], context.temp_allocator)
	matches := make([dynamic]string, context.temp_allocator)
	collect_asset_matches(strings.trim_right(directory, "/"), "", wanted, &matches)
	chosen := matches[:]
	if len(chosen) > 1 {
		// A tie: the target's own file wins, as on PC, if the build's list says one of them is (keep_target_asset_matches)
		list_buffer:[256]u8
		list_path, list_fits := build_path(list_buffer[:], mbi.asset_path, "target_assets.txt")
		if list_fits {
			if list, read := read_terminated_file(list_path, context.temp_allocator); read {
				if kept := keep_target_asset_matches(chosen, asset_type, string(list)); len(kept) > 0 do chosen = kept
			}
		}
	}
	if relative, found := choose_asset_match(chosen, wanted); found do return build_path(buffer, directory, relative)
	return
}
