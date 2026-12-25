```odin
create_animation_clip :: proc(texture:Texture, seconds_per_frame:f32) -> Animation_Clip
create_animation_range :: proc(clip:Animation_Clip, first, last:int, seconds_per_frame:f32 = 0) -> Animation_Clip
create_animated_sprite_from_clip :: proc(clip:Animation_Clip, scale:f32 = 1, looping := true, pixels_per_unit:f32 = 0) -> Animated_Sprite
destroy_animation_clip :: proc(clip:Animation_Clip)
switch_animation :: proc(sprite:^Animated_Sprite, clip:Animation_Clip, looping := true)
queue_animation :: proc(sprite:^Animated_Sprite, clip:Animation_Clip, looping:bool)
update_animation :: proc(sprite:^Animated_Sprite, delta_time:f32)
calculate_animation_frame :: proc(sprite:Animated_Sprite) -> int
is_animation_in_window :: proc(sprite:Animated_Sprite, first, last:int) -> bool
calculate_animation_render_offset :: proc(sprite:Animated_Sprite) -> [2]f32
render_animated_sprite :: proc(sprite:Animated_Sprite, mode:Sprite_Mode = .CUTOUT)

create_animator :: proc(model:Model, blend := Animation_Blend{enabled = true, duration = 0.2}) -> Animator
destroy_animator :: proc(animator:^Animator)
get_animation_index :: proc(model:Model, name:string) -> (index:int, found:bool)
get_animation_names :: proc(model:Model, allocator := context.temp_allocator) -> []string
print_skeleton :: proc(model:Model) // every node, joint, parent, name and VRM role: what a new model calls its bones
print_animations :: proc(model:Model)
get_node_index :: proc(model:Model, name:string) -> (node:u32, found:bool)
calculate_node_matrix :: proc(model:Model, animator:Animator, node:u32) -> matrix[4, 4]f32
calculate_node_world_matrix :: proc(model:Model, animator:Animator, node:u32, transform:Transform) -> matrix[4, 4]f32
play_animation :: proc(animator:^Animator, model:Model, name:string, looping := true) -> bool
play_animation_index :: proc(animator:^Animator, model:Model, index:int, looping := true)
stop_animation :: proc(animator:^Animator)
update_animator :: proc(animator:^Animator, model:Model, delta_time:f32)
play_animation_layer :: proc(animator:^Animator, model:Model, layer:int, name:string, mask:[]f32 = nil, mode := Animation_Layer_Mode.REPLACE, looping := true) -> bool
play_animation_layer_index :: proc(animator:^Animator, model:Model, layer:int, index:int, mask:[]f32 = nil, mode := Animation_Layer_Mode.REPLACE, looping := true) -> bool
stop_animation_layer :: proc(animator:^Animator, layer:int)
set_animation_layer_weight :: proc(animator:^Animator, layer:int, weight:f32)
set_animation_layer_mask :: proc(animator:^Animator, layer:int, mask:[]f32) -> bool
calculate_animation_mask_below :: proc(model:Model, root:u32, falloff := 0, allocator := context.temp_allocator) -> []f32
calculate_animation_mask_named :: proc(model:Model, names:[]string, allocator := context.temp_allocator) -> []f32

calculate_skybox_rays :: proc(view:matrix[4, 4]f32, fov_y:f32, aspect:f32) -> Skybox_Rays
split_cubemap_cross :: proc(pixels:[][4]u8, width, height:int, allocator := context.allocator) -> (faces:[6][][4]u8, face_size:int, ok:bool)
// PC only. On the 3DS and Vita these names exist and panic "A skybox is PC only for now"; destroy_skybox is empty there
create_skybox_cubemap :: proc(faces:[6]rawptr, face_size:i32) -> (skybox:Skybox)
create_skybox_panorama :: proc(pixels:rawptr, width, height:i32) -> (skybox:Skybox)
load_skybox_cubemap :: proc(filename:string) -> (skybox:Skybox)
load_skybox_panorama :: proc(filename:string) -> (skybox:Skybox)
render_skybox :: proc(skybox:Skybox)
destroy_skybox :: proc(skybox:Skybox)

// Runtime humanoid retargeting. PC only (humanoid_nri.odin, retarget_nri.odin): not compiled for the handhelds, and not in the `destroy` group
// Types: Humanoid_Bone, Humanoid_Map, Humanoid_Bone_Name, Animation_Source{skeleton, animations, expressions}, Source_Expression, Retarget_Options{names, fit}, Retarget_Fit{PROPORTIONS, ROTATION_ONLY}
// Name tables: UNITY_BONE_NAMES (a character's usual), UNREAL_BONE_NAMES (Mesh2Motion and Quaternius clip libraries; the default source)
// A .vrm (VRoid Studio's export, 0.0 or 1.0) carries its own bone map, so map_humanoid_bones(model) needs no names; `names` only fills roles it left out.
// It faces +Z, as every glTF character does: draw it with calculate_facing_rotation(yaw, .POS_Z)
// A .vrma (VRM Animation) is a clip for any VRM character: load_animation_source, then retarget_animations, with no names either way. It brings
// body and face (expressions, as tracks for the character's own morphs), not the gaze. An unnamed clip is called after its file: "wave.vrma" is "wave"
map_humanoid_bones :: proc(model:Model, names:[]Humanoid_Bone_Name = UNITY_BONE_NAMES) -> (humanoid:Humanoid_Map, mapped:int)
get_humanoid_node :: proc(humanoid:Humanoid_Map, bone:Humanoid_Bone) -> (node:u32, found:bool)
load_animation_source :: proc(path:string, rest_pose_path := "") -> (source:Animation_Source, ok:bool)
destroy_animation_source :: proc(source:Animation_Source)
retarget_animations :: proc(model:^Model, humanoid:Humanoid_Map, source:Animation_Source, options:Retarget_Options = {}) -> (added:int)

// Morphs (glTF morph targets, Blender shape keys, VRM blend shapes): shapes a mesh is blended towards by weight. PC and Android; a .mbm carries none.
// The shapes are the Model's (model.morphs) and the weights an Animator's, so characters sharing a Model hold different faces. A clip's weights
// tracks play by themselves, and win over a set weight while they do; retarget_animations carries only a .vrma's. An Animator works for this on a
// model with no skeleton too. Setting by name sets every mesh's morph of that name; false for a name the model does not have
get_morph_index :: proc(model:Model, name:string) -> (index:int, found:bool)
get_morph_names :: proc(model:Model, allocator := context.temp_allocator) -> []string
set_morph_weight :: proc(animator:^Animator, model:Model, name:string, weight:f32) -> bool
set_morph_weight_index :: proc(animator:^Animator, index:int, weight:f32)
get_morph_weight :: proc(animator:Animator, index:int) -> f32

// A VRM character's face by meaning: .HAPPY, .BLINK, .AA. The same names for both versions of VRM (0.0's Joy is .HAPPY, A is .AA); one the file
// made up goes by its own name. They add to each other and to the morphs. False when the character has no such expression.
// Type: Expression, the 18 VRM names. The weight is 0 to 1 and stays until set again. When to blink is the game's
set_expression_weight :: proc{set_expression_weight_preset, set_expression_weight_named} // (animator:^Animator, model:Model, expression:Expression or name:string, weight:f32) -> bool
get_expression_weight :: proc{get_expression_weight_preset, get_expression_weight_named} // (animator:Animator, model:Model, expression:Expression or name:string) -> f32
get_expression_names :: proc(model:Model, allocator := context.temp_allocator) -> []string

// Hair and clothing that sway, from a VRM file's springs. Call update after update_animator and before the draw, with the transform it is drawn with.
// Every target has it, but a .mbm carries no springs, so on the 3DS and Vita it does nothing. `travel` (0..1, a field too) is how much of the
// character's movement through the world the springs feel; 0 is as VRoid ties them. A model without springs costs nothing
// Type: Spring_Bones, one per character. The settings are the Model's (skeleton.springs)
create_spring_bones :: proc(model:Model, travel:f32 = 0.25) -> (springs:Spring_Bones)
update_spring_bones :: proc(springs:^Spring_Bones, model:Model, animator:^Animator, transform:Transform, delta_time:f32)
reset_spring_bones :: proc(springs:^Spring_Bones) // after moving a character in one jump
destroy_spring_bones :: proc(springs:Spring_Bones)

// Bones and springs for hair and cloth whose file has none, given as the model loads; the calls above then move them. PC only.
// Types: Model_Sway{meshes, anchor, top, bottom, chains, bones, stiffness, gravity, drag, radius, colliders}, Model_Sway_Collider{from, to, offset, radius}
load_model_with_sway_checked :: proc(filename:string, sway:[]Model_Sway, filter:Filter_Mode = .POINT) -> (model:Model, ok:bool)
add_model_sway :: proc(data:^Model_Data, sway:Model_Sway) -> bool // between read_gltf_model and create_model_from_data

// Physics (physics.odin): Box3D on every target. A game that makes none carries none of it. Once a frame: update_physics(get_delta_time());
// 1.0 / 60 instead gives the same result to the last bit on every device. Categories decide what a ray sees, not what collides
// Types: Physics_Body{id, shape, offset, half_extents}, Physics_Body_Type{STATIC, KINEMATIC, DYNAMIC}, Motion_Locks (a bit_set of LINEAR_X.. ANGULAR_Z),
// Ray_Hit{hit, body, shape, point, normal}
create_physics :: proc(gravity:[3]f32 = {0, -10, 0})
update_physics :: proc(delta_time:f32, sub_steps:i32 = 4)
destroy_physics :: proc()
create_box_body :: proc(position:[3]f32 = {}, half_extents:[3]f32 = {0.5, 0.5, 0.5}, offset:[3]f32 = {}, type:Physics_Body_Type = .STATIC, category:u64 = max(u64), density:f32 = 1, friction:f32 = 0.6, locks:Motion_Locks = {}, rotation:quaternion128 = 1) -> Physics_Body
create_capsule_body :: proc(position:[3]f32 = {}, radius:f32 = 0.5, half_height:f32 = 0.5, type:Physics_Body_Type = .STATIC, category:u64 = max(u64), density:f32 = 1, friction:f32 = 0.6, locks:Motion_Locks = {}, rotation:quaternion128 = 1) -> Physics_Body
destroy_body :: proc(body:^Physics_Body)
get_body_position :: proc(body:^Physics_Body) -> [3]f32 // the collider's centre
get_body_origin :: proc(body:^Physics_Body) -> [3]f32 // where to draw its model
get_body_rotation :: proc(body:^Physics_Body) -> quaternion128
get_body_linear_velocity :: proc(body:^Physics_Body) -> [3]f32
set_body_transform :: proc(body:^Physics_Body, position:[3]f32, rotation:quaternion128 = 1)
set_body_type :: proc(body:^Physics_Body, type:Physics_Body_Type)
set_body_linear_velocity :: proc(body:^Physics_Body, velocity:[3]f32)
set_body_angular_velocity :: proc(body:^Physics_Body, velocity:[3]f32)
cast_ray :: proc(ray:Ray, distance:f32, mask:u64 = max(u64)) -> Ray_Hit
is_body_hit :: proc(hit:Ray_Hit, body:^Physics_Body) -> bool
hold_body :: proc(body:^Physics_Body, point:[3]f32, rotation:quaternion128 = 1) // every frame it is held
place_body :: proc(body:^Physics_Body, hit:Ray_Hit) -> bool
get_category_bits :: proc(categories:$T/bit_set[$E; u64]) -> u64
// level.create_collider_body(description, category) makes the body a level's collider describes (level/collider.odin)

// WAV, OGG and MP3, on every target. The 3DS needs sdmc:/3ds/dspfirm.cdc, from the DSP1 app, and is silent without it
// Types: Audio, Audio_Voice, Audio_Settings{looping, volume, position, attenuation}, Audio_Attenuation{model, minimum_distance, maximum_distance, rolloff}
load_audio :: proc(filename:string) -> (audio:Audio)
load_audio_checked :: proc(filename:string) -> (audio:Audio, ok:bool)
create_audio :: proc(bytes:[]u8) -> (audio:Audio, ok:bool)
load_audio_stream :: proc(filename:string) -> (audio:Audio) // an OGG or MP3 decoded as it plays, for music: about 1 MB a minute, not 10. Plays once at a time
load_audio_stream_checked :: proc(filename:string) -> (audio:Audio, ok:bool)
create_audio_stream :: proc(bytes:[]u8) -> (audio:Audio, ok:bool) // `bytes` must stay until destroy_audio
destroy_audio :: proc(audio:Audio)
play_audio :: proc(audio:Audio, settings := Audio_Settings{}) -> Audio_Voice
stop_audio :: proc(voice:Audio_Voice)
is_audio_playing :: proc(voice:Audio_Voice) -> bool
set_audio_looping :: proc(voice:Audio_Voice, looping:bool)
set_audio_volume :: proc(voice:Audio_Voice, volume:f32)
get_audio_volume :: proc(voice:Audio_Voice) -> f32
set_audio_position :: proc{ set_audio_position_3d, set_audio_position_2d }
set_audio_attenuation :: proc(voice:Audio_Voice, attenuation:Audio_Attenuation)
set_audio_listener :: proc{ set_audio_listener_3d, set_audio_listener_2d } // 3D takes the way it faces, -Z by default

calculate_billboard_matrix :: proc(camera:Camera, position:[3]f32, size := [2]f32{1, 1}, settings := Billboard_Settings{}, roll:f32 = 0) -> matrix[4, 4]f32
render_billboard :: proc(sprite:Sprite, settings := Billboard_Settings{}, mode:Sprite_Mode = .CUTOUT)
render_animated_billboard :: proc(sprite:Animated_Sprite, settings := Billboard_Settings{}, mode:Sprite_Mode = .CUTOUT)

calculate_bottom_screen_view_height :: proc(height:f32, aspect:f32) -> f32

set_bottom_screen :: proc(layout:Bottom_Screen_Layout)
get_bottom_screen_layout :: proc() -> Bottom_Screen_Layout
is_bottom_screen_visible :: proc() -> bool
get_bottom_screen_size :: proc() -> [2]i32 // 3DS: 320 x 240; PC and Vita: the window's while .FULLSCREEN, else 0, 0
bottom_screen_start :: proc()
bottom_screen_end :: proc()
calculate_bottom_screen_visible_rectangle :: proc() -> (min, max:[2]f32)
calculate_bottom_screen_anchor_position :: proc(anchor:Anchor, offset:[2]f32 = {}) -> [3]f32
calculate_mouse_bottom_screen_position :: proc() -> (position:[2]f32, inside:bool)

calculate_camera_view_height :: proc(camera:Camera) -> f32
calculate_camera_view_matrix :: proc(camera:Camera) -> matrix[4,4]f32
calculate_camera_projection :: proc(camera:Camera, aspect:f32) -> matrix[4, 4]f32
create_camera_2d :: proc(view_height:f32 = 0) -> Camera
is_point_in_rectangle :: proc(point, min, max:[2]f32) -> bool
calculate_model_matrix :: proc(position:[3]f32 = {0, 0, 0}, rotation:quaternion128 = linalg.QUATERNIONF32_IDENTITY, scale:[3]f32 = {1, 1, 1}) -> matrix[4, 4]f32
calculate_rotation_axis_angle :: proc(axis:[3]f32, angle:f32) -> quaternion128
calculate_rotation_euler :: proc(pitch:f32 = 0, yaw:f32 = 0, roll:f32 = 0) -> quaternion128
follow_camera :: proc(camera:^Camera, target:[2]f32, speed:f32, delta_time:f32)
calculate_screen_to_world_2d :: proc(camera:Camera, screen:[2]f32, window:[2]f32) -> [2]f32
calculate_camera_snap_scale :: proc(camera:Camera, window_height:f32) -> f32
calculate_snapped_to_pixel :: proc(value:f32, scale:f32) -> f32
calculate_camera_snapped :: proc(camera:Camera, window:[2]f32) -> Camera
set_camera_pixel_scale :: proc(camera:^Camera, pixels_per_unit:f32, scale:f32, window_height:f32)
calculate_integer_zoom :: proc(design_height:f32, window_height:f32 = 0) -> f32
create_screen_camera :: proc(view_height:f32) -> Camera
calculate_camera_visible_rectangle :: proc(camera:Camera, aspect:f32) -> (min, max:[2]f32)
calculate_camera_anchor_position :: proc(camera:Camera, aspect:f32, anchor:Anchor, offset:[2]f32 = {}) -> [3]f32

create_camera_3d :: proc(position:[3]f32, target:[3]f32, fov_y:f32 = 70, near:f32 = 0.1, far:f32 = 1000) -> Camera
calculate_camera_forward :: proc(camera:Camera) -> [3]f32
calculate_camera_right :: proc(camera:Camera) -> [3]f32
calculate_direction_from_angles :: proc(yaw:f32, pitch:f32) -> [3]f32
calculate_camera_angles :: proc(camera:Camera) -> (yaw:f32, pitch:f32)
calculate_yaw_from_direction :: proc(direction:[3]f32) -> f32
calculate_yaw_axes :: proc(yaw:f32) -> (forward:[3]f32, right:[3]f32)
calculate_walk_direction :: proc(yaw:f32, input:[2]f32) -> [3]f32
turn_angle_toward :: proc(angle:^f32, target:f32, speed:f32, delta_time:f32)

// Input scripts (PC): keys and mouse buttons played from a text file on numbered frames, for automated checks of a game's
// own build; `-input-script:<path>` on the command line plays one from init. The format is in input_script_nri.odin
play_input_script :: proc(path:string) -> bool
stop_input_script :: proc()
is_input_script_playing :: proc() -> bool
calculate_orbit_position :: proc(focus:[3]f32, yaw:f32, pitch:f32, distance:f32) -> [3]f32
calculate_facing_rotation :: proc(yaw:f32, facing:Model_Facing = .NEG_Z) -> quaternion128
calculate_aim_rotation :: proc(yaw:f32, pitch:f32, facing:Model_Facing = .NEG_Z) -> quaternion128
create_first_person_camera :: proc(position:[3]f32 = {0, 0, 0}, yaw:f32 = 0, pitch:f32 = 0, eye_offset:[3]f32 = {0, 1.7, 0}, fov_y:f32 = 70, near:f32 = 0.1, far:f32 = 1000, sensitivity:f32 = 0.003, stick_speed:f32 = 2.5, pitch_min:f32 = -1.56, pitch_max:f32 = 1.56) -> First_Person_Camera
update_first_person_input :: proc(rig:^First_Person_Camera)
aim_first_person_camera :: proc(rig:^First_Person_Camera, position:[3]f32)
walk_first_person_camera :: proc(rig:^First_Person_Camera, position:^[3]f32, speed:f32, delta_time:f32)
create_third_person_camera :: proc(position:[3]f32 = {0, 0, 0}, facing:f32 = 0, focus_offset:[3]f32 = {0, 1.6, 0}, distance:f32 = 6, pitch:f32 = -0.3, shoulder:Camera_Shoulder = .CENTER, shoulder_offset:f32 = 0.75, steering:Camera_Steering = .CAMERA, turn_speed:f32 = 12, fov_y:f32 = 70, near:f32 = 0.1, far:f32 = 1000, sensitivity:f32 = 0.003, stick_speed:f32 = 2.5, pitch_min:f32 = -1.30, pitch_max:f32 = 0.30, zoom_speed:f32 = 1, distance_min:f32 = 1.5, distance_max:f32 = 20) -> Third_Person_Camera
update_third_person_input :: proc(rig:^Third_Person_Camera)
follow_third_person_camera :: proc(rig:^Third_Person_Camera, position:[3]f32, delta_time:f32)
walk_third_person_camera :: proc(rig:^Third_Person_Camera, position:^[3]f32, speed:f32, delta_time:f32)

create_drift_camera :: proc(position:[3]f32 = {0, 0, 0}, yaw:f32 = 0, pitch:f32 = -0.3, distance:f32 = 6, dead_zone:f32 = 1.5, follow_speed:f32 = 3, swing_speed:f32 = 0, focus_offset:[3]f32 = {0, 1.6, 0}, fov_y:f32 = 70, near:f32 = 0.1, far:f32 = 1000) -> Drift_Camera
follow_drift_camera :: proc(rig:^Drift_Camera, position:[3]f32, delta_time:f32)
snap_drift_camera :: proc(rig:^Drift_Camera, position:[3]f32)

create_fixed_camera :: proc(focus_offset:[3]f32 = {0, 1.6, 0}, near:f32 = 0.1, far:f32 = 1000) -> Fixed_Camera
add_fixed_camera_shot :: proc(rig:^Fixed_Camera, shot:Camera_Shot) -> int
follow_fixed_camera :: proc(rig:^Fixed_Camera, position:[3]f32)

get_mouse_delta :: proc() -> [2]f32
get_camera_look_input :: proc(sensitivity:f32, stick_speed:f32, delta_time:f32) -> [2]f32
get_camera_zoom_input :: proc(speed:f32, delta_time:f32) -> f32
get_movement_input :: proc() -> [2]f32

get_delta_time :: proc() -> f32
get_time :: proc() -> f64

// Frame pacing. The cap makes poll_events wait (PC; the handhelds always wait for the screen). A Fixed_Step is polled:
// `for mb.is_fixed_step_due(&step) { update(step.delta_time) }`, then draw between states with step.interpolation
set_target_frame_rate :: proc(frames_per_second:i32) // 0 is no cap
create_fixed_step :: proc(updates_per_second:f32 = 60, max_updates:int = 5) -> Fixed_Step
is_fixed_step_due :: proc(step:^Fixed_Step) -> bool

is_bounding_box_collision :: proc(a_min, a_max, b_min, b_max:[2]f32) -> bool
is_bounding_box_contact :: proc(a_min, a_max, b_min, b_max:[2]f32) -> bool
calculate_sprite_collision_bounds :: proc(sprite:Sprite) -> (min, max:[2]f32)
is_sprite_collision :: proc(a, b:Sprite) -> bool
is_sprite_contact :: proc(a, b:Sprite) -> bool
calculate_sprite_clamped_position :: proc(sprite:Sprite, area_min, area_max:[2]f32) -> [3]f32
is_mouse_over_sprite :: proc(sprite:Sprite, camera:Camera) -> bool
render_bounding_box_outline :: proc(sprite:Sprite, color:[4]f32, thickness:f32, in_front:f32 = 0.01)

start_cooldown :: proc(cooldown:^Cooldown, duration:f32)
update_cooldown :: proc(cooldown:^Cooldown, delta_time:f32)
stop_cooldown :: proc(cooldown:^Cooldown)
is_cooldown_finished :: proc(cooldown:Cooldown) -> bool
is_cooldown_running :: proc(cooldown:Cooldown) -> bool
calculate_cooldown_progress :: proc(cooldown:Cooldown) -> f32

destroy :: proc{ destroy_audio, destroy_mesh, destroy_model, destroy_texture, destroy_render_target, destroy_sprite, destroy_animation_clip, destroy_parallax, destroy_font, destroy_skybox, destroy_shader }

poll_events :: proc()

create_font :: proc(bytes:[]byte, pixel_size:f32, pixels_per_unit:f32 = 0, filter:Filter_Mode = .LINEAR) -> (font:Font)
destroy_font :: proc(font:Font)

is_gamepad_pressed :: proc (button:Button, id:i32 = 0) -> bool
is_gamepad_held :: proc (button:Button, id:i32 = 0) -> bool
is_gamepad_released :: proc (button:Button, id:i32 = 0) -> bool
get_pressed_gamepad_button :: proc(id:i32 = 0) -> (button:Button, ok:bool)
is_gamepad_connected :: proc(id:i32 = 0) -> bool
get_thumbstick_value :: proc(thumbstick:Button, id:i32 = 0) -> (axis:[2]f32)
get_trigger_value :: proc(trigger:Button, id:i32 = 0) -> f32
set_gamepad_rumble :: proc(low_frequency, high_frequency:f32, duration:f32, id:i32 = 0) // PC; nothing on the handhelds
is_key_pressed :: proc(key:Key) -> bool
is_key_held :: proc(key:Key) -> bool
is_key_released :: proc(key:Key) -> bool
get_mouse_position :: proc() -> [2]i32
get_mouse_wheel_value :: proc() -> i16
is_mouse_pressed :: proc(mouse:Mouse) -> bool
is_mouse_held :: proc(mouse:Mouse) -> bool
is_mouse_released :: proc(mouse:Mouse) -> bool
set_mouse_capture :: proc()
release_mouse_capture :: proc()
is_mouse_captured :: proc() -> bool
calculate_mouse_world_position :: proc(camera:Camera) -> [2]f32

create_directional_light :: proc(direction:[3]f32, color:[4]f32 = WHITE) -> Light
create_point_light :: proc(position:[3]f32, color:[4]f32 = WHITE) -> Light
create_spot_light :: proc(position, direction:[3]f32, color:[4]f32 = WHITE, inner_angle:f32 = 20, outer_angle:f32 = 30) -> Light
set_lights :: proc(lights:[]Light)
set_lighting :: proc(settings := Lighting_Settings{enabled = true, ambient = {0.2, 0.2, 0.2, 1}})
get_max_lights :: proc() -> int

create_cube_geometry :: proc(size:f32 = 1, colored:bool = true, allocator := context.allocator) -> (vertices:[]Lit_Vertex, indices:[]u16)
create_quad_geometry :: proc(size:f32 = 1, color:[4]f32 = {1, 1, 1, 1}, allocator := context.allocator) -> (vertices:[]Vertex, indices:[]u16)
create_triangle_geometry :: proc(allocator := context.allocator) -> (vertices:[]Vertex, indices:[]u16)
create_circle_geometry :: proc(segments:int = 48, allocator := context.allocator) -> (vertices:[]Vertex, indices:[]u16)
create_plane_geometry :: proc(size:f32 = 1, allocator := context.allocator) -> (vertices:[]Lit_Vertex, indices:[]u16)
create_sphere_geometry :: proc(radius:f32 = 1, rings:int = 16, sectors:int = 24, allocator := context.allocator) -> (vertices:[]Lit_Vertex, indices:[]u16)
create_cylinder_geometry :: proc(radius:f32 = 0.5, height:f32 = 1, sectors:int = 24, allocator := context.allocator) -> (vertices:[]Lit_Vertex, indices:[]u16)

create_transform :: proc(position:[3]f32 = {}, rotation:quaternion128 = linalg.QUATERNIONF32_IDENTITY, scale:f32 = 1) -> Transform
calculate_transform_matrix :: proc(transform:Transform) -> matrix[4, 4]f32
calculate_transform_pivoted :: proc(transform:Transform, pivot:[3]f32) -> Transform
calculate_model_center :: proc(model:Model) -> [3]f32
calculate_model_size :: proc(model:Model) -> [3]f32
render_model :: proc{ render_model_transform, render_model_at, render_model_pivoted, render_model_animated }
render_model_transform :: proc(model:Model, transform:Transform, tint:[4]f32 = {1, 1, 1, 1}, fade:f32 = 0)
render_model_animated :: proc(model:Model, animator:Animator, transform:Transform, tint:[4]f32 = {1, 1, 1, 1}, fade:f32 = 0)
render_model_at :: proc(model:Model, position:[3]f32, tint:[4]f32 = {1, 1, 1, 1}, fade:f32 = 0)
render_model_pivoted :: proc(model:Model, pivot:[3]f32, transform:Transform, tint:[4]f32 = {1, 1, 1, 1}, fade:f32 = 0)
// A copy at each transform, each part's copies one draw on PC (instancing.odin); `tints` one a transform, or nil. A skinned part is
// drawn a copy at a time in its bind pose. The handhelds queue the copies one at a time
render_model_instanced :: proc(model:Model, transforms:[]Transform, tints:[][4]f32 = nil, tint:[4]f32 = {1, 1, 1, 1})
create_model_from_mesh :: proc{create_model_from_mesh_u16, create_model_from_mesh_u32}   // indices []u16 or []u32
create_model_from_data :: proc(data:Model_Data, textures:[]Texture) -> (model:Model)
destroy_model :: proc(model:Model)
calculate_material_from_roughness :: proc(roughness, metallic:f32) -> Material
create_cube_model :: proc(size:f32 = 1) -> Model
create_plane_model :: proc(size:f32 = 1) -> Model
create_sphere_model :: proc(radius:f32 = 1, rings:int = 16, sectors:int = 24) -> Model
create_cylinder_model :: proc(radius:f32 = 0.5, height:f32 = 1, sectors:int = 24) -> Model

load_model :: proc(filename:string, filter:Filter_Mode = .POINT) -> (model:Model)
load_model_from_path :: proc(path:string, filter:Filter_Mode = .POINT) -> (model:Model)
load_model_from_path_checked :: proc(path:string, filter:Filter_Mode = .POINT) -> (model:Model, ok:bool)

create_character_controls :: proc(facing:f32 = 0, scheme:Control_Scheme = .TANK, tank_turn_speed:f32 = 3, backward_speed:f32 = 0.6, turn_speed:f32 = 12, hold_basis:bool = true, hold_tolerance:f32 = math.PI / 3) -> Character_Controls
steer_character :: proc(controls:^Character_Controls, input:[2]f32, camera:Camera, delta_time:f32)
walk_character :: proc(controls:^Character_Controls, position:^[3]f32, speed:f32, camera:Camera, delta_time:f32)

// normal_texture: a normal map (made with `linear`; glTF's convention, green up the picture), read through the mesh's uvs, leaning the
// normal by normal_scale; the tangents are worked out per pixel, so the mesh needs none. PC only, per-pixel lighting only: per-vertex
// ignores it and the handhelds warn once. A loaded glTF's normalTexture becomes Model_Part.normal_texture and .normal_scale
render_mesh :: proc(mesh:Mesh, model:matrix[4, 4]f32 = linalg.MATRIX4F32_IDENTITY, tint:[4]f32 = {1, 1, 1, 1}, blend:Blend_Mode = .NONE, cull:Cull_Mode = .BACK, texture:Texture = {}, uv_rectangle:[4]f32 = {0, 0, 1, 1}, material:Material = mbi.model_settings.default_material, emissive_texture:Texture = {}, normal_texture:Texture = {}, normal_scale:f32 = 1)
// A copy of `mesh` at each model matrix in one draw on PC, lit and shadowed as render_mesh; `tints` one a copy (times `tint`) or nil.
// No skinned mesh; a set_shader game shader is not applied to the copies; nothing is culled. The handhelds draw a copy at a time
render_mesh_instanced :: proc(mesh:Mesh, models:[]matrix[4, 4]f32, tints:[][4]f32 = nil, tint:[4]f32 = {1, 1, 1, 1}, blend:Blend_Mode = .NONE, cull:Cull_Mode = .BACK, texture:Texture = {}, uv_rectangle:[4]f32 = {0, 0, 1, 1}, material:Material = mbi.model_settings.default_material, emissive_texture:Texture = {}, normal_texture:Texture = {}, normal_scale:f32 = 1)

// Draw state, recorded on everything queued while it holds, as set_shader is (render.odin). Blend_Mode is NONE, ALPHA, ADDITIVE,
// MULTIPLY, PREMULTIPLIED; set_blend_mode is how sprites, billboards, shapes and text choose one. Stencil_Settings{compare:Stencil_Compare,
// operation:Stencil_Operation, reference:u8, hide_color:bool}; the zero value is off, and the stencil clears to 0 with the depth.
// PC only past ALPHA and for depth and stencil: the handhelds panic on anything else
set_blend_mode :: proc(mode:Maybe(Blend_Mode))
set_depth_mode :: proc(mode:Maybe(Depth_Mode))
set_stencil :: proc(settings:Stencil_Settings)

// Render_Target_Settings also has format:Render_Target_Format (RGBA8, the zero value, sRGB; RGBA16F, linear floats that keep
// values above 1 for bloom and HDR) and depth_texture:bool, which makes the depth readable after render_target_end as
// Render_Target.depth (red, 0 near to 1 far, not linear; not with no_depth or samples above 1). Both PC only: the handhelds draw
// RGBA8 with no depth texture and warn once. read_render_target_pixels clamps and sRGB-encodes an RGBA16F target's values
calculate_upscaled_rectangle :: proc(target:Render_Target, fit := Fit_Mode.FIT) -> (min, max:[2]f32)
calculate_target_position :: proc(target:Render_Target, window_position:[2]f32, fit := Fit_Mode.FIT) -> [2]f32
create_render_target :: proc(settings := Render_Target_Settings{}) -> (target:Render_Target)
destroy_render_target :: proc(target:^Render_Target)
render_target_start :: proc(target:^Render_Target, clear_color:Maybe([4]f32) = [4]f32{0, 0, 0, 0})
render_target_end :: proc()
render_upscaled_target :: proc(target:Render_Target, fit := Fit_Mode.FIT, tint := [4]f32{1, 1, 1, 1}, shader := Shader{})
set_internal_resolution :: proc(settings := Internal_Resolution_Settings{})
// Post-processing (PC; post.odin): `target` to the screen with Post_Settings{bloom:Bloom_Settings{enabled, threshold, knee, intensity,
// scatter, levels}, grade:Grade_Settings{enabled, lift, gamma, gain:[3]f32, contrast, saturation}, tonemap:Tonemap}; zeros are defaults.
// Before anything else on the screen. For bloom past white: an RGBA16F scene and Lighting_Settings.tonemap = .POST, which leaves the
// curve to the post pass. The handhelds draw the target plain and warn once. level.get_level_post_settings reads a level's post block
render_post_processed_target :: proc(target:Render_Target, settings:Post_Settings, fit := Fit_Mode.FIT, tint := [4]f32{1, 1, 1, 1})
calculate_post_settings :: proc(settings:Post_Settings) -> Post_Settings
get_internal_resolution :: proc() -> [2]i32

read_render_target_pixels :: proc(target:Render_Target, allocator := context.allocator) -> []u8
read_render_target_values :: proc(target:Render_Target, allocator := context.allocator) -> []f32   // linear RGBA; an RGBA16F target's above 1 as stored

// Each takes []u16 or []u32 indices (create_mesh_u16 / create_mesh_u32, and so on). u32 reaches past 65,536 vertices on PC; the
// handhelds narrow u32 indices that fit and panic on any that do not. A literal like {0, 1, 2} is ambiguous: type it []u16{0, 1, 2}
create_cube_mesh :: proc() -> Mesh   // a unit cube from create_cube_geometry, lit
create_mesh :: proc{create_mesh_u16, create_mesh_u32, create_cube_mesh}   // create_mesh() is a unit cube
create_lit_mesh :: proc{create_lit_mesh_u16, create_lit_mesh_u32}
create_skinned_mesh :: proc{create_skinned_mesh_u16, create_skinned_mesh_u32}
update_mesh :: proc(mesh:^Mesh, vertices:[]$V, indices:[]$I)   // V the mesh's vertex type, I u16 or u32; PC only
destroy_mesh :: proc(mesh:Mesh)
// Each draw reads the values as they were when it was queued (PC), so two draws in one camera can differ
set_shader_value :: proc(name:string, value:any, shader := Shader{})
// A texture a game shader declares with @(texture = N), past its first (the draw's own), by name: another render target for a
// post effect, a depth texture, a noise map. Draws keep the one set when they were queued; sampled with the draw's own filter and
// wrap; the zero Texture is white. PC only: the handhelds panic
set_shader_texture :: proc(name:string, texture:Texture, shader := Shader{})

// Game shaders (shader.odin, docs/game_shaders_plan.md). A shader exists only after the game loads it; the PSX ones are in
// matchbox/optional/shaders/ and a game copies the ones it uses into assets/pc/shaders/. On the 3DS
// and Vita the shader is built ahead of time by the project's build_shaders.bat and read at run time (romfs/shaders on the 3DS,
// the .vpk's assets/shaders on the Vita); a missing file stops load_shader and is ok = false from load_shader_checked
load_shader :: proc(name:string) -> Shader
load_shader_checked :: proc(name:string) -> (Shader, bool)
destroy_shader :: proc(shader:Shader)
set_shader :: proc(shader:Shader)
// A toon shader (matchbox/optional/shaders/mtoon.mbs, load_shader("mtoon")): each part one colour in the light and another out of it, with a clean edge. render_model
// gives it each part's `toon`, which a VRM character's file fills in; a part with none uses mbi.model_settings.default_toon. PC and Android
// Toon_Material :: struct { shade_color:[3]f32, shade_texture:Texture, shift, toony, evenness:f32, rim:Toon_Rim, outline:Toon_Outline } // Model_Part.toon is a Maybe of it
// Toon_Rim :: struct { color:[3]f32, power, lift, lighting:f32, matcap_color:[3]f32, matcap_texture:Texture }
// Toon_Outline :: struct { mode:Toon_Outline_Mode, width:f32, width_texture:Texture, color:[3]f32, lighting:f32 } // .NONE, .WORLD (world units) or .SCREEN (a share of the picture's height)
// Cull_Mode is .BACK, .NONE or .FRONT, which draws a mesh's far side alone
// {CPU ms render_start to render_end, GPU ms of the newest finished frame}: the 3DS from citro3d, PC from GPU timestamps a frame or
// two behind (never waits; GPU 0 on a device with no timestamps), the Vita {0, 0}
get_gpu_times :: proc() -> [2]f32
// The last frame's Render_Statistics{draw_calls:int, items:int, depth_draw_calls:int}: draws handed to the GPU (shadow maps and ambient
// occlusion left out, and counted in depth_draw_calls instead, PC) and the sprites, shapes, glyphs, tiles, mesh parts and instanced
// copies queued. The shadow tiles and the occlusion depth draw each run of one mesh as one instanced draw. On PC camera_end merges each run of alike
// neighbours (same mesh, texture, shader, blend, depth, stencil, cull, clip, cutoff and material) into one instanced draw, without
// changing what is painted over what; the handhelds batch sprite quads
get_render_statistics :: proc() -> Render_Statistics
render_start :: proc()
render_end :: proc()
clear_background :: proc(color:[4]f32)
uses :: proc(kind:Block_Kind) -> bool
camera_start :: proc(camera:Camera)
camera_end :: proc()

set_screen_height :: proc(units:f32)
screen_start :: proc()
screen_end :: proc()
calculate_visible_rectangle :: proc() -> (min, max:[2]f32)
calculate_anchor_position :: proc(anchor:Anchor, offset:[2]f32 = {}) -> [3]f32
calculate_mouse_screen_position :: proc() -> [2]f32

render_rectangle :: proc(position:[3]f32, size:[2]f32, color:[4]f32, rotation:f32 = 0, pivot:[2]f32 = {0.5, 0.5})
render_circle :: proc(position:[3]f32, radius:f32, color:[4]f32)
render_triangle :: proc(a, b, c:[3]f32, color:[4]f32)
render_line :: proc(start, end:[3]f32, thickness:f32, color:[4]f32)
render_rectangle_outline :: proc(position:[3]f32, size:[2]f32, thickness:f32, color:[4]f32, rotation:f32 = 0, pivot:[2]f32 = {0.5, 0.5})
render_rounded_rectangle :: proc(position:[3]f32, size:[2]f32, radius:f32, color:[4]f32, pivot:[2]f32 = {0.5, 0.5})
render_rounded_rectangle_outline :: proc(position:[3]f32, size:[2]f32, radius, thickness:f32, color:[4]f32, pivot:[2]f32 = {0.5, 0.5})
render_arc :: proc(position:[3]f32, radius, thickness, start_angle, end_angle:f32, color:[4]f32)
render_sector :: proc(position:[3]f32, radius, start_angle, end_angle:f32, color:[4]f32)
render_polygon :: proc(position:[3]f32, radius:f32, sides:int, color:[4]f32, rotation:f32 = 0)
render_gradient_rectangle :: proc(position:[3]f32, size:[2]f32, from, to:[4]f32, vertical := false, pivot:[2]f32 = {0.5, 0.5})

create_image :: proc(width, height:i32, color := [4]f32{0, 0, 0, 0}, allocator := context.allocator) -> (image:Image)
destroy_image :: proc(image:^Image)
render_image_pixel :: proc(image:^Image, position:[2]i32, color:[4]f32)
render_image_rectangle :: proc(image:^Image, position, size:[2]f32, color:[4]f32)
render_image_rectangle_outline :: proc(image:^Image, position, size:[2]f32, thickness:f32, color:[4]f32)
render_image_circle :: proc(image:^Image, centre:[2]f32, radius:f32, color:[4]f32)
render_image_circle_outline :: proc(image:^Image, centre:[2]f32, radius, thickness:f32, color:[4]f32)
render_image_triangle :: proc(image:^Image, a, b, c:[2]f32, color:[4]f32)
render_image_line :: proc(image:^Image, start, end:[2]f32, thickness:f32, color:[4]f32)
render_image_onto :: proc(destination:^Image, source:Image, position:[2]i32)
create_image_font :: proc(bytes:[]u8) -> (font:Image_Font, ok:bool)   // PC
destroy_image_font :: proc(font:^Image_Font)
calculate_image_text_size :: proc(font:Image_Font, text:string, size:f32) -> [2]f32   // PC
render_image_text :: proc(image:^Image, font:Image_Font, text:string, position:[2]f32, size:f32, color:[4]f32)   // PC
write_image_png :: proc(image:Image, path:string) -> bool   // PC
// Reshaping takes an Image and returns a new one, the source untouched; the render_image_ procedures (^Image) change one in place
load_image :: proc(filename:string, allocator := context.allocator) -> (image:Image)   // PC; from the images folder, as load_texture
load_image_checked :: proc(filename:string, allocator := context.allocator) -> (image:Image, ok:bool)   // PC
create_image_from_pixels :: proc(pixels:[][4]u8, width, height:i32, allocator := context.allocator) -> (image:Image)
get_image_pixel :: proc(image:Image, position:[2]i32) -> [4]u8   // {0, 0, 0, 0} off the image
crop_image :: proc(image:Image, position, size:[2]i32, allocator := context.allocator) -> (cropped:Image)   // clear past the source
resize_image :: proc(image:Image, width, height:i32, filter:Filter_Mode = .LINEAR, allocator := context.allocator) -> (resized:Image)
flip_image :: proc(image:Image, direction:Flip_Direction, allocator := context.allocator) -> (flipped:Image)   // .HORIZONTAL, .VERTICAL
rotate_image :: proc(image:Image, quarter_turns:int, allocator := context.allocator) -> (rotated:Image)   // counter-clockwise
create_texture_from_image :: proc(image:Image, filter:Filter_Mode = .LINEAR, mipmaps := false) -> (texture:Texture)

is_model_skinned :: proc(model:Model) -> bool

create_sprite_from_texture :: proc(texture:Texture, position:[3]f32 = {}, pixels_per_unit:f32 = 0) -> Sprite
create_sprite_from_file :: proc(filename:string, position:[3]f32 = {}, pixels_per_unit:f32 = 0, filter:Filter_Mode = .LINEAR) -> Sprite   // loads the texture; destroy_sprite frees it
create_sprite :: proc{ create_sprite_from_texture, create_sprite_from_file }
calculate_sprite_bounds :: proc(sprite:Sprite) -> (min, max:[2]f32)
render_sprite :: proc(sprite:Sprite, mode:Sprite_Mode = .CUTOUT)
destroy_sprite :: proc(sprite:Sprite)

render_text_string :: proc(font:Font, text:string, position:[3]f32, color:[4]f32 = {1, 1, 1, 1})
render_text_i64 :: proc(font:Font, integer:i64, position:[3]f32, color:[4]f32 = {1, 1, 1, 1})
render_text_float :: proc(font:Font, value:$T, position:[3]f32, color:[4]f32 = {1, 1, 1, 1})
render_text_2_float :: proc(font:Font, value:[2]$T, position:[3]f32, color:[4]f32 = {1, 1, 1, 1}, separator:string = " ")
render_text_2_i64 :: proc(font:Font, values:[2]i64, position:[3]f32, color:[4]f32 = {1, 1, 1, 1}, separator:string = " ")
render_text :: proc{ render_text_string, render_text_i64, render_text_float, render_text_2_float, render_text_2_i64 }
calculate_text_size :: proc(font:Font, text:string) -> [2]f32
calculate_line_height :: proc(font:Font, spacing:f32 = mbi.font_settings.line_spacing) -> f32
calculate_text_block_height :: proc(font:Font, count:int, spacing:f32 = mbi.font_settings.line_spacing) -> f32
wrap_text :: proc(font:Font, text:string, max_width:f32, allocator := context.allocator) -> []string
render_text_wrapped :: proc(font:Font, text:string, top_left:[3]f32, max_width:f32, color:[4]f32 = {1, 1, 1, 1}, spacing:f32 = mbi.font_settings.line_spacing) -> [2]f32
render_text_lines :: proc(font:Font, lines:[]string, top_left:[3]f32, color:[4]f32 = {1, 1, 1, 1}, spacing:f32 = mbi.font_settings.line_spacing) -> [2]f32
calculate_text_wrapped_size :: proc(font:Font, text:string, max_width:f32, spacing:f32 = mbi.font_settings.line_spacing) -> [2]f32

calculate_texture_frame_rectangle :: proc(texture:Texture, frame:int) -> [4]f32
calculate_texture_uv_rectangle :: proc(texture:Texture, pixel_rectangle:[4]f32) -> [4]f32

// `linear`: the pixels are numbers, not colours (a normal map): sampled as stored, mipmaps averaged without the sRGB decode, and
// Texture.linear set. PC; the handhelds sample every texture as stored and ignore it
load_texture :: proc(filename:string, filter:Filter_Mode = .LINEAR, mipmaps := false, linear := false) -> (texture:Texture)
create_texture_from_pixels :: proc(pixels:rawptr, width, height:i32, filter:Filter_Mode = .LINEAR, mipmaps := false, linear := false) -> (texture:Texture)
update_texture :: proc(texture:Texture, pixels:rawptr, region:[4]i32 = {})   // region {x, y, width, height}, zero = whole; PC only
destroy_texture :: proc(texture:Texture)

calculate_thumbstick_dead_zone :: proc(axis:[2]f32, dead_zone:f32 = mbi.thumbstick_settings.dead_zone) -> [2]f32

// Desktop input and window (handhelds: stubs that answer "nothing happened")
is_key_repeated :: proc(key:Key) -> bool
get_typed_text :: proc() -> string
is_close_requested :: proc() -> bool
set_close_confirmation :: proc(enabled:bool = true)
get_mouse_wheel_horizontal_value :: proc() -> i16
set_cursor_shape :: proc(shape:Cursor_Shape)
get_clipboard_text :: proc(allocator := context.temp_allocator) -> string
set_clipboard_text :: proc(text:string) -> bool
get_dropped_files :: proc() -> []Dropped_File
calculate_screen_position_from_window_pixels :: proc(point:[2]f32) -> [2]f32
get_display_scale :: proc() -> f32
set_minimum_window_size :: proc(width:i32, height:i32)
get_pressed_key :: proc() -> (key:Key, ok:bool)
set_cursor_visible :: proc(visible:bool)
set_mouse_position :: proc(position:[2]i32)
set_window_mode :: proc(mode:Window_Mode)
get_window_mode :: proc() -> Window_Mode
set_window_size :: proc(width:i32, height:i32)
set_window_position :: proc(position:[2]i32)
get_window_position :: proc() -> [2]i32
get_monitor_size :: proc() -> [2]i32
get_monitor_refresh_rate :: proc() -> i32
set_vsync :: proc(enabled:bool)
set_fast_processor :: proc(enabled:bool) // a New 3DS's 804 MHz, on by default, or an old one's 268; nothing on the other targets
is_fast_processor :: proc() -> bool // false wherever there is only one speed
set_window_title :: proc(title:string)
set_window_icon :: proc(image:Image)
is_window_focused :: proc() -> bool
is_window_minimized :: proc() -> bool
is_window_resized :: proc() -> bool // true for the one frame after the drawing area's size changed
open_folder :: proc(path:string) -> bool
open_url :: proc(url:string) -> bool

// Render targets, window read-back and multisampling
read_window_pixels :: proc(allocator := context.allocator) -> (pixels:[]u8, size:[2]i32)
set_window_samples :: proc(samples:i32) -> i32
resize_render_target :: proc(target:^Render_Target, width, height:i32) -> (resized:bool)

// Lights beyond sun, point and spot; shadows from any number of lights; ambient volumes and ambient occlusion
// Light.source_radius softens a light's shadows: a bulb's radius, or a sun's angle in degrees (0.27 for the real one)
// Lighting_Settings.dither breaks the bands in slow dark gradients into a grain too fine to see
// Light.intensity multiplies a light's colours in linear light (0 reads as 1, every target); Light.range (PC) is how far a
// point, spot or area light reaches, fading to nothing there; 0 keeps the fixed curve
// Lighting_Settings.volumetric: Volumetric_Settings{enabled, density, anisotropy, steps, max_distance, intensity}, light scattered
// in fog with the shadows cutting it, worked out in each lit pixel (PC only); calculate_volumetric_settings fills its defaults
// A skinned model casts its shadow in the pose it is drawn in
// (PC only in effect: the handhelds draw an area light as a point light, and no shadows, volumes or occlusion)
create_area_rectangle_light :: proc(position, direction, right:[3]f32, width, height:f32, color:[4]f32 = WHITE) -> Light
create_area_disk_light :: proc(position, direction:[3]f32, radius:f32, color:[4]f32 = WHITE) -> Light
set_shadow_casting :: proc(enabled:bool)
set_shadow_group :: proc(group:int) // a light whose skip_shadow_group it is is not shadowed by what is queued after
set_ambient_volumes :: proc(volumes:[]Ambient_Volume)
calculate_shadow_settings :: proc(settings:Shadow_Settings) -> Shadow_Settings
calculate_ambient_occlusion_settings :: proc(settings:Ambient_Occlusion_Settings) -> Ambient_Occlusion_Settings // Lighting_Settings.ambient_occlusion
calculate_shadow_matrix :: proc(light:Light, settings:Shadow_Settings) -> matrix[4, 4]f32 // PC only

// Clipping (a scissor rectangle for the draws between clip_start and clip_end)
clip_start :: proc(min, max:[2]f32)
clip_end :: proc()
get_clip_rectangle :: proc() -> (min, max:[2]f32, active:bool)

// Rays and picking
calculate_ray_point :: proc(ray:Ray, distance:f32) -> [3]f32
calculate_ray_from_screen :: proc(camera:Camera, point, min, max:[2]f32) -> Ray
calculate_world_to_screen :: proc(camera:Camera, point:[3]f32, min, max:[2]f32) -> (screen:[2]f32, in_front:bool)
calculate_ray_plane :: proc(ray:Ray, point, normal:[3]f32) -> (distance:f32, hit:bool)
calculate_ray_sphere :: proc(ray:Ray, centre:[3]f32, radius:f32) -> (distance:f32, hit:bool)
calculate_ray_box :: proc(ray:Ray, lower, upper:[3]f32) -> (distance:f32, hit:bool)
calculate_ray_oriented_box :: proc(ray:Ray, lower, upper:[3]f32, model:matrix[4, 4]f32) -> (distance:f32, hit:bool)

// Lines and shapes
render_line_3d :: proc(start, end:[3]f32, color:[4]f32)
render_grid :: proc(slices:int, spacing:f32, color:[4]f32, height:f32 = 0)
render_bounds_wires :: proc(lower, upper:[3]f32, color:[4]f32, model:matrix[4, 4]f32 = linalg.MATRIX4F32_IDENTITY)
create_line_mesh :: proc(vertices:[]Vertex, indices:[]u16) -> (mesh:Mesh)
create_line_geometry :: proc(allocator := context.allocator) -> (vertices:[]Vertex, indices:[]u16)
render_circle_outline :: proc(position:[3]f32, radius, thickness:f32, color:[4]f32)
render_texture_rectangle :: proc(texture:Texture, position:[3]f32, size:[2]f32, tint:[4]f32 = {1, 1, 1, 1}, source:[4]f32 = {0, 0, 1, 1}, pivot:[2]f32 = {0.5, 0.5})
// Corners unscaled, edges stretched along their length: UI panels. borders {left, top, right, bottom} and source {x, y, w, h} in texture pixels
render_texture_nine_slice :: proc(texture:Texture, position:[3]f32, size:[2]f32, borders:[4]f32, tint:[4]f32 = {1, 1, 1, 1}, source:[4]f32 = {}, pixels_per_unit:f32 = 0, mode:Sprite_Mode = .BLENDED, pivot:[2]f32 = {0.5, 0.5})

// Tilemaps: row 0 at the top, `position` the top left corner, a tile below 0 empty. Only the cells an orthographic camera sees are queued
create_tilemap :: proc(tileset:Texture, columns, rows:i32, tile_size:[2]f32 = {1, 1}, position:[3]f32 = {}, tile_source_size:[2]i32 = {}, allocator := context.allocator) -> (tilemap:Tilemap)
destroy_tilemap :: proc(tilemap:^Tilemap)   // the cells, not the tileset
get_tile :: proc(tilemap:Tilemap, cell:[2]i32) -> i32   // -1 off the map
set_tile :: proc(tilemap:^Tilemap, cell:[2]i32, tile:i32)   // off the map does nothing
calculate_tilemap_cell :: proc(tilemap:Tilemap, point:[2]f32) -> (cell:[2]i32, inside:bool)
render_tilemap :: proc(tilemap:Tilemap, mode:Sprite_Mode = .CUTOUT)

// Fonts and loading that reports failure instead of stopping (PC)
create_font_metrics :: proc(bytes:[]byte, pixel_size:f32, pixels_per_unit:f32 = 0) -> Font
load_texture_checked :: proc(filename:string, filter:Filter_Mode = .LINEAR, mipmaps := false, linear := false) -> (texture:Texture, ok:bool)
load_skybox_panorama_checked :: proc(filename:string) -> (skybox:Skybox, ok:bool)
load_skybox_cubemap_checked :: proc(filename:string) -> (skybox:Skybox, ok:bool)
get_asset_names :: proc(asset_type:Asset_Type, extensions:[]string = {}, allocator := context.temp_allocator) -> []string

print :: proc(args: ..any)
get_window_size :: proc() -> [2]i32 // the window, the Vita's screen, the 3DS's top screen
get_asset :: proc(filename:string, asset_type:Asset_Type) -> string

init :: proc(title:string, width:i32, height:i32)
is_running :: proc() -> bool
stop_running :: proc()
shutdown :: proc()
```
