package matchbox

import "core:math"
import "core:math/linalg"

/*
	light
	=====

	Directional, point and spot lights and the scene's ambient, shared by every target (G2 L4-1,
	docs/3ds_fragment_lighting_plan.md). A game sets them whenever it likes; each camera_end
	turns them into the lights block its shaders read (`calculate_lights_block`), so a light
	stays put in the world while the camera moves.

	The block's shape is fixed by mbsc (tools/mbsc/lighting.odin): a slot per light, unused
	ones zero colour, directions towards the light in eye space. Eye space is the 3DS fragment
	lighting unit's convention (docs/shader_pica.md, "Fragment lighting (L0)"); PC and the Vita
	follow it so one block serves all three.

	Only what a part's material does not say lives here. Shininess and specular strength belong
	to the part (L4-2), so two models under one sun can shine differently.
*/

/*
	How many lights a game can set on every target: the 3DS's fragment lighting unit has 8, and
	the Vita matches it. A game meant for all three keeps to this.
*/
MAX_LIGHTS :: 8

/*
	PC has more: the light limit is a hardware limit, one of the few differences parity_plan.md
	P-D1 lets stand while everything else is done on all three. MAX_PC_LIGHTS exists only in a
	Windows build, so a game that names it does not compile for the 3DS or the Vita, and choosing
	PC-only is visible in its code (P-D2). A game that merely passes more than 8 lights still
	compiles there, and each camera is lit by the nearest 8, with one warning (set_lights).

	LIGHT_SLOT_COUNT is this target's number, which sizes the arrays below. It must equal what
	mbsc's get_max_lights says for the target, since mbsc writes the block the engine fills.
*/
when ODIN_OS == .Windows {
	MAX_PC_LIGHTS :: 64
	@(private)
	LIGHT_SLOT_COUNT :: MAX_PC_LIGHTS
} else {
	@(private)
	LIGHT_SLOT_COUNT :: MAX_LIGHTS
}

// How many ambient volumes set_ambient_volumes keeps; mbsc's MAX_AMBIENT_VOLUMES sizes PC's block to the same
MAX_AMBIENT_VOLUMES :: 16

// How many tiles PC's shadow atlas is cut into at most: a sun or a spot takes one, a point light six. mbsc's MAX_SHADOW_TILES says the same
MAX_SHADOW_TILES :: 64

// How many lights set_lights keeps for camera_end to choose the nearest slots' worth from; past it a scene is too many to choose from each frame
@(private)
LIGHT_STORE_COUNT :: 256

// What a light is: a sun, a bulb, or a torch with a cone.
Light_Kind :: enum {
	DIRECTIONAL, // a sun: a direction and no place, everything is lit from the same angle (the zero value)
	POINT, // a bulb: a place, shining every way, fading with distance
	SPOT, // a torch: a place and a direction, lit inside a cone, fading with distance and towards the cone's edge
	AREA_RECTANGLE, // PC only: a flat rectangle shining from its front face (`direction` is the way it faces). Elsewhere, and in per-vertex lighting, a point light at its centre; the handhelds warn once
	AREA_DISK, // PC only: the same as a disk of radius `area_size.x`. Elsewhere a point light
}

/*
	A light. `diffuse` is the colour it gives a surface facing it, `specular` the colour of its highlights: two
	colours rather than one because the 3DS's unit holds them apart for free, and a warm light with white highlights
	is a common look. Which other fields count depends on `kind`; the create_ procedures fill them in.

	A point or spot light fades with distance as 1 / (1 + 0.09 d + 0.032 d^2), d in world units (the curve main's PsxGame
	lighting uses), unless it is given a `range`. Its highlight fades with it. A spot adds a smoothstep from full
	brightness at `inner_angle` to nothing at `outer_angle`.
*/
Light :: struct {
	kind:Light_Kind,
	direction:[3]f32, // DIRECTIONAL and SPOT: the way the light travels, world space; need not be unit length
	position:[3]f32, // POINT and SPOT: world space
	diffuse:[4]f32,
	specular:[4]f32,
	inner_angle:f32, // SPOT only, degrees from the axis: full brightness inside it
	outer_angle:f32, // SPOT only, degrees from the axis: faded to nothing by it
	right:[3]f32, // AREA_RECTANGLE and AREA_DISK: the way the shape's width runs, world space, at right angles to `direction`; need not be unit length
	area_size:[2]f32, // AREA_RECTANGLE: half the width and half the height; AREA_DISK: the radius in x
	/*
		PC only: this light throws shadows of what was queued under set_shadow_casting(true). Any number of lights can, sharing one shadow
		atlas (Shadow_Settings): a sun or a spot takes a tile of it and a point light six, the faces of a cube around it. A spot wider than
		45 degrees from its axis takes the six too, as one tile that wide would be coarse under it. An area light is
		shadowed as a point light at its centre, six tiles, so its shadows are as sharp as a bulb's rather than softening with distance as a
		real window's do. Past MAX_SHADOW_TILES the later lights in the list shine unshadowed, with one warning. The handhelds draw
		unshadowed and warn once
	*/
	casts_shadow:bool,
	/*
		PC only: casters queued under set_shadow_group with this group throw no shadow from this light, though they still do from every
		other. 0, the default, is no group: every caster counts. For a light inside something that is drawn, a lamp in its shade, which
		would otherwise shadow the whole room from it
	*/
	skip_shadow_group:int,
	/*
		PC only: how big the light itself is, which softens its shadows the way a real light's are, sharp where a thing meets what it
		shadows and wider the farther apart they are. POINT and SPOT: the radius of the bulb, world units. DIRECTIONAL: the angle from the
		middle of the sun to its edge, degrees (the real sun is about 0.27). 0 is a hard shadow, blurred over a texel or two. An area light
		ignores it and uses its own shape
	*/
	source_radius:f32,
	/*
		How bright the light is: its diffuse and specular colours are multiplied by it, in linear light, so 2 is twice the light
		rather than a colour pushed past white. Every target. 0 is read as 1, as Lighting_Settings.exposure's is: a light written
		as a literal without it would otherwise be dark, which two of Matchbox's own tests did before this rule. To fade a light
		out, fade its colours or leave it out of set_lights; an intensity that reaches exactly 0 jumps back to full
	*/
	intensity:f32,
	/*
		PC only: how far a POINT, SPOT or area light reaches, world units. Set, it fades as 1 / (1 + 25 (d / range)^2) eased to
		exactly nothing at `range` (Unity's old built-in curve, with the cut-off smoothed), so lights of different sizes are tuned
		by one number each. 0, the default, keeps the fixed curve above, which never quite reaches nothing. The handhelds keep the
		fixed curve and warn once
	*/
	range:f32,
}

