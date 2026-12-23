package physics_check

/*
	Physics check
	=============
	Whether physics runs on every target, and how long its step takes (#153, #154). check_matchbox_physics asks Matchbox's own procedures (physics.odin). The
	rest calls Box3D itself, which a game never needs to: the timing wants sleeping off, and the calls' own answers show a wrong calling convention.

	First a few answers are checked, chosen for how they cross from Odin to C: floats by value, a small and a large struct returned, a
	quaternion, a ray. A wrong calling convention gives garbage there and nothing else says so. Then scenes run for two seconds each, a step
	a frame, with sleeping off so no step is a free one:

		a game      a floor, 40 fixed boxes, 5 loose ones, a capsule walking into things, 10 rays a frame
		towers      10 to 200 boxes, stacked five high

	Each reports its average and worst step, the frame's own time not counted, and a number made of where everything ended to the last bit.
	That number should be the same on every target.

		check: physics-check, failures 0

	On a New 3DS it runs twice, at the old speed and the new, and says how many times the old speed Matchbox had started it at: about 3 or more, where an
	emulator, which has one speed, says 1. START or ESCAPE quits.
*/

import "core:fmt"
import "core:math"
import "core:math/linalg"

import mb "../../matchbox"
import "../../matchbox/level"
import b3 "vendor:box3d"

STEPS :: 120 // two seconds a scene; the first quarter, while things land, is not timed

Scene :: struct {
	name:string,
	boxes:int, // loose ones
	is_game:bool,
}

Result :: struct {
	average, worst:f32, // milliseconds a step
	hash:u32,
}

World :: struct {
	id:b3.WorldId,
	bodies:[dynamic]b3.BodyId, // the loose boxes, then the capsule in the game scene
	walker:b3.BodyId,
}

create_box :: proc(world:b3.WorldId, position, half:[3]f32, type:b3.BodyType) -> b3.BodyId {
	body := b3.DefaultBodyDef()
	body.type = type
	body.position = position
	body.enableSleep = false
	id := b3.CreateBody(world, body)
	hull := b3.MakeBoxHull(half.x, half.y, half.z)
	_ = b3.CreateHullShape(id, b3.DefaultShapeDef(), &hull.base)
	return id
}

create_world :: proc(scene:Scene) -> (world:World) {
	definition := b3.DefaultWorldDef()
	definition.enableSleep = false
	world.id = b3.CreateWorld(definition)
	create_box(world.id, {0, -0.5, 0}, {50, 0.5, 50}, .staticBody)

	for i in 0 ..< scene.boxes {
		tower := i / 5
		position := [3]f32{f32(tower % 8) * 1.5 - 5.25, 0.26 + f32(i % 5) * 0.52, -f32(tower / 8) * 1.5}
		append(&world.bodies, create_box(world.id, position, {0.25, 0.25, 0.25}, .dynamicBody))
	}
	if scene.is_game == false do return

	for i in 0 ..< 40 do create_box(world.id, {f32(i % 10) * 2 - 9, 0.5, -3 - f32(i / 10) * 2}, {0.5, 0.5, 0.5}, .staticBody)
	body := b3.DefaultBodyDef()
	body.type = .dynamicBody
	body.position = {-7, 0, 0}
	body.enableSleep = false
	body.motionLocks = {angularX = true, angularY = true, angularZ = true}
	world.walker = b3.CreateBody(world.id, body)
	capsule := b3.Capsule{center1 = {0, 0.3, 0}, center2 = {0, 1.5, 0}, radius = 0.3}
	_ = b3.CreateCapsuleShape(world.walker, b3.DefaultShapeDef(), &capsule)
	append(&world.bodies, world.walker)
	return
}

destroy_world :: proc(world:^World) {
	b3.DestroyWorld(world.id)
	delete(world.bodies)
	world^ = {}
}

