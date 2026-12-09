#+build freestanding arm32

package matchbox

/*
	Game shader textures (3DS and Vita)
	===================================
	Declared so a game written for PC builds on a handheld and the first call says why it stops, as the skybox does
	(skybox_handheld_freestanding_arm32.odin)
*/

set_shader_texture :: proc(name: string, texture: Texture, shader := Shader{}) {
	panic("set_shader_texture is PC only for now")
}