/*
	Where the light is worked out. Per pixel follows a highlight across a face; per vertex works
	it out at the corners and blends between them, which costs less and looks softer, and folds
	the highlight into the colour before the texture (mesh_vertex_lit.mbs says why). Per pixel is
	the zero value, so a scene that never chooses gets it
*/
Lighting_Mode :: enum {
	PER_PIXEL,
	PER_VERTEX,
}

/*
	The curve that brings a lit colour, which may be brighter than a screen can show, back into range (PC and the Vita; after
	the exposure). NONE just clamps, which is how the scene looked before tonemaps existed. AGX is the one with the gentlest
	highlights. The 3DS has no curve in its TexEnv stages: it clamps, as NONE, and warns once
*/
Tonemap :: enum {
	NONE,
	REINHARD,
	ACES,
	AGX,
	/*
		PC only: no curve and no clamp, so a lit pixel brighter than white stays brighter, for render_post_processed_target to bloom and
		then bring down with its own Post_Settings.tonemap. Draw into an RGBA16F target with it: an RGBA8 one clamps at 1 anyway. The
		handhelds draw it as NONE
	*/
	POST,
}

/*
	Distance fog, on lit models (on the 3DS by depth along the view, through its fog unit, and warns once): nothing nearer than `start` world units from the camera, everything `color` by `end`,
	a straight blend between. It is applied after the tonemap, so `color` reaches the screen as written. The zero value is off
*/
Fog_Settings :: struct {
	enabled:bool,
	color:[4]f32,
	start:f32,
	end:f32,
}

/*
	How the shadows are made (PC only; Light.casts_shadow). Zero in a field means "the default", not zero, since a map of no texels or a
	volume of no size is not something anyone is asking for; the defaults are in the comments.
*/
Shadow_Settings :: struct {
	/*
		Texels along a side of the shadow atlas, every casting light's maps in one texture; 4096. It is cut into a square grid just big enough
		for this frame's tiles, so one sun has the whole of it and a scene of 30 tiles a 6 x 6 grid of 682-texel tiles. A bigger atlas is
		sharper and costs memory and fill
	*/
	resolution:int,
	/*
		What a light's map covers. A sun's is a box, `radius` world units either side of `center` and as deep, which is as sharp as it is
		small: put it where the player is, not around the whole level. A spot's covers its own cone out to `radius` from the light, and a
		point light's every way out to `radius`. Outside it nothing is shadowed. 20 units
	*/
	center:[3]f32,
	radius:f32,
	depth_bias:f32, // how much nearer to the light than the map a point must be to count as lit, as a share of the map's depth range, the near plane to `radius` (a sun's box is twice that deep); 0.002, 4 cm at a radius of 20. Too small stripes surfaces, too big lifts shadows off their casters
	normal_offset:f32, // how far, world units, a point is pushed out along its normal before it is looked up, which cures the stripes on slopes the depth bias cannot; 0.02
}

/*
	Screen-space ambient occlusion (PC only): the ambient darkened where nearby surfaces hide a point from it, in corners, under things
	and where objects meet the floor. Only the ambient is darkened, the flat or hemisphere ambient and the ambient volumes', so a lamp
	still lights a corner fully. It is worked out from the depth of the opaque things the camera draws, each camera on its own, and lit
	models read it; unlit ones, sprites and text do not. Zero in a field means its default
*/
Ambient_Occlusion_Settings :: struct {
	enabled:bool,
	radius:f32, // how far, world units, a surface may be from a point and still hide the ambient from it; 0.5. Bigger darkens wider areas and shows more of the noise the blur hides
	strength:f32, // how dark a fully hidden point gets, 0..1; 1, which leaves it black
}

/*
	Light scattered by fog in the air (PC only): beams from lamps and torches, cut by the shadows of what stands in them. Worked out in
	each lit pixel by stepping from the eye to the surface and adding each light's share at every step, shadow included, so it is seen
	in front of lit models and not against the sky, a sprite or empty space: indoors, where a wall is behind every beam, that is
	everywhere. It costs `steps` times the lights, a shadow lookup each, per lit pixel. Zero in a field means its default, except
	`density`, whose 0 is no fog, and `anisotropy`, whose 0 scatters the same every way
*/
Volumetric_Settings :: struct {
	enabled:bool,
	density:f32, // how much light the air takes out and scatters back, per world unit; 0.05 is a light haze, 0.3 a thick fog
	anisotropy:f32, // -1..1: above 0 scatters forward, so a beam glows most looking along it towards its light; 0.3 is common for fog
	steps:int, // samples along each pixel's ray; 16. Fewer bands, more is smoother and dearer; the start is jittered per pixel to hide the steps
	max_distance:f32, // world units from the eye the fog reaches; 30. Past it a ray stops stepping
	intensity:f32, // how bright the scattered light is, times the lights' colours; 1
}

// calculate_volumetric_settings is Volumetric_Settings with the defaults filled in where it was left zero
calculate_volumetric_settings :: proc(settings:Volumetric_Settings) -> Volumetric_Settings {
	filled := settings
	if filled.steps <= 0 do filled.steps = 16
	if filled.max_distance <= 0 do filled.max_distance = 30
	if filled.intensity <= 0 do filled.intensity = 1
	filled.anisotropy = clamp(filled.anisotropy, -0.95, 0.95) // at 1 the phase function divides by zero
	return filled
}

/*
	A box of extra ambient light, for the light a room's walls bounce around it (PC only; set_ambient_volumes). A lit point
	inside the box gets `color` added to the scene's ambient. Where boxes overlap, the first in the list counts
*/
Ambient_Volume :: struct {
	minimum:[3]f32, // the box's lowest corner, world space
	maximum:[3]f32, // its highest
	color:[4]f32,
}