step_world :: proc(world:World, scene:Scene) {
	if scene.is_game {
		b3.Body_SetLinearVelocity(world.walker, {3, b3.Body_GetLinearVelocity(world.walker).y, 0})
		at := b3.Body_GetPosition(world.walker)
		for i in 0 ..< 10 {
			angle := f32(i) * math.TAU / 10
			_ = b3.World_CastRayClosest(world.id, at + {0, 1, 0}, {math.cos(angle) * 20, 0, math.sin(angle) * 20}, b3.DefaultQueryFilter())
		}
	}
	b3.World_Step(world.id, 1.0 / 60, 4)
}

/*Microseconds for ten boxes to land and stand for two seconds: long enough to time, short enough not to notice*/
time_work :: proc() -> u64 {
	world := create_world({boxes = 10})
	defer destroy_world(&world)
	start := read_microseconds()
	for _ in 0 ..< STEPS do step_world(world, {})
	return read_microseconds() - start
}

/*FNV-1a over the bits of every position and rotation*/
calculate_hash :: proc(world:World) -> u32 {
	hash:u32 = 2166136261
	for body in world.bodies {
		position, rotation := b3.Body_GetPosition(body), b3.Body_GetRotation(body)
		for value in ([7]f32{position.x, position.y, position.z, rotation.x, rotation.y, rotation.z, rotation.w}) do hash = (hash ~ transmute(u32)value) * 16777619
	}
	return hash
}

check :: proc(failures:^int, passed:bool, name:string, got:any) {
	mb.print("physics-check:", "ok  " if passed else "FAIL", name, got)
	if passed == false do failures^ += 1
}

/*What crosses between Odin and C, each with an answer known beforehand*/
check_calls :: proc(failures:^int) {
	is_near :: proc(a, b:[3]f32, by:f32 = 0.01) -> bool {
		return linalg.length(a - b) < by
	}
	definition := b3.DefaultWorldDef()
	check(failures, is_near(definition.gravity, {0, -10, 0}, 0.3), "a struct returned", definition.gravity)
	turn := b3.MakeQuatFromAxisAngle({0, 1, 0}, math.PI / 2)
	check(failures, abs(turn.y - 0.70711) < 0.001 && abs(turn.w - 0.70711) < 0.001 && abs(turn.x) < 0.001, "a quaternion from floats", turn)
	hull := b3.MakeBoxHull(1, 2, 3)
	corner:[3]f32
	for point in hull.boxPoints do corner = linalg.max(corner, point)
	check(failures, is_near(corner, {1, 2, 3}), "three floats, a large struct back", corner)

	world := b3.CreateWorld(definition)
	defer b3.DestroyWorld(world)
	create_box(world, {0, -0.5, 0}, {50, 0.5, 50}, .staticBody)
	crate := create_box(world, {0, 3, 0}, {0.2, 0.2, 0.2}, .dynamicBody)
	mover := create_box(world, {5, 5, 0}, {0.2, 0.2, 0.2}, .kinematicBody)
	b3.Body_SetLinearVelocity(mover, {1, 0, -2})
	for _ in 0 ..< 180 do b3.World_Step(world, 1.0 / 60, 4)
	check(failures, is_near(b3.Body_GetPosition(crate), {0, 0.2, 0}, 0.02), "a crate rests on the floor", b3.Body_GetPosition(crate))
	check(failures, is_near(b3.Body_GetPosition(mover), {8, 5, -6}, 0.02), "a moving body gets there", b3.Body_GetPosition(mover))
	ray := b3.World_CastRayClosest(world, {0, 5, 0}, {0, -10, 0}, b3.DefaultQueryFilter())
	check(failures, ray.hit && is_near(ray.point, {0, 0.4, 0}, 0.02) && is_near(ray.normal, {0, 1, 0}), "a ray finds its top", ray.point)
}

