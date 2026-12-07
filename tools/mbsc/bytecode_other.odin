#+build !windows
package mbsc

// d3dcompiler exists only on Windows, and the PC's bytecode is built there, so --emit-bytecode says so elsewhere.
compile_bytecode :: proc(
	source: string,
	source_name: string,
	format: Bytecode_Format,
	shift := Vulkan_Binding_Shift{sampler = 100, texture = 200, constant = 300, storage = 400},
) -> (file: Bytecode_File, message: string) {
	return {}, "the PC's bytecode is built on Windows only: d3dcompiler, which writes the DXBC, exists nowhere else"
}
