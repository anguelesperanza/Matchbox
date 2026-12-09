package level

/*
	Drawing a level, and its lights
	-------------------------------
	A level keeps nothing on the GPU of its own. Every frame it makes the calls
	a hand-written game would -- `render_model`, and the list for `set_lights` --
	from its entities' world matrices, so call `update_level` first.
*/

import "core:math"
import "core:math/linalg"

import mb ".."

// What a model that could not be loaded is drawn as instead: a box this
// colour where it would have been, so a missing file is a visible gap.
MISSING_MODEL_COLOR :: [4]f32{1, 0.25, 0.25, 1}

/*
	The `mb.Light` an entity's light component makes, placed and aimed by the
	entity's world matrix: its position, its -Z as the direction the light
	points, and for an area light its +X as the width. Scale is ignored -- a
	light under a scaled parent is not brighter or larger for it (plan 5.11).

	`intensity` multiplies the colour's red, green and blue as light, in linear
	space on PC; alpha is kept.
*/
get_entity_light :: proc(entity: Entity) -> (light: mb.Light, ok: bool) {
	component := entity.light.? or_return

	world   := calculate_transform_from_matrix(entity.world)
	forward := linalg.normalize(linalg.quaternion128_mul_vector3(world.rotation, [3]f32{0, 0, -1}))

	color := calculate_scaled_light_color(component.color, component.intensity)

	switch component.kind {
	case .DIRECTIONAL:
		light = mb.create_directional_light(forward, color)
	case .POINT:
		light = mb.create_point_light(world.position, color)
	case .SPOT:
		light = mb.create_spot_light(world.position, forward, color, component.inner_angle, component.outer_angle)
	case .AREA_RECT:
		// Faces along the entity's forward, its width along the entity's X. The component keeps half-extents, the light takes whole sizes
		right := linalg.quaternion128_mul_vector3(world.rotation, [3]f32{1, 0, 0})
		light = mb.create_area_rectangle_light(world.position, forward, right, component.area_size.x * 2, component.area_size.y * 2, color)
	case .AREA_DISK:
		light = mb.create_area_disk_light(world.position, forward, component.area_size.x, color)
	}

	light.casts_shadow = component.casts_shadow // Matchbox lets one sun or spot throw it (Light.casts_shadow); the rest are read and left
	return light, true
}

/*
	calculate_scaled_light_color is `color` brightened by `intensity`, in the form `mb.Light` takes. PC decodes a light's
	colour from sRGB when the lights are set, so the colour times the intensity would come out as decode(c * i) rather
	than decode(c) * i -- intensity 2 on a 0.5 grey would be 4.8 times the light, not 2. So on PC the colour is decoded,
	scaled and encoded again, and Matchbox's decode gives back exactly decode(c) * i. The handhelds write the colour
	straight out, so c * i is right there and is what they did before.

	An `intensity` on `mb.Light` would say this without the round trip, and is a public API change, so not made here.
	The curve is a copy of Matchbox's private calculate_linear_color / calculate_srgb_color: neither is reachable from
	this package, and must stay in step with them. Neither clamps, so a channel above 1 survives the round trip.
*/
@(private)
calculate_scaled_light_color :: proc(color: [4]f32, intensity: f32) -> [4]f32 {
	when ODIN_OS == .Windows {
		decode :: proc(value: f32) -> f32 {
			if value <= 0.04045 do return value / 12.92
			return math.pow((value + 0.055) / 1.055, 2.4)
		}
		encode :: proc(value: f32) -> f32 {
			if value <= 0.0031308 do return value * 12.92
			return 1.055 * math.pow(value, 1 / 2.4) - 0.055
		}
		return {encode(decode(color.r) * intensity), encode(decode(color.g) * intensity), encode(decode(color.b) * intensity), color.a}
	} else {
		return {color.r * intensity, color.g * intensity, color.b * intensity, color.a}
	}
}

