package level_check

/*
	P1's check: a level file with models loads and draws on every target (docs/parity_plan.md). Run from the repository
	root: `odin run examples/level-check` on PC, or `3ds_build.bat examples\level-check` / `vita_build.bat
	examples\level-check`.

	The level is assets/levels/level_check.json in this folder, written by hand. The handheld builds pack it from here
	(romfs:/levels/, app0:/assets/levels/); PC reads the path from the working directory and does not look in an example's
	own folder, so on PC copy it to the root's assets/levels first. Its models are the root's assets/models/test_crate.glb
	(`python tools/make_test_model.py` writes it) and a generated sphere.

	What should show, unlit on a dark grey background: an orange/white checkered crate on the left, the same crate tinted
	blue on the right, and a green sphere between them. Two crates share one model, so the level loads two models for three
	entities. The text reads the level's own state rather than what is expected of it, so a model that failed shows as one
	fewer loaded and a red box where it should be. SELECT or Escape quits
*/

import "core:fmt"
import mb "../../matchbox"
import "../../matchbox/level"

main :: proc() {
	mb.init("level-check", 960, 544)
	font := mb.create_font(mb.DEFAULT_FONT_BYTES, 32)

	// The same path on every target: load_level finds the packed copy on a handheld
	scene, load_error := level.load_level("assets/levels/level_check.json")
	loaded := load_error == nil

	models_loaded := 0
	for _, model in scene.runtime.models {
		if model != nil do models_loaded += 1
	}
	entities_without_model := 0
	for entity in scene.entities {
		component, has_model := entity.model.?
		if has_model && component.model == nil do entities_without_model += 1
	}

	mb.set_lighting(level.get_level_lighting(&scene))

	camera := mb.Camera {
		position = {0, 2, 6},
		target = {0, 0.5, 0},
		up = {0, 1, 0},
		fov_y = 50,
		near = 0.1,
		far = 100,
		zoom = 1,
		projection = .PERSPECTIVE,
	}

	lines := [?]string {
		"level-check",
		"level loaded" if loaded else fmt.aprintf("level not loaded: %v", load_error),
		fmt.aprintf("entities %d", len(scene.entities)),
		fmt.aprintf("models %d of %d", models_loaded, len(scene.runtime.models)),
		fmt.aprintf("missing %d", entities_without_model),
	}

	for mb.is_running() {
		mb.poll_events()
		if mb.is_key_pressed(.ESCAPE) || mb.is_gamepad_pressed(.SELECT) do mb.stop_running()

		level.update_level(&scene)

		mb.render_start()
		mb.clear_background(scene.settings.background if loaded else {0.1, 0.1, 0.1, 1})

		mb.camera_start(camera)
		level.render_level(&scene)
		mb.camera_end()

		mb.screen_start()
		visible_min, visible_max := mb.calculate_visible_rectangle()
		margin :f32 = 0.2
		// The cursor y of a line is its baseline, so the first sits one ascent below the top edge
		baseline := visible_max.y - margin - font.ascent / font.pixels_per_unit
		for line in lines {
			mb.render_text(font, line, {visible_min.x + margin, baseline, 0})
			baseline -= mb.calculate_line_height(font)
		}
		mb.screen_end()

		mb.render_end()
	}

	level.destroy_level(&scene)
	mb.destroy_font(font)
	mb.shutdown()
}
