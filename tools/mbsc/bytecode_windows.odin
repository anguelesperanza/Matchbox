package mbsc

import "core:dynlib"
import "core:fmt"
import "core:strings"
import win "core:sys/windows"
import "vendor:directx/d3d11"
import "vendor:directx/d3d_compiler"
import "vendor:directx/dxc"

/*
	Compiles HLSL to the three kinds of bytecode in bytecode.odin.

	DXIL and SPIR-V come from dxc, DXBC from d3dcompiler (the compiler the engine has used at start-up until now, with
	the same flags, so the D3D11 fallback runs the bytecode it always has).

	dxc is the copy Odin ships in vendor/directx/dxc, loaded from there at run time rather than linked. Linking would
	need dxcompiler.dll beside mbsc.exe and beside every test binary `odin test` writes, and a second dxc on PATH could
	win. The Windows SDK's and the Vulkan SDK's dxc.exe were the alternatives: two installs, two versions, and only the
	Vulkan SDK's writes SPIR-V. Odin's has both, and every machine that builds Matchbox already has it.

	dxil.dll is loaded first: dxcompiler signs DXIL with it, and finds it by name, so without it loaded the DXIL would
	be unsigned and D3D12 would refuse it.

	Shader model 6.0 and 5.0 on purpose: the lowest that NRI's D3D12 and D3D11 backends take, so the shaders run on the
	oldest GPUs and drivers those backends do (the plan names a friend's Intel GPU).
*/

Dxc_Library :: struct {
	compiler_module: dynlib.Library,
	signer_module:   dynlib.Library,
	create_instance: dxc.pCreateInstanceProc,
}

// load_dxc finds Odin's dxc. The libraries stay loaded for the life of the process: mbsc runs once and exits, and the
// tests compile dozens of shaders
load_dxc :: proc() -> (library: Dxc_Library, message: string) {
	folder :: ODIN_ROOT + "vendor/directx/dxc/"
	signer, signer_ok := dynlib.load_library(folder + "dxil.dll")
	if !signer_ok do return {}, fmt.tprintf("can't load %sdxil.dll, which signs DXIL", folder)
	compiler, compiler_ok := dynlib.load_library(folder + "dxcompiler.dll")
	if !compiler_ok do return {}, fmt.tprintf("can't load %sdxcompiler.dll", folder)
	address, found := dynlib.symbol_address(compiler, dxc.CreateInstance_ProcName)
	if !found do return {}, "dxcompiler.dll has no DxcCreateInstance"
	return {compiler_module = compiler, signer_module = signer, create_instance = dxc.pCreateInstanceProc(address)}, ""
}

// compile_bytecode compiles every entry point of `source` for one backend. The entries' code is allocated with the
// context allocator
compile_bytecode :: proc(
	source: string,
	source_name: string,
	format: Bytecode_Format,
	shift := Vulkan_Binding_Shift{sampler = 100, texture = 200, constant = 300, storage = 400},
) -> (file: Bytecode_File, message: string) {
	entries := find_hlsl_entry_points(source)
	if len(entries) == 0 {
		delete(entries)
		return {}, "no entry points: mbsc looks for functions named vertex_* and fragment_*"
	}
	file.format = format
	file.entries = entries
	if format == .SPIRV do file.shift = shift

	library: Dxc_Library
	if format != .DXBC {
		library, message = load_dxc()
		if message != "" do return file, message
	}
	for &entry in file.entries {
		switch format {
		case .DXBC:
			entry.code, message = compile_dxbc(source, source_name, entry)
		case .DXIL, .SPIRV:
			entry.code, message = compile_dxc(library, source, source_name, entry, format, shift)
		}
		if message != "" do return file, fmt.tprintf("%s: %s", entry.name, message)
	}
	return file, ""
}

