package matchbox


import "core:math"
import "core:math/linalg"


/*
	Camera
	=======
	This file contains data related to the camera for Matchbox.
	It's shared by all targets and has no GPU specific code

	This cmaera is right-handed, +Y for up and looks down on -Z

	2D games will use the orothgraphic projection whereas 3D games
	will use the perspective one
*/


Projection :: enum {
	PERSPECTIVE,
	ORTHOGRAPHIC,
}

Camera :: struct {
	position:[3]f32,
	target:[3]f32,
	up:[3]f32,
	fov_y:f32,
	view_height:f32,
	zoom:f32,
	pixel_snap:bool, // only for orthographic view

	// orthographic
	near:f32,
	far:f32,
	projection:Projection,

	// HUD
	screen:bool,
}


/*How many world units tall the view is, after zoom*/
calculate_camera_view_height :: proc(camera:Camera) -> f32 {
	if camera.zoom > 0 do return camera.view_height / camera.zoom
	return camera.view_height
}

/*Moves the world opposite to the camera*/
calculate_camera_view_matrix :: proc(camera:Camera) -> matrix[4,4]f32 {
	return linalg.matrix4_look_at_f32(camera.position, camera.target, camera.up)
}

/*The projection in OpenGL clip space (depth -1..1). A backend with another depth range adapts it*/
calculate_camera_projection :: proc(camera:Camera, aspect:f32) -> matrix[4, 4]f32 {
	switch camera.projection {
	case .PERSPECTIVE:
		return linalg.matrix4_perspective_f32(linalg.to_radians(camera.fov_y), aspect, camera.near, camera.far)
	case .ORTHOGRAPHIC:
		half_height := calculate_camera_view_height(camera) / 2
		half_width := half_height * aspect
		return linalg.matrix_ortho3d_f32(-half_width, half_width, -half_height, half_height, camera.near, camera.far)
	}
	return linalg.MATRIX4F32_IDENTITY
}

/*
	A 2D camera: orthographic
	view_height: is how many world unit (arbitruary number) the camera can see
	If a view_height is not provided, it defaults to 0 which will set the view height to the height of the window 
	It draws z from 1000 down to -1000, the layers a sprite's z picks between. It sits at z 10 looking down -z, with a near
	plane behind it (-990) and the far one at 1010, rather than 1000 units back: fog, specular and choosing the nearest
	lights go by distance from the camera, and 10 keeps them as they were when the range was 9.9 to -90
*/
create_camera_2d:: proc(view_height:f32 = 0) -> Camera {

	vh:f32 = view_height

	if view_height == 0 do vh = cast(f32)get_draw_size().y
	
	return Camera {
		position = {0, 0, 10},
		target = {0, 0, 0},
		up = {0, 1, 0},
		view_height = vh,
		near = -990,
		far = 1010,
		zoom = 1,
		projection = .ORTHOGRAPHIC,
	}
}


/*Whether `point` is inside the rectangle from `min` (bottom left) to `max` (top right), the edges
included. For clicking buttons and panels: `is_point_in_rectangle(calculate_mouse_screen_position(), min, max)`*/
is_point_in_rectangle :: proc(point, min, max:[2]f32) -> bool {
	return point.x >= min.x && point.x <= max.x && point.y >= min.y && point.y <= max.y
}

calculate_model_matrix :: proc(
	position:[3]f32 = {0, 0, 0},
	rotation:quaternion128 = linalg.QUATERNIONF32_IDENTITY,
	scale:[3]f32 = {1, 1, 1},
) -> matrix[4, 4]f32 {
	// Translate * rotate * scale, built in place: scaling scales the rotation's columns, and translating sets the last
	// column. Not written as the product, because Odin turns a matrix multiply into fused multiply-adds, and the
	// handhelds have no fused instruction: the two multiplies were 72 library calls, a sprite's biggest cost
	model := linalg.matrix4_from_quaternion_f32(rotation)
	for row in 0 ..< 3 {
		model[row, 0] *= scale.x
		model[row, 1] *= scale.y
		model[row, 2] *= scale.z
	}
	model[0, 3] = position.x
	model[1, 3] = position.y
	model[2, 3] = position.z
	return model
}

/*
	`model * linalg.matrix4_translate_f32(offset)`: moves the model's origin by `offset` in its own space, so a quad can
	turn about its pivot rather than its centre. Written out for the same reason as calculate_model_matrix: only the last
	column changes, and a matrix multiply would cost the handhelds 64 library calls to find that
*/
@(private)
calculate_model_matrix_offset :: proc(model:matrix[4, 4]f32, offset:[3]f32) -> matrix[4, 4]f32 {
	result := model
	for row in 0 ..< 4 {
		result[row, 3] += model[row, 0] * offset.x + model[row, 1] * offset.y + model[row, 2] * offset.z
	}
	return result
}

