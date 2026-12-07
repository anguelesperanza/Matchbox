package mbsc

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:testing"

/*
	The committed bytecode is what mbsc writes now. Every .pc.hlsl in matchbox/shaders and matchbox/optional/shaders
	is compiled again for the three backends and compared byte for byte with the .pc.dxil, .pc.dxbc and .pc.spv beside
	it. The folders are read with #load_directory, so a new shader is covered the day it is committed, and one
	committed without its bytecode fails here.

	The HLSL tests already hold the .mbs -> .pc.hlsl step, so together the chain is checked end to end. Byte for byte
	works because dxc and d3dcompiler both write the same bytes for the same input (checked 2026-12-07, every shader
	compiled twice). When Odin's dxc changes, these fail until the bytecode is rebuilt: run
	`mbsc <name>.pc.hlsl --emit-bytecode -o:<name>` for each shader.
*/

@(test)
the_committed_bytecode_is_what_mbsc_writes_now :: proc(t: ^testing.T) {
	check_folder(t, "matchbox/shaders", #load_directory("../../matchbox/shaders"))
	check_folder(t, "matchbox/optional/shaders", #load_directory("../../matchbox/optional/shaders"))

	check_folder :: proc(t: ^testing.T, folder: string, files: []runtime.Load_Directory_File) {
		find :: proc(files: []runtime.Load_Directory_File, name: string) -> ([]u8, bool) {
			for file in files {
				if file.name == name do return file.data, true
			}
			return nil, false
		}
		shaders := 0
		for file in files {
			if !strings.has_suffix(file.name, ".pc.hlsl") do continue
			shaders += 1
			base := file.name[:len(file.name) - len(".pc.hlsl")]
			for format in Bytecode_Format {
				name := strings.concatenate({base, get_bytecode_extension(format)}, context.temp_allocator)
				committed, found := find(files, name)
				if !testing.expectf(t, found, "%s/%s has no %s: run mbsc %s --emit-bytecode -o:%s", folder, file.name, name, file.name, base) {
					continue
				}
				compiled, message := compile_bytecode(string(file.data), file.name, format)
				defer {
					for entry in compiled.entries do delete(entry.code)
					delete(compiled.entries)
				}
				if !testing.expectf(t, message == "", "%s/%s for %v: %s", folder, file.name, format, message) do continue
				encoded := encode_bytecode_file(compiled)
				defer delete(encoded)
				testing.expectf(t, slice.equal(encoded, committed), "%s/%s is stale: run mbsc %s --emit-bytecode -o:%s", folder, name, file.name, base)
			}
		}
		// The folder holding nothing would pass the loop above without checking anything
		testing.expectf(t, shaders > 0, "no .pc.hlsl found in %s", folder)
	}
}
