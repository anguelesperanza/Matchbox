package matchbox

/*
	Sprite
	======
	A textured quad in world space.
	Position is in world units with +Y up
	z is the layer -- Drawn through the same queue as meshes.
*/

import "core:math/linalg"

/*
	How a sprite moves and collides, kept apart from how it looks. Matchbox never
	moves a sprite: the game does, and only the collision procedures (collision.odin)
	read anything here. Embedded in Sprite with `using`, so `sprite.velocity` still
	works and `sprite.body` hands the whole group around
*/
Body :: struct {
	velocity:f32,
	jump_force:f32,
	is_on_ground:bool,

	// Pulls the collision box in from the picture's edges: {left, top, right, bottom},
	// in the image's own pixels so it scales with the sprite. Per side, because art
	// rarely fills its frame evenly -- a character with a hat wants the top pulled in
	// further than the feet. Mirrored with `flip_x`. See calculate_sprite_collision_bounds
	bounding_box_padding:[4]f32,
}

Sprite :: struct {
	using body:Body,
	texture:Texture,
	position:[3]f32,
	rotation:f32, // radians, counter-clockwise about Z
	scale:[2]f32,
	tint:[4]f32,
	pivot:[2]f32, // the point of the image that sits at `position`: {0,0} bottom left, {1,1} top right
	flip_x:bool,
	flip_y:bool,
	pixels_per_unit:f32, // how many image pixels make one world unit
	frame:int, // which frame of the texture to show (see the texture's .meta file). 0 for a plain image
	source:[4]f32, // x, y, width, height in pixels from the image's top left. All zero = use `frame`
	is_alive:bool, // the game's own flag, true from create_sprite; Matchbox never reads it, so a dead sprite still draws until the game stops drawing it
}

// For additive, multiply or premultiplied sprites, set_blend_mode around the draw (render.odin); CUTOUT's alpha test still applies
Sprite_Mode :: enum {
	CUTOUT, // anything under 50% alpha is discarded
	BLENDED, // smooth see-through sorted by z
}

/*Makes a sprite from a texture or from an image file's name: `create_sprite(texture)` or `create_sprite("player.png")`*/
create_sprite :: proc{create_sprite_from_texture, create_sprite_from_file}

/*`pixels_per_unit` of 0 uses the texture's own (from its .meta file, or 1 without one)*/
create_sprite_from_texture :: proc(texture:Texture, position:[3]f32 = {}, pixels_per_unit:f32 = 0) -> Sprite {
	return Sprite {
		texture = texture,
		position = position,
		scale = {1, 1},
		tint = {1, 1, 1, 1},
		pivot = {0.5, 0.5},
		pixels_per_unit = pixels_per_unit if pixels_per_unit > 0 else texture.pixels_per_unit,
		is_alive = true,
	}
}

/*Loads the texture with load_texture and makes the sprite from it; destroy_sprite frees the texture, as for any sprite*/
create_sprite_from_file :: proc(filename:string, position:[3]f32 = {}, pixels_per_unit:f32 = 0, filter:Filter_Mode = .LINEAR) -> Sprite {
	return create_sprite_from_texture(load_texture(filename, filter), position, pixels_per_unit)
}

// The part of the image a sprite shows, in pixels {x, y, width, height}: `source` if set, else its frame
@(private)
calculate_sprite_source :: proc(sprite:Sprite) -> [4]f32 {
	if sprite.source[2] > 0 && sprite.source[3] > 0 {
		return sprite.source
	}
	return calculate_texture_frame_rectangle(sprite.texture, sprite.frame)
}

/*The rectangle a sprite covers, in world units: `min` bottom left, `max` top right. Pair it
with `is_point_in_rectangle` to find out whether the mouse is over a sprite.

Rotation is not counted: a rotated sprite gets the rectangle it would have unrotated.
Pixel snapping is not either, so the edges can be up to half a screen pixel off*/
calculate_sprite_bounds :: proc(sprite:Sprite) -> (min, max:[2]f32) {
	source := calculate_sprite_source(sprite)
	size := [2]f32{source[2], source[3]} / sprite.pixels_per_unit * sprite.scale

	min = {sprite.position.x - sprite.pivot.x * size.x, sprite.position.y - sprite.pivot.y * size.y}
	max = min + size
	return
}

