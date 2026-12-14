package level

/*
	Levels
	------
	A level saved by the Stargate editor, loaded by the editor or by any
	Matchbox game -- `import "matchbox/level"` beside `import "matchbox"`.
	Stargate's `level_editor_plan.md`, sections 3, 4 and 5.11, is the design
	and the alternatives it turned down.

	**A package of its own, inside the matchbox folder**, at `matchbox/level/`
	-- not files in package `matchbox`:

	- **inside the folder**, since 2026-11-27 on `full-rewrite`: farlite copies
	  only the repository's `matchbox/` folder into a project, so a sibling
	  `level/` never arrived. (It was a sibling of `matchbox/`, `tether/` and
	  `eko/` on `main`, and a child before 2026-09-18.) It imports Matchbox as
	  `..`, its own parent folder.
	- **its own package**, so the format's churn while the editor is young stays
	  out of `matchbox`'s own namespace, and so a game that only wants to draw a
	  sprite does not carry a level loader.

	**`..` is still one Matchbox.** Odin identifies a package by the full path it
	lands on, so an `mb.Model` from the game's `matchbox` import is this
	package's `mb.Model` too.

	**Where things are:**

	- `level.odin` -- the data, its JSON, and the repairs a hand-edited file
	  can need
	- `world.odin` -- handles, and world transforms through parents
	- `draw.odin` -- lights and drawing
	- `load.odin` -- loading a level with its models, and saving one
	- `sky.odin` -- the skybox behind everything
	- `instance.odin` -- writing a repeated model component once
	- `primitive.odin` -- a model with no file behind it
	- a file per component that has more to it than its fields: `shape.odin`,
	  `camera.odin`, `collider.odin`

	A game's frame, once loaded: `update_level`, `get_level_lights` into
	`mb.set_lights`, and `render_level` inside the 3D pass. `examples/walk-level` is that, whole.

	**The file is whatever `core:encoding/json` writes for these structs**,
	with no hand-written reader or writer beside it. A component gains a field
	and the file gains a key, with nothing else to keep in step. The price is
	that the format follows Odin's marshal, so each rule relied on was read in
	Odin's source first and is asserted in a test now.
*/

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:reflect"
import "core:slice"
import "core:strings"

import mb ".."

/*
	What this build of the package reads and writes.

	A named constant of struct type rather than a loose `LEVEL_VERSION`, per
	CLAUDE.md -- `BUTTON_STYLE` is the precedent it names.
*/
Level_Format :: struct {
	version:   int,
	extension: string,
}

/*
	**`.json`, not a name of its own.** A level *is* a JSON file, so a reader,
	an editor and a diff tool all already know what to do with one, and an
	extension of its own bought nothing but a file the system opens with
	nothing. Changed on 2026-09-16; the editor still opens a `.level` file so
	that levels written before the change are not stranded, and always saves
	`.json`.
*/
LEVEL_FORMAT :: Level_Format{version = 1, extension = ".json"}

Level :: struct {
	version:  int,
	settings: Level_Settings,

	// Model components written once and referred to by many entities
	// (instance.odin). Filled only in a file: a level in memory has always had
	// its components expanded onto the entities themselves.
	instances: [dynamic]Instance_Source,

	entities: [dynamic]Entity,

	runtime: Level_Runtime `json:"-"`,
}

/*
	What a level holds while it is in use and never writes to a file.

	One struct under one `json:"-"` rather than a tag on each field, so that a
	field added here cannot forget its tag and end up in every saved level.
*/
Level_Runtime :: struct {
	// The asset table: one load per path, however many entities share it. A
	// path that failed to load maps to nil, so it is not tried again and not
	// logged again.
	models: map[string]^mb.Model,

	// What a model that could not be loaded is drawn as (draw.odin). Made by `render_level` the first time one is drawn, because
	// it needs a GPU and `load_level_models` runs in tests that have none. **A handheld port makes it
	// between frames instead**: creating a GPU object mid-frame killed the real 3DS in G5
	missing_box: mb.Model,

	// The loaded skybox, and which path and kind it was loaded from
	// (sky.odin).
	sky: Sky_Runtime,

	// Rebuilt by `update_level` each frame: where each id is in `entities`,
	// and the scratch space resolving parents needs, kept rather than
	// allocated every frame.
	index_of:      map[u64]int,
	resolve_state: [dynamic]Resolve_State,
	resolve_chain: [dynamic]int,
}

