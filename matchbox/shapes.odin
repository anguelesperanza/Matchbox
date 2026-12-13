package matchbox

/*
	Shapes
	======
	Filled shapes in world units, drawn through the same queue as sprites.
	Positions are [3]f32 where z is the layer.

	A color with alpha below 1 is drawn blended and sorted.
	Anything else is drawn solid with depth. set_blend_mode overrides both (render.odin)
	Overlapping solid shapes need different z values

	Every rectangle that is drawn, here and in sprite.odin, is placed the same way: `position` (z is the layer), `size`
	and a `pivot` defaulting to the centre, so a filled form and its outline swap without moving. Bounds and clips
	(calculate_sprite_bounds, clip_start, ui's Rectangle) stay `min` and `max` corners: they are asked about rather than
	drawn, and a corner pair is what a hit test or an intersection wants
*/

import "core:math"
import "core:math/linalg"

/*A matrix that sends the unit axes to x, y and z, and the origin to `origin`*/
@(private)
calculate_basis_matrix :: proc(x, y, z, origin:[3]f32) -> matrix[4, 4]f32 {
	return matrix[4, 4]f32 {
		x.x, y.x, z.x, origin.x,
		x.y, y.y, z.y, origin.y,
		x.z, y.z, z.z, origin.z,
		0,   0,   0,   1,
	}
}

@(private)
shape_blend :: proc(color:[4]f32) -> Blend_Mode {
	if color.a < 1 {
		return .ALPHA
	}
	return .NONE
}

/*A filled rectangle. `pivot` is the point of the rectangle that sits at `position`
and that `rotation` (radians, counter-clockwise) turns about*/
render_rectangle :: proc(position:[3]f32, size:[2]f32, color:[4]f32, rotation:f32 = 0, pivot:[2]f32 = {0.5, 0.5}) {
	turn := calculate_rotation_axis_angle({0, 0, 1}, rotation)
	model := calculate_model_matrix_offset(calculate_model_matrix(position, turn, {size.x, size.y, 1}), {0.5 - pivot.x, 0.5 - pivot.y, 0})
	if is_quad_outside_view(model) do return

	queue_render(mbi.sprite_mesh, model, color, shape_blend(color), .NONE, {}, {0, 0, 1, 1}, 0)
}

/*A filled circle centred on `position`*/
render_circle :: proc(position:[3]f32, radius:f32, color:[4]f32) {
	model := calculate_model_matrix(position, linalg.QUATERNIONF32_IDENTITY, {radius, radius, 1})

	queue_render(mbi.circle_mesh, model, color, shape_blend(color), .NONE, {}, {0, 0, 1, 1}, 0)
}

/*
	A ring: a circle's outline, `thickness` wide, drawn inside `radius` so the outer edge is exactly the circle. A thickness
	of the radius or more fills it. Built from two triangles a segment, sharing edges, so a see-through colour stays even
	all the way round; render_line quads would overlap at every join
*/
render_circle_outline :: proc(position:[3]f32, radius, thickness:f32, color:[4]f32) {
	if radius <= 0 || thickness <= 0 do return
	if thickness >= radius {
		render_circle(position, radius, color)
		return
	}

	// Enough segments that the polygon stays within a fraction of a unit of the circle: more for a bigger ring
	segments := clamp(int(radius * 8), 16, 96)
	inner := radius - thickness

	for index in 0 ..< segments {
		angle_a := f32(index) / f32(segments) * math.TAU
		angle_b := f32(index + 1) / f32(segments) * math.TAU
		direction_a := [3]f32{math.cos(angle_a), math.sin(angle_a), 0}
		direction_b := [3]f32{math.cos(angle_b), math.sin(angle_b), 0}

		outer_a := position + direction_a * radius
		outer_b := position + direction_b * radius
		inner_a := position + direction_a * inner
		inner_b := position + direction_b * inner

		render_triangle(outer_a, outer_b, inner_a, color)
		render_triangle(inner_a, outer_b, inner_b, color)
	}
}

/*A filled triangle through three points. Either winding works*/
render_triangle :: proc(a, b, c:[3]f32, color:[4]f32) {
	// The unit triangle's x axis becomes a->b and its y axis becomes a->c
	model := calculate_basis_matrix(b - a, c - a, {0, 0, 1}, a)

	queue_render(mbi.triangle_mesh, model, color, shape_blend(color), .NONE, {}, {0, 0, 1, 1}, 0)
}

