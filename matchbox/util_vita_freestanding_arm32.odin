#+build freestanding arm32

package matchbox

/*
	Util -- Vita
	============
	Inside `when VITA` for the reason in backend_vita_freestanding_arm32.odin
*/

import "core:fmt"
import "core:strings"

import "vito/sce"
import "vito/vito"

when VITA {

	Asset_Type :: enum {
		IMAGE,
		AUDIO,
		MODEL,
		SHADER, // as on PC, so get_asset_names(.SHADER) builds
		DATA, // the game's own files, packed as they are (load_data_bytes)
	}

	/*
		Where print's lines are kept on the memory card. A real Vita shows nothing from
		sceClibPrintf without a plugin, so a run that crashes or hangs on hardware would leave
		no trace; this file is read afterwards with VitaShell or FTP. It is for those runs:
		anything meant to be seen while playing is drawn with render_text instead
	*/
	Print_Log :: struct {
		path:cstring, // one file for every game: ux0:data always exists, and a game's own folder would need its title id
		started:bool, // emptied for this run, by init or the first print
	}

	/*
		Prints a line to Vita3K's log window (a tty or log plugin on a real console) and to the
		print log file. Formats on the stack, 1024 bytes at most; longer lines are cut off
	*/
	print :: proc(args: ..any) {
		buffer:[1024]u8
		// bprintln into a full buffer cuts the line off and loses its newline too, so a long log message ran into the next one in
		// the file; format into all but the last byte and put the newline there ourselves
		text := fmt.bprint(buffer[:len(buffer) - 1], ..args, sep = " ")
		buffer[len(text)] = '\n'
		line := string(buffer[:len(text) + 1])
		vito.write(line) // one write: Vita3K logs each sceClibPrintf call as a line of its own

		start_print_log(&mbi.print_log)
		// Opened, written and closed for every line, the way vito's crash report does it. A file
		// kept open lost every line before a crash in Vita3K: the writes sat in a buffer that
		// was never flushed, and only the crash report, written and closed, survived. Slow, but
		// print is for tracing a crash or a hang, not for every frame
		file := sce.sceIoOpen(mbi.print_log.path, sce.O_WRONLY | sce.O_CREAT | sce.O_APPEND, 0o777)
		if file < 0 do return
		sce.sceIoWrite(file, raw_data(line), sce.Size(len(line)))
		sce.sceIoClose(file)
	}

	/*
		Deletes last run's file once per run, so it holds this run only; the first line makes it
		again. Removed rather than opened with O_TRUNC, which Vita3K ignores: the file grew by a
		run each time
	*/
	@(private)
	start_print_log :: proc(log:^Print_Log) {
		if log.started do return
		log.started = true
		sce.sceIoRemove(log.path)
	}

	/*
		The app0: path an asset is packed at, whether or not it is there (get_asset searches subfolders
		when it is not). The build has already chosen shared vs Vita-only
		(assets\vita wins) and packed the files as they are, so `filename` means the same file
		here as on PC: no extension to change, unlike the 3DS's .t3x
	*/
	@(private)
	get_packed_asset_path :: proc(buffer: []u8, filename: string, asset_type: Asset_Type) -> (path: cstring, ok: bool) {
		switch asset_type {
		case .IMAGE:
			return build_path(buffer, mbi.asset_path, "images/", filename)
		case .AUDIO:
			return build_path(buffer, mbi.asset_path, "audio/", filename)
		case .MODEL:
			// The build turned models/<name>.gltf or .glb into models/<name>.mbm (tools/modelpack.odin)
			return build_path(buffer, mbi.asset_path, "models/", strip_extension(filename), ".mbm")
		case .SHADER:
			return build_path(buffer, mbi.asset_path, "shaders/", filename)
		case .DATA:
			return build_path(buffer, mbi.asset_path, "data/", filename) // copied as it is by vita_build.bat
		}
		return nil, false
	}

	/*True if the file is there, as the 3DS's file_exists; find_asset asks it*/
	@(private)
	file_exists :: proc(path:cstring) -> bool {
		stat:sce.IoStat
		return sce.sceIoGetstat(path, &stat) >= 0
	}

	/*read_file_bytes' read, once the path is null-terminated: sceIo wants a C string*/
	@(private)
	read_terminated_file :: proc(path:cstring, allocator := context.allocator) -> (bytes:[]u8, ok:bool) {
		return vito.read_entire_file(path, allocator)
	}

	/*The app0: folder a kind is packed in, under mbi.asset_path, as get_packed_asset_path builds it*/
	@(private)
	get_packed_asset_folder :: proc(asset_type: Asset_Type) -> string {
		switch asset_type {
		case .IMAGE: return "images/"
		case .AUDIO: return "audio/"
		case .MODEL: return "models/"
		case .SHADER: return "shaders/"
		case .DATA: return "data/"
		}
		return "images/"
	}

	/*PC's collect_asset_matches, through sceIoDopen*/
	@(private)
	collect_asset_matches :: proc(directory, prefix, wanted:string, matches:^[dynamic]string) {
		buffer:[512]u8
		path, fits := build_path(buffer[:], directory)
		if fits == false do return
		folder := sce.sceIoDopen(path)
		if folder < 0 do return
		defer sce.sceIoDclose(folder)
		entry:sce.IoDirent
		for sce.sceIoDread(folder, &entry) > 0 {
			name := string(cstring(&entry.d_name[0]))
			if name == "." || name == ".." do continue
			relative := join_asset_path(prefix, name)
			if sce.S_ISDIR(entry.d_stat.st_mode) {
				collect_asset_matches(strings.concatenate({directory, "/", name}, context.temp_allocator), relative, wanted, matches)
			} else if is_asset_path_match(relative, wanted) {
				append(matches, relative)
			}
		}
	}

	/*save_bytes' folder, ux0:data/<title>/: each level made in turn, as sceIoMkdir makes one. True when the last is there*/
	@(private)
	make_save_folder :: proc(folder:string) -> bool {
		buffer:[512]u8
		for index in 0..<len(folder) {
			// Every slash past the device's "ux0:" ends a folder to make; one that is there already answers an error, and is fine
			if folder[index] != '/' || index == 0 || folder[index - 1] == ':' do continue
			path, fits := build_path(buffer[:], folder[:index])
			if !fits do return false
			sce.sceIoMkdir(path, 0o777)
		}
		path, fits := build_path(buffer[:], strings.trim_right(folder, "/"))
		if !fits do return false
		stat:sce.IoStat
		return sce.sceIoGetstat(path, &stat) >= 0 && sce.S_ISDIR(stat.st_mode)
	}

	@(private)
	write_whole_file :: proc(path:string, bytes:[]u8) -> bool {
		buffer:[512]u8
		terminated, fits := build_path(buffer[:], path)
		if !fits do return false
		return vito.write_entire_file(terminated, bytes)
	}

	/*The handhelds' swap (save.odin): the old file aside, the new one in, the old one gone. Written as the 3DS's, whose rename will not overwrite: sceIoRename is not documented to*/
	@(private)
	replace_with_file :: proc(unfinished, path, old:string) -> bool {
		unfinished_buffer, path_buffer, old_buffer:[512]u8
		unfinished_c, unfinished_fits := build_path(unfinished_buffer[:], unfinished)
		path_c, path_fits := build_path(path_buffer[:], path)
		old_c, old_fits := build_path(old_buffer[:], old)
		if !unfinished_fits || !path_fits || !old_fits do return false

		sce.sceIoRemove(old_c) // a .old a stopped save left
		had_file := sce.sceIoRename(path_c, old_c) >= 0 // false on a first save, with nothing at `path`
		if sce.sceIoRename(unfinished_c, path_c) < 0 {
			if had_file do sce.sceIoRename(old_c, path_c) // put the save back where load_save_bytes looks first
			return false
		}
		if had_file do sce.sceIoRemove(old_c)
		return true
	}
}
