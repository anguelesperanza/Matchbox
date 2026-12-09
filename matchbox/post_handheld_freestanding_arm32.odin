package matchbox

/*
	The handhelds have no post pass yet: the target is drawn plain, as render_upscaled_target, and the first call warns. Bloom would be
	extra full-screen passes, which the Vita's frame (its pixel cost) and the 3DS's 6 MB of VRAM have not been measured against
*/
render_post_processed_target :: proc(target:Render_Target, settings:Post_Settings, fit := Fit_Mode.FIT, tint := [4]f32{1, 1, 1, 1}) {
	if settings.bloom.enabled || settings.grade.enabled || settings.tonemap != .NONE {
		warn_target_gap(.POST_PROCESSING, "Post-processing is PC only for now: this target draws the scene without bloom, tonemap or grade")
	}
	render_upscaled_target(target, fit, tint)
}