// A sprite's `source` as 0..1 texture coordinates {u0, v0, u1, v1}, flips included. v = 0 is the top of the image
@(private)
calculate_sprite_uv_rectangle :: proc(sprite:Sprite, source:[4]f32) -> [4]f32 {
	u0 := source[0] / f32(sprite.texture.width)
	v0 := source[1] / f32(sprite.texture.height)
	u1 := (source[0] + source[2]) / f32(sprite.texture.width)
	v1 := (source[1] + source[3]) / f32(sprite.texture.height)

	// Flipping is just reading the region backwards
	if sprite.flip_x == true do u0, u1 = u1, u0
	if sprite.flip_y == true do v0, v1 = v1, v0
	return {u0, v0, u1, v1}
}

// How a Sprite_Mode is queued: cut-outs are opaque with an alpha test, blended ones blend with none
@(private)
calculate_sprite_blend :: proc(mode:Sprite_Mode) -> (blend:Blend_Mode, alpha_cutoff:f32) {
	if mode == .BLENDED do return .ALPHA, 0
	return .NONE, 0.5
}

/*Queues a sprite to be drawn at camera_end. Sprites are see-through by default*/
render_sprite :: proc(sprite:Sprite, mode:Sprite_Mode = .CUTOUT) {
	ensure(sprite.texture.width > 0, "Sprite has no texture") // not `view`: that is only the PC's
	ensure(sprite.pixels_per_unit > 0, "Sprite pixels_per_unit must be above zero")

	// Which part of the image to show, in pixels
	source := calculate_sprite_source(sprite)

	// World size: pixels -> units, then the user's scale
	size := [2]f32{source[2], source[3]} / sprite.pixels_per_unit * sprite.scale

	model:matrix[4, 4]f32
	if mbi.pixel_scale > 0 && sprite.rotation == 0 {
		// Pixel snapping: put the four edges on whole screen pixels. Rotated sprites are left as they are. Built only
		// here, not over a matrix made first and thrown away: a matrix costs the handhelds more than the rest of a sprite
		left := calculate_snapped_to_pixel(sprite.position.x - sprite.pivot.x * size.x, mbi.pixel_scale)
		right := calculate_snapped_to_pixel(sprite.position.x + (1 - sprite.pivot.x) * size.x, mbi.pixel_scale)
		bottom := calculate_snapped_to_pixel(sprite.position.y - sprite.pivot.y * size.y, mbi.pixel_scale)
		top := calculate_snapped_to_pixel(sprite.position.y + (1 - sprite.pivot.y) * size.y, mbi.pixel_scale)

		centre := [3]f32{(left + right) * 0.5, (bottom + top) * 0.5, sprite.position.z}
		model = calculate_model_matrix(centre, linalg.QUATERNIONF32_IDENTITY, {right - left, top - bottom, 1})
	} else {
		// The shared quad is 1x1 and centred on its origin. Shift it so the pivot
		// is at the origin, then scale, rotate and move. Rotation turns about the pivot
		rotation := calculate_rotation_axis_angle({0, 0, 1}, sprite.rotation)
		model = calculate_model_matrix_offset(calculate_model_matrix(sprite.position, rotation, {size.x, size.y, 1}), {0.5 - sprite.pivot.x, 0.5 - sprite.pivot.y, 0})
	}

	if is_quad_outside_view(model) do return

	uv_rectangle := calculate_sprite_uv_rectangle(sprite, source)
	blend, alpha_cutoff := calculate_sprite_blend(mode)

	queue_render(mbi.sprite_mesh, model, sprite.tint, blend, .NONE, sprite.texture, uv_rectangle, alpha_cutoff)
}

/*Destroys the sprite -- calls destory_texture under the hood as sprite as the texture*/
destroy_sprite :: proc(sprite:Sprite) {
	destroy_texture(sprite.texture)
}

/*
	Draws `texture` filling a rectangle of `size` world units, whatever the texture's size, placed like render_rectangle
	(`pivot` at `position`, z the layer): for putting a render target (a 3D viewport) or an icon into a panel. `source` is the part of the texture to show as
	{u0, v0, u1, v1}, where v = 0 is the top of the image, so a part can be cut out or, reversed, flipped. A `tint` with
	alpha below 1 blends. Unlike render_sprite its size comes from the rectangle, not from pixels and a scale
*/
render_texture_rectangle :: proc(texture:Texture, position:[3]f32, size:[2]f32, tint:[4]f32 = {1, 1, 1, 1}, source:[4]f32 = {0, 0, 1, 1}, pivot:[2]f32 = {0.5, 0.5}) {
	ensure(texture.width > 0, "render_texture_rectangle needs a texture")
	if size.x <= 0 || size.y <= 0 do return

	centre := position + {(0.5 - pivot.x) * size.x, (0.5 - pivot.y) * size.y, 0}
	model := calculate_model_matrix(centre, linalg.QUATERNIONF32_IDENTITY, {size.x, size.y, 1})
	queue_render(mbi.sprite_mesh, model, tint, shape_blend(tint), .NONE, texture, source, 0)
}

