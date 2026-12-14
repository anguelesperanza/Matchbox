package level

/*
	Drawing a level, and its lights
	-------------------------------
	A level keeps nothing on the GPU of its own. Every frame it makes the calls
	a hand-written game would -- `render_model`, and the list for `set_lights` --
	from its entities' world matrices, so call `update_level` first.
*/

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

	`intensity`, `range`, `source_radius` and `skip_shadow_group` are passed on
	as `mb.Light`'s own fields.
*/
get_entity_light :: proc(entity: Entity) -> (light: mb.Light, ok: bool) {
	component := entity.light.? or_return

	world   := calculate_transform_from_matrix(entity.world)
	forward := linalg.normalize(linalg.quaternion128_mul_vector3(world.rotation, [3]f32{0, 0, -1}))

	color := component.color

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

	// Any number of lights cast, sharing the shadow atlas (Light.casts_shadow)
	light.casts_shadow = component.casts_shadow
	light.intensity = component.intensity
	light.range = component.range
	light.source_radius = component.source_radius
	light.skip_shadow_group = component.skip_shadow_group
	return light, true
}

/*
	The level's lighting as Matchbox takes it, ready for `mb.set_lighting`: the ambient (a hemisphere when the file says so),
	fog, exposure, tonemap, ambient occlusion, dither, volumetric fog and the lighting mode. The handhelds draw what of it they can and warn once for the rest. Like `get_level_lights` it is handed back rather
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
		ambient_occlusion = {enabled = file.ssao.enabled, radius = file.ssao.radius, strength = file.ssao.intensity},
		dither = file.dither,
		volumetric = {
			enabled = file.volumetric.enabled,
			density = file.volumetric.density,
			anisotropy = file.volumetric.anisotropy,
			steps = file.volumetric.steps,
			max_distance = file.volumetric.max_distance,
			intensity = file.volumetric.intensity,
		},
		mode = .PER_VERTEX if file.mode == .PER_VERTEX else .PER_PIXEL,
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

/*
	The level's bloom and grade as Matchbox takes them, for `mb.render_post_processed_target`, with the level's tonemap as the post pass's.
	The tonemap then belongs to the post pass, so set the lighting's to `.POST` when drawing through it, and the scene into an RGBA16F
	target, or the light above white the bloom is for is clamped before it gets there:

		lighting := get_level_lighting(&level)
		lighting.tonemap = .POST
		mb.set_lighting(lighting)
		...
		mb.render_post_processed_target(scene, get_level_post_settings(&level))
*/
get_level_post_settings :: proc(level: ^Level) -> mb.Post_Settings {
	file := level.settings.lighting
	bloom := file.post.bloom
	grade := file.post.grade
	return mb.Post_Settings {
		bloom = {
			enabled = bloom.enabled,
			threshold = bloom.threshold,
			knee = bloom.knee,
			intensity = bloom.intensity,
			scatter = bloom.scatter,
			levels = bloom.levels,
		},
		grade = {
			enabled = grade.enabled,
			lift = grade.lift,
			gamma = grade.gamma,
			gain = grade.gain,
			contrast = grade.contrast,
			saturation = grade.saturation,
		},
		tonemap = get_matchbox_tonemap(file.tonemap),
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
	Draws every model not hidden (set_entity_hidden), and a `MISSING_MODEL_COLOR` box for every model component whose file could not be loaded. Call it
	inside `camera_start`, after `update_level`.

	A model's `casts_shadow` and `shadow_group` are passed on through `mb.set_shadow_casting` and `mb.set_shadow_group`, and a light's
	through `Light.casts_shadow` (get_entity_light): every light that asks throws the shadow of every model that does, skinned ones in their pose. PC only; the handhelds draw none. The shadow map's size and
	where it covers are `Lighting_Settings.shadow`, which the file does not carry: set them on `get_level_lighting`'s result.
	The old `draw_level_shadow_casters` is gone.

	The missing-model box is a solid cube and not the wire box `main` drew: no wire draw exists here (see `docs/the_game_port_plan.md`)
*/
render_level :: proc(level: ^Level) {
	for entity in level.entities {
		component, has_model := entity.model.?
		if !has_model || entity.hidden do continue

		transform := calculate_transform_from_matrix(entity.world)

		if component.model == nil {
			if level.runtime.missing_box.parts == nil do level.runtime.missing_box = mb.create_cube_model(1)
			mb.render_model(level.runtime.missing_box, transform, MISSING_MODEL_COLOR)
			continue
		}

		mb.set_shadow_casting(component.casts_shadow && level.settings.lighting.shadows.enabled)
		mb.set_shadow_group(component.shadow_group)
		mb.render_model(component.model^, transform, component.tint, entity.fade_amount)
	}
	// What a game draws after the level is not the level's to decide
	mb.set_shadow_casting(false)
	mb.set_shadow_group(0)
}

/*
	The level's ambient volumes, for mb.set_ambient_volumes: each entity with an ambient volume component, boxed by its BOX
	shape. The box is the shape's upright bounds (calculate_shape_bounds), so a rotated box lights the larger upright box
	around it, since Matchbox's volumes are axis aligned. An ambient volume with no BOX shape is skipped with a warning; past
	MAX_AMBIENT_VOLUMES the first ones in entity order are kept and one warning is logged. Needs `update_level` first

		volumes := level.get_level_ambient_volumes(&house, context.temp_allocator)
		mb.set_ambient_volumes(volumes[:])
*/
get_level_ambient_volumes :: proc(level: ^Level, allocator := context.allocator) -> [dynamic]mb.Ambient_Volume {
	volumes := make([dynamic]mb.Ambient_Volume, allocator)
	warned := false
	for entity, index in level.entities {
		component := entity.ambient_volume.? or_continue
		shape, has_shape := entity.shape.?
		if !has_shape || shape.kind != .BOX {
			log_message(.Warning, "level: %q has an ambient volume but no box shape, so it lights nothing", entity.name)
			continue
		}
		if len(volumes) == mb.MAX_AMBIENT_VOLUMES {
			if !warned do log_message(.Warning, "level: more than %d ambient volumes; %q and those after it are left out", mb.MAX_AMBIENT_VOLUMES, entity.name)
			warned = true
			continue
		}
		low, high := calculate_shape_bounds(level, {index = index, id = entity.id}) or_continue
		append(&volumes, mb.Ambient_Volume{minimum = low, maximum = high, color = component.color})
	}
	return volumes
}