// Settings that belong to the whole scene rather than to one light.
Lighting_Settings :: struct {
	/*
		Whether lit models are shaded at all. Off, they draw as they did before lighting
		existed: texture times tint. A separate switch rather than "lit when there are lights",
		so a scene whose only light is switched off goes dark instead of flipping back to
		unlit. That flip was a real bug on main (its lighting.odin, "the fix for both defects").
	*/
	enabled:bool,
	ambient:[4]f32, // the light every surface gets, whichever way it faces; with `hemisphere`, the colour of the sky
	/*
		All three targets (the 3DS: a hemisphere per vertex only, and no tonemap), and the zero value of each means "as before": a flat ambient, no fog, an exposure of 1 and no tonemap, so a scene
		that never heard of them draws as it always did. They are applied by the lit shaders (light_finish in mbsc), so an unlit model, a
		sprite, text and the skybox are left alone
	*/
	hemisphere:bool, // ambient is lit from above and `ambient_ground` from below, blending with the surface's up-ness, rather than the same everywhere
	ambient_ground:[4]f32,
	fog:Fog_Settings,
	exposure:f32, // multiplies the lit colour before the tonemap; 0 is read as 1, since an exposure of 0 would be a black screen and not a choice
	tonemap:Tonemap,
	shadow:Shadow_Settings,
	ambient_occlusion:Ambient_Occlusion_Settings, // PC only: the handhelds draw without it and warn once
	mode:Lighting_Mode, // for every part whose material doesn't choose (Material.lighting)
	/*
		PC only: a lit pixel is nudged by under one of the screen's 256 steps, differently from its neighbours, before it is written. A slow
		dark gradient, a wall falling away from a lamp, otherwise rounds to flat bands a step apart that the eye picks out as rings; nudged,
		each band's edge breaks into a grain too fine to see. Lit models only, as the rest of these
	*/
	dither:bool,
	volumetric:Volumetric_Settings, // PC only: light scattered in fog, beams and their shadows; the handhelds draw without it and warn once
}

// What set_lights and set_lighting keep, held in mbi.lighting.
Lighting_State :: struct {
	settings:Lighting_Settings,
	lights:[LIGHT_STORE_COUNT]Light, // as the game gave them; camera_end puts the nearest LIGHT_SLOT_COUNT in the block
	light_count:int,
	warned_light_limit:bool, // set_lights has logged its one warning about more lights than slots
	casting:bool, // set_shadow_casting: whether what is queued now throws a shadow
	shadow_group:int, // set_shadow_group: the group what is queued now is in, which a light's skip_shadow_group leaves out
	warned_shadow_limit:bool, // the shadow pass has logged its one warning about more tiles than MAX_SHADOW_TILES
	volumes:[MAX_AMBIENT_VOLUMES]Ambient_Volume, // set_ambient_volumes
	volume_count:int,
	warned_volume_limit:bool, // set_ambient_volumes has logged its one warning about more volumes than there is room for
}

/*
	The lights block as each target uploads it, in the order and layout of mbsc's (`lights_ambient`, then
	`lights_direction`, `_diffuse`, `_specular`, `_position` and `_cone`, and on PC `lights_count`). Every row is four
	floats, which suits HLSL's constant buffer packing and the PICA's vec4 registers alike.
*/
@(private)
Lights_Block :: struct {
	ambient:[4]f32,
	direction:[LIGHT_SLOT_COUNT][4]f32, // DIRECTIONAL: towards the light; SPOT: back along its axis, the way a sun's is; eye space, w = 0, unit length (the 3DS's vertex program has no instructions to spare for normalizing); zero when unused
	diffuse:[LIGHT_SLOT_COUNT][4]f32,
	specular:[LIGHT_SLOT_COUNT][4]f32,
	position:[LIGHT_SLOT_COUNT][4]f32, // eye space, w = the kind: 0 directional, 1 point, 2 spot, and on PC 3 a rectangle and 4 a disk (an area light's centre)
	cone:[LIGHT_SLOT_COUNT][4]f32, // SPOT: cos(outer angle), cos(inner angle), then k = 1 / (the difference) and -outer * k, so a shader works the cone out as cos * k + (-outer * k), two instructions on the 3DS where subtracting and scaling is three; zero otherwise
	/*
		Where PC's shader loop stops, so a scene with one sun doesn't pay for 64 slots. The Vita's per-pixel shader
		uses the three counts below instead; the 3DS's per-vertex loop runs all 8 and reads neither. The padding fills the row, as HLSL rounds
		a constant buffer up to whole rows of 16 bytes.
	*/
	count:i32,
	sun_count:i32, // the Vita's only, set by sort_lights_block_by_kind: how many of the first `count` slots are suns
	point_count:i32, // the Vita's only: how many of the next are bulbs; the rest are spots
	_padding:i32,
	// The four scene rows (mbsc's LIGHT_SCENE_NAMES): the ground's ambient, the world's up in eye space (w: hemisphere on), the fog colour (w: fog on), and
	// the fog's start and 1 / length, the exposure and the tonemap. PC and the Vita; the 3DS's per-vertex program reads ground and up filled its own way (calculate_pica_hemisphere_rows)
	ground:Scene_Row,
	up:Scene_Row,
	fog_color:Scene_Row,
	fog_range:Scene_Row,
	// The shadow: y a texel's width in the atlas, z the depth bias, w the normal offset (PC only, though the row is the handhelds' too)
	shadow_parameters:Scene_Row,
	// PC only (mbsc's LIGHT_PC_ROW_NAMES and LIGHT_PC_ARRAYS): the rows taking an eye-space point back to the world, the volume count in x of
	// volume_parameters, the projection's x, y and w rows and the ambient occlusion map's use and size (both filled by set_lights_constants,
	// which knows the camera's pass), and each ambient volume's box and colour
	eye_to_world_x:Pc_Row,
	eye_to_world_y:Pc_Row,
	eye_to_world_z:Pc_Row,
	volume_parameters:Pc_Row,
	eye_to_clip_x:Pc_Row,
	eye_to_clip_y:Pc_Row,
	eye_to_clip_w:Pc_Row,
	occlusion_parameters:Pc_Row, // x 1 when the map was drawn, y and z its size in pixels
	dither_parameters:Pc_Row, // x 1 when Lighting_Settings.dither is on
	volumetric_parameters:Pc_Row, // x the steps (0 for off), y the density, z the anisotropy, w the furthest distance
	volumetric_intensity:Pc_Row, // x how bright the scattered light is
	volume_minimum:[MAX_AMBIENT_VOLUMES]Pc_Row,
	volume_maximum:[MAX_AMBIENT_VOLUMES]Pc_Row,
	volume_color:[MAX_AMBIENT_VOLUMES]Pc_Row,
	// Per light slot: x its first tile (-1 for no shadow), y its tile count. Then per tile the rows from eye space to its clip space and its place in the atlas, uv
	shadow_light:[LIGHT_SLOT_COUNT]Pc_Row,
	tile_x:[MAX_SHADOW_TILES]Pc_Row,
	tile_y:[MAX_SHADOW_TILES]Pc_Row,
	tile_z:[MAX_SHADOW_TILES]Pc_Row,
	tile_w:[MAX_SHADOW_TILES]Pc_Row,
	tile_rectangle:[MAX_SHADOW_TILES]Pc_Row,
	// Per tile, for soft shadows: x and y the near and far planes, z how fast the penumbra grows (0: hard), w 1 for a perspective tile, 0 for a sun's box
	tile_depth:[MAX_SHADOW_TILES]Pc_Row,
}

