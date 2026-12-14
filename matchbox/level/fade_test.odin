#+build windows

package level

/*
	The fade component and find_hiding_entities, without a GPU: the models are Model values holding bounds alone, which is all
	the query reads. The camera is at (0, 2, 10) and the player's chest at (0, 1, 0), so the line runs down the z axis
*/

import "core:strings"
import "core:testing"

import mb ".."

@(private = "file")
CAMERA :: [3]f32{0, 2, 10}

@(private = "file")
CHEST :: [3]f32{0, 1, 0}

// A one-metre cube's bounds, the model every entity here draws
@(private = "file")
cube := mb.Model{bounds_min = {-0.5, -0.5, -0.5}, bounds_max = {0.5, 0.5, 0.5}}

@(private = "file")
add_block :: proc(level: ^Level, id: u64, at: [3]f32, fade: Maybe(Fade_Component), scale: [3]f32 = {1, 1, 1}) {
	append(&level.entities, Entity{
		id        = id,
		name      = strings.clone("block", level_allocator(level)),
		transform = {position = at, rotation = {0, 0, 0, 1}, scale = scale},
		model     = Model_Component{path = strings.clone("assets/models/block.glb", level_allocator(level)), tint = {1, 1, 1, 1}, model = &cube},
		fade      = fade,
	})
}

@(private = "file")
has_id :: proc(handles: []Entity_Handle, id: u64) -> bool {
	for handle in handles do if handle.id == id do return true
	return false
}

@(test)
test_what_hides_the_player_is_found_and_brings_its_group :: proc(t: ^testing.T) {
	level := create_level()
	defer destroy_level(&level)
	add_block(&level, 1, {0, 1.5, 5}, Fade_Component{mode = .WHEN_HIDING}) // in the way
	add_block(&level, 2, {0, 1.5, 3}, Fade_Component{mode = .NEVER}) // in the way, but never fades
	add_block(&level, 3, {0, 1.5, 4}, nil) // in the way, with no component: NEVER
	add_block(&level, 4, {3, 1.5, 5}, Fade_Component{mode = .WHEN_HIDING}) // off to the side
	add_block(&level, 5, {0.9, 1.5, 6}, Fade_Component{mode = .WHEN_HIDING}) // its edge 0.4 from the line: only a radius finds it
	add_block(&level, 6, {0, 1.5, 7}, Fade_Component{mode = .WHEN_HIDING, group = 2}) // in the way, in group 2
	add_block(&level, 7, {9, 5, -9}, Fade_Component{mode = .WHEN_HIDING, group = 2}) // nowhere near, but group 2's roof
	add_block(&level, 8, {9, 6, -9}, Fade_Component{mode = .NEVER, group = 2}) // in group 2, but never fades
	update_level(&level)

	thin := make([dynamic]Entity_Handle, context.temp_allocator)
	find_hiding_entities(&level, CAMERA, CHEST, 0, &thin)
	testing.expect(t, has_id(thin[:], 1), "the block in the way was not found")
	testing.expect(t, !has_id(thin[:], 2) && !has_id(thin[:], 3), "a block that never fades was found")
	testing.expect(t, !has_id(thin[:], 4), "a block off to the side was found")
	testing.expect(t, !has_id(thin[:], 5), "a block clear of the line was found with no radius")
	testing.expect(t, has_id(thin[:], 6) && has_id(thin[:], 7), "group 2 did not come whole")
	testing.expect(t, !has_id(thin[:], 8), "a NEVER block came with its group")
	testing.expect_value(t, len(thin), 3)

	// The same with a radius, into the same list: the edge block joins, and nothing is there twice
	find_hiding_entities(&level, CAMERA, CHEST, 0.5, &thin)
	testing.expect(t, has_id(thin[:], 5), "a radius of 0.5 missed a block 0.4 from the line")
	testing.expect_value(t, len(thin), 4)

	// Behind the player is not between: a segment, not a ray
	behind := make([dynamic]Entity_Handle, context.temp_allocator)
	find_hiding_entities(&level, CHEST, CHEST + {0, 0, -0.1}, 0, &behind)
	testing.expect_value(t, len(behind), 0)
}

