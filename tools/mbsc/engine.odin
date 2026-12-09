package mbsc

import "core:strings"

// What the engine provides to every shader. The reference is docs/shader_language.md, sections 4 and 5, and
// the engine's own Frame_Constants and Render_Constants in render_windows.odin.

Engine_Field :: struct {
	name: string,
	type: string, // written without spaces, as type_key makes it
}

// `view` is the camera's view matrix alone, which a lit shader needs to put normals and positions in eye space,
// the space the light built-ins and the 3DS's lighting unit work in (G2 L4-3). It comes after `time` so the fields
// before it keep their offsets; HLSL starts a matrix on a whole row, so it sits at 80, not 68.
@(rodata)
FRAME_FIELDS := [?]Engine_Field{{"view_projection", "matrix[4,4]f32"}, {"time", "f32"}, {"view", "matrix[4,4]f32"}}

// `shininess` and `specular_strength` are the part's material, which the light built-ins read (G2 L3). They sit in
// the row `alpha_cutoff` already starts. `normal_scale` (how far the normal texture leans the normal, 0 for a part with
// none) fills that row's last float, and `emissive` is the light the part gives off, linear, which light_emissive
// reads; both PC only for now, so the PC's block is 128 bytes and the handhelds' stays 112.
@(rodata)
RENDER_FIELDS := [?]Engine_Field {
	{"model", "matrix[4,4]f32"},
	{"tint", "[4]f32"},
	{"uv_rectangle", "[4]f32"},
	{"alpha_cutoff", "f32"},
	{"shininess", "f32"},
	{"specular_strength", "f32"},
	{"normal_scale", "f32"}, // PC only: RENDER_PC_ONLY_FIELDS
	{"emissive", "[4]f32"}, // PC only
	{"fade", "f32"}, // PC only: how much of the draw the screen-door pattern leaves out, 0 none and 1 all (is_faded)
}

// How many of RENDER_FIELDS, at its end, only the PC's block has: read only by PC built-ins (light_normal_map,
// light_emissive and is_faded), so the handhelds' shaders stay as they were
RENDER_PC_ONLY_FIELDS :: 3

/*
	The lights block a shader may declare (G2 L5), the same one the light built-ins read: directions towards each
	light in eye space, and its colours, a row per slot; an empty slot is all zeros (lighting.odin). PC's block also
	ends with `lights_count`, which isn't here: the PICA has no integers (MBS-E9), so a loop meant for every target
	runs to LIGHT_SLOT_COUNT, and an empty slot adds nothing. The block must be named `lights`, since the built-ins'
	code and the runtimes use the names `lights_<field>`.
*/
@(rodata)
LIGHTS_FIELDS := [?]Engine_Field {
	{"ambient", "[4]f32"},
	{"direction", "[LIGHT_SLOT_COUNT][4]f32"},
	{"diffuse", "[LIGHT_SLOT_COUNT][4]f32"},
	{"specular", "[LIGHT_SLOT_COUNT][4]f32"},
	{"position", "[LIGHT_SLOT_COUNT][4]f32"},
	{"cone", "[LIGHT_SLOT_COUNT][4]f32"},
	// The scene's finish rows (LIGHT_SCENE_NAMES), filled on PC and the Vita; the 3DS fills ground and up for its per-vertex hemisphere, and fogs in hardware
	{"ground", "[4]f32"},
	{"up", "[4]f32"},
	{"fog_color", "[4]f32"},
	{"fog_range", "[4]f32"},
}

/*
	The joint palette of a skinned draw (G6): a skin matrix is an affine 3 x 4, so only its three rows are kept, and the
	block is three arrays of rows, one row per joint in each. Row arrays rather than one array indexed `joint * 3 + row`,
	because the 3DS's vertex unit indexes with an address register it loads from a vertex attribute and has no integer
	maths to scale it with (MBS-E9). A block named `skin`, like `lights`: the runtimes find `skin_row0`, ...
*/
@(rodata)
SKIN_FIELDS := [?]Engine_Field{{"row0", "[JOINT_SLOT_COUNT][4]f32"}, {"row1", "[JOINT_SLOT_COUNT][4]f32"}, {"row2", "[JOINT_SLOT_COUNT][4]f32"}}