Level_Settings :: struct {
	background: [4]f32,

	// The skybox drawn behind everything, or none (sky.odin). In the level
	// rather than in the editor, because an outdoor area is built against its
	// sky and a sky only the editor knew about would be a backdrop that lies
	// about the game.
	sky: Sky_Settings,

	// Saved whole rather than as a level-owned copy of some of its fields, so
	// that every lighting feature Matchbox gains is in the file and the
	// editor without being ported by hand. The plan's section 4 has the trade.
	lighting: Lighting_Settings,
}

Entity :: struct {
	id:        u64,             // stable across saves; never an array index; 0 means none
	name:      string,
	parent:    u64,             // the parent's id, or 0 -- plan 5.11
	transform: Level_Transform, // relative to the parent

	// A `Maybe` rather than a `bit_set` of which components are present plus a
	// field each: json.marshal writes a bit_set as one bare integer, which
	// tells a person reading the file nothing.
	model: Maybe(Model_Component),
	light: Maybe(Light_Component),

	// Which instance's model this entity draws, or 0 (instance.odin).
	//
	// **On the entity rather than inside `Model_Component`**, which is where it
	// first went. In a file a folded entity has no model component at all -- it
	// is `"model": null` and `"instance": 3`, two lines -- whereas an emptied
	// component still costs every key marshal writes, and a zeroed tint alone
	// is six lines of pretty-printed zeros. Measured: folding the reference
	// inside the component made a six-entity level *larger*, 5545 bytes against
	// 5383; moving it out here is what actually makes the file smaller.
	//
	// In memory it is only a note of which group the entity belongs to: the
	// model component is always whole by the time anything reads it.
	instance: u64,

	// Where a shot is taken from, and what it can see. Position and aim come
	// from the entity's world matrix, so only the lens is here -- see
	// camera.odin. The editor can look through one; a game reads
	// `get_level_camera`.
	camera: Maybe(Camera_Component),

	// A box or a sphere: a spawn point, an area that triggers something, the
	// zone a fixed camera shot is framed in. See shape.odin -- the editor draws
	// these, and a game reads `calculate_shape_bounds` or `is_point_in_shape`.
	shape: Maybe(Shape_Component),

	// What the entity is solid with: a box or a capsule a game gives to a
	// physics engine. See collider.odin -- a shape is asked questions and a
	// collider is collided with, so an entity may carry either or both.
	collider: Maybe(Collider_Component),

	// Fill light inside the entity's BOX shape (get_level_ambient_volumes). The box is the shape component's, so the
	// editor's shape tools size it; an ambient volume on an entity with no box is skipped
	ambient_volume: Maybe(Ambient_Volume_Component),

	// Whether the entity fades out of the way when it hides the player, and with which group (fade.odin). None is NEVER
	fade: Maybe(Fade_Component),

	// How faded the entity's model is drawn now, 0 whole and 1 gone (set_entity_fade). A game's state from frame to frame,
	// never saved: a level opened again starts whole
	fade_amount: f32 `json:"-"`,

	// Not drawn at all, its shadow included, and never found by find_hiding_entities (set_entity_hidden): a picked-up item.
	// The game's state, never saved, like fade_amount. The model component stays, so destroy_level frees it as usual
	hidden: bool `json:"-"`,

	// Resolved once a frame and never saved -- nor could it be, since
	// json.marshal rejects every matrix type outright.
	world: matrix[4, 4]f32 `json:"-"`,
}

/*
	Where an entity is, relative to its parent.

	Not `mb.Transform`, which holds a `quaternion128`: json.marshal rejects
	every quaternion (marshal.odin, `Type_Info_Quaternion`). The rotation is the
	same quaternion as four plain numbers, x y z w with the real part last, and
	becomes a quaternion again when it is drawn.
*/
Level_Transform :: struct {
	position: [3]f32,
	rotation: [4]f32,
	scale:    [3]f32,
}

/*
	The colour added to the scene's ambient inside an entity's box (mb.Ambient_Volume). Sharing the sRGB convention of every
	colour in the file: Matchbox decodes it to linear on upload. No intensity, because a multiplier applied before that
	decode would scale the sRGB number and not the light; brighter is a brighter colour
*/
Ambient_Volume_Component :: struct {
	color: [4]f32,
}