/*
	The level's lighting as Matchbox takes it, ready for `mb.set_lighting`: the ambient (a hemisphere when the file says so),
	fog, exposure and tonemap, which only the PC draws (the handhelds ignore them). Like `get_level_lights` it is handed back rather
	than set, so a game can change a field first: `settings := get_level_lighting(&level); settings.exposure = 1.5`
*/
get_level_lighting :: proc(level: ^Level) -> mb.Lighting_Settings {
	file := level.settings.lighting
	return mb.Lighting_Settings {
		enabled = file.enabled,
		ambient = file.ambient.color,
		hemisphere = file.ambient.kind == .HEMISPHERE,
		ambient_ground = file.ambient.ground_color,
		fog = {enabled = file.fog.enabled, color = file.fog.color, start = file.fog.start, end = file.fog.end},
		exposure = file.exposure,
		tonemap = get_matchbox_tonemap(file.tonemap),
		// Zeros stay zero: Matchbox reads a zero here as its own default. `center` is left at the origin because the level does
		// not know where the camera is looking; a game or editor sets `shadow.center` to its focus each frame
		shadow = {
			resolution = file.shadows.resolution,
			radius = file.shadows.extent,
			depth_bias = file.shadows.bias.depth,
			normal_offset = file.shadows.bias.normal_offset,
		},
	}
}

// By name, not by position, so reordering either enum cannot change what a saved level looks like
@(private)
get_matchbox_tonemap :: proc(tonemap: Tonemap) -> mb.Tonemap {
	switch tonemap {
	case .NONE:     return .NONE
	case .REINHARD: return .REINHARD
	case .ACES:     return .ACES
	case .AGX:      return .AGX
	}
	return .NONE
}

/*
	Every light in the level, in list order, ready for `mb.set_lights`.

	Handed back rather than set, because `set_lights` replaces the whole list:
	a level that set it would erase the game's own lights, or the game's call
	would erase the level's. Append the game's lights to this and make the one
	call.
*/
get_level_lights :: proc(level: ^Level, allocator := context.allocator) -> [dynamic]mb.Light {
	lights := make([dynamic]mb.Light, 0, 8, allocator)
	for entity in level.entities {
		if light, ok := get_entity_light(entity); ok {
			// The level's own switch for shadows, which a light's flag alone cannot express: off in the file means no light throws one
			light.casts_shadow &&= level.settings.lighting.shadows.enabled
			append(&lights, light)
		}
	}
	return lights
}

/*
	Draws every model, and a `MISSING_MODEL_COLOR` box for every model component whose file could not be loaded. Call it
	inside `camera_start`, after `update_level`.

	A model's `casts_shadow` is passed on through `mb.set_shadow_casting`, and a light's through `Light.casts_shadow` (get_entity_light): the
	first sun or spot that asks throws the shadow of every model that does. PC only; the handhelds draw none. The shadow map's size and
	where it covers are `Lighting_Settings.shadow`, which the file does not carry: set them on `get_level_lighting`'s result.
	The old `draw_level_shadow_casters` is gone.

	The missing-model box is a solid cube and not the wire box `main` drew: no wire draw exists here (see `docs/the_game_port_plan.md`)
*/
render_level :: proc(level: ^Level) {
	for entity in level.entities {
		component, has_model := entity.model.?
		if !has_model do continue

		transform := calculate_transform_from_matrix(entity.world)

		if component.model == nil {
			if level.runtime.missing_box.parts == nil do level.runtime.missing_box = mb.create_cube_model(1)
			mb.render_model(level.runtime.missing_box, transform, MISSING_MODEL_COLOR)
			continue
		}

		mb.set_shadow_casting(component.casts_shadow && level.settings.lighting.shadows.enabled)
		mb.render_model(component.model^, transform, component.tint)
	}
	mb.set_shadow_casting(false) // what a game draws after the level is not the level's to decide
}
