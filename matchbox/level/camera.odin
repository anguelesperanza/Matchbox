package level

/*
	Cameras
	-------
	A camera on an entity: where a shot is taken from, and what it can see.
	Stargate's `level_editor_plan.md` section 5.20 is the design.

	**A camera is its entity's transform plus a lens**, the way a light is
	(draw.odin). Where it stands and which way it looks come from the entity's
	world matrix, so the move and rotate gizmos aim a camera exactly as they
	aim anything else, and there is no second direction to keep in step with
	the first. What the component holds is only what a transform cannot say:
	the field of view and the two clip planes.

	**Looking down -Z, with the entity's own up.** That is the convention
	everything else in Matchbox uses (math3d.odin:203), so an entity with no
	rotation looks the way an unrotated anything looks. The up is taken from
	the entity rather than fixed at +Y, so that rolling the entity rolls the
	shot -- a camera that could not be rolled would be a rotate gizmo with one
	axis that silently does nothing.

	**Scale is ignored**, as it is for a light. A camera twice as large is not
	a camera with a different lens, and a shot that changed its framing because
	somebody scaled a parent would be a surprise with no use.

	**The level package answers; it does not draw.** `get_entity_camera` hands
	back an `mb.Camera` ready for `camera_start`; the editor draws the
	frustum, and a game does what it likes with the camera.
*/

import "core:math"
import "core:math/linalg"

import mb ".."

/*
	What a transform cannot say about a camera.

	Every field may be left at zero: `camera3d_defaults` fills in 70 degrees,
	0.1 and 1000 for exactly the fields left unset (camera3d.odin), so a camera
	component written by hand as `{}` is the same camera `create_camera3d`
	makes. That is why there is no "is this configured" flag -- there is no
	unconfigured state to be in.
*/
Camera_Component :: struct {
	fov:  f32, // vertical, in degrees
	near: f32,
	far:  f32,

	// A fixed shot, or a drift camera that slides after the character (mb.Drift_Camera). FIXED is the zero, so a level from
	// before stays fixed
	kind: Level_Camera_Kind,

	// mb.Drift_Camera's own fields, read only for a DRIFT camera (get_entity_drift_camera). A zero is create_drift_camera's
	// default, except swing_speed's, which is already Matchbox's "never swing". A negative dead_zone or follow_speed is how to
	// ask for Matchbox's own zero: no slack, or a camera that does not follow
	distance:     f32,
	dead_zone:    f32,
	follow_speed: f32,
	swing_speed:  f32, // radians per second
	focus_offset: [3]f32, // all three zero is the default; a camera looking at the feet needs a tiny height
}

// Its own enum, not Matchbox's, for the reason `Tonemap` gives
Level_Camera_Kind :: enum {
	FIXED,
	DRIFT,
}

// What Matchbox fills in for a field left at zero, repeated here so the editor
// can show the number that will actually be used rather than a zero.
CAMERA_DEFAULTS :: Camera_Component{fov = 70, near = 0.1, far = 1000}

/*
	The `mb.Camera` an entity's camera component makes, placed and aimed by
	the entity's world matrix.

	Needs `update_level` to have run, like everything that reads a world
	placement. False when the entity has no camera component.

		if camera, ok := level.camera_from_entity(entity); ok {
			mb.camera_start(camera)
		}
*/
get_entity_camera :: proc(entity: Entity) -> (camera: mb.Camera, ok: bool) {
	component := entity.camera.? or_return

	world   := calculate_transform_from_matrix(entity.world)
	forward := linalg.normalize(linalg.quaternion128_mul_vector3(world.rotation, [3]f32{0, 0, -1}))
	up      := linalg.normalize(linalg.quaternion128_mul_vector3(world.rotation, [3]f32{0, 1, 0}))

	return mb.Camera{
		position   = world.position,
		target     = world.position + forward,
		up         = up,
		fov_y      = component.fov,
		zoom       = 1,
		projection = .PERSPECTIVE,
		near       = component.near,
		far        = component.far,
	}, true
}

/*
	The same, for the entity with this name -- what a game reads while it is
	setting up, beside `get_level_entity_position` and
	`calculate_level_shape_bounds`.

		camera, ok := level.get_level_camera(&yard, "hall_shot")

	A name with a slash in it is a path through the tree
	(`find_entity_path`), which is how the `camera` inside one group is named
	when every group has one:

		camera, ok := level.get_level_camera(&yard, "fixed_angle_one/camera")
*/
get_level_camera :: proc(level: ^Level, name: string) -> (camera: mb.Camera, ok: bool) {
	handle := find_entity_path(level, name) or_else Entity_Handle{}

	entity := get_entity(level, handle)
	if entity == nil do return {}, false

	return get_entity_camera(entity^)
}