/*Matchbox's physics as a game uses it: a level's floor and crate, a player that walks and falls, a ray, and a crate picked up and put down*/
check_matchbox_physics :: proc(failures:^int) {
	is_near :: proc(a, b:[3]f32, by:f32 = 0.03) -> bool {
		return linalg.length(a - b) < by
	}
	Category :: enum {
		WORLD,
		PLAYER,
	}
	Categories :: bit_set[Category; u64]
	world, player_category := mb.get_category_bits(Categories{.WORLD}), mb.get_category_bits(Categories{.PLAYER})

	mb.create_physics()
	defer mb.destroy_physics()
	floor := level.create_collider_body({kind = .BOX, offset = {0, -0.5, 0}, half_extents = {50, 0.5, 50}, rotation = 1, density = 1, friction = 0.6}, world)
	crate := mb.create_box_body(position = {0, 2, 0}, half_extents = {0.25, 0.25, 0.25}, offset = {0, 0.25, 0}, type = .DYNAMIC, category = world, rotation = linalg.quaternion_angle_axis_f32(math.PI / 2, {0, 1, 0}))
	player := mb.create_capsule_body(position = {4, 3, 0}, radius = 0.4, type = .DYNAMIC, category = player_category, friction = 0, locks = {.ANGULAR_X, .ANGULAR_Y, .ANGULAR_Z})
	for _ in 0 ..< 120 {
		mb.set_body_linear_velocity(&player, {1, mb.get_body_linear_velocity(&player).y, 0})
		mb.update_physics(1.0 / 60)
	}
	check(failures, is_near(mb.get_body_origin(&crate), {}), "mb: a crate is drawn on the floor", mb.get_body_origin(&crate))
	turn := mb.get_body_rotation(&crate)
	check(failures, abs(abs(turn.y) - 0.7071) < 0.01, "mb: and is still turned", turn)
	check(failures, is_near(mb.get_body_position(&player), {6, 0.9, 0}, 0.06), "mb: a player walks and falls", mb.get_body_position(&player))

	down := mb.Ray{{6, 5, 0}, {0, -1, 0}}
	seen := mb.cast_ray(down, 10)
	check(failures, mb.is_body_hit(seen, &player) && is_near(seen.point, {6, 1.8, 0}, 0.08), "mb: a ray sees the player", seen.point)
	seen = mb.cast_ray(down, 10, world)
	check(failures, mb.is_body_hit(seen, &floor) && is_near(seen.normal, {0, 1, 0}), "mb: and not through its mask", seen.normal)
	check(failures, mb.cast_ray(down, 1).hit == false, "mb: nor past its distance", false)

	for _ in 0 ..< 30 {
		mb.hold_body(&crate, {-3, 2, 1})
		mb.update_physics(1.0 / 60)
	}
	check(failures, is_near(mb.get_body_position(&crate), {-3, 2, 1}), "mb: a held crate stays", mb.get_body_position(&crate))
	placed := mb.place_body(&crate, mb.cast_ray({{-5, 3, 0}, {0, -1, 0}}, 10, world))
	for _ in 0 ..< 60 do mb.update_physics(mb.get_delta_time() if mb.get_delta_time() > 0 else 1.0 / 60)
	check(failures, placed && is_near(mb.get_body_position(&crate), {-5, 0.25, 0}), "mb: and is put down", mb.get_body_position(&crate))
	mb.destroy(&crate)
	check(failures, crate == {}, "mb: and is taken out", crate.id)
}