/*A line of `thickness` world units, with flat ends. Lies in the XY plane, facing the camera*/
render_line :: proc(start, end:[3]f32, thickness:f32, color:[4]f32) {
	direction := end - start
	if direction.x == 0 && direction.y == 0 {
		return // no length to draw (or pointing straight at the camera)
	}

	// Sideways from the line, in the XY plane, as long as the thickness
	sideways := linalg.normalize([3]f32{-direction.y, direction.x, 0}) * thickness
	centre := (start + end) * 0.5

	// The unit quad runs -0.5..0.5, so its axes are the full length and thickness
	model := calculate_basis_matrix(direction, sideways, {0, 0, 1}, centre)

	queue_render(mbi.sprite_mesh, model, color, shape_blend(color), .NONE, {}, {0, 0, 1, 1}, 0)
}

/*
	A grid in the XY plane with cells `cell_size` wide and tall and a line through the origin, drawn over just what `camera`
	sees, so it never runs out however far the camera pans. Call it inside camera_start / camera_end with that same camera.
	Lines are one screen pixel wide at any zoom. Once a cell is narrower than `minimum_cell_pixels` on screen nothing is drawn:
	the lines would merge into a solid fill.

	render_grid is not this: it lies on the ground plane (XZ), which a 2D camera looking down -Z sees edge-on, as nothing,
	and it covers a fixed patch rather than the view. render_grid_2d is the one with edges
*/
render_endless_grid_2d :: proc(camera:Camera, cell_size:[2]f32, color:[4]f32, layer:f32 = 0, minimum_cell_pixels:f32 = 4) {
	if cell_size.x <= 0 || cell_size.y <= 0 do return
	draw_size := get_draw_size()
	if draw_size.y <= 0 do return
	low, high := calculate_camera_visible_rectangle(camera, calculate_window_aspect())
	pixel := calculate_camera_view_height(camera) / f32(draw_size.y)
	if cell_size.x < pixel * minimum_cell_pixels || cell_size.y < pixel * minimum_cell_pixels do return

	// Lines are counted by index and multiplied out, not stepped by adding cell_size, which drifts far from the origin
	for index in int(math.floor(low.x / cell_size.x)) ..= int(math.ceil(high.x / cell_size.x)) {
		x := f32(index) * cell_size.x
		render_line({x, low.y, layer}, {x, high.y, layer}, pixel, color)
	}
	for index in int(math.floor(low.y / cell_size.y)) ..= int(math.ceil(high.y / cell_size.y)) {
		y := f32(index) * cell_size.y
		render_line({low.x, y, layer}, {high.x, y, layer}, pixel, color)
	}
}

/*
	A grid `cells` across and up, each cell `cell_size`, border included, placed like render_rectangle: `pivot` is the point
	of it that sits at `position` (z is the layer). Drawn the way render_endless_grid_2d is, through `camera`: lines one
	screen pixel wide at any zoom, nothing once a cell is narrower than `minimum_cell_pixels`, and only the part `camera`
	sees, so a large grid mostly off screen costs no more than the part on it
*/
render_grid_2d :: proc(camera:Camera, position:[3]f32, cells:[2]int, cell_size:[2]f32, color:[4]f32, pivot:[2]f32 = {0.5, 0.5}, minimum_cell_pixels:f32 = 4) {
	if cells.x <= 0 || cells.y <= 0 || cell_size.x <= 0 || cell_size.y <= 0 do return
	draw_size := get_draw_size()
	if draw_size.y <= 0 do return
	view_low, view_high := calculate_camera_visible_rectangle(camera, calculate_window_aspect())
	pixel := calculate_camera_view_height(camera) / f32(draw_size.y)
	if cell_size.x < pixel * minimum_cell_pixels || cell_size.y < pixel * minimum_cell_pixels do return

	corner, size := calculate_grid_area(position.xy, cells, cell_size, pivot)
	// The grid's part of the view: lines run only that far, and only the lines inside it are drawn
	low := linalg.max(corner, view_low)
	high := linalg.min(corner + size, view_high)
	if low.x > high.x || low.y > high.y do return

	first_column := max(int(math.ceil((low.x - corner.x) / cell_size.x)), 0)
	last_column := min(int(math.floor((high.x - corner.x) / cell_size.x)), cells.x)
	for index in first_column ..= last_column {
		x := corner.x + f32(index) * cell_size.x
		render_line({x, low.y, position.z}, {x, high.y, position.z}, pixel, color)
	}
	first_row := max(int(math.ceil((low.y - corner.y) / cell_size.y)), 0)
	last_row := min(int(math.floor((high.y - corner.y) / cell_size.y)), cells.y)
	for index in first_row ..= last_row {
		y := corner.y + f32(index) * cell_size.y
		render_line({low.x, y, position.z}, {high.x, y, position.z}, pixel, color)
	}
}

