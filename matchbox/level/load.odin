package level

/*
	Loading and saving
	------------------
	A level on disk is JSON (`marshal_level`, `unmarshal_level`). Loading one
	for use also loads its models and works out where everything is; saving
	one writes the file safely, on PC only (load_windows.odin).
*/

import "core:encoding/json"
import "core:strings"

import mb ".."

// Whatever stopped a level loading or saving: a file that could not be read
// or written, or text that was not a level.
Level_Error :: union #shared_nil {
	json.Unmarshal_Error,
	json.Marshal_Error,
	Level_File_Error,
}

// A file that could not be read or written. Not `core:os`'s error, which the handhelds do not have; save_level logs that one
Level_File_Error :: enum {
	NONE,
	NOT_READ,
	NOT_WRITTEN,
}

/*
	Reads a level file, loads every model and the sky it names, and works out
	where everything is -- ready to draw.

	What was read but could not be used -- an unknown enum name, a repaired
	parent, a model file that is not there -- is **logged, not returned**: the
	level loads, with the loss written down. The editor, which wants to show
	those, calls `unmarshal_level` and `load_level_models` itself.

	The file is read through Matchbox, so the same call works on every target. A path from
	the project root, `assets/levels/x.json`, is read from the folder the build packed it into
	on a handheld (`romfs:/levels/`, `app0:/assets/levels/`) and as it is on PC; any other path
	is read as it is. A model path is looked for in Matchbox's `models/` asset folder; a
	leading `assets/models/` in the saved path (the editor writes paths from the project root)
	is dropped first.

	`destroy_level` when finished; it releases the models too.
*/
load_level :: proc(path: string, allocator := context.allocator) -> (level: Level, err: Level_Error) {
	file_path := build_level_file_path(path, context.temp_allocator)
	data, read_ok := mb.read_file_bytes(file_path, allocator)
	if read_ok == false {
		log_message(.Warning, "could not read the level file %q", file_path)
		return {}, .NOT_READ
	}
	defer delete(data, allocator)

	problems: [dynamic]string
	unmarshal_err: json.Unmarshal_Error
	level, problems, unmarshal_err = unmarshal_level(data, allocator)
	if unmarshal_err != nil do return {}, unmarshal_err
	defer destroy_problems(problems)

	for problem in problems do log_message(.Warning, "%s: %s", path, problem)

	load_level_models(&level)
	load_level_sky(&level)
	update_level(&level)
	return level, nil
}

/*
	Loads every model the level names that is not loaded yet, once per path,
	and points each model component at its model. Returns how many components
	are left without one.

	**A `primitive:` path is built rather than read** (primitive.odin): a cube,
	a sphere, a cylinder or a plane with no file behind it. It goes into the
	same asset table under the same rules, so a level of two hundred blocked-out
	cubes builds one mesh.

	A path that fails is logged once and remembered as failed, so it is not
	tried again on the next call; its entities are drawn as wire boxes and keep
	their path, so saving the level does not lose the reference. `load_level`
	calls this; the editor calls it again after an entity with a new path is
	added.
*/
load_level_models :: proc(level: ^Level) -> (missing: int) {
	allocator := level_allocator(level)
	rt := &level.runtime
	if rt.models == nil do rt.models = make(map[string]^mb.Model, allocator)

	for &entity in level.entities {
		component, has_model := &entity.model.?
		if !has_model do continue

		loaded, tried := rt.models[component.path]
		if !tried {
			model, loaded_ok := build_model(component.path)
			if loaded_ok {
				loaded = new_clone(model, allocator)
			} else {
				log_message(.Warning, "could not load model %q; entities using it are drawn as red boxes", component.path)
			}
			rt.models[strings.clone(component.path, allocator)] = loaded
		}

		component.model = loaded
		if loaded == nil do missing += 1
	}

	return missing
}

// A model path as a model: a generated primitive, or a file.
@(private)
build_model :: proc(path: string) -> (model: mb.Model, ok: bool) {
	if is_primitive_path(path) {
		// A prefixed name this build does not know comes back `NONE`, and
		// `create_primitive_model` fails on it -- so a newer editor's primitive
		// is a missing model here rather than the wrong shape.
		return create_primitive_model(get_primitive_from_path(path))
	}
	// The editor saves paths from the project root; Matchbox looks inside the asset folder's models/
	name := strings.trim_prefix(path, MODEL_PATH_PREFIX)
	return mb.load_model_checked(name)
}

// What the editor writes in front of every model path, which Matchbox's model lookup supplies itself
@(private)
MODEL_PATH_PREFIX :: "assets/models/"

// Where a level path is on this target. The handhelds' builds pack assets/levels into their own folder, the way get_asset finds a model's packed copy
@(private)
build_level_file_path :: proc(path: string, allocator := context.allocator) -> string {
	LEVEL_PATH_PREFIX :: "assets/levels/"
	when ODIN_OS == .Windows {
		// PC reads the project's own folders, and init may not have run (a tool, a test), which would leave mbi.asset_path empty
		return path
	} else {
		if !strings.has_prefix(path, LEVEL_PATH_PREFIX) do return path
		joined, _ := strings.concatenate({mb.mbi.asset_path, "levels/", path[len(LEVEL_PATH_PREFIX):]}, allocator)
		return joined
	}
}
