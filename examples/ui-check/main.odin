package ui_check

/*
	A window to see Matchbox's UI and the 3D editor pieces working together. Run from the repository root:
	`odin run examples/ui-check`. Escape quits.

	What should show: a dark window. On the left a panel with a button, a ticked toggle, a text field (click it and type), a number
	field (drag it sideways, or click and type), a dropdown (its list opens over everything) and a status line. Under them a scroll
	view of 40 rows, which the wheel scrolls and whose bar can be dragged; the rows are cut off cleanly at the view's edges. On the
	right a 3D viewport drawn into a render target and put in a rectangle: a ground grid with the two axes brighter, a wire box
	standing on it, and a small green square that follows the pointer over the ground (the ray from the pointer meets the floor).
	The title line says where.
*/

import "core:fmt"

import mb "../../matchbox"

State :: struct {
	toggle_value:  bool,
	number_value:  f32,
	number_field:  mb.Number_Field,
	text_field:    mb.Text_Field,
	dropdown:      mb.Dropdown,
	scroll:        mb.Scroll_View,
	status:        mb.Status_Line,
	hit:           [3]f32,
	hit_valid:     bool,
}

OPTIONS := []string{"Move", "Rotate", "Scale"}

main :: proc() {
	mb.init("ui check", 1280, 720)

	state := State{toggle_value = true, number_value = 1.5}
	state.text_field.placeholder = "name"
	state.text_field.label = "Name"
	mb.set_status(&state.status, "Ready", .GOOD)

	viewport_size := [2]f32{560, 420}
	target := mb.create_render_target({width = i32(viewport_size.x), height = i32(viewport_size.y)})
	camera := mb.create_camera_3d({6, 6, 8}, {0, 0, 0}, 50)

	for mb.is_running() {
		mb.poll_events()
		if mb.is_key_pressed(.ESCAPE) do mb.stop_running()

		mb.ui_frame_start()
		screen := mb.get_screen_rectangle()

		// The 3D view
		viewport := mb.create_rectangle({screen.max.x - viewport_size.x - 20, screen.max.y - 60}, viewport_size)
		ray := mb.calculate_ray_from_screen(camera, mb.get_pointer_position(), viewport.min, viewport.max)
		distance, hit := mb.calculate_ray_plane(ray, {0, 0, 0}, {0, 1, 0})
		state.hit_valid = hit && mb.is_point_in_rectangle(mb.get_pointer_position(), viewport.min, viewport.max)
		if state.hit_valid do state.hit = mb.calculate_ray_point(ray, distance)

		mb.render_start()
		mb.render_target_start(&target, [4]f32{0.12, 0.13, 0.17, 1})
		mb.camera_start(camera)
		mb.render_grid(20, 1, {0.5, 0.5, 0.55, 0.5})
		mb.render_bounds_wires({-1, 0, -1}, {1, 2, 1}, {1, 0.8, 0.2, 1})
		if state.hit_valid do mb.render_bounds_wires(state.hit - {0.25, 0, 0.25}, state.hit + {0.25, 0.01, 0.25}, {0.3, 1, 0.4, 1})
		mb.camera_end()
		mb.render_target_end()

		mb.clear_background({0.08, 0.08, 0.1, 1})
		mb.screen_start()

		// The widgets, down the left from a top edge
		x := screen.min.x + 20
		top := screen.max.y - 60
		mb.render_text(mb.get_default_ui_font()^, "Matchbox UI check", {x, screen.max.y - 40, 0}, mb.WHITE)

		if mb.button(mb.create_rectangle({x, top}, {160, 32}), "Click me") {
			mb.set_status(&state.status, "Button clicked", .INFO, 3)
		}
		top -= 44
		if mb.toggle(mb.create_rectangle({x, top}, {200, 24}), &state.toggle_value, "A toggle") {
			mb.set_status(&state.status, fmt.tprintf("Toggle is %v", state.toggle_value), .WARN, 3)
		}
		top -= 40

		mb.place_text_field(&state.text_field, {x, top}, {240, 30})
		mb.update_text_field(&state.text_field)
		mb.render_text_field(&state.text_field)
		top -= mb.calculate_text_field_height(&state.text_field, 30) + 12

		mb.number_field(&state.number_field, mb.create_rectangle({x, top}, {240, 30}), &state.number_value)
		top -= 42

		mb.dropdown(&state.dropdown, mb.create_rectangle({x, top}, {240, 30}), OPTIONS)
		top -= 46

		// A scroll view of rows, clipped to its panel
		panel := mb.create_rectangle({x, top}, {300, 220})
		mb.render_rectangle({panel.min.x, panel.min.y, 0}, mb.calculate_rectangle_size(panel), {0.14, 0.14, 0.18, 1}, pivot = {0, 0})
		origin := mb.scroll_start(&state.scroll, panel, 40 * 28)
		for row in 0 ..< 40 {
			row_rectangle := mb.create_rectangle({origin.x, origin.y - f32(row) * 28}, {280, 26})
			mb.render_rectangle({row_rectangle.min.x, row_rectangle.min.y, 0}, mb.calculate_rectangle_size(row_rectangle), {0.2, 0.22, 0.3, 1} if row % 2 == 0 else {0.17, 0.18, 0.25, 1}, pivot = {0, 0})
			mb.render_text(mb.get_default_ui_font()^, fmt.tprintf("Row %d", row), {row_rectangle.min.x + 8, mb.calculate_baseline_centred(mb.get_default_ui_font(), row_rectangle), 0}, mb.WHITE)
		}
		mb.scroll_end(&state.scroll)

		mb.render_status(&state.status, {x, panel.min.y - 12})

		// The viewport
		mb.render_texture_rectangle(target.texture, {viewport.min.x, viewport.min.y, 0}, mb.calculate_rectangle_size(viewport), pivot = {0, 0})
		mb.render_rectangle_outline({viewport.min.x, viewport.min.y, 0}, mb.calculate_rectangle_size(viewport), 1, {0.4, 0.4, 0.5, 1}, pivot = {0, 0})
		text := "Move the pointer over the ground"
		if state.hit_valid do text = fmt.tprintf("Ground at x %.2f  z %.2f", state.hit.x, state.hit.z)
		mb.render_text(mb.get_default_ui_font()^, text, {viewport.min.x, viewport.min.y - 28, 0}, mb.WHITE)

		// Last, so it is on top: the dropdown's open list
		mb.render_dropdown_overlay(&state.dropdown, OPTIONS)

		mb.screen_end()
		mb.render_end()
		mb.ui_frame_end()
		free_all(context.temp_allocator)
	}
}
