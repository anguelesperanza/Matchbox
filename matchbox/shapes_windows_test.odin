#+build windows

package matchbox

/*
	The rounded rectangles, arcs, sectors, polygons and gradients (shapes.odin), drawn on WARP into a 64x64 target through a
	screen camera 64 units tall, one unit a pixel, origin at the centre, +Y up: pixel (px, py) is centred on
	(px - 31.5, 31.5 - py). Each shape is checked against its own maths (a signed distance), pixel by pixel, so a seam, a
	gap or a doubled triangle shows as a pixel off its expected value. Half-covered edge pixels are left out
*/

import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:sync"
import "core:testing"

@(private = "file")
SIZE :: 64

@(private = "file")
Saved_Device :: struct {
	backend:           Backend_State,
	opaque_items:      [dynamic]Render_Item,
	transparent_items: [dynamic]Render_Item,
	camera_active:     bool,
	state:             Render_Target_State,
}

@(private = "file")
start_device :: proc() -> (saved: Saved_Device, ok: bool) {
	sync.mutex_lock(&render_queue_lock)
	saved = {mbi.backend, mbi.opaque_items, mbi.transparent_items, mbi.camera_active, mbi.render_target_state}
	if !start_test_gpu() do return saved, false
	mbi.opaque_items = {}
	mbi.transparent_items = {}
	return saved, true
}

@(private = "file")
stop_device :: proc(saved: Saved_Device) {
	stop_test_gpu()
	mbi.backend = saved.backend
	mbi.opaque_items = saved.opaque_items
	mbi.transparent_items = saved.transparent_items
	mbi.camera_active = saved.camera_active
	mbi.render_target_state = saved.state
	sync.mutex_unlock(&render_queue_lock)
}

@(private = "file")
Shape_Kind :: enum {
	ROUNDED,
	ROUNDED_THIN_OUTLINE,
	ROUNDED_THICK_OUTLINE,
	SECTOR,
	ARC,
	HEXAGON,
}

// Draws one shape in see-through black over white, reads it back
@(private = "file")
draw_shape :: proc(target: ^Render_Target, kind: Shape_Kind) -> []u8 {
	render_target_start(target, [4]f32{1, 1, 1, 1})
	camera_start(create_screen_camera(SIZE))
	half_black := [4]f32{0, 0, 0, 0.5}
	switch kind {
	case .ROUNDED: render_rounded_rectangle({-24, -16, 0}, {48, 32}, 9, half_black, pivot = {0, 0})
	case .ROUNDED_THIN_OUTLINE: render_rounded_rectangle_outline({0, 0, 0}, {48, 32}, 9, 3, half_black)
	case .ROUNDED_THICK_OUTLINE: render_rounded_rectangle_outline({0, 0, 0}, {48, 32}, 5, 8, half_black)
	case .SECTOR: render_sector({0, 0, 0}, 24, 0, math.PI / 2, half_black)
	case .ARC: render_arc({0, 0, 0}, 24, 6, math.PI / 4, math.PI * 1.5, half_black)
	case .HEXAGON: render_polygon({0, 0, 0}, 24, 6, half_black, rotation = 0.3)
	}
	camera_end()
	render_target_end()
	return slice.clone(read_render_target_pixels(target^, context.temp_allocator), context.temp_allocator)
}

// Distance from a rounded rectangle centred on the origin, negative inside
@(private = "file")
calculate_rounded_distance :: proc(point, half: [2]f32, radius: f32) -> f32 {
	q := linalg.abs(point) - (half - radius)
	outside := linalg.length(linalg.max(q, 0))
	return outside + min(max(q.x, q.y), 0) - radius
}

// Distance from the shape, negative inside, the way the procedures are documented
@(private = "file")
calculate_shape_distance :: proc(kind: Shape_Kind, point: [2]f32) -> f32 {
	half := [2]f32{24, 16}
	switch kind {
	case .ROUNDED: return calculate_rounded_distance(point, half, 9)
	case .ROUNDED_THIN_OUTLINE, .ROUNDED_THICK_OUTLINE:
		radius, thickness: f32 = 9, 3
		if kind == .ROUNDED_THICK_OUTLINE do radius, thickness = 5, 8
		outer := calculate_rounded_distance(point, half, radius)
		inner := calculate_rounded_distance(point, half - thickness, max(radius - thickness, 0))
		return max(outer, -inner)
	case .SECTOR, .ARC:
		radius := linalg.length(point)
		angle := math.atan2(point.y, point.x)
		if angle < 0 do angle += math.TAU
		low, high: f32 = 0, math.PI / 2
		inner: f32 = 0
		if kind == .ARC do low, high, inner = math.PI / 4, math.PI * 1.5, 18
		// Near the straight edges the angle test alone is too coarse to call a pixel whole, so a margin of a pixel's
		// worth of angle at this radius is treated as an edge
		margin := 1.5 / max(radius, 1)
		if angle < low - margin || angle > high + margin do return 10
		if angle < low + margin || angle > high - margin do return 0
		return max(radius - 24, inner - radius)
	case .HEXAGON:
		// The polygon's edges are chords of the circle; inside the inscribed circle is inside, past the circle outside
		radius := linalg.length(point)
		apothem := 24 * math.cos(f32(math.PI / 6))
		if radius < apothem do return radius - apothem
		if radius > 24 do return radius - 24
		return 0
	}
	return 0
}