when ODIN_OS == .Windows || VITA {
	@(private)
	Scene_Row :: [4]f32
} else {
	@(private)
	Scene_Row :: struct {}
}

when ODIN_OS == .Windows {
	@(private)
	Pc_Row :: [4]f32
} else {
	@(private)
	Pc_Row :: struct {}
}

// create_directional_light makes a sun shining along `direction`, `color` used for both its diffuse and highlights.
create_directional_light :: proc(direction:[3]f32, color:[4]f32 = WHITE) -> Light {
	return Light{kind = .DIRECTIONAL, direction = direction, diffuse = color, specular = color}
}

// create_point_light makes a bulb at `position` shining every way, `color` used for both its diffuse and highlights.
create_point_light :: proc(position:[3]f32, color:[4]f32 = WHITE) -> Light {
	return Light{kind = .POINT, position = position, diffuse = color, specular = color}
}

// create_spot_light makes a torch at `position` shining along `direction`, full brightness inside `inner_angle` degrees of the axis and none past `outer_angle`.
create_spot_light :: proc(position, direction:[3]f32, color:[4]f32 = WHITE, inner_angle:f32 = 20, outer_angle:f32 = 30) -> Light {
	return Light{kind = .SPOT, position = position, direction = direction, diffuse = color, specular = color, inner_angle = inner_angle, outer_angle = outer_angle}
}

/*
	create_area_rectangle_light makes a flat rectangle of light, `width` along `right` and `height` across it, centred on `position` and facing
	`direction` (the way its light goes). It shines only from its front. PC only: the handhelds draw it as a point light at `position`.
	The light is the nearest point of the rectangle to each pixel shining as a point light does, so it fades with distance like one
*/
create_area_rectangle_light :: proc(position, direction, right:[3]f32, width, height:f32, color:[4]f32 = WHITE) -> Light {
	return Light{kind = .AREA_RECTANGLE, position = position, direction = direction, right = right, area_size = {width * 0.5, height * 0.5}, diffuse = color, specular = color}
}

// create_area_disk_light makes a flat disk of light of `radius` centred on `position` and facing `direction`, like create_area_rectangle_light.
create_area_disk_light :: proc(position, direction:[3]f32, radius:f32, color:[4]f32 = WHITE) -> Light {
	// A disk is round, so which way is "right" is only the direction its two axes are measured from: any one at right angles will do
	helper := [3]f32{1, 0, 0} if abs(direction.x) < 0.9 * math.sqrt(max(direction.x * direction.x + direction.y * direction.y + direction.z * direction.z, 1e-12)) else [3]f32{0, 1, 0}
	right := [3]f32{direction.y * helper.z - direction.z * helper.y, direction.z * helper.x - direction.x * helper.z, direction.x * helper.y - direction.y * helper.x}
	return Light{kind = .AREA_DISK, position = position, direction = direction, right = right, area_size = {radius, 0}, diffuse = color, specular = color}
}

/*
	set_lights replaces the scene's lights with `lights`. Call it again whenever they change;
	the camera_end after it uses them. More than get_max_lights() (8, or MAX_PC_LIGHTS on PC)
	lights each camera with the nearest of them, suns first, and logs once (parity_plan.md P-D2).
	What this target cannot draw, an area light or a shadow on the handhelds, logs once and
	draws the nearest thing.

		mb.set_lights({mb.create_directional_light({-1, -2, -1})})
*/
set_lights :: proc(lights:[]Light) {
	if len(lights) > LIGHT_SLOT_COUNT && !mbi.lighting.warned_light_limit {
		mbi.lighting.warned_light_limit = true
		log_message(.Warning, "set_lights: %d lights given; this target lights each camera with the nearest %d (of the first %d)", len(lights), LIGHT_SLOT_COUNT, LIGHT_STORE_COUNT)
	}
	when ODIN_OS != .Windows {
		for light in lights {
			if light.kind == .AREA_RECTANGLE || light.kind == .AREA_DISK do warn_target_gap(.AREA_LIGHTS, "Area lights are point lights at their centre on this target (parity_plan.md section 4)")
			if light.casts_shadow do warn_target_gap(.SHADOWS, "Shadows are PC only: this target draws unshadowed (parity_plan.md section 4)")
		}
	}
	mbi.lighting.lights = {}
	copy(mbi.lighting.lights[:], lights)
	mbi.lighting.light_count = min(len(lights), LIGHT_STORE_COUNT)
}

/*
	set_lighting sets what belongs to the whole scene, and turns lighting on unless told not to.
	The whole struct is replaced each call, like set_lights replaces the whole list.
*/
set_lighting :: proc(settings := Lighting_Settings{enabled = true, ambient = {0.2, 0.2, 0.2, 1}}) {
	when ODIN_OS != .Windows {
		if settings.ambient_occlusion.enabled do warn_target_gap(.AMBIENT_OCCLUSION, "Ambient occlusion is PC only: this target draws without it")
		if settings.volumetric.enabled do warn_target_gap(.VOLUMETRIC, "Volumetric fog is PC only: this target draws without it")
	}
	mbi.lighting.settings = settings
}

/*
	set_shadow_casting chooses whether what is queued from now on throws a shadow, until it is called again (PC only; the handhelds draw no shadows). It
	is separate from the light that casts: this says which things are in the way, `Light.casts_shadow` which light they are in the way of. A skinned
	model casts in the pose it is drawn in; a see-through one casts none, whatever this says
*/
set_shadow_casting :: proc(enabled:bool) {
	when ODIN_OS != .Windows {
		if enabled do warn_target_gap(.SHADOWS, "Shadows are PC only: this target draws unshadowed (parity_plan.md section 4)")
	}
	mbi.lighting.casting = enabled
}

/*
	set_shadow_group puts what is queued from now on in `group`, until it is called again; 0 is no group, where everything starts (PC only,
	as shadows are). A light whose skip_shadow_group is that group is not shadowed by it. Whether a thing casts at all is still
	set_shadow_casting's: this only says which light it does not cast for. Many things can share a group, and each light skips one
*/
set_shadow_group :: proc(group:int) {
	mbi.lighting.shadow_group = group
}

