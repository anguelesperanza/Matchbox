package animation_layers

/*
	A reload that plays on the upper body while the legs keep walking underneath it, on a VRoid character. PC only: retargeting is.

		odin run examples/animation-layers        (from the repository root)

	It joins two files that were never made for each other: a `.vrm` as VRoid Studio exported it, and a clip library
	made for a different rig. The character says which of its bones is the chest, so nothing here names one. See docs/vrm.md.

	Neither file is committed. Put them in assets/models, or point at them with -define:MODEL=<path> and -define:CLIPS=<path>:
	- character.vrm: any VRM 0.0 or 1.0 character
	- UAL1_Standard.glb: Quaternius's CC0 "Universal Animation Library", from the pack's Unreal-Godot folder

	Things to try:
	- walk (WASD), then run (Shift). The clip changes when the state does
	- hold R while walking: the arms reload and the legs carry on, as the layer's mask is the chest and what hangs from it
	- hold R standing still, then start walking: the reload carries on over the new clip
	- H changes how much of the character's travel its hair and clothes feel: none (as VRoid ties them), a quarter, all of it
	- M steps through the moods, eased in and out, over whatever the body is doing. The eyes blink on their own
	- T turns VRoid's toon look on and off. It is a shader a game copies in: put matchbox/optional/shaders/mtoon*.pc.* in
	  assets/pc/shaders, or run from the repository root, where it is found in place
	- drag the mouse to orbit, wheel to zoom, F for how the camera steers, 1 2 3 for the shoulder. Escape quits
*/

import "core:fmt"
import "core:math"
import mb "../../matchbox"

MODEL :: #config(MODEL, "assets/models/character.vrm")
CLIPS :: #config(CLIPS, "assets/models/UAL1_Standard.glb")

Locomotion :: enum {
	IDLE,
	WALK,
	RUN,
}

