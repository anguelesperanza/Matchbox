package matchbox

import "core:fmt"
import "core:os"
import "core:strings"

/*
	What a loaded game shader holds (PC). `Shader.data` points at one. The shader is up to two pipelines, as the built-ins
	are several: `plain` draws Vertex and Lit_Vertex meshes (`name`), `skinned` draws Skinned_Vertex ones
	(`name_skinned`). The two share the game's uniforms: one block, written by set_shader_value, so they must
	declare the same ones
*/
@(private)
Shader_Data :: struct {
	name:             string,
	plain:            Render_Pipeline,
	has_plain:        bool,
	reads_normal:     bool, // the plain pipeline needs a Lit_Vertex mesh; a plain Vertex one has no normal to give it
	skinned:          Render_Pipeline,
	has_skinned:      bool,
	reflection_texts: [2]string, // the reflections' strings point into these, so they live as long as the shader
	game_shadow:      []byte, // the game's uniforms, kept on the CPU and written to the frame's upload memory when a draw needs them
	game_dirty:       bool,
	gpu_game_constants: Gpu_Constant_Binding, // where game_shadow was last written (gpu_draw_windows.odin)
}

/*
	Loads a game's shader by name, from `assets/pc/shaders/` and then `assets/shaders/`: the bytecode for the graphics API
	in use (`<name>.pc.dxil`, `.pc.dxbc` or `.pc.spv`) with its `<name>.pc.refl`, all written by tools/mbsc, and
	optionally the same for `<name>_skinned` for skinned models. A game ships all three kinds of bytecode, as it cannot
	know which API the player's PC will start. Call it between frames, as with `load_model`. Stops with a message if the
	files are not there
*/
load_shader :: proc(name: string) -> Shader {
	shader, ok := load_shader_checked(name)
	if ok == false do panic("Failed to load shader")
	return shader
}

/*
	The same as load_shader, but a file that is not there, or bytecode or a reflection that cannot be read, is `ok` =
	false, with the reason printed, instead of a stop
*/
load_shader_checked :: proc(name: string) -> (shader: Shader, ok: bool) {
	data := new(Shader_Data)
	data.name = strings.clone(name)

	if load_shader_variant(data, name, false) == false {
		free_shader_data(data)
		return {}, false
	}
	// Optional: a shader that leaves it out draws skinned meshes with the built-in
	skinned_name := strings.concatenate({name, "_skinned"}, context.temp_allocator)
	if skinned_path, found := find_shader_file(skinned_name, get_gpu_bytecode_extension()); found {
		delete(skinned_path)
		if load_shader_variant(data, skinned_name, true) == false {
			free_shader_data(data)
			return {}, false
		}
	}

	if data.has_plain && data.has_skinned && data.plain.reflection.blocks[.GAME].size != data.skinned.reflection.blocks[.GAME].size {
		print("Shader", name, "and its _skinned variant declare different game uniforms; they have to match")
		free_shader_data(data)
		return {}, false
	}

	// The game's uniforms: one block, as big as the shader says, starting out as zeros
	reflection := &data.plain.reflection if data.has_plain else &data.skinned.reflection
	if reflection.blocks[.GAME].present && reflection.blocks[.GAME].size > 0 {
		data.game_shadow = make([]byte, reflection.blocks[.GAME].size)
		data.game_dirty = true
	}
	return Shader{data = data}, true
}