/*
	set_ambient_volumes replaces the scene's ambient volumes (Ambient_Volume) with `volumes`, as set_lights replaces the
	lights. More than MAX_AMBIENT_VOLUMES keeps the first ones and logs once. PC only: the handhelds light with the
	scene's ambient alone and warn once
*/
set_ambient_volumes :: proc(volumes:[]Ambient_Volume) {
	when ODIN_OS != .Windows {
		if len(volumes) > 0 do warn_target_gap(.AMBIENT_VOLUMES, "Ambient volumes are PC only: this target lights with the scene's ambient alone")
	}
	if len(volumes) > MAX_AMBIENT_VOLUMES && !mbi.lighting.warned_volume_limit {
		mbi.lighting.warned_volume_limit = true
		log_message(.Warning, "set_ambient_volumes: %d volumes given; the first %d are kept", len(volumes), MAX_AMBIENT_VOLUMES)
	}
	mbi.lighting.volumes = {}
	copy(mbi.lighting.volumes[:], volumes)
	mbi.lighting.volume_count = min(len(volumes), MAX_AMBIENT_VOLUMES)
}

// calculate_ambient_occlusion_settings is what set_lighting's Ambient_Occlusion_Settings come to with the defaults filled in where it was left zero.
calculate_ambient_occlusion_settings :: proc(settings:Ambient_Occlusion_Settings) -> Ambient_Occlusion_Settings {
	filled := settings
	if filled.radius <= 0 do filled.radius = 0.5
	if filled.strength <= 0 do filled.strength = 1
	filled.strength = min(filled.strength, 1)
	return filled
}

// calculate_shadow_settings is what set_lighting's Shadow_Settings come to with the defaults filled in where it was left zero.
calculate_shadow_settings :: proc(settings:Shadow_Settings) -> Shadow_Settings {
	filled := settings
	if filled.resolution <= 0 do filled.resolution = 4096
	if filled.radius <= 0 do filled.radius = 20
	if filled.depth_bias <= 0 do filled.depth_bias = 0.002
	if filled.normal_offset <= 0 do filled.normal_offset = 0.02
	return filled
}

when ODIN_OS == .Windows {
	/*
		Which tiles of the shadow atlas each light has this camera, and what each tile sees. Worked out the same way twice a camera, for the
		lights block and for the pass that draws the atlas, from the same lights, so the two agree
	*/
	@(private)
	Shadow_Plan :: struct {
		first_tile:[LIGHT_SLOT_COUNT]int, // per block slot; -1 for none
		tile_count_of:[LIGHT_SLOT_COUNT]int, // 1, or 6 for a point light
		tile_matrix:[MAX_SHADOW_TILES]matrix[4,4]f32, // world space to the tile's D3D clip space
		tile_skip_group:[MAX_SHADOW_TILES]int, // the caster group the tile's light leaves out (Light.skip_shadow_group); 0 for none
		tile_depth:[MAX_SHADOW_TILES][4]f32, // the lights block's row of the same name (Lights_Block.tile_depth)
		tile_count:int,
		grid:int, // tiles along a side of the atlas
		dropped:bool, // a light asked for tiles past MAX_SHADOW_TILES and has none
	}

	// The faces of a point light's cube, in the order mbsc's mbs_light_shadow picks them: the way each looks, and its up
	@(private, rodata)
	CUBE_FACES := [6][2][3]f32{{{1, 0, 0}, {0, 1, 0}}, {{-1, 0, 0}, {0, 1, 0}}, {{0, 1, 0}, {0, 0, -1}}, {{0, -1, 0}, {0, 0, 1}}, {{0, 0, 1}, {0, 1, 0}}, {{0, 0, -1}, {0, 1, 0}}}

	/*
		calculate_shadow_plan hands out the atlas's tiles to the lights in the block's slots that cast, in order, while they last. `chosen` is the
		block's slots, as calculate_nearest_lights gives them
	*/
	@(private)
	calculate_shadow_plan :: proc(lighting:Lighting_State, chosen:[LIGHT_SLOT_COUNT]int, chosen_count:int) -> (plan:Shadow_Plan) {
		shadow := calculate_shadow_settings(lighting.settings.shadow)
		for slot in 0 ..< LIGHT_SLOT_COUNT do plan.first_tile[slot] = -1
		for slot in 0 ..< chosen_count {
			light := lighting.lights[chosen[slot]]
			if light.casts_shadow == false do continue
			needed := 0
			switch light.kind {
			case .DIRECTIONAL: needed = 1
			// A spot wider than a cube face is shadowed through the cube, as a bulb: one perspective tile that wide spreads its texels thin,
			// worst straight down its axis, where it shines most. A ceiling light's 88 degree cone (170 degrees across, the cap) put about 8 cm
			// of floor in a texel 2.5 m below it, where a cube face puts under 1 cm, for six tiles rather than one. 45 degrees from the axis is
			// where one tile is as wide as a face
			case .SPOT: needed = 6 if light.outer_angle > 45 else 1
			case .POINT, .AREA_RECTANGLE, .AREA_DISK: needed = 6
			}
			if plan.tile_count + needed > MAX_SHADOW_TILES {
				plan.dropped = true
				continue
			}
			plan.first_tile[slot] = plan.tile_count
			plan.tile_count_of[slot] = needed
			for tile in plan.tile_count ..< plan.tile_count + needed {
				plan.tile_skip_group[tile] = light.skip_shadow_group
				plan.tile_depth[tile] = calculate_shadow_softness(light, shadow, needed == 6)
			}
			if needed == 6 {
				// An area light from its centre, as a bulb: one tile wide enough for its half of the world would be coarse across a room, and
				// the cube's tiles behind it cost texels the light never reads, as it shines from its front only
				// A quarter turn each way, so the six faces meet edge to edge; out to `radius`, as a spot's cone is
				projection := GL_TO_D3D_DEPTH * linalg.matrix4_perspective_f32(math.PI / 2, 1, 0.05, shadow.radius)
				for face, index in CUBE_FACES {
					view := linalg.matrix4_look_at_f32(light.position, light.position + face[0], face[1])
					plan.tile_matrix[plan.tile_count + index] = projection * view
				}
			} else {
				plan.tile_matrix[plan.tile_count] = calculate_shadow_matrix(light, lighting.settings.shadow)
			}
			plan.tile_count += needed
		}
		plan.grid = 1
		for plan.grid * plan.grid < plan.tile_count do plan.grid += 1
		return plan
	}

	/*
		The soft-shadow row of a light's tiles (Lights_Block.tile_depth): its near and far planes, so a depth read from the map can be turned
		back into a distance, and the rate the penumbra grows at, in the tile's own uv (0..1 across it).
		In a perspective tile the light is a disk of radius r at the apex. A blocker at distance b from it, seen from a point at distance d,
		covers the disk over r * (d - b) / b of world at the point, and a tile 2 * tan(half angle) * d across puts that at
		r * k * (d - b) / (b * d) of uv, k being 1 / (2 * tan(half angle)): z holds r * k, and the shader does the rest.
		A sun's box is parallel: a sun of angle a spreads (d - b) * tan(a) of world, over the box's 2 * radius: z holds tan(a) / (2 * radius)
	*/
	@(private)
	calculate_shadow_softness :: proc(light:Light, shadow:Shadow_Settings, cube:bool) -> [4]f32 {
		size := light.source_radius
		switch light.kind {
		case .AREA_RECTANGLE: size = math.sqrt(light.area_size.x * light.area_size.y) // the radius of a square of its area, near enough for a blur
		case .AREA_DISK: size = light.area_size.x
		case .DIRECTIONAL, .POINT, .SPOT:
		}
		size = max(size, 0)
		if light.kind == .DIRECTIONAL {
			return {0, 2 * shadow.radius, math.tan(math.to_radians(min(size, 10))) / (2 * shadow.radius), 0}
		}
		if cube do return {0.05, shadow.radius, size * 0.5, 1} // a cube face is 90 degrees: tan 45 is 1
		field_of_view := math.to_radians(max(min(2 * light.outer_angle, 170), 1))
		return {0.1, shadow.radius, size / (2 * math.tan(field_of_view * 0.5)), 1}
	}

	// calculate_shadow_tile_rectangle is where tile `tile` sits in the atlas, in texels: x, y, width, height
	@(private)
	calculate_shadow_tile_rectangle :: proc(plan:Shadow_Plan, tile:int, resolution:int) -> [4]int {
		size := resolution / plan.grid
		return {(tile % plan.grid) * size, (tile / plan.grid) * size, size, size}
	}
}