/*
	Which cell of a grid placed as render_grid_2d places it holds `point`, and whether it is inside the grid at all. Cell
	{0, 0} is the bottom-left one, as world y is up; an Image counts rows from the top, so a canvas row is
	`cells.y - 1 - cell.y`. Outside the grid `cell` is still the cell the point would be in were the grid to go on, which a
	drag that leaves it can clamp. A point on a line between two cells belongs to the cell above and to the right, and the
	top and right edges are outside, so every point is in exactly one cell.

	It takes a point rather than a camera so the same call answers for the mouse
	(calculate_mouse_world_position(camera)), a touch, or anything else in world units
*/
calculate_grid_cell :: proc(position:[3]f32, cells:[2]int, cell_size:[2]f32, point:[2]f32, pivot:[2]f32 = {0.5, 0.5}) -> (cell:[2]int, inside:bool) {
	if cell_size.x <= 0 || cell_size.y <= 0 do return
	corner, _ := calculate_grid_area(position.xy, cells, cell_size, pivot)
	// floor rather than a plain conversion, which rounds toward zero and would give the cell left of and below the grid 0 too
	cell = {int(math.floor((point.x - corner.x) / cell_size.x)), int(math.floor((point.y - corner.y) / cell_size.y))}
	inside = cell.x >= 0 && cell.y >= 0 && cell.x < cells.x && cell.y < cells.y
	return
}

/*A grid's bottom-left corner and its size, so drawing it and asking about it place it the same way*/
@(private)
calculate_grid_area :: proc(position:[2]f32, cells:[2]int, cell_size, pivot:[2]f32) -> (corner, size:[2]f32) {
	size = [2]f32{f32(cells.x), f32(cells.y)} * cell_size
	corner = position - pivot * size
	return
}

/*
	A hollow rectangle, placed like render_rectangle: `pivot` is the point of it that sits at `position` and that `rotation`
	(radians, counter-clockwise) turns about. Its sides are `thickness` world units wide, drawn inside the edges so the
	outer edge is exactly the rectangle. A thickness of half the smaller side or more fills it.

	Four filled strips rather than a shader: the bottom and top run the full width and
	the sides fit between them, so no corner is drawn twice and a see-through colour
	stays even all the way round.

	`main` drew this with an outline shader and measured `thickness` in pixels, after an
	earlier fraction-of-the-size version drew long boxes with fat sides. World units
	here, like render_line: the camera decides how many pixels that is.
*/
render_rectangle_outline :: proc(position:[3]f32, size:[2]f32, thickness:f32, color:[4]f32, rotation:f32 = 0, pivot:[2]f32 = {0.5, 0.5}) {
	if size.x <= 0 || size.y <= 0 || thickness <= 0 do return

	if thickness * 2 >= size.x || thickness * 2 >= size.y {
		render_rectangle(position, size, color, rotation, pivot)
		return
	}

	low := -pivot * size
	side_height := size.y - thickness * 2
	render_outline_strip(position, rotation, low, {size.x, thickness}, color) // bottom
	render_outline_strip(position, rotation, low + {0, size.y - thickness}, {size.x, thickness}, color) // top
	render_outline_strip(position, rotation, low + {0, thickness}, {thickness, side_height}, color) // left
	render_outline_strip(position, rotation, low + {size.x - thickness, thickness}, {thickness, side_height}, color) // right
}

/*One side of render_rectangle_outline: `corner` is the strip's bottom left measured from the pivot, turned with the whole outline*/
@(private)
render_outline_strip :: proc(position:[3]f32, rotation:f32, corner, size:[2]f32, color:[4]f32) {
	cosine, sine := math.cos(rotation), math.sin(rotation)
	turned := [2]f32{corner.x * cosine - corner.y * sine, corner.x * sine + corner.y * cosine}
	render_rectangle({position.x + turned.x, position.y + turned.y, position.z}, size, color, rotation, {0, 0})
}

/*
	How many straight pieces an arc of `radius` through `angle` radians is drawn with: the count render_circle_outline
	gives a whole circle, shared out by the angle, so a corner of a rounded rectangle is as smooth as a circle of its size.
	There is no `segments` argument on purpose: a count chosen for one size of UI is wrong once the UI scales
*/
@(private)
calculate_arc_segments :: proc(radius, angle:f32) -> int {
	whole := f32(clamp(int(radius * 8), 16, 96))
	return max(1, int(math.ceil(whole * abs(angle) / math.TAU)))
}

