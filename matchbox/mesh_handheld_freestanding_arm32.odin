#+build freestanding arm32

package matchbox

/*
	Mesh entry points the PC has more of (3DS and Vita)
	====================================================
	Both handhelds draw with u16 indices, so a mesh given u32 ones is narrowed when every index fits and stops otherwise; the
	groups match the PC's, so a game passing either compiles everywhere. update_mesh and update_texture stop with a message, as
	the skybox does: declared, a PC game builds for a handheld and says why at the first call rather than at a missing name
*/

create_mesh :: proc{create_mesh_u16, create_mesh_u32, create_cube_mesh}
create_lit_mesh :: proc{create_lit_mesh_u16, create_lit_mesh_u32}
create_skinned_mesh :: proc{create_skinned_mesh_u16, create_skinned_mesh_u32}

create_mesh_u32 :: proc(vertices:[]Vertex, indices:[]u32) -> (mesh:Mesh) {
	return create_mesh_u16(vertices, narrow_mesh_indices(indices))
}

create_lit_mesh_u32 :: proc(vertices:[]Lit_Vertex, indices:[]u32) -> (mesh:Mesh) {
	return create_lit_mesh_u16(vertices, narrow_mesh_indices(indices))
}

create_skinned_mesh_u32 :: proc(vertices:[]Skinned_Vertex, indices:[]u32) -> (mesh:Mesh) {
	return create_skinned_mesh_u16(vertices, narrow_mesh_indices(indices))
}

/*The indices as u16, in the temp allocator; stops if one does not fit*/
@(private = "file")
narrow_mesh_indices :: proc(indices:[]u32) -> []u16 {
	narrow := make([]u16, len(indices), context.temp_allocator)
	for index, at in indices {
		ensure(index <= 65535, "A mesh past 65536 vertices is PC only: the handhelds draw with u16 indices")
		narrow[at] = u16(index)
	}
	return narrow
}

update_mesh :: proc(mesh:^Mesh, vertices:[]$V, indices:[]$I) where (V == Vertex || V == Lit_Vertex || V == Skinned_Vertex) && (I == u16 || I == u32) {
	panic("update_mesh is PC only for now")
}

update_texture :: proc(texture:Texture, pixels:rawptr, region:[4]i32 = {}) {
	panic("update_texture is PC only for now")
}
