package mbsc

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"

// The bytecode file format and the entry-point rule (bytecode.odin), which need no compiler

@(test)
a_bytecode_file_reads_back_as_it_was_written :: proc(t: ^testing.T) {
	code_a := []u8{1, 2, 3, 4, 5} // not a multiple of 4, so the padding is exercised
	code_b := []u8{9, 8, 7, 6, 5, 4, 3, 2}
	entries := []Bytecode_Entry{{stage = .VERTEX, name = "vertex_main", code = code_a}, {stage = .FRAGMENT, name = "fragment_cubemap", code = code_b}}
	written := Bytecode_File{format = .SPIRV, shift = {100, 200, 300, 400}, entries = entries}
	encoded := encode_bytecode_file(written)
	defer delete(encoded)
	testing.expect_value(t, len(encoded) % 4, 0)

	read, ok := decode_bytecode_file(encoded)
	defer delete(read.entries)
	if !testing.expect(t, ok) do return
	testing.expect_value(t, read.format, Bytecode_Format.SPIRV)
	testing.expect_value(t, read.shift, Vulkan_Binding_Shift{100, 200, 300, 400})
	if !testing.expect_value(t, len(read.entries), 2) do return
	for entry, i in entries {
		testing.expect_value(t, read.entries[i].stage, entry.stage)
		testing.expect_value(t, read.entries[i].name, entry.name)
		testing.expect(t, slice.equal(read.entries[i].code, entry.code))
	}

	_, truncated_ok := decode_bytecode_file(encoded[:len(encoded) - 4])
	testing.expect(t, !truncated_ok, "a file cut short reads as whole")
}

@(test)
entry_points_are_found_by_their_names :: proc(t: ^testing.T) {
	source := `float4 helper(float4 x) { return x; }
Varying vertex_main(uint id : SV_VertexID) {
	Varying v = vertex_helper_call(id);
}
// float4 fragment_commented(Varying v) : SV_TARGET {
float4 fragment_cubemap(Varying v) : SV_TARGET {
float4 fragment_panorama(Varying v) : SV_TARGET {
`
	entries := find_hlsl_entry_points(source)
	defer delete(entries)
	found := make([dynamic]string, context.temp_allocator)
	for entry in entries do append(&found, fmt.tprintf("%v %s", entry.stage, entry.name))
	testing.expect_value(t, strings.join(found[:], ", ", context.temp_allocator), "VERTEX vertex_main, FRAGMENT fragment_cubemap, FRAGMENT fragment_panorama")
}