/*A point `radius` from `centre` at `angle` radians, counter-clockwise from +x*/
@(private)
calculate_arc_point :: proc(centre:[3]f32, radius, angle:f32) -> [3]f32 {
	return centre + {math.cos(angle), math.sin(angle), 0} * radius
}

/*
	A filled slice of a circle from `start_angle` to `end_angle` (radians, counter-clockwise from +x; either way round).
	A fan of triangles from the centre, none overlapping, so a see-through colour stays even
*/
render_sector :: proc(position:[3]f32, radius, start_angle, end_angle:f32, color:[4]f32) {
	if radius <= 0 || start_angle == end_angle do return
	segments := calculate_arc_segments(radius, end_angle - start_angle)
	for index in 0 ..< segments {
		a := start_angle + (end_angle - start_angle) * f32(index) / f32(segments)
		b := start_angle + (end_angle - start_angle) * f32(index + 1) / f32(segments)
		render_triangle(position, calculate_arc_point(position, radius, a), calculate_arc_point(position, radius, b), color)
	}
}

/*
	Part of a ring: render_circle_outline from `start_angle` to `end_angle` (radians, counter-clockwise from +x),
	`thickness` wide inside `radius`. A thickness of the radius or more is a sector
*/
render_arc :: proc(position:[3]f32, radius, thickness, start_angle, end_angle:f32, color:[4]f32) {
	if radius <= 0 || thickness <= 0 || start_angle == end_angle do return
	if thickness >= radius {
		render_sector(position, radius, start_angle, end_angle, color)
		return
	}
	inner := radius - thickness
	segments := calculate_arc_segments(radius, end_angle - start_angle)
	for index in 0 ..< segments {
		a := start_angle + (end_angle - start_angle) * f32(index) / f32(segments)
		b := start_angle + (end_angle - start_angle) * f32(index + 1) / f32(segments)
		outer_a, outer_b := calculate_arc_point(position, radius, a), calculate_arc_point(position, radius, b)
		inner_a, inner_b := calculate_arc_point(position, inner, a), calculate_arc_point(position, inner, b)
		render_triangle(outer_a, outer_b, inner_a, color)
		render_triangle(inner_a, outer_b, inner_b, color)
	}
}

/*A regular polygon of `sides` corners `radius` from `position`, the first at `rotation` radians counter-clockwise from +x*/
render_polygon :: proc(position:[3]f32, radius:f32, sides:int, color:[4]f32, rotation:f32 = 0) {
	if radius <= 0 do return
	count := max(sides, 3)
	for index in 0 ..< count {
		a := rotation + math.TAU * f32(index) / f32(count)
		b := rotation + math.TAU * f32(index + 1) / f32(count)
		render_triangle(position, calculate_arc_point(position, radius, a), calculate_arc_point(position, radius, b), color)
	}
}

/*
	A filled rectangle with its corners rounded to `radius` world units, at most half its shorter side. `pivot` as in
	render_rectangle (no rotation: a rounded panel is a UI thing). A cross of three rectangles and a sector in each corner,
	none overlapping, so a see-through colour has no darker seams
*/
render_rounded_rectangle :: proc(position:[3]f32, size:[2]f32, radius:f32, color:[4]f32, pivot:[2]f32 = {0.5, 0.5}) {
	if size.x <= 0 || size.y <= 0 do return
	r := clamp(radius, 0, min(size.x, size.y) / 2)
	low := [2]f32{position.x, position.y} - pivot * size
	z := position.z
	if r <= 0 {
		render_rectangle({low.x, low.y, z}, size, color, pivot = {0, 0})
		return
	}
	high := low + size
	render_rounded_strip({low.x + r, low.y, z}, {size.x - r * 2, size.y}, color)
	render_rounded_strip({low.x, low.y + r, z}, {r, size.y - r * 2}, color)
	render_rounded_strip({high.x - r, low.y + r, z}, {r, size.y - r * 2}, color)
	quarter :: math.PI / 2
	render_sector({low.x + r, low.y + r, z}, r, quarter * 2, quarter * 3, color)
	render_sector({high.x - r, low.y + r, z}, r, quarter * 3, quarter * 4, color)
	render_sector({high.x - r, high.y - r, z}, r, 0, quarter, color)
	render_sector({low.x + r, high.y - r, z}, r, quarter, quarter * 2, color)
}