/*
	calculate_shadow_matrix is the caster's view of the world as a matrix: world space to D3D clip space (depth 0..1). A sun is looked at through a box
	around `center`, set back `radius` along its direction so the box holds everything that can fall on it; a spot through a cone as wide as its
	outer angle. The same matrix draws the map and, at the end of the chain, looks it up
*/
when ODIN_OS == .Windows {
	calculate_shadow_matrix :: proc(light:Light, settings:Shadow_Settings) -> matrix[4,4]f32 {
		shadow := calculate_shadow_settings(settings)
		direction := calculate_unit_direction(light.direction).xyz
		if direction == {} do direction = {0, -1, 0}
		// look_at breaks when the way up is the way it looks
		up := [3]f32{0, 1, 0} if abs(direction.y) < 0.99 else [3]f32{0, 0, 1}
		if light.kind == .SPOT {
			view := linalg.matrix4_look_at_f32(light.position, light.position + direction, up)
			field_of_view := min(2 * light.outer_angle, 170) // the whole cone, from the light's centre line out to the edge on both sides
			projection := linalg.matrix4_perspective_f32(math.to_radians(max(field_of_view, 1)), 1, 0.1, shadow.radius)
			return GL_TO_D3D_DEPTH * projection * view
		}
		center := shadow.center
		view := linalg.matrix4_look_at_f32(center - direction * shadow.radius, center, up)
		projection := linalg.matrix_ortho3d_f32(-shadow.radius, shadow.radius, -shadow.radius, shadow.radius, 0, 2 * shadow.radius)
		return GL_TO_D3D_DEPTH * projection * view
	}
}

// get_max_lights is how many lights set_lights takes on this target: MAX_LIGHTS (8) on the 3DS and the Vita, MAX_PC_LIGHTS (64) on PC.
get_max_lights :: proc() -> int {
	return LIGHT_SLOT_COUNT
}

// calculate_unit_direction makes a direction unit length, a zero one staying zero rather than becoming a NaN.
@(private)
calculate_unit_direction :: proc(direction:[3]f32) -> [4]f32 {
	length_squared := direction.x * direction.x + direction.y * direction.y + direction.z * direction.z
	if length_squared < 1e-24 do return {}
	unit := direction / math.sqrt(length_squared)
	return {unit.x, unit.y, unit.z, 0}
}

/*
	sort_lights_block_by_kind puts the block's lights in the order suns, bulbs, spots, keeping the game's order inside
	each kind, and says how many of each in `sun_count` and `point_count`. The Vita's per-pixel shader runs one loop per
	kind, so a sun costs a direction and no more and a bulb has no cone to work out; with the lights in the game's order
	every turn of one loop would pay for all three. The Vita only: PC's shader tests the kind, and the 3DS's unit takes
	any order. The sum of the lights does not depend on their order.
*/
@(private)
sort_lights_block_by_kind :: proc(block:^Lights_Block) {
	sorted:Lights_Block = block^
	next := 0
	for kind in 0 ..< 3 {
		for slot in 0 ..< int(block.count) {
			if int(block.position[slot].w) != kind do continue
			sorted.direction[next] = block.direction[slot]
			sorted.diffuse[next] = block.diffuse[slot]
			sorted.specular[next] = block.specular[slot]
			sorted.position[next] = block.position[slot]
			sorted.cone[next] = block.cone[slot]
			next += 1
		}
		if kind == 0 do sorted.sun_count = i32(next)
		if kind == 1 do sorted.point_count = i32(next) - sorted.sun_count
	}
	block^ = sorted
}

// calculate_block_color is a light colour as this target's lighting maths takes it: PC's is linear, the handhelds' writes its sums straight out (P-D3 (a))
@(private)
calculate_block_color :: proc(color:[4]f32) -> [4]f32 {
	when ODIN_OS == .Windows {
		return calculate_linear_color(color)
	} else {
		return color
	}
}

// calculate_finish_color is a scene colour as the finish blends it: linear on PC, and on the Vita decoded by the 2.2 power its shaders encode back with (mbsc's CG_LIGHT_FINISH)
@(private)
calculate_finish_color :: proc(color:[4]f32) -> [4]f32 {
	when ODIN_OS == .Windows {
		return calculate_linear_color(color)
	} else {
		return {math.pow(max(color.r, 0), 2.2), math.pow(max(color.g, 0), 2.2), math.pow(max(color.b, 0), 2.2), color.a}
	}
}