/*Reads one bytecode and `.pc.refl` pair and makes its program in `data`*/
@(private = "file")
load_shader_variant :: proc(data: ^Shader_Data, name: string, skinned: bool) -> bool {
	extension := get_gpu_bytecode_extension()
	bytecode_path, bytecode_found := find_shader_file(name, extension)
	if bytecode_found == false {
		print("No", extension, "file for shader (build it with mbsc --emit-bytecode):", name)
		return false
	}
	defer delete(bytecode_path)
	refl_path, refl_found := find_shader_file(name, ".pc.refl")
	if refl_found == false {
		print("No reflection file for shader (build it with mbsc --emit-reflection):", name)
		return false
	}
	defer delete(refl_path)
	bytecode, bytecode_error := os.read_entire_file(bytecode_path, context.allocator)
	if bytecode_error != nil {
		print("Could not read shader", bytecode_path)
		return false
	}
	refl_bytes, refl_error := os.read_entire_file(refl_path, context.allocator)
	if refl_error != nil {
		delete(bytecode)
		print("Could not read shader reflection", refl_path)
		return false
	}
	// Kept: the reflection's strings point into the text, and the stages into the bytecode
	data.reflection_texts[1 if skinned else 0] = string(refl_bytes)
	pipeline := &data.skinned if skinned else &data.plain
	if message := create_gpu_program(pipeline, string(refl_bytes), bytecode, lit = true, skinned = skinned); message != "" {
		delete(bytecode)
		print("Shader", name, ":", message)
		return false
	}
	pipeline.gpu.file = bytecode
	if skinned {
		data.has_skinned = true
	} else {
		data.has_plain = true
		for attribute in pipeline.reflection.attributes {
			if attribute.name == "normal" do data.reads_normal = true
		}
	}
	return true
}

/*Finds `<name><extension>` in assets/pc/shaders and then assets/shaders. The caller deletes the path*/
@(private = "file")
find_shader_file :: proc(name, extension: string) -> (path: string, found: bool) {
	file := strings.concatenate({name, extension}, context.temp_allocator)
	return find_asset(file, .SHADER)
}

@(private = "file")
free_shader_data :: proc(data: ^Shader_Data) {
	if data.has_plain do destroy_gpu_program(&data.plain)
	if data.has_skinned do destroy_gpu_program(&data.skinned)
	for text in data.reflection_texts do delete(text)
	delete(data.game_shadow)
	delete(data.name)
	free(data)
}

/*Frees a shader. Anything still queued with it must not be drawn afterwards*/
destroy_shader :: proc(shader: Shader) {
	if shader.data == nil do return
	if mbi.shader_state.current.data == shader.data do mbi.shader_state.current = {}
	free_shader_data((^Shader_Data)(shader.data))
}

/*
	The game shader that draws this item, or nil when the built-in does: no shader set, or the shader has no pipeline for
	this kind of mesh
*/
@(private)
choose_shader :: proc(item: Render_Item) -> ^Shader_Data {
	data := (^Shader_Data)(item.shader.data)
	if data == nil do return nil
	facts := Shader_Facts{has_plain = data.has_plain, has_skinned = data.has_skinned, reads_normal = data.reads_normal}
	// The rule is shared with the 3DS (shader_pica.odin)
	return data if choose_shader_variant(facts, item.mesh.skinned, item.mesh.lit) != .NONE else nil
}

/*
	Sets a uniform the shader declares with `@(uniform)`, by its name. The value stays until it is set again.
	`shader` is the game shader whose uniform it is; left out, it is mesh.mbs's, the built-in's. `value` has the
	uniform's type: 0.5 for an f32, a [3]f32 for a [3]f32, a matrix[4, 4]f32 for a matrix, and a slice or array with
	every element for an array uniform. A struct's field is named as in the shader: "key_light.strength"
*/
set_shader_value :: proc(name: string, value: any, shader := Shader{}) {
	if shader.data == nil {
		ok, message := write_shader_value(&mbi.pipeline.reflection, mbi.game_shadow, name, value)
		ensure(ok, message)
		mbi.game_dirty = true
		return
	}

	data := (^Shader_Data)(shader.data)
	reflection := &data.plain.reflection if data.has_plain else &data.skinned.reflection
	ok, message := write_shader_value(reflection, data.game_shadow, name, value)
	ensure(ok, fmt.tprintf("shader `%s`: %s", data.name, message))
	data.game_dirty = true
}