/*What a camera sees, for skipping quads outside it before they cost a queued item and a batched quad. Lives in `mbi.view_culling`*/
@(private)
View_Culling :: struct {
	enabled:bool, // orthographic cameras only: a perspective one's view is a frustum, which this box can't stand in for
	half_size:[2]f32, // half the view's width and height in world units, around the view's centre
}

/*Records what `camera` sees for is_quad_outside_view. Every target's camera_start calls it with the aspect its projection uses*/
@(private)
set_view_culling :: proc(camera:Camera, aspect:f32) {
	half_height := calculate_camera_view_height(camera) / 2
	mbi.view_culling = View_Culling{enabled = camera.projection == .ORTHOGRAPHIC, half_size = {half_height * aspect, half_height}}
}

/*
	Whether the unit quad placed by `model` lies wholly outside the camera's view, so it can be dropped. A dungeon draws
	every tile and the handhelds see a tenth of them; the ones off screen cost the same queued item and batched quad as
	the rest. Tested along the view's x and y axes only: the quad's reach along each is its two half sides projected onto
	it, so a turned sprite is never cut early. Depth is not tested, so near and far keep clipping as they did. Off while
	shadows are being cast, as a sprite off screen can still throw one onto it
*/
@(private)
is_quad_outside_view :: proc(model:matrix[4, 4]f32) -> bool {
	if !mbi.view_culling.enabled || mbi.lighting.casting do return false
	for axis in 0 ..< 2 {
		// The view's row for this axis, applied to the quad's centre and its two half sides. Written out for the reason
		// calculate_model_matrix is
		row := [4]f32{mbi.view[axis, 0], mbi.view[axis, 1], mbi.view[axis, 2], mbi.view[axis, 3]}
		centre := row.x * model[0, 3] + row.y * model[1, 3] + row.z * model[2, 3] + row.w
		reach := 0.5 * (abs(row.x * model[0, 0] + row.y * model[1, 0] + row.z * model[2, 0]) + abs(row.x * model[0, 1] + row.y * model[1, 1] + row.z * model[2, 1]))
		if abs(centre) - reach > mbi.view_culling.half_size[axis] do return true
	}
	return false
}

/*A rotation of `angle` radians around `axis`*/
calculate_rotation_axis_angle :: proc(axis:[3]f32, angle:f32) -> quaternion128 {
	return linalg.quaternion_angle_axis_f32(angle, axis)
}

/*A rotation built from pitch (around X), yaw (around Y) and roll (around Z).
Roll is applied first, then pitch, then yaw*/
calculate_rotation_euler :: proc(pitch:f32 = 0, yaw:f32 = 0, roll:f32 = 0) -> quaternion128 {
	x := linalg.quaternion_angle_axis_f32(pitch, {1, 0, 0})
	y := linalg.quaternion_angle_axis_f32(yaw, {0, 1, 0})
	z := linalg.quaternion_angle_axis_f32(roll, {0, 0, 1})
	return y * x * z
}

/*Eases the camera toward `target` (world x, y). Call once per frame.
`speed` is how fast it catches up; 0 means it doesn't move.
The camera keeps looking straight ahead: position and target move together*/
follow_camera :: proc(camera:^Camera, target:[2]f32, speed:f32, delta_time:f32) {
	// Clamped to 1: a long frame or a high speed would otherwise overshoot and wobble
	t := min(speed * delta_time, 1)
	if t <= 0 do return

	dx := (target.x - camera.position.x) * t
	dy := (target.y - camera.position.y) * t

	camera.position.x += dx
	camera.position.y += dy
	camera.target.x += dx
	camera.target.y += dy
}

/*Converts a point in window pixels (top-left origin, y down) to world units.
For cameras from create_camera_2d: looking straight down -Z with +Y up*/
calculate_screen_to_world_2d :: proc(camera:Camera, screen:[2]f32, window:[2]f32) -> [2]f32 {
	if window.y <= 0 do return {camera.position.x, camera.position.y}

	// The view is calculate_camera_view_height tall and the window is window.y pixels tall,
	// so one pixel is the same size in units on both axes
	units_per_pixel := calculate_camera_view_height(camera) / window.y

	return {
		camera.position.x + (screen.x - window.x * 0.5) * units_per_pixel,
		camera.position.y - (screen.y - window.y * 0.5) * units_per_pixel, // screen y is down, world y is up
	}
}