// get_engine_fields is an engine block's fields on `target` in the engine's order; a game's own uniforms have none.
get_engine_fields :: proc(kind: Uniform_Kind, target: Target) -> []Engine_Field {
	switch kind {
	case .FRAME:
		return FRAME_FIELDS[:]
	case .RENDER:
		if target == .PC do return RENDER_FIELDS[:]
		return RENDER_FIELDS[:len(RENDER_FIELDS) - RENDER_PC_ONLY_FIELDS]
	case .LIGHTS:
		return LIGHTS_FIELDS[:]
	case .SKIN:
		return SKIN_FIELDS[:]
	case .GAME:
	}
	return nil
}

// get_engine_block_name is what the engine calls a block, which is how messages name it: `frame`, `render`, `lights`.
get_engine_block_name :: proc(kind: Uniform_Kind) -> string {
	switch kind {
	case .FRAME:
		return "frame"
	case .RENDER:
		return "render"
	case .LIGHTS:
		return "lights"
	case .SKIN:
		return "skin"
	case .GAME:
	}
	return ""
}

// The vertex attributes the engine's mesh format has: `normal` is a Lit_Vertex's (G2 L4); `joints` and `weights` a
// Skinned_Vertex's (G6), four bytes each: joints as 0..255 whole numbers, weights as 0..1 on PC and the Vita and as 0..255 on the 3DS.
@(rodata)
VERTEX_ATTRIBUTES := [?]string{"position", "texcoord", "color", "normal", "joints", "weights"}

// What an instanced draw hands each copy rather than each vertex: the model matrix's four columns, a tint and a uv rectangle,
// read from a second vertex stream the engine steps once an instance. PC only: the handhelds draw each copy on its own
@(rodata)
INSTANCE_ATTRIBUTES := [?]string{"instance_model_x", "instance_model_y", "instance_model_z", "instance_model_w", "instance_tint", "instance_uv_rectangle"}

// The names a vertex stage can write for the fragment stage (part 1, section 4, "Varyings").
@(rodata)
VARYING_OUTPUTS := [?]string{"position", "color", "texcoord0", "texcoord1", "texcoord2", "normalquat", "view"}

/*
	Names that exist before the shader declares anything. LIGHT_SLOT_COUNT is a constant whose value is the target's
	(get_max_lights: 8 on the handhelds, 64 on PC), so one shader sizes and loops over the lights block on every
	target. Not MAX_LIGHTS: in the engine that is 8 on every target, PC included, and one name meaning two numbers
	would be read wrong
*/
@(rodata)
PREDECLARED_NAMES := [?]string{"TARGET", "Target", "Texture2D", "LIGHT_SLOT_COUNT", "JOINT_SLOT_COUNT"}

// type_key writes a type the way the engine tables do, with the spaces taken out, so `matrix[4, 4]f32` and
// `matrix[4,4]f32` compare equal.
type_key :: proc(text: string, allocator := context.allocator) -> string {
	builder := strings.builder_make(allocator)
	for character in transmute([]u8)text {
		if character != ' ' && character != '\t' && character != '\r' && character != '\n' {
			strings.write_byte(&builder, character)
		}
	}
	return strings.to_string(builder)
}

// suggest_name finds the candidate closest to `name`, when one is close enough to be a likely typing mistake.
suggest_name :: proc(name: string, candidates: []string) -> (suggestion: string, found: bool) {
	best := 3 // a name must be within two edits
	for candidate in candidates {
		distance := edit_distance(name, candidate)
		if distance < best {
			best = distance
			suggestion = candidate
			found = true
		}
	}
	return
}

// edit_distance is the number of single-letter changes (add, remove, swap one) between two words.
@(private = "file")
edit_distance :: proc(a, b: string) -> int {
	if len(a) == 0 {
		return len(b)
	}
	if len(b) == 0 {
		return len(a)
	}
	previous := make([]int, len(b) + 1, context.temp_allocator)
	current := make([]int, len(b) + 1, context.temp_allocator)
	for j in 0 ..= len(b) {
		previous[j] = j
	}
	for i in 1 ..= len(a) {
		current[0] = i
		for j in 1 ..= len(b) {
			cost := 0 if a[i - 1] == b[j - 1] else 1
			current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
		}
		previous, current = current, previous
	}
	return previous[len(b)]
}

// display_type turns an engine type key back into the way a shader writes it: `matrix[4,4]f32` to `matrix[4, 4]f32`.
display_type :: proc(key: string) -> string {
	result, _ := strings.replace_all(key, ",", ", ")
	return result
}