/*
	A fixed-angle shot assembled from a group of entities: an empty entity
	holding a camera and the area that camera covers.

	**A shot is two things in two places, and the level is where they are put
	together.** `mb.Camera_Shot` is a placement plus a box of the world, and
	those are two different entities in the editor -- one an empty with a camera
	component on it, the other an empty with a box shape. Both are moved by the
	same gizmo as anything else, and the group they hang off is what says they
	belong to each other. So the editor has no shot tool and needs none, and a
	game reads the shot back in one call:

		shot, ok := level.get_level_camera_shot(&house, "fixed_angle_one")
		if ok do mb.add_fixed_camera_shot(&rig, shot)

	**Which child is which is decided by component, not by name.** The camera is
	the group's own camera component, or the first child that has one. The zone
	is the first child with a shape and no camera -- the camera's child carries a
	shape of its own, because that is the marker the editor draws it as, and
	taking the first shape it found would frame every shot on a half-metre cube.
	Naming the children `camera` and `bounds` is then a convenience for a person
	reading the file rather than something this depends on.

	**False unless both were found.** A shot with no zone contains nothing, so
	`fixed_camera_follow` would never pick it and the camera would simply never
	cut there -- a level-building mistake that shows as nothing at all. A game
	wanting the placement alone has `get_level_camera`.

	`aim` is not in the level file. A shot that tracks is a decision about how
	the game plays rather than about where the camera stands, and the editor has
	nowhere to show the difference -- a tracked shot drawn in the editor is a
	frustum pointed at a character who is not there. Pass `.TRACK` for the
	corridors.

	Needs `update_level` to have run, like everything that reads a world
	placement.
*/
get_level_camera_shot :: proc(
	level: ^Level,
	name:  string,
	aim:   mb.Camera_Shot_Aim = .FIXED,
) -> (shot: mb.Camera_Shot, ok: bool) {
	return get_entity_camera_shot(level, find_entity_path(level, name) or_else Entity_Handle{}, aim)
}

// The same, for a group already found -- what walking `get_level_children` over a
// `cameras` empty reads, so a level gains a shot without the game being told
// its name.
get_entity_camera_shot :: proc(
	level:  ^Level,
	handle: Entity_Handle,
	aim:    mb.Camera_Shot_Aim = .FIXED,
) -> (shot: mb.Camera_Shot, ok: bool) {
	group := get_entity(level, handle)
	if group == nil do return {}, false

	lens := handle
	if !is_camera_entity(group^) {
		lens = find_child_camera(level, handle) or_return
	}

	entity := get_entity(level, lens)
	if entity == nil do return {}, false

	// A drift camera has no fixed placement to cut to, so a game walking a `cameras` group skips it here and asks
	// get_entity_drift_camera instead
	if component := entity.camera.? or_else {}; component.kind != .FIXED do return {}, false

	camera := get_entity_camera(entity^) or_return
	zone   := find_child_zone(level, handle, lens) or_return

	low, high := calculate_shape_bounds(level, zone) or_return

	return mb.Camera_Shot{
		position = camera.position,
		target   = camera.target,

		// Filled in rather than left at whatever the component holds, so that a
		// shot reads back the angle it will be rendered at. A zero would be 70
		// by the time it was drawn and 0 to anything that looked.
		fov_y    = calculate_camera_settings(entity.camera.? or_else {}).fov,
		aim      = aim,

		zone_min = low,
		zone_max = high,
	}, true
}

/*
	The drift camera a camera entity makes: aimed by the entity's rotation (its -Z gives the yaw and the pitch), lens and drift
	settings from its component with zeros filled in. False unless the camera is DRIFT.

	`handle` is the camera entity, or a `cameras` group holding it the way get_entity_camera_shot takes one, so one walk over a
	group's children reads both kinds. The zone is in the same place as a fixed shot's and is read with calculate_camera_zone.

	**Seated where the entity stands.** With no `position`, the anchor is put where the camera, seated, stands exactly on the
	entity, so the first frame is the shot the level placed. Projecting the entity to the ground was the other choice, and it
	moves the camera `distance` from where it was put, which the editor would then show wrongly. A game snaps it onto the
	character on entry (`mb.snap_drift_camera`), or passes the character's feet here

		rig, ok := level.get_entity_drift_camera(&yard, handle, player_feet)

	Needs `update_level` to have run, like everything that reads a world placement
*/
get_entity_drift_camera :: proc(level: ^Level, handle: Entity_Handle, position: Maybe([3]f32) = nil) -> (rig: mb.Drift_Camera, ok: bool) {
	group := get_entity(level, handle)
	if group == nil do return {}, false
	lens := handle
	if !is_camera_entity(group^) do lens = find_child_camera(level, handle) or_return
	entity := get_entity(level, lens)
	if entity == nil do return {}, false

	component := calculate_camera_settings(entity.camera.? or_return)
	if component.kind != .DRIFT do return {}, false

	world   := calculate_transform_from_matrix(entity.world)
	forward := linalg.normalize(linalg.quaternion128_mul_vector3(world.rotation, [3]f32{0, 0, -1}))
	yaw     := mb.calculate_yaw_from_direction(forward)
	pitch   := math.asin(clamp(forward.y, -1, 1))

	// The anchor that seats the camera on the entity: the camera stands `distance` back along the look from the focus
	anchor := world.position + mb.calculate_direction_from_angles(yaw, pitch) * component.distance - component.focus_offset

	return mb.create_drift_camera(
		position     = position.? or_else anchor,
		yaw          = yaw,
		pitch        = pitch,
		distance     = component.distance,
		dead_zone    = component.dead_zone,
		follow_speed = component.follow_speed,
		swing_speed  = component.swing_speed,
		focus_offset = component.focus_offset,
		fov_y        = component.fov,
		near         = component.near,
		far          = component.far,
	), true
}

