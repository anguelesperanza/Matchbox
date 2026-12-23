package matchbox

/*
	Expressions
	===========
	A character's face by what it means and not by how its maker built it: happy, a blink, an "oh". A VRM file says which of its
	morphs (morph.odin) make each one, so a game asks any VRM character the same way:

		mb.set_expression_weight(&animator, model, .HAPPY, 1)
		mb.set_expression_weight(&animator, model, .BLINK, blink)

	Expressions add to each other and to whatever the morphs are at already, set or from a clip. A file may also say that one mood
	quietens the blinking, the mouth or the eyes (VRM 1.0's overrides), which is followed; VRoid's say no such thing, so a character
	whose HAPPY shuts its eyes should not be made to blink at the same time.

	When to blink is the game's: it is one weight, and only the game knows when a face is acting. The colours and texture shifts an
	expression may carry are not read, only its shapes
*/

/*The expressions VRM names, by its 1.0 names. 0.0's Joy is HAPPY, Sorrow SAD, Fun RELAXED, and A I U E O are AA IH OU EE OH*/
Expression :: enum {
	NONE, // the zero value: one the file made up, reached by its name

	NEUTRAL,
	HAPPY,
	ANGRY,
	SAD,
	RELAXED,
	SURPRISED,

	AA,
	IH,
	OU,
	EE,
	OH,

	BLINK,
	BLINK_LEFT,
	BLINK_RIGHT,

	LOOK_UP,
	LOOK_DOWN,
	LOOK_LEFT,
	LOOK_RIGHT,
}

/*What an expression does to a group of others while it is on*/
Expression_Override :: enum {
	NONE,
	BLOCK, // they are off
	BLEND, // they are turned down by as much as it is turned up
}

/*One morph's part in an expression: the weight it has when the expression is whole*/
Expression_Bind :: struct {
	morph:u32, // into Model.morphs
	weight:f32,
}

/*One expression of a model, as its file gives it*/
Model_Expression :: struct {
	expression:Expression, // NONE for one the file made up
	name:string, // the file's own: "Joy" in 0.0, "happy" in 1.0
	binds:[]Expression_Bind,
	binary:bool, // on or off, nothing between: past half is on
	override_blink:Expression_Override,
	override_look:Expression_Override,
	override_mouth:Expression_Override,
}

/*
	How far a face is into an expression, 0 to 1. It stays until set again. By VRM's own names, or by the file's name for one it
	made up. False, with nothing changed, when the character has no such expression, which is ordinary: a file need not have them all
*/
set_expression_weight :: proc{set_expression_weight_preset, set_expression_weight_named}

set_expression_weight_preset :: proc(animator:^Animator, model:Model, expression:Expression, weight:f32) -> bool {
	for entry, index in model.expressions {
		if expression != .NONE && entry.expression == expression do return set_expression_weight_index(animator, model, index, weight)
	}
	return false
}

set_expression_weight_named :: proc(animator:^Animator, model:Model, name:string, weight:f32) -> bool {
	for entry, index in model.expressions do if entry.name == name do return set_expression_weight_index(animator, model, index, weight)
	return false
}

/*How far a face was set into an expression. 0 for one the character does not have*/
get_expression_weight :: proc{get_expression_weight_preset, get_expression_weight_named}

get_expression_weight_preset :: proc(animator:Animator, model:Model, expression:Expression) -> f32 {
	if len(animator.pose.morphs.expressions) != len(model.expressions) do return 0
	for entry, index in model.expressions do if expression != .NONE && entry.expression == expression do return animator.pose.morphs.expressions[index]
	return 0
}

get_expression_weight_named :: proc(animator:Animator, model:Model, name:string) -> f32 {
	if len(animator.pose.morphs.expressions) != len(model.expressions) do return 0
	for entry, index in model.expressions do if entry.name == name do return animator.pose.morphs.expressions[index]
	return 0
}

/*The names a model's file gives its expressions. The slice is temp-allocated; the strings are the model's own*/
get_expression_names :: proc(model:Model, allocator := context.temp_allocator) -> []string {
	names := make([]string, len(model.expressions), allocator)
	for entry, index in model.expressions do names[index] = entry.name
	return names
}

@(private = "file")
set_expression_weight_index :: proc(animator:^Animator, model:Model, index:int, weight:f32) -> bool {
	morphs := animator.pose.morphs
	if len(morphs.expressions) != len(model.expressions) do return false
	weight := clamp(weight, 0, 1)
	if morphs.expressions[index] == weight do return true
	morphs.expressions[index] = weight

	// Worked out again from all of them, as one may turn others down. Seldom enough, and a face has few on at once
	for &added in morphs.added do added = 0
	for entry, entry_index in model.expressions {
		amount := calculate_expression_amount(model, morphs, entry_index)
		if amount <= 0 do continue
		for bind in entry.binds do morphs.added[bind.morph] += bind.weight * amount
	}
	add_expressions(morphs)
	return true
}

/*What is drawn: the settled weights with the expressions on top*/
@(private)
add_expressions :: proc(morphs:Morph_Pose) {
	for &weight, index in morphs.weights do weight = morphs.settled[index] + morphs.added[index]
}

/*An expression's weight as it counts: on or off for a binary one, and turned down by the others that override its kind*/
@(private = "file")
calculate_expression_amount :: proc(model:Model, morphs:Morph_Pose, index:int) -> f32 {
	calculate_own :: proc(model:Model, morphs:Morph_Pose, index:int) -> f32 {
		weight := morphs.expressions[index]
		if model.expressions[index].binary do return 1 if weight > 0.5 else 0
		return weight
	}

	amount := calculate_own(model, morphs, index)
	if amount <= 0 do return 0
	kept:f32 = 1
	for other, other_index in model.expressions {
		if other_index == index do continue
		override := Expression_Override.NONE
		#partial switch model.expressions[index].expression {
		case .BLINK, .BLINK_LEFT, .BLINK_RIGHT: override = other.override_blink
		case .LOOK_UP, .LOOK_DOWN, .LOOK_LEFT, .LOOK_RIGHT: override = other.override_look
		case .AA, .IH, .OU, .EE, .OH: override = other.override_mouth
		}
		if override == .NONE do continue
		on := calculate_own(model, morphs, other_index)
		if override == .BLOCK && on > 0 do return 0
		if override == .BLEND do kept -= on
	}
	return amount * max(kept, 0)
}

@(private)
destroy_model_expressions :: proc(expressions:[]Model_Expression) {
	for entry in expressions {
		delete(entry.name)
		delete(entry.binds)
	}
	delete(expressions)
}
