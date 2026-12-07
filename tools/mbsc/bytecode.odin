package mbsc

import "core:bytes"
import "core:encoding/endian"
import "core:strings"

/*
	The PC's precompiled shaders (docs/nri_port_plan.md, decisions 3 and 4). NRI takes bytecode, never HLSL, and each of
	its backends takes its own kind: DXIL for D3D12, DXBC for the D3D11 fallback, SPIR-V for Vulkan. So every shader is
	committed three times, as <name>.pc.dxil, <name>.pc.dxbc and <name>.pc.spv, beside its .pc.hlsl and .pc.refl.

	Each file holds every entry point of the shader. The skybox has three (one vertex, two fragment), and one file
	per shader per backend keeps load_shader's single name rather than one file per stage. Little-endian u32s:

		"MBBC"  version  format  binding shift: s t b u  entry count
		then per entry:  stage  name length  name (padded to 4)  code size  code (padded to 4)

	The SPIR-V's binding shifts are in the file because NRI applies its own (`VKBindingOffsets`) when it builds the
	pipeline layout, for the whole device. The two must agree or every binding is off; with the numbers in the file,
	the engine can check that rather than trust it. DXIL and DXBC keep D3D's registers and write zeros there.

	Code is padded to 4 bytes because Vulkan reads SPIR-V as u32 words and refuses a pointer that is not aligned.
*/

Bytecode_Format :: enum u32 {
	DXIL  = 1,
	DXBC  = 2,
	SPIRV = 3,
}

Shader_Stage :: enum u32 {
	VERTEX   = 1,
	FRAGMENT = 2,
}

// Where dxc moves each HLSL register class in SPIR-V: binding = register + shift. These are the numbers NRI's own
// ShaderMake passes, so shaders built with NRI's tools and ours agree with one VKBindingOffsets
Vulkan_Binding_Shift :: struct {
	sampler:  u32, // s registers
	texture:  u32, // t registers
	constant: u32, // b registers (cbuffers)
	storage:  u32, // u registers
}

Bytecode_Entry :: struct {
	stage: Shader_Stage,
	name:  string,
	code:  []u8,
}

Bytecode_File :: struct {
	format:  Bytecode_Format,
	shift:   Vulkan_Binding_Shift,
	entries: []Bytecode_Entry,
}

get_bytecode_extension :: proc(format: Bytecode_Format) -> string {
	switch format {
	case .DXIL:  return ".pc.dxil"
	case .DXBC:  return ".pc.dxbc"
	case .SPIRV: return ".pc.spv"
	}
	return ""
}

// find_hlsl_entry_points lists a shader's entry points by their names: mbsc writes vertex_main and fragment_main, and
// the skybox (written by hand) follows the same rule. A function counts when its line starts at column 0, so a call
// inside a body never does. The caller frees the slice; the names point into `source`
find_hlsl_entry_points :: proc(source: string) -> []Bytecode_Entry {
	entries := make([dynamic]Bytecode_Entry)
	text := source
	for line in strings.split_lines_iterator(&text) {
		if len(line) == 0 || line[0] == ' ' || line[0] == '\t' || strings.has_prefix(line, "//") {
			continue
		}
		open := strings.index_byte(line, '(')
		if open < 0 {
			continue
		}
		head := strings.trim_right_space(line[:open])
		name_start := strings.last_index_any(head, " \t*&") + 1
		name := head[name_start:]
		if name_start == 0 {
			continue // no return type: not a function definition
		}
		switch {
		case strings.has_prefix(name, "vertex_"):
			append(&entries, Bytecode_Entry{stage = .VERTEX, name = name})
		case strings.has_prefix(name, "fragment_"):
			append(&entries, Bytecode_Entry{stage = .FRAGMENT, name = name})
		}
	}
	return entries[:]
}

// encode_bytecode_file lays out a file as the comment at the top describes. The caller frees the bytes
encode_bytecode_file :: proc(file: Bytecode_File) -> []u8 {
	buffer: bytes.Buffer
	write_u32 :: proc(buffer: ^bytes.Buffer, value: u32) {
		word: [4]u8
		endian.put_u32(word[:], .Little, value)
		bytes.buffer_write(buffer, word[:])
	}
	write_padded :: proc(buffer: ^bytes.Buffer, data: []u8) {
		bytes.buffer_write(buffer, data)
		padding := [3]u8{}
		bytes.buffer_write(buffer, padding[:(4 - len(data) % 4) % 4])
	}

	bytes.buffer_write_string(&buffer, "MBBC")
	write_u32(&buffer, 1)
	write_u32(&buffer, u32(file.format))
	write_u32(&buffer, file.shift.sampler)
	write_u32(&buffer, file.shift.texture)
	write_u32(&buffer, file.shift.constant)
	write_u32(&buffer, file.shift.storage)
	write_u32(&buffer, u32(len(file.entries)))
	for entry in file.entries {
		write_u32(&buffer, u32(entry.stage))
		write_u32(&buffer, u32(len(entry.name)))
		write_padded(&buffer, transmute([]u8)entry.name)
		write_u32(&buffer, u32(len(entry.code)))
		write_padded(&buffer, entry.code)
	}
	return bytes.buffer_to_bytes(&buffer)
}

// decode_bytecode_file reads a file back; the entries' names and code point into `data`. It is what the engine's
// loader will do, kept here so the format has one reader the tests exercise
decode_bytecode_file :: proc(data: []u8) -> (file: Bytecode_File, ok: bool) {
	position := 0
	read_u32 :: proc(data: []u8, position: ^int) -> (value: u32, ok: bool) {
		if position^ + 4 > len(data) do return 0, false
		value = endian.unchecked_get_u32le(data[position^:])
		position^ += 4
		return value, true
	}
	read_padded :: proc(data: []u8, position: ^int, size: u32) -> (slice: []u8, ok: bool) {
		end := position^ + int(size)
		if end > len(data) do return nil, false
		slice = data[position^:end]
		position^ = end + (4 - int(size) % 4) % 4
		return slice, true
	}

	if len(data) < 4 || string(data[:4]) != "MBBC" do return {}, false
	position = 4
	version := read_u32(data, &position) or_return
	if version != 1 do return {}, false
	format := read_u32(data, &position) or_return
	if format < 1 || format > 3 do return {}, false
	file.format = Bytecode_Format(format)
	file.shift.sampler = read_u32(data, &position) or_return
	file.shift.texture = read_u32(data, &position) or_return
	file.shift.constant = read_u32(data, &position) or_return
	file.shift.storage = read_u32(data, &position) or_return
	count := read_u32(data, &position) or_return
	if count > 16 do return {}, false
	entries := make([]Bytecode_Entry, count)
	// Every early return below reports failure; none of them may leave the slice behind
	defer if !ok {
		delete(entries)
		file.entries = nil
	}
	for &entry in entries {
		stage := read_u32(data, &position) or_return
		if stage < 1 || stage > 2 do return {}, false
		entry.stage = Shader_Stage(stage)
		name_length := read_u32(data, &position) or_return
		name := read_padded(data, &position, name_length) or_return
		entry.name = string(name)
		code_size := read_u32(data, &position) or_return
		entry.code = read_padded(data, &position, code_size) or_return
	}
	file.entries = entries
	ok = position == len(data)
	return
}
