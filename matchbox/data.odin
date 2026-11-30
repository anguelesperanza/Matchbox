package matchbox

/*
	Data
	====
	The game's own files -- dialogue, item tables, config, maps -- read whole by name from
	assets/data, with assets/<target>/data winning, the way images and models are found.
	PC reads them in place; 3ds_build.bat and vita_build.bat copy them as they are into
	romfs:/data/ and app0:/assets/data/, subfolders kept, so one name works on every target.

	Bytes and text only. A game that wants JSON calls json.unmarshal on load_data_bytes, as
	`level` does: wrapping core:encoding/json here would pull it into every build for a
	one-line saving.

	Match the file's own spelling: romfs is case sensitive, so `intro.txt` for `Intro.txt` loads on
	PC and is missing on the 3DS (examples/data-check, in Azahar). Vita3K found it, but it reads the
	host's folders, so a real Vita's answer is not known.
*/

/*The whole file, as bytes. A missing file stops with its name. Free with destroy_data_bytes*/
load_data_bytes :: proc(filename:string, allocator := context.allocator) -> []u8 {
	bytes, ok := load_data_bytes_checked(filename, allocator)
	if ok == false do panic("Failed to load data file")
	return bytes
}

/*The same as load_data_bytes, but a missing or unreadable file is `ok` = false (with the reason printed) and not a stop. Nothing is allocated when `ok` is false*/
load_data_bytes_checked :: proc(filename:string, allocator := context.allocator) -> (bytes:[]u8, ok:bool) {
	path, found := find_asset(filename, .DATA)
	if found == false {
		print("No such data file:", filename)
		return nil, false
	}
	defer delete(path)

	bytes, ok = read_file_bytes(path, allocator)
	if ok == false do print("Could not read data file", path)
	return
}

/*The whole file, as text. A UTF-8 byte-order mark is dropped; line endings are left as the file has them. A missing file stops. Free with destroy_data_text*/
load_data_text :: proc(filename:string, allocator := context.allocator) -> string {
	text, ok := load_data_text_checked(filename, allocator)
	if ok == false do panic("Failed to load data file")
	return text
}

/*The same as load_data_text, but a missing or unreadable file is `ok` = false and not a stop*/
load_data_text_checked :: proc(filename:string, allocator := context.allocator) -> (text:string, ok:bool) {
	bytes: []u8
	bytes, ok = load_data_bytes_checked(filename, allocator)
	if ok == false do return "", false
	return remove_byte_order_mark(bytes), true
}

/*
	Drops a leading UTF-8 byte-order mark (Notepad writes one) by moving the text down over it,
	not by slicing past it: a slice would start 3 bytes into the allocation, and freeing it would
	hand the allocator a pointer it never gave out
*/
@(private)
remove_byte_order_mark :: proc(bytes:[]u8) -> string {
	if len(bytes) >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
		copy(bytes, bytes[3:])
		return string(bytes[:len(bytes) - 3])
	}
	return string(bytes)
}

/*Frees what load_data_bytes returned. Pass the allocator it was loaded with*/
destroy_data_bytes :: proc(bytes:[]u8, allocator := context.allocator) {
	delete(bytes, allocator)
}

/*Frees what load_data_text returned. Pass the allocator it was loaded with*/
destroy_data_text :: proc(text:string, allocator := context.allocator) {
	delete(text, allocator)
}
