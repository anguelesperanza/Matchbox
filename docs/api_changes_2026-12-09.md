# API changes, 2026-12-09

The naming sweep against CLAUDE.md. Every old name below is gone, with no alias, so a game that used one fails to
compile until it is updated. Search the game for the left column and replace it with the right.

## matchbox (`mb.`)

| Old | New |
|---|---|
| `camera_follow` | `follow_camera` |
| `camera_set_pixel_scale` | `set_camera_pixel_scale` |
| `animation_range` | `create_animation_range` |
| `parallax_move` | `move_parallax` |
| `calculate_camera_projection_gl` | `calculate_camera_projection` (same matrix: OpenGL depth, -1..1) |
| `get_shadow_settings` | `calculate_shadow_settings` |
| `get_ambient_occlusion_settings` | `calculate_ambient_occlusion_settings` |
| `create_area_rect_light` | `create_area_rectangle_light` |
| `Light_Kind.AREA_RECT` | `Light_Kind.AREA_RECTANGLE` |
| `default_texture_meta` | `get_default_texture_meta` |
| `delete_skinned_piece` | `destroy_skinned_piece` (also in the `destroy` group now) |
| `delete_mipmap_levels` | `destroy_mipmap_levels` |

### Changed signatures

Every drawn rectangle is now placed like `render_rectangle`: `position:[3]f32` (z is the layer), `size:[2]f32`, and a
`pivot` that defaults to the centre. To keep drawing from a bottom-left corner, pass `pivot = {0, 0}`.

| Old | New |
|---|---|
| `render_rectangle_outline(min, max:[2]f32, z, thickness, color)` | `render_rectangle_outline(position:[3]f32, size:[2]f32, thickness, color, rotation = 0, pivot = {0.5, 0.5})` |
| `render_rounded_rectangle_outline(min, max:[2]f32, z, radius, thickness, color)` | `render_rounded_rectangle_outline(position:[3]f32, size:[2]f32, radius, thickness, color, pivot = {0.5, 0.5})` |
| `render_texture_rectangle(texture, min, max:[2]f32, z = 0, tint, source)` | `render_texture_rectangle(texture, position:[3]f32, size:[2]f32, tint, source, pivot = {0.5, 0.5})` |
| `render_texture_nine_slice(texture, min, max:[2]f32, borders, z = 0, tint, source, pixels_per_unit, mode)` | `render_texture_nine_slice(texture, position:[3]f32, size:[2]f32, borders, tint, source, pixels_per_unit, mode, pivot = {0.5, 0.5})` |

A call written `render_rectangle_outline(min, max, z, thickness, color)` becomes
`render_rectangle_outline({min.x, min.y, z}, max - min, thickness, color, pivot = {0, 0})`.

### Made package-private

Nothing outside Matchbox used these; they can no longer be reached as `mb.X`: the `Backend_*`, `Gpu_*`, `Pica_*`,
`Vita_*` and `Tev_*` types, `Shader_Facts`, `Shader_Variant`, `parse_pica_reflection`, `parse_vita_reflection`,
`parse_vita_type`, `parse_tev_plan`, `destroy_pica_reflection`, `destroy_vita_reflection`, `create_pica_game_uniforms`,
`create_vita_game_uniforms`, `destroy_pica_game_uniforms`, `destroy_vita_game_uniforms`, `set_pica_game_value`,
`set_vita_game_value`, `get_vita_texture_slot`, `choose_shader_variant`, `is_engine_uniform`, `window_event_proc`,
`bake_font_atlas`, and the renamed `pica_reads_normal` (`is_normal_read_by_pica`), `vita_reads_normal`
(`is_normal_read_by_vita`) and `value_as_f32` (`get_value_as_f32`).

## matchbox/level (`level.`)

| Old | New |
|---|---|
| `transform_from_matrix` | `calculate_transform_from_matrix` |
| `transform_from_level_transform` | `get_transform_from_level_transform` |
| `level_transform_from_transform` | `get_level_transform_from_transform` |
| `shape_bounds` | `calculate_shape_bounds` |
| `get_level_shape_bounds` | `calculate_level_shape_bounds` |
| `shape_contains` | `is_point_in_shape` |
| `shape_color` | `get_shape_color` |
| `sky_tint` | `get_sky_tint` |
| `sky_failed` | `is_level_sky_failed` |
| `unload_level_sky` | `destroy_level_sky` |
| `primitive_path` | `get_primitive_path` |
| `primitive_from_path` | `get_primitive_from_path` |
| `level_children` | `get_level_children` |
| `camera_settings` | `calculate_camera_settings` |
| `has_camera` | `is_camera_entity` |
| `collider_desc` | `get_collider_description` |
| `Collider_Desc` (type) | `Collider_Description` |
| `delete_problems` | `destroy_problems` |
| `get_level_entity_transform` | `get_level_entity_position` (it always returned the position) |

Saved level files are unchanged: the level's own `Light_Kind` still says `AREA_RECT`.

## matchbox/ui (`ui.`)

| Old | New |
|---|---|
| `begin_frame` / `end_frame` | `frame_start` / `frame_end` |
| `begin_clip` / `end_clip` | `clip_start` / `clip_end` |
| `begin_scroll` / `end_scroll` | `scroll_start` / `scroll_end` |
| `modal_begin` | `modal_start` |
| `default_font` | `get_default_font` |

The `Dropdown` parameter of the dropdown procedures is named `dropdown` (was `dd`); only a call that names the argument
changes.
