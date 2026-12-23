package matchbox

/*
	Physics
	=======
	Box3D, which Odin ships as `vendor:box3d`, behind what a game asks of it: boxes and capsules that fall, stop and push, rays, and picking a
	body up and putting it down. It was `main`'s `tether` package. A game never imports Box3D itself.

		mb.create_physics()
		defer mb.destroy_physics()
		mb.create_box_body(position = {0, -0.5, 0}, half_extents = {20, 0.5, 20}) // a floor, its top at y = 0
		crate := mb.create_box_body(position = {0, 5, 0}, type = .DYNAMIC)
		...
		mb.update_physics(mb.get_delta_time()) // once a frame
		mb.render_model(model, mb.create_transform(mb.get_body_origin(&crate), mb.get_body_rotation(&crate)))

	**init and shutdown never call anything here, and must not.** A game that makes no physics then carries none of Box3D: the same size on PC,
	32 bytes more on the 3DS (measured). One call from init would put all of it in every game. The build scripts look for the calls too.

	The handhelds and Android link a Box3D built by tools/build_box3d.ps1, whose header says what it takes to call it from Odin there
*/

import "core:math"
import "core:math/linalg"

import b3 "vendor:box3d"

/*The one world every body and ray belongs to. Lives in mbi.physics*/
Physics_State :: struct {
	world:b3.WorldId,
}

/*How a frame's time becomes steps. Lives in mbi.physics_settings*/
Physics_Settings :: struct {
	// Seconds. A frame longer than this is split: from 1/144 to 1/30 a stack of boxes stands the same, at 1/20 it sinks into itself (measured)
	longest_step:f32,
	most_steps:int, // in one update_physics. Past it physics runs slow rather than taking longer still: a level load's one long frame would
}

/*Box3D's names for a body and its shape. Not distinct types, so `hit.body == item.body.id` needs no cast*/
Physics_Body_Id :: b3.BodyId
Physics_Shape_Id :: b3.ShapeId

/*What moves a body. In Box3D's order, so converting is a cast*/
Physics_Body_Type :: enum {
	STATIC, // never moves, still solid: floors, walls
	KINEMATIC, // moved by the game; pushes dynamic bodies, pushed by nothing
	DYNAMIC, // moved by physics: gravity, contacts, velocity
}

#assert(int(Physics_Body_Type.STATIC) == int(b3.BodyType.staticBody))
#assert(int(Physics_Body_Type.KINEMATIC) == int(b3.BodyType.kinematicBody))
#assert(int(Physics_Body_Type.DYNAMIC) == int(b3.BodyType.dynamicBody))

/*A way a body may not move. A player wants the three ANGULAR ones, so a capsule clipped by a corner stays upright*/
Motion_Lock :: enum {
	LINEAR_X,
	LINEAR_Y,
	LINEAR_Z,
	ANGULAR_X,
	ANGULAR_Y,
	ANGULAR_Z,
}
Motion_Locks :: bit_set[Motion_Lock]

/*
	One body with one collider on it. Nothing here changes once it is made, so a copy stays true: where it is, how it is turned and its type
	are Box3D's, and are read from there.

	Not `Body`: that is a sprite's own movement (sprite.odin)
*/
Physics_Body :: struct {
	id:Physics_Body_Id,
	shape:Physics_Shape_Id,
	offset:[3]f32, // the collider's centre from where the model is drawn, unturned: a model's origin is often its base (get_body_origin)
	half_extents:[3]f32, // half the collider's size, or half the box a capsule fits in
}

/*What cast_ray found. All zero on a miss, and so is the id of a body never made: compare with is_body_hit, not the ids alone*/
Ray_Hit :: struct {
	hit:bool,
	body:Physics_Body_Id,
	shape:Physics_Shape_Id,
	point:[3]f32,
	normal:[3]f32, // unit length, out of the surface
}

/*Makes the world the bodies live in. A world made before is destroyed first, with its bodies*/
create_physics :: proc(gravity:[3]f32 = {0, -10, 0}) {
	destroy_physics()
	definition := b3.DefaultWorldDef()
	definition.gravity = gravity
	mbi.physics.world = b3.CreateWorld(definition)
}

/*Destroys the world and every body in it. Nothing happens without one, so it is safe twice*/
destroy_physics :: proc() {
	if b3.World_IsValid(mbi.physics.world) do b3.DestroyWorld(mbi.physics.world)
	mbi.physics = {}
}