compile_dxbc :: proc(source: string, source_name: string, entry: Bytecode_Entry) -> (code: []u8, message: string) {
	profile: cstring = entry.stage == .VERTEX ? "vs_5_0" : "ps_5_0"
	blob, errors: ^d3d11.IBlob
	result := d3d_compiler.Compile(
		pSrcData = raw_data(source),
		SrcDataSize = uint(len(source)),
		pSourceName = strings.clone_to_cstring(source_name, context.temp_allocator),
		pDefines = nil,
		pInclude = nil,
		pEntrypoint = strings.clone_to_cstring(entry.name, context.temp_allocator),
		pTarget = profile,
		Flags1 = 0,
		Flags2 = 0,
		ppCode = &blob,
		ppErrorMsgs = &errors,
	)
	if errors != nil {
		if result < 0 do message = strings.clone(string(cstring(errors->GetBufferPointer())), context.temp_allocator)
		errors->Release()
	}
	if result < 0 {
		if blob != nil do blob->Release()
		if message == "" do message = fmt.tprintf("d3dcompiler failed with code %x", u32(result))
		return nil, message
	}
	defer blob->Release()
	return clone_bytes(blob->GetBufferPointer(), int(blob->GetBufferSize())), ""
}

compile_dxc :: proc(
	library: Dxc_Library,
	source: string,
	source_name: string,
	entry: Bytecode_Entry,
	format: Bytecode_Format,
	shift: Vulkan_Binding_Shift,
) -> (code: []u8, message: string) {
	compiler: ^dxc.ICompiler3
	if result := library.create_instance(dxc.Compiler_CLSID, dxc.ICompiler3_UUID, &compiler); result < 0 {
		return nil, fmt.tprintf("DxcCreateInstance failed with code %x", u32(result))
	}
	defer compiler->Release()

	arguments := make([dynamic]string, context.temp_allocator)
	append(&arguments, source_name, "-E", entry.name, "-T", entry.stage == .VERTEX ? "vs_6_0" : "ps_6_0")
	if format == .SPIRV {
		// dx-layout: the engine fills cbuffers by D3D's packing rules (the .pc.refl offsets), not std140's.
		// No -fvk-invert-y: NRI already flips Vulkan's viewport, so clip space is D3D's on every backend
		append(&arguments, "-spirv", "-fspv-target-env=vulkan1.2", "-fvk-use-dx-layout")
		// In every space, as NRI applies its VKBindingOffsets to every descriptor set (textures and samplers are in spaces 1 and 2: hlsl.odin's REGISTER_SPACES)
		append(&arguments, "-fvk-s-shift", fmt.tprint(shift.sampler), "all")
		append(&arguments, "-fvk-t-shift", fmt.tprint(shift.texture), "all")
		append(&arguments, "-fvk-b-shift", fmt.tprint(shift.constant), "all")
		append(&arguments, "-fvk-u-shift", fmt.tprint(shift.storage), "all")
	} else {
		// NRI takes everything it needs from the pipeline layout, so the reflection and debug parts are dead weight
		append(&arguments, "-Qstrip_debug", "-Qstrip_reflect")
	}
	wide := make([]win.wstring, len(arguments), context.temp_allocator)
	for argument, i in arguments do wide[i] = win.utf8_to_wstring(argument, context.temp_allocator)

	buffer := dxc.Buffer{Ptr = raw_data(source), Size = uint(len(source)), Encoding = win.CP_UTF8}
	result: ^dxc.IResult
	if status := compiler->Compile(&buffer, raw_data(wide), u32(len(wide)), nil, dxc.IResult_UUID, &result); status < 0 {
		return nil, fmt.tprintf("dxc failed with code %x", u32(status))
	}
	defer result->Release()

	status: dxc.HRESULT
	result->GetStatus(&status)
	if status < 0 {
		errors: ^dxc.IBlobEncoding
		result->GetErrorBuffer(&errors)
		if errors != nil {
			defer errors->Release()
			text := string(([^]u8)(errors->GetBufferPointer())[:errors->GetBufferSize()])
			return nil, strings.clone(strings.trim_right_null(text), context.temp_allocator)
		}
		return nil, fmt.tprintf("dxc failed with code %x", u32(status))
	}
	blob: ^dxc.IBlob
	result->GetResult(&blob)
	if blob == nil do return nil, "dxc returned no code"
	defer blob->Release()
	return clone_bytes(blob->GetBufferPointer(), int(blob->GetBufferSize())), ""
}

@(private = "file")
clone_bytes :: proc(pointer: rawptr, size: int) -> []u8 {
	code := make([]u8, size)
	copy(code, ([^]u8)(pointer)[:size])
	return code
}