@(test)
see_through_shapes_have_no_seams_gaps_or_doubled_triangles :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	target := create_render_target({width = SIZE, height = SIZE, no_depth = true})
	defer destroy_render_target(&target)

	for kind in Shape_Kind {
		pixels := draw_shape(&target, kind)
		inside_count, wrong := 0, 0
		first_wrong: [2]int
		for py in 0 ..< SIZE {
			for px in 0 ..< SIZE {
				distance := calculate_shape_distance(kind, {f32(px) - 31.5, 31.5 - f32(py)})
				value := int(pixels[(py * SIZE + px) * 4])
				// Half black over white is 0.5 linear, 188 in sRGB; a doubled triangle would be 0.25 linear, 137
				want := -1
				if distance < -0.75 do want = 188
				if distance > 0.75 do want = 255
				if want < 0 do continue
				if want == 188 do inside_count += 1
				if abs(value - want) > 1 {
					if wrong == 0 do first_wrong = {px, py}
					wrong += 1
				}
			}
		}
		testing.expectf(t, wrong == 0, "%v: %v pixels off, the first at %v", kind, wrong, first_wrong)
		testing.expectf(t, inside_count > 40, "%v: only %v pixels wholly inside, the shape is not where it should be", kind, inside_count)
	}
}

@(test)
a_gradient_shades_in_linear_light_from_one_side_to_the_other :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	target := create_render_target({width = SIZE, height = SIZE, no_depth = true})
	defer destroy_render_target(&target)

	for vertical in ([2]bool{false, true}) {
		render_target_start(&target, [4]f32{1, 0, 0, 1})
		camera_start(create_screen_camera(SIZE))
		render_gradient_rectangle({0, 0, 0}, {SIZE, SIZE}, {0, 0, 0, 1}, {1, 1, 1, 1}, vertical)
		camera_end()
		render_target_end()
		pixels := read_render_target_pixels(target, context.temp_allocator)

		worst := 0
		for step in 0 ..< SIZE {
			// Black to white across the quad: the overlay's alpha is linear across it, so pixel `step` is (step + 0.5) / 64
			// white in linear light, stored sRGB-encoded
			linear := (f32(step) + 0.5) / SIZE
			encoded := linear * 12.92 if linear <= 0.0031308 else 1.055 * math.pow(linear, 1 / 2.4) - 0.055
			want := int(math.round(encoded * 255))
			px, py := step, 20
			if vertical do px, py = 20, step // top to bottom: `from` at the top, row 0
			value := int(pixels[(py * SIZE + px) * 4])
			worst = max(worst, abs(value - want))
			// Green is 0 under the red clear only if the gradient covered it whole
			testing.expectf(t, pixels[(py * SIZE + px) * 4 + 1] == pixels[(py * SIZE + px) * 4], "vertical %v, step %v: not grey, the clear shows through", vertical, step)
		}
		testing.expectf(t, worst <= 2, "vertical %v: up to %v levels from the linear blend", vertical, worst)
	}
}