/*
	Moves everything on by `delta_time` seconds. Once a frame, with get_delta_time: a game then runs at one speed on any monitor. A game that
	wants the same result to the last bit on every device passes 1.0 / 60 each time instead. 0, a paused game, does nothing.

	More `sub_steps` settle tall stacks and fast bodies better, and cost more
*/
update_physics :: proc(delta_time:f32, sub_steps:i32 = 4) {
	ensure_physics()
	steps := calculate_physics_steps(delta_time)
	if steps == 0 do return
	step := min(delta_time / f32(steps), mbi.physics_settings.longest_step)
	for _ in 0 ..< steps do b3.World_Step(mbi.physics.world, step, sub_steps)
}

/*How many steps a frame is split into. The small allowance keeps a 30 FPS frame, never exactly 1/30, one step rather than two*/
@(private)
calculate_physics_steps :: proc(delta_time:f32) -> int {
	if delta_time <= 0 do return 0
	return clamp(int(math.ceil(delta_time / mbi.physics_settings.longest_step - 0.05)), 1, mbi.physics_settings.most_steps)
}

/*Box3D would stop on a line of its own that names no cause*/
@(private)
ensure_physics :: proc(location := #caller_location) {
	ensure(b3.World_IsValid(mbi.physics.world), "Physics was used before create_physics", location)
}

/*
	A game's own categories as the bits a body's `category` and a ray's `mask` are given in. They decide what a ray sees, not what collides:
	every body still collides with every other.

		Category :: enum {
			WORLD,
			PLAYER,
		}
		Categories :: bit_set[Category; u64]
		mb.get_category_bits(Categories{.WORLD})

	The `where` is for its error, which names the caller's line when the set is not a u64
*/
get_category_bits :: proc(categories:$T/bit_set[$E; u64]) -> u64 where size_of(T) == size_of(u64) {
	return transmute(u64)categories
}

/*
	A body with a box collider. For a model: `position` is where it is drawn, `offset` its scaled centre and `half_extents` **half** its scaled size:

		body := mb.create_box_body(
			position = position,
			half_extents = mb.calculate_model_size(model) * scale * 0.5,
			offset = mb.calculate_model_center(model) * scale,
			type = .DYNAMIC,
		)

	`rotation` turns the box and its offset together, so get_body_origin gives `position` back. `density` is 1 where Box3D's own is 1000: only
	how bodies compare matters. `category` is every bit, so any ray sees it
*/
create_box_body :: proc(
	position:[3]f32 = {},
	half_extents:[3]f32 = {0.5, 0.5, 0.5},
	offset:[3]f32 = {},
	type:Physics_Body_Type = .STATIC,
	category:u64 = max(u64),
	density:f32 = 1,
	friction:f32 = 0.6,
	locks:Motion_Locks = {},
	rotation:quaternion128 = 1,
) -> Physics_Body {
	body := create_empty_body(position + linalg.quaternion_mul_vector3(rotation, offset), rotation, type, locks)
	body.offset = offset
	body.half_extents = half_extents
	hull := b3.MakeBoxHull(half_extents.x, half_extents.y, half_extents.z)
	body.shape = b3.CreateHullShape(body.id, create_shape_definition(category, density, friction), &hull.base)
	return body
}

/*
	A body with a capsule collider, upright unless `rotation` tips it: a player, since it has no edges to catch on a corner. `half_height` is from
	its centre to the centre of a rounded end, so it stands 2 * (half_height + radius) tall
*/
create_capsule_body :: proc(
	position:[3]f32 = {},
	radius:f32 = 0.5,
	half_height:f32 = 0.5,
	type:Physics_Body_Type = .STATIC,
	category:u64 = max(u64),
	density:f32 = 1,
	friction:f32 = 0.6,
	locks:Motion_Locks = {},
	rotation:quaternion128 = 1,
) -> Physics_Body {
	body := create_empty_body(position, rotation, type, locks)
	body.half_extents = {radius, half_height + radius, radius}
	capsule := b3.Capsule{center1 = {0, -half_height, 0}, center2 = {0, half_height, 0}, radius = radius}
	body.shape = b3.CreateCapsuleShape(body.id, create_shape_definition(category, density, friction), &capsule)
	return body
}

@(private)
create_empty_body :: proc(position:[3]f32, rotation:quaternion128, type:Physics_Body_Type, locks:Motion_Locks) -> (body:Physics_Body) {
	ensure_physics()
	definition := b3.DefaultBodyDef()
	definition.type = b3.BodyType(type)
	definition.position = position
	definition.rotation = rotation
	definition.motionLocks = {
		linearX = .LINEAR_X in locks,
		linearY = .LINEAR_Y in locks,
		linearZ = .LINEAR_Z in locks,
		angularX = .ANGULAR_X in locks,
		angularY = .ANGULAR_Y in locks,
		angularZ = .ANGULAR_Z in locks,
	}
	body.id = b3.CreateBody(mbi.physics.world, definition)
	return
}