Model_Component :: struct {
	// Relative to the project root, with forward slashes -- or `primitive:cube`
	// and friends for a generated shape with no file behind it
	// (primitive.odin).
	path:         string,
	tint:         [4]f32,
	casts_shadow: bool,
	shadow_group: int, // mb.set_shadow_group: a light whose skip_shadow_group is this is not shadowed by the model; 0 is no group

	// Kept out of every instance, so that changing this one's tint or its model
	// does not change the others'. What "make this one different" means.
	unique: bool,

	// The loaded model, from the level's asset table. A GPU handle means
	// nothing in a file, so it is never written and never read.
	model: ^mb.Model `json:"-"`,
}

/*
	A light, minus where it is and which way it points: both come from the
	entity's world transform, so the rotate gizmo aims a light and there is no
	second direction to keep in step with the first. Plan section 4.
*/
// The kinds of light a level file can hold. All five are drawn on PC; the handhelds draw the two area kinds as point lights at their centre.
// The file's names, not mb.Light_Kind: mb's AREA_RECT became AREA_RECTANGLE on 2026-12-09 and saved levels still say AREA_RECT
Light_Kind :: enum {
	DIRECTIONAL,
	POINT,
	SPOT,
	AREA_RECT,
	AREA_DISK,
}

/*
	A level's whole `lighting` block, every key the format has ever had. Matchbox reads only part of it: whether lighting runs,
	the ambient (flat or a hemisphere), fog, exposure, tonemap, the shadow map's size, reach and bias, ambient occlusion (from
	`ssao`), dither, volumetric fog and the lighting mode (`get_level_lighting`), and `post`'s bloom and grade (`get_level_post_settings`).
	Ambient volumes are entities, not part of this block (`get_level_ambient_volumes`).
	`pipeline`, `cluster` and the rest of `ssao`
	belong to the renderer on `main`, which this branch does not have; they are **carried, not used**, so that opening a level and saving it again does not take them out of the file. A subset
	was tried first and lost them: json.unmarshal skips keys it has no field for, so a re-save wrote the file without them.
	A key left out reads as its zero, which means "as before" (flat ambient, no fog, no tonemap); `create_level` fills the
	ones that have no usable zero (an exposure of 1, shadows on).
*/
// The file's shape, not mb.Lighting_Settings: it carries keys Matchbox does not read, and get_level_lighting converts
Lighting_Settings :: struct {
	enabled:    bool,
	pipeline:   Level_Pipeline,
	shadows:    Level_Shadows,
	ambient:    Level_Ambient,
	fog:        Level_Fog,
	cluster:    Level_Cluster,
	exposure:   f32,
	tonemap:    Tonemap,
	post:       Level_Post,
	ssao:       Level_Ssao,
	volumetric: Level_Volumetric,
	dither:     bool, // mb.Lighting_Settings.dither: PC only
	mode:       Level_Lighting_Mode, // per pixel or per vertex, for every part whose material doesn't choose
}

// Its own enum, not Matchbox's, for the reason `Tonemap` gives. The zero is per pixel, as Matchbox's is, so a level from before keeps it
Level_Lighting_Mode :: enum {
	PER_PIXEL,
	PER_VERTEX,
}

Level_Pipeline :: enum {
	FORWARD,
	CLUSTERED,
	DEFERRED,
}

Level_Shadow_Technique :: enum {
	PCF,
	PCSS,
	CASCADED,
}

// Used: `enabled`, `resolution`, `extent` (how far a sun's map reaches from its centre) and `bias`. The rest is carried
Level_Shadows :: struct {
	enabled:              bool,
	technique:            Level_Shadow_Technique,
	resolution:           int, // 0 is Matchbox's default
	extent:               f32, // 0 is Matchbox's default
	near:                 f32,
	far:                  f32,
	bias:                 Level_Shadow_Bias,
	light_size:           f32,
	cascade_count:        int,
	cascade_split_lambda: f32,
}

Level_Shadow_Bias :: struct {
	depth:         f32,
	normal_offset: f32,
}

Level_Cluster :: struct {
	grid:   struct {x, y, z: int},
	cutoff: f32,
}