// calculate_finish_exposure is the exposure as the shader multiplies by it: as given on PC, and its 1 / 2.2 power on the handhelds, whose sums are encoded, so scaling them scales the light they decode to by the exposure
@(private)
calculate_finish_exposure :: proc(exposure:f32) -> f32 {
	when ODIN_OS == .Windows {
		return exposure
	} else {
		return math.pow(exposure, 1 / 2.2)
	}
}

// The 3DS's finish is worked out here rather than in its backend so PC's tests can measure it; like the Vita's it blends decoded by a 2.2 power

// calculate_pica_hemisphere_rows is the ambient the 3DS's per-vertex program sums: the decoded sky and ground's middle and half their difference, and up in eye space; for a flat ambient, the ambient and up zero, so one sum serves both with no branch
@(private)
calculate_pica_hemisphere_rows :: proc(settings:Lighting_Settings, view:matrix[4,4]f32) -> (middle, half, up:[4]f32) {
	decode :: proc(color:[4]f32) -> [4]f32 {
		return {math.pow(max(color.r, 0), 2.2), math.pow(max(color.g, 0), 2.2), math.pow(max(color.b, 0), 2.2), 0}
	}
	sky := decode(settings.ambient)
	ground := decode(settings.ambient_ground) if settings.hemisphere else sky
	middle = (sky + ground) / 2
	half = (sky - ground) / 2
	if settings.hemisphere {
		turned := view * [4]f32{0, 1, 0, 0}
		up = {turned.x, turned.y, turned.z, 0}
	}
	return
}

// calculate_pica_unit_ambient is the one ambient the 3DS's lighting unit takes: for a hemisphere its middle, the mean over every facing, encoded again since the unit sums colours as written
@(private)
calculate_pica_unit_ambient :: proc(settings:Lighting_Settings) -> [4]f32 {
	if !settings.hemisphere do return settings.ambient
	middle, _, _ := calculate_pica_hemisphere_rows(settings, linalg.MATRIX4F32_IDENTITY)
	return {math.pow(middle.r, 1 / 2.2), math.pow(middle.g, 1 / 2.2), math.pow(middle.b, 1 / 2.2), settings.ambient.a}
}

// calculate_fog_table is the 3DS fog unit's table for FogLut_FromArray: colour kept (1 - PC's fog) at 128 depths even in distance (set_depth_map), rounded to 11 bits here as FogLut_FromArray truncates, then the steps between
@(private)
calculate_fog_table :: proc(fog:Fog_Settings, near, far:f32) -> (table:[256]f32) {
	kept :: proc(fog:Fog_Settings, near, far:f32, index:int) -> f32 {
		distance := far - f32(index) / 128 * (far - near)
		amount := clamp((distance - fog.start) / max(fog.end - fog.start, 1e-6), 0, 1)
		return min(math.round((1 - amount) * 2048), 2047) // 0x7FF is the most an entry holds
	}
	for index in 0 ..< 128 {
		here := kept(fog, near, far, index)
		table[index] = here / 2048
		table[128 + index] = (kept(fog, near, far, index + 1) - here) / 2048
	}
	return
}

// calculate_exposure_stage is the 3DS's exposure as a TexEnv stage: a byte constant and the stage's scale of 1, 2 or 4, whose product is nearest `exposure`; past 4 it holds at 4
@(private)
calculate_exposure_stage :: proc(exposure:f32) -> (constant:f32, scale:int) {
	scale = 1
	for scale < 4 && exposure > f32(scale) do scale *= 2
	constant = clamp(math.round(exposure / f32(scale) * 255), 0, 255) / 255
	return
}

/*
	calculate_nearest_lights is which of the game's lights fill the block's slots: all of them while they fit, and otherwise the
	nearest to this camera, a sun counting as nearest since it reaches everywhere, kept in the game's order
*/
@(private)
calculate_nearest_lights :: proc(lighting:Lighting_State, view:matrix[4,4]f32) -> (chosen:[LIGHT_SLOT_COUNT]int, count:int) {
	if lighting.light_count <= LIGHT_SLOT_COUNT {
		for slot in 0 ..< lighting.light_count do chosen[slot] = slot
		return chosen, lighting.light_count
	}
	distance:[LIGHT_STORE_COUNT]f32
	taken:[LIGHT_STORE_COUNT]bool
	for index in 0 ..< lighting.light_count {
		light := lighting.lights[index]
		if light.kind == .DIRECTIONAL do continue
		place := view * [4]f32{light.position.x, light.position.y, light.position.z, 1}
		distance[index] = place.x * place.x + place.y * place.y + place.z * place.z
	}
	for _ in 0 ..< LIGHT_SLOT_COUNT {
		best := -1
		for index in 0 ..< lighting.light_count {
			if !taken[index] && (best < 0 || distance[index] < distance[best]) do best = index
		}
		taken[best] = true
	}
	for index in 0 ..< lighting.light_count {
		if taken[index] {
			chosen[count] = index
			count += 1
		}
	}
	return chosen, count
}