// The same, for the camera or group with this name (find_entity_path)
get_level_drift_camera :: proc(level: ^Level, name: string, position: Maybe([3]f32) = nil) -> (rig: mb.Drift_Camera, ok: bool) {
	return get_entity_drift_camera(level, find_entity_path(level, name) or_else Entity_Handle{}, position)
}

/*
	The world box a `cameras` group's zone covers, for either kind of camera: the first child shape that is not the camera
	(as get_entity_camera_shot finds it), as its upright bounds. A game switches to the drift camera while the character is
	inside, as it switches between fixed shots. False when the group has no camera or no zone. Needs `update_level`
*/
calculate_camera_zone :: proc(level: ^Level, handle: Entity_Handle) -> (zone_min, zone_max: [3]f32, ok: bool) {
	group := get_entity(level, handle)
	if group == nil do return {}, {}, false
	lens := handle
	if !is_camera_entity(group^) do lens = find_child_camera(level, handle) or_return
	zone := find_child_zone(level, handle, lens) or_return
	return calculate_shape_bounds(level, zone)
}

// The first child of `parent` carrying a camera component.
@(private)
find_child_camera :: proc(level: ^Level, parent: Entity_Handle) -> (handle: Entity_Handle, found: bool) {
	owner := get_entity(level, parent)
	if owner == nil do return {}, false

	id := owner.id
	for entity, i in level.entities {
		if entity.parent == id && is_camera_entity(entity) do return {index = i, id = entity.id}, true
	}
	return {}, false
}

// The first child of `parent` that marks out an area rather than the shot: a
// shape, on an entity that is not the camera and has no camera of its own.
@(private)
find_child_zone :: proc(level: ^Level, parent, lens: Entity_Handle) -> (handle: Entity_Handle, found: bool) {
	owner := get_entity(level, parent)
	if owner == nil do return {}, false

	id := owner.id
	for entity, i in level.entities {
		if entity.parent != id || entity.id == lens.id || is_camera_entity(entity) do continue
		if _, has_shape := entity.shape.?; has_shape do return {index = i, id = entity.id}, true
	}
	return {}, false
}

/*
	A camera component with every field it left at zero filled in.

	What the editor shows and what the frustum is drawn from, so that a field
	left unset reads as the 70 degrees it will actually be rendered at rather
	than as a zero that would draw a frustum with no angle.
*/
calculate_camera_settings :: proc(component: Camera_Component) -> Camera_Component {
	filled := component

	if filled.fov <= 0           do filled.fov = CAMERA_DEFAULTS.fov
	if filled.near <= 0          do filled.near = CAMERA_DEFAULTS.near
	if filled.far <= filled.near do filled.far = CAMERA_DEFAULTS.far

	// A drift camera's from create_drift_camera itself, so a changed default there is the one shown here. Only for DRIFT:
	// a fixed camera shown with a distance it never uses would be a number that means nothing
	if filled.kind == .DRIFT {
		drift := mb.create_drift_camera()
		if filled.distance <= 0          do filled.distance = drift.distance
		if filled.dead_zone == 0         do filled.dead_zone = drift.dead_zone
		if filled.follow_speed == 0      do filled.follow_speed = drift.follow_speed
		if filled.focus_offset == {}     do filled.focus_offset = drift.focus_offset
	}

	return filled
}

// Whether the entity has a camera on it -- for a caller that wants the
// question without the camera.
is_camera_entity :: proc(entity: Entity) -> bool {
	_, ok := entity.camera.?
	return ok
}