main :: proc() {
	mb.init("Matchbox physics check", 960, 544)
	defer mb.shutdown()
	window := mb.get_window_size()
	scale := f32(window.y) / 240
	mb.set_screen_height(f32(window.y))
	font := mb.create_font(mb.DEFAULT_FONT_BYTES, 10 * scale, 1)
	defer mb.destroy(font)
	mb.set_lights({mb.create_directional_light({-0.5, -1, -0.6})})
	mb.set_lighting({enabled = true, ambient = {0.4, 0.4, 0.4, 1}})
	cube := mb.create_cube_model()
	defer mb.destroy(cube)
	camera := mb.create_camera_3d({0, 5, 11}, {0, 0.5, -2}, 50)

	failures := 0
	check_calls(&failures)
	check_matchbox_physics(&failures)

	scenes := [?]Scene {
		{"a game", 5, true},
		{"10 boxes", 10, false},
		{"25 boxes", 25, false},
		{"50 boxes", 50, false},
		{"100 boxes", 100, false},
		{"200 boxes", 200, false},
	}
	results:[2][len(scenes)]Result
	// The same work at the speed init left and at the old one
	started := time_work()
	speeds := 2 if mb.is_fast_processor() else 1
	mb.set_fast_processor(false)
	if mb.is_fast_processor() do check(&failures, false, "the fast speed turns off", speeds)
	started_at := f32(time_work()) / f32(max(started, 1))
	if speeds == 2 do mb.print(fmt.tprintf("physics-check: started at %.1f times the old speed", started_at))
	speed, index, steps := 0, 0, 0
	world := create_world(scenes[0])
	is_done := false

	for mb.is_running() {
		mb.poll_events()
		if mb.is_key_pressed(.ESCAPE) || mb.is_gamepad_pressed(.START) do mb.stop_running()

		if is_done == false {
			result := &results[speed][index]
			start := read_microseconds()
			step_world(world, scenes[index])
			taken := f32(read_microseconds() - start) / 1000
			steps += 1
			if steps > STEPS / 4 {
				result.average += taken / (STEPS - STEPS / 4)
				result.worst = max(result.worst, taken)
			}
			if steps == STEPS {
				result.hash = calculate_hash(world)
				mb.print(fmt.tprintf("physics-check: speed %d, %s: %.2f ms, worst %.2f, ended %8x", speed, scenes[index].name, result.average, result.worst, result.hash))
				if scenes[index].is_game == false {
					top := b3.Body_GetPosition(world.bodies[4])
					if abs(top.y - 2.25) > 0.05 do check(&failures, false, "the first tower stands", top)
				}
				steps = 0
				index += 1
				if index == len(scenes) {
					index = 0
					speed += 1
					mb.set_fast_processor(speed == 1)
				}
				if speed < speeds {
					destroy_world(&world)
					world = create_world(scenes[index])
				} else {
					is_done = true
					for result, i in results[1] do if speeds == 2 && result.hash != results[0][i].hash do check(&failures, false, "both speeds end the same", scenes[i].name)
					mb.print(fmt.tprintf("check: physics-check, failures %d", failures))
				}
			}
		}

		mb.render_start()
		mb.clear_background({0.08, 0.08, 0.1, 1})
		mb.camera_start(camera)
		mb.render_model(cube, mb.Transform{position = {0, -0.5, 0}, rotation = 1, scale = {30, 1, 30}}, {0.3, 0.35, 0.3, 1})
		for body in world.bodies {
			position := b3.Body_GetPosition(body)
			size := [3]f32{0.6, 1.8, 0.6} if body == world.walker else [3]f32{0.5, 0.5, 0.5}
			if body == world.walker do position.y += 0.9
			mb.render_model(cube, mb.Transform{position = position, rotation = b3.Body_GetRotation(body), scale = size}, {0.85, 0.6, 0.3, 1})
		}
		mb.camera_end()

		mb.screen_start()
		corner := mb.calculate_anchor_position(.TOP_LEFT, {6 * scale, -14 * scale})
		for scene, i in scenes {
			line := fmt.tprintf("%s  %.2f ms, worst %.2f", scene.name, results[0][i].average, results[0][i].worst)
			if speeds == 2 do line = fmt.tprintf("%s   fast %.2f, worst %.2f", line, results[1][i].average, results[1][i].worst)
			mb.render_text(font, line, corner - {0, f32(i) * 13 * scale, 0})
		}
		mb.render_text(font, fmt.tprintf("done, failures %d", failures) if is_done else "measuring", corner - {0, len(scenes) * 13 * scale, 0})
		if speeds == 2 do mb.render_text(font, fmt.tprintf("started at %.1f times the old speed", started_at), corner - {0, (len(scenes) + 1) * 13 * scale, 0})
		mb.screen_end()
		mb.render_end()
		free_all(context.temp_allocator)
	}
	destroy_world(&world)
}
