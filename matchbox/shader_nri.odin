#+build windows, linux:android

package matchbox

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"

import nri "nri"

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
	reads_toon:       bool, // it declares `toon_shade_color`, so render_model gives it each part's toon material (toon.odin)
	skinned:          Render_Pipeline,
	has_skinned:      bool,
	reflection_texts: [2]string, // the reflections' strings point into these, so they live as long as the shader
	game_shadow:      []byte, // the game's uniforms, kept on the CPU and written to the frame's upload memory when a draw needs them
	game_dirty:       bool,
	gpu_game_constants: Gpu_Constant_Binding, // where game_shadow was last written, for a draw with no snapshot (gpu_draw_nri.odin)
	game_snapshot:    int, // 1 + game_shadow's last snapshot in mbi.shader_values, which a draw queued with the same values reuses
	textures:         [MAX_GPU_TEXTURE_REGISTERS]^nri.Descriptor, // set_shader_texture's, by register; nil is white
	has_textures:     bool, // any of `textures` set, so a draw with none skips recording them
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
	// set_shader_texture keeps one texture a register for both, so each name has to be at the same register in both
	if data.has_plain && data.has_skinned && !is_same_texture_list(data.plain.reflection.textures[:], data.skinned.reflection.textures[:]) {
		print("Shader", name, "and its _skinned variant declare different textures; they have to match")
		free_shader_data(data)
		return {}, false
	}

	create_shader_game_block(data)
	return Shader{data = data}, true
}

/*The game's uniforms: one block, as big as the shader says, starting out as zeros*/
@(private = "file")
create_shader_game_block :: proc(data: ^Shader_Data) {
	reflection := &data.plain.reflection if data.has_plain else &data.skinned.reflection
	for value in reflection.values do if value.block == .GAME && value.name == "toon_shade_color" do data.reads_toon = true
	if reflection.blocks[.GAME].present && reflection.blocks[.GAME].size > 0 {
		data.game_shadow = make([]byte, reflection.blocks[.GAME].size)
		data.game_dirty = true
	}
}