// calculate_lights_block turns the scene's lights into the block a camera's shaders read, in eye space: a direction with w = 0 so the view's translation stays out, a position with w = 1.
@(private)
calculate_lights_block :: proc(lighting:Lighting_State, view:matrix[4,4]f32) -> Lights_Block {
	block:Lights_Block
	block.ambient = calculate_block_color(lighting.settings.ambient)
	chosen, chosen_count := calculate_nearest_lights(lighting, view)
	block.count = i32(chosen_count)
	for slot in 0 ..< chosen_count {
		light := lighting.lights[chosen[slot]]
		// Scaled after the decode, so intensity is a multiple of the light itself rather than of its sRGB numbers
		block.diffuse[slot] = calculate_block_color(light.diffuse)
		block.specular[slot] = calculate_block_color(light.specular)
		intensity := light.intensity if light.intensity != 0 else 1
		block.diffuse[slot].rgb *= intensity
		block.specular[slot].rgb *= intensity
		/*
			1 / range in the specular's w, which no shader read before: a new PC-only array would have done too, but the per-vertex shader
			declares the shared rows only and is compiled for all three targets, and this row reaches it without changing any layout
		*/
		block.specular[slot].w = 0
		when ODIN_OS == .Windows {
			if light.range > 0 && light.kind != .DIRECTIONAL do block.specular[slot].w = 1 / light.range
		} else {
			if light.range > 0 do warn_target_gap(.LIGHT_RANGE, "Light.range is PC only for now: this target fades every light by the fixed curve")
		}
		// The handhelds' lighting has no area lights: the point light at the centre is the nearest it can do
		effective := light.kind
		when ODIN_OS != .Windows {
			if effective == .AREA_RECTANGLE || effective == .AREA_DISK do effective = .POINT
		}
		kind := f32(int(effective))
		block.position[slot].w = kind
		switch effective {
		case .DIRECTIONAL:
			// reversed, to point towards the light
			towards := view * [4]f32{-light.direction.x, -light.direction.y, -light.direction.z, 0}
			block.direction[slot] = calculate_unit_direction(towards.xyz)
		case .AREA_RECTANGLE, .AREA_DISK:
			// The way it faces, not reversed like a sun's: the shader tests which side of the shape a pixel is on. Its half height rides in
			// the direction's w and its right vector and half width in `cone` (mbsc's mbs_light_sample)
			place := view * [4]f32{light.position.x, light.position.y, light.position.z, 1}
			block.position[slot] = {place.x, place.y, place.z, kind}
			facing := calculate_unit_direction((view * [4]f32{light.direction.x, light.direction.y, light.direction.z, 0}).xyz)
			right := calculate_unit_direction((view * [4]f32{light.right.x, light.right.y, light.right.z, 0}).xyz)
			block.direction[slot] = {facing.x, facing.y, facing.z, light.area_size.y}
			block.cone[slot] = {right.x, right.y, right.z, light.area_size.x}
		case .POINT, .SPOT:
			place := view * [4]f32{light.position.x, light.position.y, light.position.z, 1}
			block.position[slot] = {place.x, place.y, place.z, kind}
			if light.kind == .SPOT {
				// reversed, like a sun's, so a shader reads the cosine of the angle from the axis as one dot product
				axis := view * [4]f32{-light.direction.x, -light.direction.y, -light.direction.z, 0}
				block.direction[slot] = calculate_unit_direction(axis.xyz)
				outer, inner := math.cos(math.to_radians(light.outer_angle)), math.cos(math.to_radians(light.inner_angle))
				scale := 1 / max(inner - outer, 1e-6)
				block.cone[slot] = {outer, inner, scale, -outer * scale}
			}
		}
	}
	when ODIN_OS == .Windows || VITA {
		settings := lighting.settings
		block.ground = calculate_finish_color(settings.ambient_ground)
		up := view * [4]f32{0, 1, 0, 0}
		block.up = {up.x, up.y, up.z, 1 if settings.hemisphere else 0}
		fog_color := calculate_finish_color(settings.fog.color) // fog is mixed decoded, like every other colour on PC
		block.fog_color = {fog_color.r, fog_color.g, fog_color.b, 1 if settings.fog.enabled else 0}
		exposure := settings.exposure if settings.exposure > 0 else 1
		block.fog_range = {
			settings.fog.start,
			1 / max(settings.fog.end - settings.fog.start, 1e-6),
			calculate_finish_exposure(exposure),
			f32(int(settings.tonemap if ODIN_OS == .Windows || settings.tonemap != .POST else Tonemap.NONE)), // the Vita's curves have no POST
		}
	}
	when ODIN_OS == .Windows {
		shadow := calculate_shadow_settings(settings.shadow)
		block.shadow_parameters = {0, 1 / f32(shadow.resolution), shadow.depth_bias, shadow.normal_offset}
		plan := calculate_shadow_plan(lighting, chosen, chosen_count)
		for slot in 0 ..< LIGHT_SLOT_COUNT do block.shadow_light[slot] = {f32(plan.first_tile[slot]), f32(plan.tile_count_of[slot]), 0, 0}
		eye_to_world := linalg.inverse(view)
		for tile in 0 ..< plan.tile_count {
			// The block's points are in eye space, so each tile's matrix starts from there: back to the world with the view's inverse, then the light's
			eye_to_tile := plan.tile_matrix[tile] * eye_to_world
			block.tile_x[tile] = {eye_to_tile[0, 0], eye_to_tile[0, 1], eye_to_tile[0, 2], eye_to_tile[0, 3]}
			block.tile_y[tile] = {eye_to_tile[1, 0], eye_to_tile[1, 1], eye_to_tile[1, 2], eye_to_tile[1, 3]}
			block.tile_z[tile] = {eye_to_tile[2, 0], eye_to_tile[2, 1], eye_to_tile[2, 2], eye_to_tile[2, 3]}
			block.tile_w[tile] = {eye_to_tile[3, 0], eye_to_tile[3, 1], eye_to_tile[3, 2], eye_to_tile[3, 3]}
			place := calculate_shadow_tile_rectangle(plan, tile, shadow.resolution)
			scale := 1 / f32(shadow.resolution)
			block.tile_rectangle[tile] = {f32(place[0]) * scale, f32(place[1]) * scale, f32(place[2]) * scale, f32(place[3]) * scale}
			block.tile_depth[tile] = plan.tile_depth[tile]
		}
		block.eye_to_world_x = {eye_to_world[0, 0], eye_to_world[0, 1], eye_to_world[0, 2], eye_to_world[0, 3]}
		block.eye_to_world_y = {eye_to_world[1, 0], eye_to_world[1, 1], eye_to_world[1, 2], eye_to_world[1, 3]}
		block.eye_to_world_z = {eye_to_world[2, 0], eye_to_world[2, 1], eye_to_world[2, 2], eye_to_world[2, 3]}
		block.volume_parameters = {f32(lighting.volume_count), 0, 0, 0}
		block.dither_parameters = {1 if settings.dither else 0, 0, 0, 0}
		if settings.volumetric.enabled && settings.volumetric.density > 0 {
			volumetric := calculate_volumetric_settings(settings.volumetric)
			block.volumetric_parameters = {f32(volumetric.steps), volumetric.density, volumetric.anisotropy, volumetric.max_distance}
			block.volumetric_intensity = {volumetric.intensity, 0, 0, 0}
		}
		for index in 0 ..< lighting.volume_count {
			volume := lighting.volumes[index]
			block.volume_minimum[index] = {volume.minimum.x, volume.minimum.y, volume.minimum.z, 0}
			block.volume_maximum[index] = {volume.maximum.x, volume.maximum.y, volume.maximum.z, 0}
			block.volume_color[index] = calculate_block_color(volume.color)
		}
	}
	return block
}

/*
	get_lighting_mode is how a part with this material is lit: the material's own choice, or the
	scene's when it has none. Read at draw time, so a game changing either sees it the next frame
*/
get_lighting_mode :: proc(material:Material) -> Lighting_Mode {
	return material.lighting.? or_else mbi.lighting.settings.mode
}
