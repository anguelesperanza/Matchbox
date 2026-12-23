#+build freestanding arm32

package matchbox

import "core:strings"

/*What the handhelds cannot do yet: each is declared, does the nearest thing and logs one warning on its first use, so a game written against the API always compiles and no gap is silent*/
@(private)
Target_Gap :: enum {
	SKYBOX,      // P6 draws one; until then the checked loaders answer not-ok
	ASSET_NAMES, // P7 lists romfs and app0:; until then the list is empty
	GLTF,        // never: the build packs glTF into .mbm, and the consoles read only that
	AMBIENT_VOLUMES, // PC only for now: the handhelds' blocks end before the volumes
	AMBIENT_OCCLUSION, // PC only for now: it needs a depth prepass and two screen passes, a cost not yet measured on either handheld
	MODEL_PATH,  // the build packs only assets/models, so a model elsewhere was never put on the console
	AREA_LIGHTS, // a point light at the centre: the 3DS's light unit has none; the Vita could in shader code, which waits on a hardware cost measurement
	SHADOWS,     // drawn unshadowed: an open hardware-cost question on the Vita, hard on the 3DS
	TONEMAP,     // the 3DS: clamped, as NONE; its TexEnv stages have no curve, only sums and products of bytes
	FOG,         // the 3DS: its fog unit reads depth along the view, not distance from the eye, and blends colours as written rather than decoded
	HEMISPHERE,  // the 3DS per pixel: the hemisphere's middle, as its lighting unit has one ambient; per vertex has the hemisphere
	RENDER_TARGET_FORMAT, // PC only for now: an RGBA16F target is drawn RGBA8, so values above 1 clamp
	DEPTH_TEXTURE, // PC only for now: a target's depth stays the GPU's own, with no texture to sample it through
	NORMAL_MAP,  // PC only for now: lit by the mesh's own normals; the 3DS's light unit reads the interpolated normal, and the Vita waits on a cost measurement
	LIGHT_RANGE, // PC only for now: the fixed curve; the 3DS's one DA table serves every light, and the Vita waits on the rendering API settling
	VOLUMETRIC,  // PC only for now: a march through the shadow atlas per lit pixel, which neither handheld has the shadows or the time for
	FADE, // PC only for now: the screen-door discard is a fragment-stage branch the 3DS's TEV cannot make
	POST_PROCESSING, // PC only for now: bloom's extra full-screen passes have not been measured against either handheld's frame
	AUDIO, // silent: NDSP and SceAudioOut are not written yet (#150, #151)
}

/*Once a run rather than once a call, so a game that asks every frame leaves one line rather than a log full of them*/
@(private)
warn_target_gap :: proc(gap:Target_Gap, message:string) {
	if gap in mbi.warned_gaps do return
	mbi.warned_gaps += {gap}
	log_message(.Warning, "%s", message)
}

/*Empty, and warns once: P7 lists romfs on the 3DS and app0: on the Vita. The same signature as PC's*/
get_asset_names :: proc(asset_type:Asset_Type, extensions:[]string = {}, allocator := context.temp_allocator) -> []string {
	warn_target_gap(.ASSET_NAMES, "get_asset_names lists nothing on this target yet")
	return {}
}

/*Not-ok and warns once: the handhelds read the .mbm the build packed (load_model), never glTF, and parsing it here would carry cgltf onto both consoles*/
read_gltf_model :: proc(path:string, joint_limit:int = 0) -> (data:Model_Data, ok:bool) {
	warn_target_gap(.GLTF, "read_gltf_model does nothing on this target: load_model reads the build's packed .mbm instead")
	return {}, false
}

/*The packed file get_asset names, if it is there; the caller deletes `path`, as on PC. The build has already put the target's own copy first*/
find_asset :: proc(filename:string, asset_type:Asset_Type) -> (path:string, found:bool) {
	buffer:[256]u8
	packed, fits := get_asset(buffer[:], filename, asset_type)
	if fits == false || file_exists(packed) == false do return "", false
	return strings.clone(string(packed)), true
}

/*Not-ok and warns once: the build packs the models in assets/models (load_model); one at another path is not on the console*/
load_model_from_path_checked :: proc(path:string, filter:Filter_Mode = .POINT) -> (model:Model, ok:bool) {
	warn_target_gap(.MODEL_PATH, "load_model_from_path does nothing on this target: only assets/models is packed, so use load_model")
	return {}, false
}

/*Stops, as load_model does for a model that is not there: see load_model_from_path_checked*/
load_model_from_path :: proc(path:string, filter:Filter_Mode = .POINT) -> (model:Model) {
	ok:bool
	model, ok = load_model_from_path_checked(path, filter)
	if ok == false do panic("Failed to load model")
	return
}