// mb.Bloom_Settings and mb.Grade_Settings, field for field (get_level_post_settings): 0 is Matchbox's default for each
Level_Post :: struct {
	bloom: struct {
		enabled:   bool,
		threshold: f32,
		knee:      f32,
		intensity: f32,
		scatter:   f32,
		levels:    int,
	},
	grade: struct {
		enabled:    bool,
		lift:       [3]f32,
		gamma:      [3]f32,
		gain:       [3]f32,
		contrast:   f32,
		saturation: f32,
	},
}

/*
	Ambient occlusion. Read: `enabled`, `radius` and `intensity`, which is mb.Ambient_Occlusion_Settings' strength (0 is Matchbox's
	default, 1). Mapped rather than replaced, so a file from `main` keeps meaning what it did. `bias`, `samples` and `blur` are
	carried: Matchbox's pass has its own and takes none of them
*/
Level_Ssao :: struct {
	enabled:   bool,
	radius:    f32,
	intensity: f32,
	bias:      f32,
	samples:   int,
	blur:      int,
}

// mb.Volumetric_Settings, field for field: 0 is Matchbox's default for each but density (no fog) and anisotropy (every way alike)
Level_Volumetric :: struct {
	enabled:      bool,
	density:      f32,
	anisotropy:   f32,
	steps:        int,
	max_distance: f32,
	intensity:    f32,
}

Ambient_Kind :: enum {
	CONSTANT, // `color` everywhere
	HEMISPHERE, // `color` from above, blending to `ground_color` from below
}

Level_Ambient :: struct {
	kind:         Ambient_Kind,
	color:        [4]f32,
	ground_color: [4]f32,
}

// Distance fade: nothing nearer than `start`, everything `color` by `end`
Level_Fog :: struct {
	enabled: bool,
	color:   [4]f32,
	start:   f32,
	end:     f32,
}

// The curve that brings lit colour back into what a display can show, after exposure. Its own enum, not Matchbox's, so a
// renamed value there cannot change what a saved level means (the same reason `Light_Kind` is here)
Tonemap :: enum {
	NONE,
	REINHARD,
	ACES,
	AGX,
}

Light_Component :: struct {
	kind:         Light_Kind,
	color:        [4]f32,
	intensity:    f32, // mb.Light.intensity: multiplies the colour as light (0 is read as 1, as Matchbox reads it)
	casts_shadow: bool,
	inner_angle:  f32, // spot, degrees
	outer_angle:  f32, // spot, degrees
	area_size:    [2]f32, // an area rectangle's half-extents; x alone is a disk's radius
	// These three are mb.Light's own, and 0 is Matchbox's default for each: the fixed falloff, a hard shadow, no group skipped
	range:             f32, // how far a point, spot or area light reaches, world units (PC only)
	source_radius:     f32, // how big the light is, which softens its shadow: a radius in world units, a sun's in degrees (PC only)
	skip_shadow_group: int, // the shadow group (Model_Component.shadow_group) that throws no shadow from this light: a lamp's own shade (PC only)
}

/*
	An empty level at the current format version, lit with Matchbox's own
	defaults. What New starts from.

	Names and paths put into it later are freed by `destroy_level` with the
	allocator given here, so allocate them with the same one.
*/
create_level :: proc(allocator := context.allocator) -> Level {
	return Level{
		version   = LEVEL_FORMAT.version,
		// An exposure of 0 would be a black screen, not a choice (`mb.set_lighting` reads it as 1), but a level that saves a 0
		// shows an editor a field reading 0 -- so it starts as 1. Shadows start on, as the files from `main` had them
		settings  = {
			background = {0, 0, 0, 1},
			lighting = {
				enabled = true,
				exposure = 1,
				shadows = {enabled = true},
				cluster = {grid = {x = 16, y = 9, z = 24}, cutoff = 1.0 / 256.0},
			},
		},
		instances = make([dynamic]Instance_Source, allocator),
		entities  = make([dynamic]Entity, allocator),
	}
}