@(test)
a_2d_grid_draws_one_pixel_lines_at_any_zoom_endless_or_bounded :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	target := create_render_target({width = SIZE, height = SIZE, no_depth = true})
	defer destroy_render_target(&target)

	cell := [2]f32{16, 8}
	// The bounded grid is 96 by 16, wider than the view at zoom 1, so it is cut at the view's edges as well as ending at its
	// own top and bottom. It sits a tenth of a unit off the origin so its ends fall between pixel centres at both zooms
	cells := [2]int{6, 2}
	position := [3]f32{0.1, 0.1, 0}
	corner := position.xy - 0.5 * [2]f32{f32(cells.x), f32(cells.y)} * cell
	far_corner := corner + [2]f32{f32(cells.x), f32(cells.y)} * cell
	for bounded in ([2]bool{false, true}) {
		// Zoom 0.4 makes a cell 6.4 by 3.2 pixels, under the 4 pixel minimum on y, so nothing is drawn
		for zoom in ([3]f32{1, 2, 0.4}) {
			camera := create_screen_camera(SIZE)
			camera.zoom = zoom
			// A quarter-unit off the origin keeps every line's edges off the pixel centres, so no pixel is a coin toss
			camera.position.xy = {0.25, 0.25}
			camera.target.xy = {0.25, 0.25}
			render_target_start(&target, [4]f32{1, 1, 1, 1})
			camera_start(camera)
			if bounded {
				render_grid_2d(camera, position, cells, cell, {0, 0, 0, 1})
			} else {
				render_endless_grid_2d(camera, cell, {0, 0, 0, 1})
			}
			camera_end()
			render_target_end()
			pixels := read_render_target_pixels(target, context.temp_allocator)

			pixel := 1 / zoom
			drawn := cell.y >= pixel * 4
			lit, wrong := 0, 0
			first_wrong: [2]int
			for py in 0 ..< SIZE {
				for px in 0 ..< SIZE {
					world := [2]f32{(f32(px) - 31.5) * pixel + 0.25, (31.5 - f32(py)) * pixel + 0.25}
					origin := corner if bounded else {}
					local := world - origin
					on_column := abs(local.x - math.round(local.x / cell.x) * cell.x) < pixel / 2
					on_row := abs(local.y - math.round(local.y / cell.y) * cell.y) < pixel / 2
					if bounded {
						// A line runs the grid's length, from one edge to the other and no further
						on_column = on_column && world.y > corner.y && world.y < far_corner.y && world.x > corner.x - pixel && world.x < far_corner.x + pixel
						on_row = on_row && world.x > corner.x && world.x < far_corner.x && world.y > corner.y - pixel && world.y < far_corner.y + pixel
					}
					want := 0 if drawn && (on_column || on_row) else 255
					if want == 0 do lit += 1
					if abs(int(pixels[(py * SIZE + px) * 4]) - want) > 1 {
						if wrong == 0 do first_wrong = {px, py}
						wrong += 1
					}
				}
			}
			testing.expectf(t, wrong == 0, "bounded %v, zoom %v: %v pixels off, the first at %v", bounded, zoom, wrong, first_wrong)
			testing.expectf(t, drawn == (lit > 0), "bounded %v, zoom %v: %v line pixels expected, the grid is not where it should be", bounded, zoom, lit)
		}
	}
}

/*
	render_rectangle_outline's rotation turns all four strips about the pivot. A quarter turn of a 40x20 outline is a 20x40
	one, about its centre or (pivot {0, 0}) about its corner; at 45 degrees a see-through colour covers the ring's area once
*/
@(test)
a_turned_rectangle_outline_turns_its_four_strips_together :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if !testing.expect(t, ok, "no D3D12 WARP device") do return

	target := create_render_target({width = SIZE, height = SIZE, no_depth = true})
	defer destroy_render_target(&target)
	half_black := [4]f32{0, 0, 0, 0.5}
	Outline :: struct {
		position: [3]f32,
		size:     [2]f32,
		rotation: f32,
		pivot:    [2]f32,
	}
	draw :: proc(target: ^Render_Target, outline: Outline, color: [4]f32) -> []u8 {
		render_target_start(target, [4]f32{1, 1, 1, 1})
		camera_start(create_screen_camera(SIZE))
		render_rectangle_outline(outline.position, outline.size, 3, color, outline.rotation, outline.pivot)
		camera_end()
		render_target_end()
		return slice.clone(read_render_target_pixels(target^, context.temp_allocator), context.temp_allocator)
	}
	Pair :: struct {
		turned, upright: Outline,
	}
	pairs := [?]Pair{
		{{{0, 0, 0}, {40, 20}, math.PI / 2, {0.5, 0.5}}, {{0, 0, 0}, {20, 40}, 0, {0.5, 0.5}}},
		{{{4, -20, 0}, {40, 20}, math.PI / 2, {0, 0}}, {{-16, -20, 0}, {20, 40}, 0, {0, 0}}},
	}
	for pair, index in pairs {
		turned := draw(&target, pair.turned, half_black)
		upright := draw(&target, pair.upright, half_black)
		different, lit := 0, 0
		for at := 0; at < len(turned); at += 4 {
			if turned[at] != upright[at] do different += 1
			if upright[at] != 255 do lit += 1
		}
		testing.expectf(t, different == 0, "pair %v: %v pixels differ from the upright outline", index, different)
		testing.expectf(t, lit == 40 * 20 - 34 * 14, "pair %v: %v pixels lit, wanted the ring's %v", index, lit, 40 * 20 - 34 * 14)
	}

	// At 45 degrees: every covered pixel the same grey (no strip over another), and as many as the pixel centres inside the
	// turned ring, 360 by a count in Python (the ring is 324 units; at this placement its slanted edges happen to take 36 more centres than its area)
	slanted := draw(&target, {{0, 0, 0}, {40, 20}, math.PI / 4, {0.5, 0.5}}, half_black)
	shades: map[u8]int
	defer delete(shades)
	for at := 0; at < len(slanted); at += 4 do if slanted[at] != 255 do shades[slanted[at]] += 1
	testing.expectf(t, len(shades) == 1, "covered pixels come in %v shades, wanted one: %v", len(shades), shades)
	for _, count in shades do testing.expectf(t, count == 360, "%v pixels covered at 45 degrees, wanted 360", count)
}