/*Screen pixels to world unit*/
calculate_camera_snap_scale :: proc(camera:Camera, window_height:f32) -> f32 {
	if camera.pixel_snap == false || camera.projection != .ORTHOGRAPHIC || window_height <= 0 {
		return 0
	}

	return window_height / calculate_camera_view_height(camera)
}

calculate_snapped_to_pixel :: proc(value:f32, scale:f32) -> f32 {
	return math.round(value * scale) / scale
}

calculate_camera_snapped :: proc(camera:Camera, window:[2]f32) -> Camera {
	result := camera
	scale := calculate_camera_snap_scale(camera, window.y)

	if scale == 0 do return result

	 
	origin_x := math.round(window.x * 0.5 - camera.position.x * scale)
	origin_y := math.round(window.y * 0.5 + camera.position.y * scale)

	snapped_x := (window.x * 0.5 - origin_x) / scale
	snapped_y := (origin_y - window.y * 0.5) / scale

	// Move the target by the same amount so the camera keeps looking straight ahead
	result.target.x += snapped_x - camera.position.x
	result.target.y += snapped_y - camera.position.y
	result.position.x = snapped_x
	result.position.y = snapped_y
	
	return result	
}

set_camera_pixel_scale :: proc(camera:^Camera, pixels_per_unit:f32, scale:f32, window_height:f32) {
	camera.zoom = 1
	camera.view_height = window_height / (pixels_per_unit * scale)
}

/*
	Calculates the zoom level (used by a 2D camera) based on a value.
	Use the height of the art asset with the biggest height
*/
calculate_integer_zoom :: proc(design_height:f32, window_height:f32 = 0) -> f32 {
	height := window_height
	if height <= 0 do height = f32(get_draw_size().y)
	if design_height <= 0 do return 1
	return max(1, math.floor(height / design_height))
}

/*A HUD camera: like a 2D camera, `view_height` units tall, but drawn with depth off. It draws the same z range, 1000 down to -1000.
Use it through screen_start, or pass it to camera_start*/
create_screen_camera :: proc(view_height:f32) -> Camera {
	camera := create_camera_2d(view_height)
	camera.screen = true
	return camera
}

/*Where on the visible rectangle something is pinned*/
Anchor :: enum {
	TOP_LEFT,
	TOP,
	TOP_RIGHT,
	LEFT,
	CENTER,
	RIGHT,
	BOTTOM_LEFT,
	BOTTOM,
	BOTTOM_RIGHT,
}

/*The corners of what an orthographic camera sees, in world units, for a window `aspect` (width / height) wide.
`min` is the bottom left corner and `max` the top right*/
calculate_camera_visible_rectangle :: proc(camera:Camera, aspect:f32) -> (min, max:[2]f32) {
	half_height := calculate_camera_view_height(camera) / 2
	half_width := half_height * aspect

	min = {camera.position.x - half_width, camera.position.y - half_height}
	max = {camera.position.x + half_width, camera.position.y + half_height}
	return
}

/*A point on the camera's visible rectangle, pinned to `anchor` and then moved by `offset`
(plain addition, +Y up, so a TOP_LEFT offset of {1, -1} sits one unit in from the corner).
z is 0; set it afterwards to put things in front of or behind each other*/
calculate_camera_anchor_position :: proc(camera:Camera, aspect:f32, anchor:Anchor, offset:[2]f32 = {}) -> [3]f32 {
	min, max := calculate_camera_visible_rectangle(camera, aspect)

	// How far across (x) and up (y) the rectangle the anchor sits, 0 to 1
	fraction:[2]f32
	switch anchor {
	case .TOP_LEFT:     fraction = {0, 1}
	case .TOP:          fraction = {0.5, 1}
	case .TOP_RIGHT:    fraction = {1, 1}
	case .LEFT:         fraction = {0, 0.5}
	case .CENTER:       fraction = {0.5, 0.5}
	case .RIGHT:        fraction = {1, 0.5}
	case .BOTTOM_LEFT:  fraction = {0, 0}
	case .BOTTOM:       fraction = {0.5, 0}
	case .BOTTOM_RIGHT: fraction = {1, 0}
	}

	return {
		min.x + (max.x - min.x) * fraction.x + offset.x,
		min.y + (max.y - min.y) * fraction.y + offset.y,
		0,
	}
}