// Frees everything the level holds -- each entity's name and model path, the
// entity list, every model it loaded, and what `update_level` keeps between
// frames -- with the allocator the level was made with.
destroy_level :: proc(level: ^Level) {
	allocator := level_allocator(level)

	// Before the entities, so the sky's own copy of its path is freed out of
	// the same allocator while there still is one.
	destroy_level_sky(level)
	delete(level.settings.sky.path, allocator)

	for &entity in level.entities {
		delete(entity.name, allocator)
		if model, ok := entity.model.?; ok do delete(model.path, allocator)
	}
	delete(level.entities)

	// An instance list survives only between unmarshalling a file and
	// `expand_instances` copying each path onto the entities that share it; a
	// level built in memory has none. Its paths are its own either way.
	for source in level.instances do delete(source.model.path, allocator)
	delete(level.instances)

	rt := &level.runtime
	for path, model in rt.models {
		if model != nil {
			mb.destroy_model(model^)
			free(model, allocator)
		}
		delete(path, allocator)
	}
	delete(rt.models)
	if rt.missing_box.parts != nil do mb.destroy_model(rt.missing_box)
	delete(rt.index_of)
	delete(rt.resolve_state)
	delete(rt.resolve_chain)

	level^ = {}
}

/*
	The level as the text of a level file.

	**Enum names rather than numbers** (`use_enum_names`), for a file a person
	can read that also survives an enum being reordered. **Pretty-printed**, so
	a moved entity is a small diff rather than one changed line a megabyte
	long.

	`instancing` writes every model component that more than one entity shares
	once, under an id those entities refer to (instance.odin). It changes the
	shape of the file and not the level: `unmarshal_level` puts the components
	back, and a level saved either way reads back the same.
*/
marshal_level :: proc(level: Level, instancing := true, allocator := context.allocator) -> (data: []byte, err: json.Marshal_Error) {
	written := level
	if instancing {
		// Into the temp allocator, and never destroyed: the packed copy shares
		// the level's own names and paths, so freeing it would free theirs.
		written = pack_instances(level, context.temp_allocator)
	}
	return json.marshal(written, {pretty = true, use_enum_names = true}, allocator)
}

/*
	A level from the text of a `.level` file.

	`problems` is what was read but could not be used, one line each, for the
	caller to log or show; free it with `destroy_problems`. The level comes back
	regardless -- a lost field is a loss rather than a failure, the same rule
	unknown keys follow.

	What gets reported:

	- **an enum name this build does not have.** The field is read as its zero
	  value and the rest of the level loads, so a renamed `Light_Kind` value
	  turns a spot light into a directional one -- which is why it is reported
	- **a newer format version**, whose new fields were skipped
	- **every repair `repair_level` made** -- a missing or repeated id, a
	  parent that is not there, is the entity itself, or makes a loop

	On an error nothing is returned and nothing is left allocated.
*/
unmarshal_level :: proc(
	data: []byte,
	allocator := context.allocator,
) -> (
	level: Level,
	problems: [dynamic]string,
	err: json.Unmarshal_Error,
) {
	// json.unmarshal stops the whole read at an enum name it does not know (it read it as zero until Odin's
	// 2026-12 json). Writing `0` over the name in a copy and reading again keeps the rest of the level;
	// `check_enum_names` below reads the original text, so the name is still reported.
	text := data
	defer if raw_data(text) != raw_data(data) do delete(text)
	for {
		err = json.unmarshal(text, &level, allocator = allocator)
		if err == nil do break
		destroy_level(&level)
		level = {}

		unknown, is_unsupported := err.(json.Unsupported_Type_Error)
		token := unknown.token
		end := token.pos.offset + len(token.text)
		if !is_unsupported || token.kind != .String || !reflect.is_enum(type_info_of(unknown.id)) || end > len(text) {
			return {}, nil, err
		}
		delete(unknown.field, allocator)

		if raw_data(text) == raw_data(data) do text = slice.clone(data)
		// Padded with spaces to the name's length, so every later offset in the text stays where it was.
		text[token.pos.offset] = '0'
		for i in token.pos.offset + 1 ..< end do text[i] = ' '
	}

	// The second read, as a plain tree, is the only way to see what the typed
	// read threw away: by the time unmarshal returns, a name it did not know
	// and a name that really meant the zero value look identical.
	value, parse_err := json.parse(data, allocator = allocator)
	defer json.destroy_value(value, allocator)

	if parse_err != nil {
		// Unreachable while unmarshal and parse agree on what JSON is, which
		// they do today; kept so that a disagreement is an error, not a crash.
		destroy_level(&level)
		return {}, nil, parse_err
	}

	problems = make([dynamic]string, allocator)

	if level.version > LEVEL_FORMAT.version {
		append(&problems, fmt.aprintf(
			"saved as format version %d, and this build reads version %d: anything newer was skipped",
			level.version, LEVEL_FORMAT.version, allocator = allocator))
	}

	check_enum_names(value, type_info_of(Level), "level", &problems, allocator)

	// Before the repairs, so that an entity which is only a reference to an
	// instance is repaired as the whole component it stands for -- otherwise
	// every instanced entity would look like a model component with a black
	// tint and get `mb.WHITE` written over the instance's own.
	expand_instances(&level, &problems, allocator)

	repair_level(&level, &problems, allocator)

	return level, problems, nil
}