/*
	A texture stretched over a rectangle of `size`, placed like render_rectangle (`pivot` at `position`), with its border
	kept at its own size, for UI panels and buttons: the four corners are drawn unscaled, the four edges stretch along their length only and
	the middle stretches both ways. Raylib's DrawTextureNPatch.

	`borders` is how much of each side is border, {left, top, right, bottom} in the texture's pixels (the order of a
	sprite's bounding_box_padding). `source` is the part of the texture to use, {x, y, width, height} in pixels from its top
	left, for a panel in an atlas; all zero is the whole texture. Pixels, not render_texture_rectangle's uvs, because the
	borders are counted in pixels and the two have to agree. A border is `pixels_per_unit` texture pixels a world unit (0
	takes the texture's own, 1 without a .meta), so under a screen camera one unit a pixel, a corner is drawn pixel for
	pixel. A rectangle too small for both borders shrinks them in proportion rather than turning the middle inside out.

	`.BLENDED` by default, unlike a sprite, because a panel's edge is usually soft (a rounded corner, a shadow) and a
	cut-out would make it jagged
*/
render_texture_nine_slice :: proc(texture:Texture, position:[3]f32, size:[2]f32, borders:[4]f32, tint:[4]f32 = {1, 1, 1, 1}, source:[4]f32 = {}, pixels_per_unit:f32 = 0, mode:Sprite_Mode = .BLENDED, pivot:[2]f32 = {0.5, 0.5}) {
	ensure(texture.width > 0, "render_texture_nine_slice needs a texture")
	if size.x <= 0 || size.y <= 0 do return
	min := [2]f32{position.x, position.y} - pivot * size
	max := min + size
	z := position.z
	region := source if source[2] > 0 && source[3] > 0 else [4]f32{0, 0, f32(texture.width), f32(texture.height)}
	units_per_pixel := 1 / (pixels_per_unit if pixels_per_unit > 0 else (texture.pixels_per_unit if texture.pixels_per_unit > 0 else 1))

	// The borders in world units, shrunk together when the two on one axis would overlap
	left, top, right, bottom := borders[0] * units_per_pixel, borders[1] * units_per_pixel, borders[2] * units_per_pixel, borders[3] * units_per_pixel
	if left + right > size.x {
		shrink := size.x / (left + right)
		left, right = left * shrink, right * shrink
	}
	if top + bottom > size.y {
		shrink := size.y / (top + bottom)
		top, bottom = top * shrink, bottom * shrink
	}

	// Edges across (x) left to right and down (y) top to bottom, the order the texture's own pixels run
	across := [4]f32{min.x, min.x + left, max.x - right, max.x}
	down := [4]f32{max.y, max.y - top, min.y + bottom, min.y}
	if mbi.pixel_scale > 0 {
		// On whole screen pixels, as render_sprite does, so a corner is not smeared over a pixel boundary. Neighbours
		// share each snapped edge, so the pieces still meet
		for &edge in across do edge = calculate_snapped_to_pixel(edge, mbi.pixel_scale)
		for &edge in down do edge = calculate_snapped_to_pixel(edge, mbi.pixel_scale)
	}
	texture_size := [2]f32{f32(texture.width), f32(texture.height)}
	u := [4]f32{region[0], region[0] + borders[0], region[0] + region[2] - borders[2], region[0] + region[2]} / texture_size.x
	v := [4]f32{region[1], region[1] + borders[1], region[1] + region[3] - borders[3], region[1] + region[3]} / texture_size.y

	blend, alpha_cutoff := calculate_sprite_blend(mode)
	for row in 0 ..< 3 {
		for column in 0 ..< 3 {
			width, height := across[column + 1] - across[column], down[row] - down[row + 1]
			if width <= 0 || height <= 0 do continue // a border of 0, or squeezed out
			centre := [3]f32{(across[column] + across[column + 1]) * 0.5, (down[row] + down[row + 1]) * 0.5, z}
			model := calculate_model_matrix(centre, linalg.QUATERNIONF32_IDENTITY, {width, height, 1})
			queue_render(mbi.sprite_mesh, model, tint, blend, .NONE, texture, {u[column], v[row], u[column + 1], v[row + 1]}, alpha_cutoff)
		}
	}
}

// calculate_position_from_array :: proc()
