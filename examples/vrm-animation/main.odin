package vrm_animation

/*
	Plays VRM Animation files (.vrma) on a VRM character: the quickest way to look at a clip just exported from Blender. PC only.

		odin run examples/vrm-animation -- character.vrm                     (from the repository root: plays wave.vrma, beside this file)
		odin run examples/vrm-animation -- character.vrm bow.vrma run.vrma   (your own clips, as many as you like)

	The character is any VRM 0.0 or 1.0 file and needs no preparing. How to make a clip in Blender is in docs/vrm.md.

	- LEFT and RIGHT change the clip, SPACE pauses, and while paused A and D step a 30th of a second
	- L loops the clip or plays it once, R starts it again
	- T turns VRoid's toon look on and off
	- drag the mouse to orbit, wheel to zoom. Escape quits
*/

import "core:fmt"
import "core:math"
import "core:os"
import mb "../../matchbox"

main :: proc() {
	if len(os.args) < 2 {
		mb.print("Which character? odin run examples/vrm-animation -- character.vrm [clip.vrma ...]")
		return
	}
	clip_paths := os.args[2:] if len(os.args) > 2 else []string{"examples/vrm-animation/wave.vrma"}

	mb.init("vrm animation", 1280, 720)
	defer mb.shutdown()

	model, model_ok := mb.load_model_from_path_checked(os.args[1])
	if model_ok == false do return // it has said why
	defer mb.destroy(model)

	// This is all a .vrma needs: both files say which of their nodes is which bone
	humanoid, _ := mb.map_humanoid_bones(model)
	for path in clip_paths {
		source, source_ok := mb.load_animation_source(path)
		if source_ok == false do continue
		if mb.retarget_animations(&model, humanoid, source) == 0 do mb.print("Nothing in this file moves the character:", path)
		mb.destroy_animation_source(source)
	}
	mb.print_animations(model)
	if len(model.animations) == 0 do return

	animator := mb.create_animator(model)
	defer mb.destroy_animator(&animator)
	hair := mb.create_spring_bones(model)
	defer mb.destroy(hair)

	clip, looping := 0, true
	mb.play_animation_index(&animator, model, clip, looping)

	mb.set_lights({mb.create_directional_light({0.4, -1, -0.7})})
	mb.set_lighting({enabled = true, ambient = {0.45, 0.45, 0.45, 1}})
	ground := mb.create_plane_model(20)
	defer mb.destroy(ground)
	font := mb.create_font(mb.DEFAULT_FONT_BYTES, 32, 90)
	defer mb.destroy_font(font)

	// The shader is found in place when this is run from the repository root; a game copies it into its own assets
	assets := mb.mbi.asset_path
	mb.mbi.asset_path = "matchbox/optional/"
	toon, has_toon := mb.load_shader_checked("mtoon")
	mb.mbi.asset_path = assets
	defer mb.destroy_shader(toon)
	is_toon := has_toon

	rig := mb.create_third_person_camera(distance = 2, focus_offset = {0, 1, 0}, pitch = -0.1)
	transform := mb.create_transform({0, 0, 0}, mb.calculate_facing_rotation(math.PI, .POS_Z)) // towards the camera
	paused := false

	for mb.is_running() {
		mb.poll_events()
		if mb.is_key_pressed(.ESCAPE) do mb.stop_running()
		mb.update_third_person_input(&rig)
		mb.follow_third_person_camera(&rig, {0, 0, 0}, mb.get_delta_time())

		restart := mb.is_key_pressed(.R)
		if mb.is_key_pressed(.RIGHT) do clip, restart = (clip + 1) % len(model.animations), true
		if mb.is_key_pressed(.LEFT) do clip, restart = (clip + len(model.animations) - 1) % len(model.animations), true
		if mb.is_key_pressed(.L) do looping, restart = !looping, true
		if restart {
			mb.play_animation_index(&animator, model, clip, looping)
			animator.time, animator.playing = 0, true // asking for the clip already playing changes nothing, so it is wound back here
			animator.blend.active = false // no fade: this is for seeing the clip as it is, and a paused fade would never end
		}

		if mb.is_key_pressed(.SPACE) do paused = !paused
		delta_time := mb.get_delta_time()
		if paused {
			delta_time = 0
			if mb.is_key_pressed(.D) do delta_time = 1.0 / 30
			if mb.is_key_pressed(.A) do delta_time = -1.0 / 30
			if delta_time != 0 do animator.playing = true // a clip played once has stopped at its end
		}
		mb.update_animator(&animator, model, delta_time)
		if delta_time > 0 do mb.update_spring_bones(&hair, model, &animator, transform, delta_time)

		if mb.is_key_pressed(.T) && has_toon do is_toon = !is_toon

		mb.render_start()
		mb.clear_background(mb.CORNFLOWER_BLUE)
		mb.camera_start(rig.camera)
		mb.render_model(ground, [3]f32{0, 0, 0}, tint = {0.42, 0.47, 0.40, 1})
		mb.render_grid(10, 1, {1, 1, 1, 0.2}, 0.01)
		if is_toon do mb.set_shader(toon)
		mb.render_model(model, animator, transform)
		mb.set_shader({})
		mb.camera_end()

		mb.screen_start()
		visible_min, visible_max := mb.calculate_visible_rectangle()
		baseline := visible_max.y - 0.2 - font.ascent / font.pixels_per_unit
		playing := model.animations[clip]
		lines := [?]string {
			fmt.tprintf("%s  %.2f of %.2f s  (%d of %d, LEFT and RIGHT)", playing.name, animator.time, playing.duration, clip + 1, len(model.animations)),
			fmt.tprintf("%s (L)  %s (SPACE, then A and D)  R starts again", "looping" if looping else "once", "paused" if paused else "playing"),
			fmt.tprintf("%d bone tracks, %d face tracks  %s (T)", len(playing.tracks), len(playing.morph_tracks), "toon" if is_toon else "ordinary light"),
		}
		for line in lines {
			mb.render_text(font, line, {visible_min.x + 0.2, baseline, 0})
			baseline -= mb.calculate_line_height(font)
		}
		mb.screen_end()
		mb.render_end()
		free_all(context.temp_allocator) // the lines of text above
	}
}