/*A rectangle from its bottom left that may have nothing to draw: a rounded rectangle whose radius is half its side has an empty middle*/
@(private)
render_rounded_strip :: proc(bottom_left:[3]f32, size:[2]f32, color:[4]f32) {
	if size.x <= 0 || size.y <= 0 do return
	render_rectangle(bottom_left, size, color, pivot = {0, 0})
}

/*
	The outline of a rounded rectangle, placed like render_rounded_rectangle (`pivot` at `position`, no rotation),
	`thickness` wide inside its edge, as render_rectangle_outline. A thickness of half the shorter side or more fills it. A
	thickness past the radius keeps the outside round and leaves the inside square: the corner is a full sector with a filler
	beside it, still nothing drawn twice
*/
render_rounded_rectangle_outline :: proc(position:[3]f32, size:[2]f32, radius, thickness:f32, color:[4]f32, pivot:[2]f32 = {0.5, 0.5}) {
	if size.x <= 0 || size.y <= 0 || thickness <= 0 do return
	shorter := min(size.x, size.y)
	r := clamp(radius, 0, shorter / 2)
	low := [2]f32{position.x, position.y} - pivot * size
	high := low + size
	z := position.z
	if r <= 0 {
		render_rectangle_outline({low.x, low.y, z}, size, thickness, color, pivot = {0, 0})
		return
	}
	if thickness * 2 >= shorter {
		render_rounded_rectangle({low.x, low.y, z}, size, r, color, pivot = {0, 0})
		return
	}
	t := thickness
	side := r if r > t else t // where the side strips start, above the corner and the bottom strip
	render_rounded_strip({low.x + r, low.y, z}, {size.x - r * 2, t}, color) // bottom
	render_rounded_strip({low.x + r, high.y - t, z}, {size.x - r * 2, t}, color) // top
	render_rounded_strip({low.x, low.y + side, z}, {t, size.y - side * 2}, color) // left
	render_rounded_strip({high.x - t, low.y + side, z}, {t, size.y - side * 2}, color) // right
	if t > r {
		// Between the corner's sector and the side strip, the part of the thick edge the corner does not reach
		render_rounded_strip({low.x, low.y + r, z}, {r, t - r}, color)
		render_rounded_strip({high.x - r, low.y + r, z}, {r, t - r}, color)
		render_rounded_strip({low.x, high.y - t, z}, {r, t - r}, color)
		render_rounded_strip({high.x - r, high.y - t, z}, {r, t - r}, color)
	}
	quarter :: math.PI / 2
	band := t if t < r else r
	render_arc({low.x + r, low.y + r, z}, r, band, quarter * 2, quarter * 3, color)
	render_arc({high.x - r, low.y + r, z}, r, band, quarter * 3, quarter * 4, color)
	render_arc({high.x - r, high.y - r, z}, r, band, 0, quarter, color)
	render_arc({low.x + r, high.y - r, z}, r, band, quarter, quarter * 2, color)
}

/*
	A rectangle shading from `from` to `to`: left to right, or top to bottom when `vertical`. `from` is filled, then `to`
	laid over it through mbi.fade_mesh, a quad clear at one end and solid at the other. The blend happens where the
	picture is stored (linear on PC), so with an opaque `from` the middle is exactly halfway in linear light; a see-through
	`from` comes close but not exactly, as the overlay is blended over whatever `from` let through. A mesh with a colour
	per corner would be exact, but a mesh is a GPU object, and making one per call is the cost this avoids
*/
render_gradient_rectangle :: proc(position:[3]f32, size:[2]f32, from, to:[4]f32, vertical := false, pivot:[2]f32 = {0.5, 0.5}) {
	if size.x <= 0 || size.y <= 0 do return
	render_rectangle(position, size, from, pivot = pivot)
	centre := [2]f32{position.x, position.y} + ({0.5, 0.5} - pivot) * size
	// The fade runs clear at -x to solid at +x; a quarter turn clockwise puts solid at the bottom, for top to bottom
	turn := calculate_rotation_axis_angle({0, 0, 1}, -math.PI / 2 if vertical else 0)
	scale := [3]f32{size.y, size.x, 1} if vertical else [3]f32{size.x, size.y, 1}
	model := calculate_model_matrix({centre.x, centre.y, position.z}, turn, scale)
	if is_quad_outside_view(model) do return
	// Blended whatever `to`'s alpha is: the fade itself is see-through
	queue_render(mbi.fade_mesh, model, to, .ALPHA, .NONE, {}, {0, 0, 1, 1}, 0)
}