/*
	Makes a level read from a file safe to use, and says what it changed. Each
	repair is the smallest that lets the rest load: a problem costs the field
	it is in, never the file.

	- **An id of 0, or one an earlier entity already has**, gets a new id past
	  the largest in the file. A parent naming a repeated id keeps the first
	  entity that had it.
	- **A parent id that names no entity, names the entity itself, or makes a
	  loop** is cleared, so the entity sits at the root. In a loop, the entity
	  listed first is the one moved.
	- **A zero with no sensible meaning gets its default, silently**, the way
	  `set_lighting` treats a zero exposure: a key left out of a hand-written
	  file reads as zero, and a zero-length quaternion, a zero scale or a black,
	  invisible tint is never what was meant. A rotation that is not unit
	  length is normalised, but only when it is visibly off, so a value that
	  went through a save comes back bit for bit.
	- **A light component exists to light something**, so a black colour or a
	  zero intensity is a key left out -- and so are zero spot angles on a spot
	  light and a zero size on an area light. Other kinds keep their unused
	  zeros, or a point light would save differently from how it loaded.
*/
@(private)
repair_level :: proc(level: ^Level, problems: ^[dynamic]string, allocator := context.allocator) {
	// Ids first, since parents are checked against them. New ids start past
	// the largest in the file, so no repair can collide with a later entity.
	largest: u64
	for entity in level.entities do largest = max(largest, entity.id)

	seen := make(map[u64]bool, len(level.entities), allocator)
	defer delete(seen)

	for &entity, i in level.entities {
		if entity.id != 0 && !seen[entity.id] {
			seen[entity.id] = true
			continue
		}

		largest += 1
		append(problems, fmt.aprintf("entities[%d] %q: id %d is %s; given id %d",
			i, entity.name, entity.id, "missing" if entity.id == 0 else "already taken", largest,
			allocator = allocator))
		entity.id = largest
	}

	index_of := make(map[u64]int, len(level.entities), allocator)
	defer delete(index_of)
	for entity, i in level.entities do index_of[entity.id] = i

	for &entity, i in level.entities {
		if entity.parent == 0 do continue

		if entity.parent == entity.id {
			append(problems, fmt.aprintf("entities[%d] %q: is its own parent; moved to the root",
				i, entity.name, allocator = allocator))
			entity.parent = 0
		} else if _, found := index_of[entity.parent]; !found {
			append(problems, fmt.aprintf("entities[%d] %q: parent %d is not in the level; moved to the root",
				i, entity.name, entity.parent, allocator = allocator))
			entity.parent = 0
		}
	}

	// Loops, now that every parent names a real entity. Walking up from each
	// entity reaches the root or comes back round to it; the walk is bounded by
	// the entity count, so one that runs into a loop elsewhere still ends --
	// that loop is broken when its own first member is walked from.
	for &entity, i in level.entities {
		current := i
		for _ in 0 ..< len(level.entities) {
			parent_id := level.entities[current].parent
			if parent_id == 0 do break

			current = index_of[parent_id]
			if current == i {
				append(problems, fmt.aprintf("entities[%d] %q: parent %d leads back round to it; moved to the root",
					i, entity.name, entity.parent, allocator = allocator))
				entity.parent = 0
				break
			}
		}
	}

	default_spot := mb.create_spot_light({}, {})

	for &entity in level.entities {
		repair_transform(&entity.transform)

		if model, ok := &entity.model.?; ok {
			if model.tint == {} do model.tint = mb.WHITE
		}

		if light, ok := &entity.light.?; ok {
			if light.color == {} do light.color = mb.WHITE
			if light.intensity == 0 do light.intensity = 1

			if light.kind == .SPOT && light.inner_angle == 0 && light.outer_angle == 0 {
				light.inner_angle = default_spot.inner_angle
				light.outer_angle = default_spot.outer_angle
			}

			// Matchbox has no default area size; a metre square, as half-extents.
			if (light.kind == .AREA_RECT || light.kind == .AREA_DISK) && light.area_size == {} {
				light.area_size = {0.5, 0.5}
			}
		}

		// A shape with no size is a shape nobody can see or click, and a black one
		// is invisible against the viewport -- both are a key left out rather than
		// something anyone meant.
		if shape, ok := &entity.shape.?; ok {
			if shape.color == {} do shape.color = SHAPE_DEFAULTS.color

			if shape.kind == .BOX && shape.size == {} do shape.size = SHAPE_DEFAULTS.size
			if shape.kind == .SPHERE && shape.size.x == 0 do shape.size.x = SHAPE_DEFAULTS.size
		}

		// The collider's own rules are in collider.odin, beside the component
		// they belong to.
		if collider, ok := &entity.collider.?; ok do repair_collider(collider)
	}
}