@(private)
create_shape_definition :: proc(category:u64, density, friction:f32) -> b3.ShapeDef {
	definition := b3.DefaultShapeDef()
	definition.filter.categoryBits = category
	definition.density = density
	definition.baseMaterial.friction = friction
	return definition
}

/*Takes one body out of the world. Zeroed too, since Box3D gives its id's slot to a later body. Safe twice, and after destroy_physics*/
destroy_body :: proc(body:^Physics_Body) {
	if b3.Body_IsValid(body.id) do b3.DestroyBody(body.id)
	body^ = {}
}

/*The collider's centre. Where to draw a model is get_body_origin; without an `offset` the two are the same*/
get_body_position :: proc(body:^Physics_Body) -> [3]f32 {
	return b3.Body_GetPosition(body.id)
}

/*How the body is turned*/
get_body_rotation :: proc(body:^Physics_Body) -> quaternion128 {
	return b3.Body_GetRotation(body.id)
}

/*Where to draw the body's model, with get_body_rotation: the offset is turned before it is taken off, or a tumbling model swings round the wrong point*/
get_body_origin :: proc(body:^Physics_Body) -> [3]f32 {
	return get_body_position(body) - linalg.quaternion_mul_vector3(get_body_rotation(body), body.offset)
}

/*Units a second. A player that walks and falls keeps this one's y: set_body_linear_velocity(&player, {walk.x, get_body_linear_velocity(&player).y, walk.z})*/
get_body_linear_velocity :: proc(body:^Physics_Body) -> [3]f32 {
	return b3.Body_GetLinearVelocity(body.id)
}

/*Puts the collider's centre at `position`, through anything between*/
set_body_transform :: proc(body:^Physics_Body, position:[3]f32, rotation:quaternion128 = 1) {
	b3.Body_SetTransform(body.id, position, rotation)
}

set_body_type :: proc(body:^Physics_Body, type:Physics_Body_Type) {
	b3.Body_SetType(body.id, b3.BodyType(type))
}

/*Units a second. How a player is moved: set every frame from the keys, and a wall stops them*/
set_body_linear_velocity :: proc(body:^Physics_Body, velocity:[3]f32) {
	b3.Body_SetLinearVelocity(body.id, velocity)
}

/*Radians a second about each axis*/
set_body_angular_velocity :: proc(body:^Physics_Body, velocity:[3]f32) {
	b3.Body_SetAngularVelocity(body.id, velocity)
}

/*
	The first body along `ray` within `distance`, among the categories in `mask`. `ray.direction` is unit length, as calculate_ray_from_screen makes it.

	Mask the player out of a look ray. A ray ignores a shape it starts inside or exactly on, and reports one it starts outside of by the
	smallest amount: an eye at a capsule's top is on either side by rounding alone, and looking down would name the player
*/
cast_ray :: proc(ray:Ray, distance:f32, mask:u64 = max(u64)) -> Ray_Hit {
	ensure_physics()
	filter := b3.DefaultQueryFilter()
	filter.maskBits = mask
	result := b3.World_CastRayClosest(mbi.physics.world, ray.origin, ray.direction * distance, filter)
	if result.hit == false do return {} // all zero, as Ray_Hit says: Box3D does not promise it
	return {hit = true, body = b3.Shape_GetBody(result.shapeId), shape = result.shapeId, point = result.point, normal = result.normal}
}

/*Whether the ray hit this body. False for a miss and a body never made, whose ids are both zero and so equal*/
is_body_hit :: proc(hit:Ray_Hit, body:^Physics_Body) -> bool {
	return hit.hit && hit.body == body.id
}

/*
	Keeps the body's centre at `point`, as if in a hand. Every frame it is held. It is made kinematic, since gravity and contacts would shake a
	dynamic one between frames; place_body, or set_body_type, lets go
*/
hold_body :: proc(body:^Physics_Body, point:[3]f32, rotation:quaternion128 = 1) {
	set_body_type(body, .KINEMATIC)
	set_body_transform(body, point, rotation)
	stop_body(body)
}

/*
	Sets a body down on the surface a ray hit, and lets go of it. False on a miss: nothing moved, so keep holding it. It is put down square to the
	world, as how far its half size reaches along the surface's normal is exact only then
*/
place_body :: proc(body:^Physics_Body, hit:Ray_Hit) -> bool {
	if hit.hit == false do return false
	lift := linalg.dot(linalg.abs(hit.normal), body.half_extents)
	set_body_transform(body, hit.point + hit.normal * lift)
	set_body_type(body, .DYNAMIC)
	stop_body(body)
	return true
}

/*Takes away the motion it had from being carried, or from the fall it was caught in*/
@(private)
stop_body :: proc(body:^Physics_Body) {
	set_body_linear_velocity(body, {})
	set_body_angular_velocity(body, {})
}
