package level

/*
	Fading what hides the player
	----------------------------
	A drift camera does not move round what stands between it and the player: the thing fades out of the way, as a dissolve
	(mb.render_model's `fade`), and back once it is clear. The level says what may fade and what fades together; the game
	asks find_hiding_entities each frame, eases the amounts and sets them with set_entity_fade, and render_level draws them.
*/

import "core:math"

// Its own enum, not Matchbox's, for the reason `Tonemap` gives. NEVER is the zero, so nothing fades unless the level says so
Level_Fade_Mode :: enum {
	NEVER, // the ground, the sky, anything whose loss would show the void
	WHEN_HIDING, // fades while it stands between the camera and the player
}

Fade_Component :: struct {
	mode:  Level_Fade_Mode,
	group: int, // 0 fades on its own; otherwise everything with the same group fades together, so a building's walls, roof and sign go as one
}

// The entity's fade component, NEVER when it has none. Every field's zero already means its default, so nothing is filled in
get_entity_fade_settings :: proc(level: ^Level, handle: Entity_Handle) -> Fade_Component {
	entity := get_entity(level, handle)
	if entity == nil do return {}
	return entity.fade.? or_else {}
}

// How faded the entity's model is drawn: 0 whole, 1 gone. Clamped to that range. Kept on the level, never saved
set_entity_fade :: proc(level: ^Level, handle: Entity_Handle, amount: f32) {
	entity := get_entity(level, handle)
	if entity == nil do return
	entity.fade_amount = clamp(amount, 0, 1)
}

get_entity_fade :: proc(level: ^Level, handle: Entity_Handle) -> f32 {
	entity := get_entity(level, handle)
	if entity == nil do return 0
	return entity.fade_amount
}

// Stops the entity being drawn, shadow included, or starts it again; its children keep their own flag. Kept on the level, never saved
set_entity_hidden :: proc(level: ^Level, handle: Entity_Handle, hidden: bool) {
	entity := get_entity(level, handle)
	if entity == nil do return
	entity.hidden = hidden
}

is_entity_hidden :: proc(level: ^Level, handle: Entity_Handle) -> bool {
	entity := get_entity(level, handle)
	if entity == nil do return false
	return entity.hidden
}

/*
	Appends to `out` every WHEN_HIDING entity whose model's bounds cross the capsule from `from` to `to` of `radius`, and with
	it every other WHEN_HIDING entity in its group, each once. A handle already in `out` is not added again, so two calls (to
	the chest, to the head) can share one list.

	**Model bounds, not colliders**: a roof or an awning has no collider and is exactly what hides a player. The bounds are
	the model's own box turned into the world and boxed upright again, grown by `radius`, so a corner that clips the edge of
	the player counts and a long diagonal wall is boxed generously; per triangle is not needed to decide what to fade.

	Needs `update_level` and the models loaded (load_level_models): an entity whose model did not load has no bounds and
	is never found.
*/
find_hiding_entities :: proc(level: ^Level, from, to: [3]f32, radius: f32, out: ^[dynamic]Entity_Handle) {
	groups := make(map[int]bool, context.temp_allocator)
	for entity, index in level.entities {
		if entity.hidden do continue // not drawn, so hides nothing
		settings := entity.fade.? or_continue
		if settings.mode != .WHEN_HIDING do continue
		low, high := calculate_entity_model_bounds(entity) or_continue
		radius := max(radius, 0)
		if !is_segment_crossing_box(from, to, low - radius, high + radius) do continue
		if settings.group == 0 {
			append_handle_once(out, {index = index, id = entity.id})
		} else {
			groups[settings.group] = true
		}
	}
	if len(groups) == 0 do return
	for entity, index in level.entities {
		settings := entity.fade.? or_continue
		if !entity.hidden && settings.mode == .WHEN_HIDING && settings.group != 0 && groups[settings.group] {
			append_handle_once(out, {index = index, id = entity.id})
		}
	}
}

@(private = "file")
append_handle_once :: proc(out: ^[dynamic]Entity_Handle, handle: Entity_Handle) {
	for existing in out do if existing.id == handle.id do return
	append(out, handle)
}

// The upright world box round the entity's loaded model: its own bounds' eight corners through the world matrix
@(private = "file")
calculate_entity_model_bounds :: proc(entity: Entity) -> (low, high: [3]f32, ok: bool) {
	component := entity.model.? or_return
	if component.model == nil do return {}, {}, false
	model := component.model^
	low, high = math.F32_MAX, -math.F32_MAX
	for corner in 0 ..< 8 {
		local := [4]f32{
			model.bounds_min.x if corner & 1 == 0 else model.bounds_max.x,
			model.bounds_min.y if corner & 2 == 0 else model.bounds_max.y,
			model.bounds_min.z if corner & 4 == 0 else model.bounds_max.z,
			1,
		}
		world := entity.world * local
		low = {min(low.x, world.x), min(low.y, world.y), min(low.z, world.z)}
		high = {max(high.x, world.x), max(high.y, world.y), max(high.z, world.z)}
	}
	return low, high, true
}

// Whether the segment from `from` to `to` touches the box: the slab test, each axis narrowing the part of the segment inside
@(private = "file")
is_segment_crossing_box :: proc(from, to, low, high: [3]f32) -> bool {
	enter, leave: f32 = 0, 1
	direction := to - from
	for axis in 0 ..< 3 {
		if abs(direction[axis]) < 1e-8 {
			if from[axis] < low[axis] || from[axis] > high[axis] do return false
			continue
		}
		a := (low[axis] - from[axis]) / direction[axis]
		b := (high[axis] - from[axis]) / direction[axis]
		enter = max(enter, min(a, b))
		leave = min(leave, max(a, b))
		if enter > leave do return false
	}
	return true
}