@(private)
repair_transform :: proc(t: ^Level_Transform) {
	q := t.rotation
	length_squared := q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w

	if length_squared == 0 {
		t.rotation = {0, 0, 0, 1}
	} else if abs(length_squared - 1) > 1e-4 {
		t.rotation = q / math.sqrt(length_squared)
	}

	for &axis in t.scale {
		if axis == 0 do axis = 1
	}
}

// Frees what `unmarshal_level` returned as `problems`.
destroy_problems :: proc(problems: [dynamic]string) {
	for problem in problems do delete(problem, problems.allocator)
	delete(problems)
}

/*
	Walks the parsed file alongside the type it was read into, and reports
	every enum field whose text is not one of that enum's names.

	Generic over the type rather than written out per component, so a
	component added later is checked without anything being added here -- the
	same reason the format itself is not hand-written.
*/
@(private)
check_enum_names :: proc(
	value: json.Value,
	type: ^reflect.Type_Info,
	path: string,
	problems: ^[dynamic]string,
	allocator := context.allocator,
) {
	base := reflect.type_info_base(type)

	#partial switch info in base.variant {
	case ^reflect.Type_Info_Enum:
		name, is_name := value.(json.String)
		if !is_name {
			append(problems, fmt.aprintf("%s: expected one of %v's names, found %v",
				path, type.id, value, allocator = allocator))
			return
		}

		for known in info.names {
			if known == name do return
		}

		append(problems, fmt.aprintf("%s: %q is not a %v, and was read as its zero value",
			path, name, type.id, allocator = allocator))

	case ^reflect.Type_Info_Struct:
		object, is_object := value.(json.Object)
		if !is_object do return

		for field in reflect.struct_fields_zipped(base.id) {
			key := json_key(field)
			if key == "-" do continue

			if child, found := object[key]; found {
				check_enum_names(child, field.type, fmt.tprintf("%s.%s", path, key), problems, allocator)
			}
		}

	case ^reflect.Type_Info_Union:
		// A `Maybe`: null is "not there", anything else is its one variant.
		if len(info.variants) != 1 do return

		#partial switch _ in value {
		case nil, json.Null:
		case:
			check_enum_names(value, info.variants[0], path, problems, allocator)
		}

	case ^reflect.Type_Info_Array:
		check_enum_elements(value, info.elem, path, problems, allocator)
	case ^reflect.Type_Info_Dynamic_Array:
		check_enum_elements(value, info.elem, path, problems, allocator)
	case ^reflect.Type_Info_Slice:
		check_enum_elements(value, info.elem, path, problems, allocator)
	}
}

@(private)
check_enum_elements :: proc(
	value: json.Value,
	elem: ^reflect.Type_Info,
	path: string,
	problems: ^[dynamic]string,
	allocator := context.allocator,
) {
	array, is_array := value.(json.Array)
	if !is_array do return

	for child, i in array {
		check_enum_names(child, elem, fmt.tprintf("%s[%d]", path, i), problems, allocator)
	}
}

// The key json.marshal writes a field under: the name in its `json` tag, or
// the field's own name when the tag has none. Mirrors marshal.odin and
// unmarshal.odin, which both cut the tag at the first comma.
@(private)
json_key :: proc(field: reflect.Struct_Field) -> string {
	tag := reflect.struct_tag_get(field.tag, "json")
	if comma := strings.index_byte(tag, ','); comma >= 0 do tag = tag[:comma]
	return tag if tag != "" else field.name
}
