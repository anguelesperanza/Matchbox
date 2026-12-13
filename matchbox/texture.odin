package matchbox

/*
	Texture
	=======
	What a texture is on every target. The GPU objects differ per console and live in
	`Backend_Texture` (backend_<target>.odin), embedded with `using`; loading and
	destroying are each backend's (texture_<target>.odin).
*/

Filter_Mode :: enum {
	POINT, // blocky -- like pixel art
	LINEAR, // smooth blending -- like photos and 3D
}

/*What a texture does past its edges, uvs below 0 or above 1. Read when it is drawn, so it can be changed any time*/
Wrap_Mode :: enum {
	CLAMP, // the edge pixels carry on: a sprite sheet's frame never bleeds into the next
	REPEAT, // the picture tiles, like wallpaper
}

Texture :: struct {
	using backend:Backend_Texture, // the GPU objects, which differ per target
	filter:Filter_Mode,
	wrap:Wrap_Mode, // set it on the texture: `paper.wrap = .REPEAT`. The 3DS and Vita clamp whatever it says, for now
	mip_count:i32, // how many sizes it has on the GPU: 1 without mipmaps, 0 on the 3DS and Vita, which make none yet
	linear:bool, // made with `linear`: numbers such as a normal map's, sampled as stored rather than decoded from sRGB (PC)
	width:i32,
	height:i32,

	// From the optional .meta file next to the image (see texture_meta.odin)
	pixels_per_unit:f32, // image pixels per world unit. Sprites use it as their default
	source_pixels_per_unit:f32, // the full-size sheet's ppu when this is a target's smaller copy, else 0 (texture_meta.odin)
	columns:i32, // frames across
	rows:i32, // frames down
	frame_count:i32,
	spacing:i32, // pixels between neighbouring frames
	margin:i32, // pixels between the outer frames and the image's edges

	// For an image with no .meta file: a best guess at its frames, worked out from
	// its pixels when it is loaded, since they are gone from the CPU after that.
	// create_animation_clip uses it; plain drawing never does (see
	// calculate_guessed_texture_meta). All zero when there was a .meta file.
	guessed_meta:Texture_Meta,
}

/*The pixel rectangle {x, y, width, height} of one frame. Frame 0 is the top left,
then left to right, then down*/
calculate_texture_frame_rectangle :: proc(texture:Texture, frame:int) -> [4]f32 {
	ensure(frame >= 0 && frame < int(texture.frame_count), "Texture frame is out of range")

	frame_width := (texture.width - 2 * texture.margin - (texture.columns - 1) * texture.spacing) / texture.columns
	frame_height := (texture.height - 2 * texture.margin - (texture.rows - 1) * texture.spacing) / texture.rows
	column := i32(frame) % texture.columns
	row := i32(frame) / texture.columns
	x := texture.margin + column * (frame_width + texture.spacing)
	y := texture.margin + row * (frame_height + texture.spacing)

	return {f32(x), f32(y), f32(frame_width), f32(frame_height)}
}

/*A pixel rectangle {x, y, width, height} of the texture as the uv_rectangle render_mesh takes: left, top, right, bottom, 0..1*/
calculate_texture_uv_rectangle :: proc(texture:Texture, pixel_rectangle:[4]f32) -> [4]f32 {
	ensure(texture.width > 0 && texture.height > 0, "The texture has no size")
	size := [2]f32{f32(texture.width), f32(texture.height)}
	return {
		pixel_rectangle[0] / size.x,
		pixel_rectangle[1] / size.y,
		(pixel_rectangle[0] + pixel_rectangle[2]) / size.x,
		(pixel_rectangle[1] + pixel_rectangle[3]) / size.y,
	}
}
