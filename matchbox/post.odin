package matchbox

/*
	Post-processing: bloom and a colour grade over a finished render target, drawn to the screen (render_post_processed_target, PC
	only; the handhelds draw the target plain and warn once). The scene goes into a target as for render_upscaled_target, and this
	draws it instead:

		scene := mb.create_render_target({format = .RGBA16F})   // above-white light survives for the bloom
		mb.set_lighting({enabled = true, tonemap = .POST, ...})   // the lit shaders leave the curve to the post pass
		...
		mb.render_target_start(&scene, mb.BLACK); /* the world */ mb.render_target_end()
		mb.render_post_processed_target(scene, {bloom = {enabled = true}, grade = {enabled = true, saturation = 0.6}, tonemap = .ACES})
		mb.screen_start(); /* the HUD, ungraded */ mb.screen_end()

	It draws more render targets of its own for the bloom, so like any target it comes before anything else is drawn to the
	screen (clear_background may come first). An RGBA8 scene works too, but nothing in it is brighter than white: set the
	threshold under 1 for it to bloom at all.

	A separate call rather than something render_end does by itself, so the game chooses what is graded and what glows: the
	world through it, the HUD drawn after it, untouched.
*/

/*
	The glow round bright things. What is brighter than `threshold` is blurred wide, by halving the picture `levels` times and
	adding the halves back up, and added to the scene. Zero in a field means its default
*/
Bloom_Settings :: struct {
	enabled:bool,
	threshold:f32, // how bright, linear, a pixel must be to glow; 1, white. Under 1 for an RGBA8 scene, which never passes 1
	knee:f32, // how softly the glow comes in about the threshold, in the same units; 0.5. Without it a surface flickers on and off as it nears the threshold
	intensity:f32, // how strongly the glow is added; 1
	scatter:f32, // how much each wider level adds to the one above, 0..1: higher spreads the glow further; 0.7
	levels:int, // how many times the picture is halved, which is how wide the glow can reach; 5, at most MAX_BLOOM_LEVELS
}

/*
	A colour grade, in display space as lift, gamma and gain are judged by eye: lift raises the darks, gamma bends the middle, gain
	scales the lights, each per channel (a blue lift tints the shadows blue); then contrast about the middle grey and saturation.
	Zero in a field means its default, the grade that changes nothing: a lift of 0, gamma 1, gain 1, contrast 1, saturation 1. A
	channel of gain or gamma at 0 is read as 1 alone. For a picture with no colour at all, a saturation of 0 is read as 1: use 0.001
*/
Grade_Settings :: struct {
	enabled:bool,
	lift:[3]f32,
	gamma:[3]f32,
	gain:[3]f32,
	contrast:f32,
	saturation:f32,
}

Post_Settings :: struct {
	bloom:Bloom_Settings,
	grade:Grade_Settings,
	// The curve from scene light to the screen, after the bloom is added and before the grade: what the lit shaders do themselves under
	// any tonemap but Lighting_Settings.tonemap = .POST, which leaves it to here. NONE clamps at white; POST here is NONE
	tonemap:Tonemap,
}

// How many times bloom can halve the picture: the size of the post state's array of levels
MAX_BLOOM_LEVELS :: 8

/*calculate_post_settings is `settings` with the defaults filled in where it was left zero*/
calculate_post_settings :: proc(settings:Post_Settings) -> Post_Settings {
	filled := settings
	bloom := &filled.bloom
	if bloom.threshold <= 0 do bloom.threshold = 1
	if bloom.knee <= 0 do bloom.knee = 0.5
	if bloom.intensity <= 0 do bloom.intensity = 1
	if bloom.scatter <= 0 do bloom.scatter = 0.7
	bloom.scatter = min(bloom.scatter, 1)
	if bloom.levels <= 0 do bloom.levels = 5
	bloom.levels = min(bloom.levels, MAX_BLOOM_LEVELS)
	grade := &filled.grade
	for channel in 0 ..< 3 {
		if grade.gamma[channel] <= 0 do grade.gamma[channel] = 1
		if grade.gain[channel] == 0 do grade.gain[channel] = 1
	}
	if grade.contrast <= 0 do grade.contrast = 1
	if grade.saturation <= 0 do grade.saturation = 1
	return filled
}

/*
	The sizes of bloom's levels for a scene of `size`: each half the one before, rounded up, starting at half the scene, stopping at
	`levels` or before a level would be under 2 pixels across, where halving again would blur nothing more
*/
@(private)
calculate_bloom_level_sizes :: proc(size:[2]i32, levels:int) -> (sizes:[MAX_BLOOM_LEVELS][2]i32, count:int) {
	current := size
	for count < min(levels, MAX_BLOOM_LEVELS) {
		next := [2]i32{(current.x + 1) / 2, (current.y + 1) / 2}
		if next.x < 2 || next.y < 2 do break
		sizes[count] = next
		count += 1
		current = next
	}
	return sizes, count
}