/*
	A shader the engine carries itself (the post pass's), made as load_shader makes a game's, so set_shader_value and set_shader_texture
	reach it. The reflection and bytecode are copied: a shader frees its own, and these are #load'ed
*/
@(private)
create_built_in_shader :: proc(name: string, reflection: string, bytecode: []u8) -> Shader {
	data := new(Shader_Data)
	data.name = strings.clone(name)
	data.reflection_texts[0] = strings.clone(reflection)
	file := slice.clone(bytecode)
	message := create_gpu_program(&data.plain, data.reflection_texts[0], file, lit = true, skinned = false)
	ensure(message == "", message)
	data.plain.gpu.file = file
	data.has_plain = true
	create_shader_game_block(data)
	return Shader{data = data}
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

@(private = "file")
is_same_texture_list :: proc(first, second: []Reflected_Texture) -> bool {
	if len(first) != len(second) do return false
	for texture, index in first {
		if texture.name != second[index].name || texture.slot != second[index].slot do return false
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
	Sets a uniform the shader declares with `@(uniform)`, by its name. The value stays until it is set again, and each draw
	reads the values as they were when it was queued, so two draws in one camera can have different ones.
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

/*
	Gives a texture the shader declares with `@(texture = N)` to `shader`, by its name: a second picture for a game shader to
	read, such as another render target for a post effect or a noise texture. The shader's first texture is the draw's
	own (the sprite's, the model's, render_upscaled_target's target) and cannot be named. Every draw queued from now on
	reads this texture until it is set again; draws already queued keep the one they were queued with. It is sampled with
	the draw's own texture's filter and wrap, since a shader has one sampler. The zero Texture puts white back.
	The texture must outlive the draws that read it, as with any texture. `shader` is left out only to keep
	set_shader_value's shape: the built-in's one texture is the draw's own, so that stops with a message. PC only for now
*/
set_shader_texture :: proc(name: string, texture: Texture, shader := Shader{}) {
	data := (^Shader_Data)(shader.data)
	ensure(data != nil, fmt.tprintf("`%s`: the built-in shader's only texture is the draw's own; give set_shader_texture the game shader whose texture it is", name))
	reflection := &data.plain.reflection if data.has_plain else &data.skinned.reflection
	for declared, index in reflection.textures {
		if declared.name != name do continue
		ensure(index != 0, fmt.tprintf("shader `%s`: `%s` is its first texture, which is the draw's own; pass that texture to the draw", data.name, name))
		// Recorded by register: the slot is the register the shader reads it from (mbsc writes `tN`)
		data.textures[declared.slot] = texture.gpu_view
		data.has_textures = false
		for each in data.textures do if each != nil do data.has_textures = true
		return
	}
	panic(fmt.tprintf("shader `%s` has no texture called `%s`", data.name, name))
}

/*
	queue_render's: the textures `shader` has from set_shader_texture as the item is queued, as 1 + where they are in
	mbi.shader_texture_sets, or 0 for none. A pass's items mostly share one set, so one is added only when it differs from the last
*/
@(private)
record_shader_textures :: proc(shader: Shader) -> int {
	data := (^Shader_Data)(shader.data)
	if data == nil || !data.has_textures do return 0
	sets := &mbi.shader_texture_sets
	if len(sets) == 0 || sets[len(sets) - 1] != data.textures do append(sets, data.textures)
	return len(sets)
}

/*set_shader_value's uniforms as one pass's items were queued: the bytes of each snapshot, one after another, and where each is*/
@(private)
Shader_Value_Snapshots :: struct {
	bytes:[dynamic]u8,
	snapshots:[dynamic]Shader_Value_Snapshot,
}

@(private)
Shader_Value_Snapshot :: struct {
	offset:int, // into `bytes`
	size:int,
	gpu:Gpu_Constant_Binding, // where it was written for the GPU, by the first draw that read it; written again in a later frame
}

/*
	queue_render's: the game uniforms of `shader` (the built-in's when it is zero) as the item is queued, as 1 + their snapshot in
	mbi.shader_values, or 0 for a shader with none. The bytes are compared with the shader's last snapshot rather than kept
	whenever set_shader_value is called, so a pass that sets the same values before every draw still holds one copy, and one
	that sets nothing holds one for the whole pass. A snapshot from an earlier pass is gone by then; its index may name another
	shader's now, which is only reused if its bytes are the same, and the same bytes are the same uniforms
*/
@(private)
record_shader_values :: proc(shader: Shader) -> int {
	data := (^Shader_Data)(shader.data)
	shadow, last := mbi.game_shadow, &mbi.game_snapshot
	if data != nil do shadow, last = data.game_shadow, &data.game_snapshot
	if len(shadow) == 0 do return 0
	values := &mbi.shader_values
	if last^ > 0 && last^ <= len(values.snapshots) {
		previous := values.snapshots[last^ - 1]
		if previous.size == len(shadow) && mem.compare(values.bytes[previous.offset:][:previous.size], shadow) == 0 do return last^
	}
	append(&values.snapshots, Shader_Value_Snapshot{offset = len(values.bytes), size = len(shadow)})
	append(&values.bytes, ..shadow)
	last^ = len(values.snapshots)
	return last^
}

/*camera_end's: the pass's snapshots are drawn, so the next pass starts with none*/
@(private)
clear_shader_values :: proc() {
	clear(&mbi.shader_values.bytes)
	clear(&mbi.shader_values.snapshots)
}

/*Where `item`'s snapshot is in this frame's upload memory, written there by the first draw that reads it*/
@(private)
get_gpu_shader_values :: proc(item: Render_Item) -> Gpu_Constant_Binding {
	snapshot := &mbi.shader_values.snapshots[item.shader_values - 1]
	if snapshot.gpu.view == nil || snapshot.gpu.frame != mbi.gpu.frame_index {
		snapshot.gpu = write_gpu_constants(&mbi.shader_values.bytes[snapshot.offset], snapshot.size)
	}
	return snapshot.gpu
}
