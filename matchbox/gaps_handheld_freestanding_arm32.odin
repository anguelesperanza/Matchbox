#+build freestanding arm32

package matchbox

import "core:log"
import "core:strings"

/*What the handhelds cannot do yet: each is declared, does the nearest thing and logs one warning on its first use (parity_plan.md P-D2)*/
@(private)
Target_Gap :: enum {
	SKYBOX,      // P6 draws one; until then the checked loaders answer not-ok
	ASSET_NAMES, // P7 lists romfs and app0:; until then the list is empty
	LINE_MESH,   // P3 draws lines as quads; until then the mesh is empty and draws nothing
	GLTF,        // never: the build packs glTF into .mbm, and the consoles read only that
}

/*Once a run rather than once a call, so a game that asks every frame leaves one line rather than a log full of them*/
@(private)
warn_target_gap :: proc(gap:Target_Gap, message:string) {
	if gap in mbi.warned_gaps do return
	mbi.warned_gaps += {gap}
	log.warn(message)
}

/*Empty, and warns once: P7 lists romfs on the 3DS and app0: on the Vita. The same signature as PC's*/
get_asset_names :: proc(asset_type:Asset_Type, extensions:[]string = {}, allocator := context.temp_allocator) -> []string {
	warn_target_gap(.ASSET_NAMES, "get_asset_names lists nothing on this target yet (parity_plan.md P7)")
	return {}
}

/*An empty mesh, which draws nothing, and warns once: drawn as a list of indices for triangles, a line list would be stray triangles (P3)*/
create_line_mesh :: proc(vertices:[]Vertex, indices:[]u16) -> (mesh:Mesh) {
	warn_target_gap(.LINE_MESH, "create_line_mesh draws nothing on this target yet (parity_plan.md P3)")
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
