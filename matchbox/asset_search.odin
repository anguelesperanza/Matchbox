package matchbox

/*
	Finding an asset in a subfolder
	===============================
	find_asset tries the name as a path first, `<kind>/<filename>`, which costs one file check. Only when that misses does it
	walk the kind's folder for a file whose path ends in the name, so `load_texture("meme.png")` finds
	assets/images/sprites/meme.png. On PC the target's folder is tried both ways before the shared one, so the target's
	copy wins even from further down; the handhelds' builds have already merged the two. The rules are here, shared, so the three targets choose the same file; each target walks
	its own file system (assets_windows.odin, util_3ds and util_vita).

	The walk happens at each load that misses, not from an index made at init. An index goes stale when a game writes an
	asset at run time (write_image_png, a saved level) and when the asset folders change, as the tests change them;
	loading happens between frames, and a walk of one kind's folder is cheap there
*/

import "core:slice"
import "core:strings"

/*Whether `relative`, a file's path under a kind's folder with forward slashes ("sprites/meme.png"), is the file `wanted` names: the whole path, or its end from a slash on. Letters are compared exactly, as the handhelds' file systems do*/
@(private)
is_asset_path_match :: proc(relative, wanted:string) -> bool {
	if relative == wanted do return true
	start := len(relative) - len(wanted)
	return start > 0 && relative[start - 1] == '/' && relative[start:] == wanted
}

/*
	Which of `matches`, paths found under one folder, find_asset uses: the shortest, then the first alphabetically, so the
	choice never depends on the order a file system lists them in. More than one is a warning naming two, since the game
	almost certainly meant one of them and may be getting the other
*/
@(private)
choose_asset_match :: proc(matches:[]string, wanted:string) -> (chosen:string, found:bool) {
	if len(matches) == 0 do return "", false
	slice.sort_by(matches, proc(a, b:string) -> bool {
		return len(a) < len(b) || (len(a) == len(b) && a < b)
	})
	if len(matches) > 1 {
		log_message(.Warning, "%v assets match %v, among them %v and %v: using %v. Give more of the path to choose", len(matches), wanted, matches[0], matches[1], matches[0])
	}
	return matches[0], true
}

/*The path of a file under `prefix`, the folder found so far, in the temp allocator*/
@(private)
join_asset_path :: proc(prefix, name:string) -> string {
	if prefix == "" do return strings.clone(name, context.temp_allocator)
	return strings.concatenate({prefix, "/", name}, context.temp_allocator)
}

// The folder under assets/ that holds a kind of asset, with its trailing slash: where PC reads it, and where the handhelds' builds take it from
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

/*
	Of `matches`, paths under a kind's packed folder, the ones the build listed as the target's own in `list`, the text of
	target_assets.txt: one source path a line under assets/<target>/ (images\x\meme.png, Windows' slashes). The handhelds' builds merge
	the target's folder into the shared one, so this list is the only record of which file came from where, and the user's
	rule is that the target's copy wins (#47). Paths are compared without their extension, because the build changes some:
	.png to the 3DS's .t3x, .glb to .mbm, .mp3 to .wav
*/
@(private)
keep_target_asset_matches :: proc(matches:[]string, asset_type:Asset_Type, list:string) -> []string {
	kept := make([dynamic]string, context.temp_allocator)
	folder := get_asset_folder_name(asset_type)
	text := list
	for line in strings.split_lines_iterator(&text) {
		entry, _ := strings.replace_all(strings.trim_space(line), "\\", "/", context.temp_allocator)
		if !strings.has_prefix(entry, folder) do continue
		stem := remove_asset_extension(entry[len(folder):])
		for match in matches {
			if remove_asset_extension(match) == stem && !slice.contains(kept[:], match) do append(&kept, match)
		}
	}
	return kept[:]
}

/*`path` without the extension of its last part: "x.y/meme.png" is "x.y/meme"*/
@(private)
remove_asset_extension :: proc(path:string) -> string {
	dot := strings.last_index_byte(path, '.')
	if dot <= strings.last_index_byte(path, '/') do return path
	return path[:dot]
}