@(test)
test_a_fade_is_kept_at_runtime_and_the_component_is_saved :: proc(t: ^testing.T) {
	built := create_level()
	defer destroy_level(&built)
	add_block(&built, 1, {}, Fade_Component{mode = .WHEN_HIDING, group = 4})
	add_block(&built, 2, {}, nil)
	update_level(&built)

	handle := Entity_Handle{index = 0, id = 1}
	set_entity_fade(&built, handle, 2)
	testing.expect_value(t, get_entity_fade(&built, handle), 1)
	set_entity_fade(&built, handle, 0.4)
	testing.expect_value(t, get_entity_fade(&built, handle), 0.4)
	testing.expect_value(t, get_entity_fade_settings(&built, {index = 1, id = 2}), Fade_Component{mode = .NEVER})

	data, marshal_err := marshal_level(built, allocator = context.temp_allocator)
	testing.expectf(t, marshal_err == nil, "marshal: %v", marshal_err)
	testing.expect(t, !strings.contains(string(data), "fade_amount"), "the runtime fade was saved")
	read, problems, unmarshal_err := unmarshal_level(data, context.temp_allocator)
	defer destroy_problems(problems)
	testing.expectf(t, unmarshal_err == nil, "unmarshal: %v", unmarshal_err)
	testing.expect_value(t, read.entities[0].fade.? or_else {}, Fade_Component{mode = .WHEN_HIDING, group = 4})
	testing.expect_value(t, read.entities[0].fade_amount, 0)
	_, second_fades := read.entities[1].fade.?
	testing.expect(t, !second_fades, "an entity with no fade component came back with one")
}

@(test)
test_a_hidden_entity_is_not_found_or_saved_and_shows_again :: proc(t: ^testing.T) {
	level := create_level()
	defer destroy_level(&level)
	add_block(&level, 1, {0, 1.5, 5}, Fade_Component{mode = .WHEN_HIDING}) // in the way
	add_block(&level, 2, {0, 1.5, 7}, Fade_Component{mode = .WHEN_HIDING, group = 3}) // in the way, group 3
	add_block(&level, 3, {9, 5, -9}, Fade_Component{mode = .WHEN_HIDING, group = 3}) // group 3's roof, out of the way
	update_level(&level)

	first := Entity_Handle{index = 0, id = 1}
	set_entity_hidden(&level, first, true)
	set_entity_hidden(&level, {index = 2, id = 3}, true)
	testing.expect(t, is_entity_hidden(&level, first))
	testing.expect(t, !is_entity_hidden(&level, {index = 1, id = 2}))

	// A hidden entity hides nothing, and is not brought along by its group
	found := make([dynamic]Entity_Handle, context.temp_allocator)
	find_hiding_entities(&level, CAMERA, CHEST, 0, &found)
	testing.expect(t, !has_id(found[:], 1), "a hidden block was found")
	testing.expect(t, has_id(found[:], 2), "a shown block in the way was not found")
	testing.expect(t, !has_id(found[:], 3), "a hidden block came with its group")

	// Never saved: the level read back has every entity shown
	data, marshal_err := marshal_level(level, allocator = context.temp_allocator)
	testing.expectf(t, marshal_err == nil, "marshal: %v", marshal_err)
	testing.expect(t, !strings.contains(string(data), "hidden"), "the runtime flag was saved")
	read, problems, unmarshal_err := unmarshal_level(data, context.temp_allocator)
	defer destroy_problems(problems)
	testing.expectf(t, unmarshal_err == nil, "unmarshal: %v", unmarshal_err)
	testing.expect(t, !read.entities[0].hidden, "a hidden flag came back from the file")

	// Cleared, it is found again
	set_entity_hidden(&level, first, false)
	clear(&found)
	find_hiding_entities(&level, CAMERA, CHEST, 0, &found)
	testing.expect(t, has_id(found[:], 1), "a block shown again was not found")
}
