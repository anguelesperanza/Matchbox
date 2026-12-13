#+build freestanding arm32

package matchbox

/*
	Util
	====
	This file contains utility procedures +
	procedures I couldn't thematically find a spot for
*/

import "core:fmt"
import "core:strings"

import "o3dx/ctru"
import "o3dx/o3dx"

when !VITA {

	Asset_Type :: enum {
		IMAGE,
		AUDIO,
		MODEL,
		SHADER, // as on PC, so get_asset_names(.SHADER) builds
		DATA, // the game's own files, packed as they are (load_data_bytes)
	}

	/*
		Prints a line on the bottom screen (drawn at render_end, over the game; see
		bottom_screen_3ds_freestanding_arm32.odin) and to the emulator's log (Luma3DS's
		debugger on hardware). The log matters: it is the only copy a test run can read back
		without looking at the screen. Formats on the stack, 1024 bytes at most
	*/
	print :: proc(args: ..any) {
		buffer:[o3dx.PRINT_BUFFER_SIZE]u8
		text := fmt.bprint(buffer[:], ..args, sep = " ")
		o3dx.write(text)
		o3dx.write("\n")
		add_print_lines(text)
	}

	/*
		Reads a whole file into memory the caller deletes, as 32-bit words: what the shader
		binary parser takes, which also gives it the 4-byte alignment it needs. Empty when the
		file cannot be read
	*/
	read_file_words :: proc(path:cstring) -> []u32 {
		file := ctru.fopen(path, "rb")
		if file == nil do return nil
		defer ctru.fclose(file)

		ctru.fseek(file, 0, 2) // SEEK_END
		size := int(ctru.ftell(file))
		ctru.fseek(file, 0, 0) // SEEK_SET
		if size <= 0 do return nil

		words := make([]u32, (size + 3) / 4)
		if int(ctru.fread(raw_data(words), 1, uint(size), file)) != size {
			delete(words)
			return nil
		}
		return words
	}

	/*read_file_bytes' read, once the path is null-terminated: ctru's stdio wants a C string*/
	@(private)
	read_terminated_file :: proc(path:cstring, allocator := context.allocator) -> (bytes:[]u8, ok:bool) {
		file := ctru.fopen(path, "rb")
		if file == nil do return nil, false
		defer ctru.fclose(file)

		ctru.fseek(file, 0, 2) // SEEK_END
		size := int(ctru.ftell(file))
		ctru.fseek(file, 0, 0) // SEEK_SET
		if size < 0 do return nil, false
		if size == 0 do return nil, true

		bytes = make([]u8, size, allocator)
		if int(ctru.fread(raw_data(bytes), 1, uint(size), file)) != size {
			delete(bytes, allocator)
			return nil, false
		}
		return bytes, true
	}

	/*3DS equivalent of os.is_file: true if the file can be opened*/
	file_exists :: proc(path: cstring) -> bool {
		file := ctru.fopen(path, "rb")
		if file == nil do return false
		ctru.fclose(file)
		return true
	}

	/*
		The romfs path an asset is packed at, whether or not it is there (get_asset searches subfolders
		when it is not). The build step has already chosen shared vs
		3DS-specific. Subfolders are kept: 3ds_build.bat writes each image's .t3x at its path
		under assets/images, so `filename` means the same file here as on PC (D4)
	*/
	@(private)
	get_packed_asset_path :: proc(buffer: []u8, filename: string, asset_type: Asset_Type) -> (path: cstring, ok: bool) {
		switch asset_type {
		case .IMAGE:
			return build_path(buffer, mbi.asset_path, "gfx/", strip_extension(filename), ".t3x")
		case .AUDIO:
			return build_path(buffer, mbi.asset_path, "audio/", filename) // untested; mp3 becomes .wav in the build
		case .MODEL:
			// The build turned models/<name>.gltf or .glb into romfs:/models/<name>.mbm (tools/modelpack.odin)
			return build_path(buffer, mbi.asset_path, "models/", strip_extension(filename), ".mbm")
		case .SHADER:
			return build_path(buffer, mbi.asset_path, "shaders/", filename)
		case .DATA:
			return build_path(buffer, mbi.asset_path, "data/", filename) // copied as it is by 3ds_build.bat
		}
		return nil, false
	}

	/*The romfs folder a kind is packed in, under mbi.asset_path, as get_packed_asset_path builds it*/
	@(private)
	get_packed_asset_folder :: proc(asset_type: Asset_Type) -> string {
		switch asset_type {
		case .IMAGE: return "gfx/"
		case .AUDIO: return "audio/"
		case .MODEL: return "models/"
		case .SHADER: return "shaders/"
		case .DATA: return "data/"
		}
		return "gfx/"
	}

	/*PC's collect_asset_matches, through newlib's opendir, which reads the romfs*/
	@(private)
	collect_asset_matches :: proc(directory, prefix, wanted:string, matches:^[dynamic]string) {
		buffer:[512]u8
		path, fits := build_path(buffer[:], directory)
		if fits == false do return
		folder := ctru.opendir(path)
		if folder == nil do return
		defer ctru.closedir(folder)
		for entry := ctru.readdir(folder); entry != nil; entry = ctru.readdir(folder) {
			name := string(cstring(&entry.d_name[0]))
			if name == "." || name == ".." do continue
			relative := join_asset_path(prefix, name)
			if entry.d_type == ctru.DT_DIR {
				collect_asset_matches(strings.concatenate({directory, "/", name}, context.temp_allocator), relative, wanted, matches)
			} else if is_asset_path_match(relative, wanted) {
				append(matches, relative)
			}
		}
	}

}