main :: proc() {
	mb.init("animation layers", 1280, 720)
	defer mb.shutdown()

	model, model_ok := mb.load_model_from_path_checked(MODEL)
	source, source_ok := mb.load_animation_source(CLIPS)
	if model_ok == false || source_ok == false {
		mb.print("See the top of examples/animation-layers/main.odin for the two files this needs")
		return
	}
	defer mb.destroy(model)

	// The clips become the model's own, so the source can go straight away
	humanoid, _ := mb.map_humanoid_bones(model)
	added := mb.retarget_animations(&model, humanoid, source)
	mb.destroy_animation_source(source)
	mb.print_animations(model)
	if added == 0 do mb.print("No clips landed: do the clip file's bones have the names in UNREAL_BONE_NAMES?")

	animator := mb.create_animator(model)
	defer mb.destroy_animator(&animator)

	// Its hair and clothing, from the springs in the file. A character without any gets one that does nothing
	hair := mb.create_spring_bones(model)
	defer mb.destroy(hair)

	// The chest by role, not by name, so any VRM works. Two ancestors share the seam, or the waist creases where the clips meet
	upper_body:[]f32
	if chest, found := mb.get_humanoid_node(humanoid, .CHEST); found {
		upper_body = mb.calculate_animation_mask_below(model, chest, 2, context.allocator)
	}
	defer delete(upper_body)

	clips := [Locomotion]string {
		.IDLE = "Idle_Loop",
		.WALK = "Walk_Formal_Loop",
		.RUN = "Sprint_Loop",
	}
	speeds := [Locomotion]f32 {
		.IDLE = 0,
		.WALK = 1.6,
		.RUN = 6,
	}
	state := Locomotion.IDLE
	mb.play_animation(&animator, model, clips[state])

	mb.set_lights({mb.create_directional_light({0.4, -1, -0.7})})
	mb.set_lighting({enabled = true, ambient = {0.45, 0.45, 0.45, 1}})
	ground := mb.create_plane_model(60)
	defer mb.destroy(ground)
	font := mb.create_font(mb.DEFAULT_FONT_BYTES, 32, 90)
	defer mb.destroy_font(font)

	// The moods M steps through. A character without them just keeps its face
	moods := [?]mb.Expression{.NEUTRAL, .HAPPY, .ANGRY, .SAD, .RELAXED, .SURPRISED}
	mood := 0
	seconds:f32

	// VRoid's own look, when the shader is there to load
	toon, has_toon := mb.load_shader_checked("mtoon")
	if has_toon == false {
		assets := mb.mbi.asset_path
		mb.mbi.asset_path = "matchbox/optional/"
		toon, has_toon = mb.load_shader_checked("mtoon")
		mb.mbi.asset_path = assets
	}
	defer mb.destroy_shader(toon)
	is_toon := has_toon

	position:[3]f32
	rig := mb.create_third_person_camera(position, distance = 4, focus_offset = {0, 1.1, 0})

	for mb.is_running() {
		mb.poll_events()
		delta_time := mb.get_delta_time()
		if mb.is_key_pressed(.ESCAPE) do mb.stop_running()
		if mb.is_key_pressed(.F) {
			switch rig.steering {
			case .CAMERA: rig.steering = .STRAFE
			case .STRAFE: rig.steering = .CHARACTER
			case .CHARACTER: rig.steering = .CAMERA
			}
		}
		if mb.is_key_pressed(._1) do rig.shoulder = .CENTER
		if mb.is_key_pressed(._2) do rig.shoulder = .LEFT
		if mb.is_key_pressed(._3) do rig.shoulder = .RIGHT

		mb.update_third_person_input(&rig)
		state = .IDLE
		if rig.move != {0, 0, 0} do state = .RUN if mb.is_key_held(.LEFT_SHIFT) else .WALK
		position += rig.move * speeds[state] * delta_time
		mb.follow_third_person_camera(&rig, position, delta_time)
		mb.play_animation(&animator, model, clips[state]) // asking for the clip already playing changes nothing

		// The layer fades itself in and out over a fifth of a second
		if len(upper_body) > 0 && mb.is_key_pressed(.R) do mb.play_animation_layer(&animator, model, 0, "Pistol_Reload", upper_body, looping = false)
		if mb.is_key_held(.R) == false do mb.stop_animation_layer(&animator, 0)

		if mb.is_key_pressed(.M) do mood = (mood + 1) % len(moods)
		for entry, index in moods {
			weight, target := mb.get_expression_weight(animator, model, entry), f32(1 if index == mood else 0)
			mb.set_expression_weight(&animator, model, entry, weight + clamp(target - weight, -6 * delta_time, 6 * delta_time))
		}
		// A blink of a sixth of a second every three and a half, but not over a mood, most of which move the lids too
		seconds += delta_time
		blink := max(0, 1 - abs(math.mod(seconds, 3.5) - 3.4) * 12)
		mb.set_expression_weight(&animator, model, .BLINK, blink if mood == 0 else 0)
		mb.update_animator(&animator, model, delta_time)

		if mb.is_key_pressed(.T) && has_toon do is_toon = !is_toon
		if mb.is_key_pressed(.H) do hair.travel = 0.25 if hair.travel == 0 else 1 if hair.travel < 1 else 0
		// A VRoid character faces +Z once loaded, whichever version of VRM it is
		transform := mb.create_transform(position, mb.calculate_facing_rotation(rig.facing, .POS_Z))
		mb.update_spring_bones(&hair, model, &animator, transform, delta_time) // after the clips, or they put the hair back

		mb.render_start()
		mb.clear_background(mb.CORNFLOWER_BLUE)
		mb.camera_start(rig.camera)
		mb.render_model(ground, [3]f32{0, 0, 0}, tint = {0.42, 0.47, 0.40, 1})
		mb.render_grid(30, 2, {1, 1, 1, 0.2}, 0.01)
		if is_toon do mb.set_shader(toon) // each part's own toon settings go to it with the part
		mb.render_model(model, animator, transform)
		mb.set_shader({})
		mb.camera_end()

		mb.screen_start()
		visible_min, visible_max := mb.calculate_visible_rectangle()
		baseline := visible_max.y - 0.2 - font.ascent / font.pixels_per_unit
		lines := [?]string {
			"WASD to walk, Shift to run, drag the mouse to orbit, wheel to zoom",
			"hold R to reload: upper body only, the legs carry on",
			fmt.tprintf("%v  layer %.0f%%  camera steering %v  hair feels %.2f of the travel (H)", state, animator.layers[0].fade.level * 100, rig.steering, hair.travel),
			fmt.tprintf("mood %v (M)  %s (T)", moods[mood], "toon" if is_toon else "ordinary light" if has_toon else "no toon shader found"),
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
