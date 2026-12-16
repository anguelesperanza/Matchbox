#+build windows, linux:android

package matchbox

/*Tells the GPU which pixels may be drawn: the clip of an item, or the whole target for one with none*/
@(private)
set_scissor :: proc(item_clip: Clip_Rectangle, clipped: bool, target: [2]i32) {
	if clipped {
		set_gpu_scissor({item_clip.left, item_clip.top, item_clip.right, item_clip.bottom})
	} else {
		set_gpu_scissor({0, 0, target.x, target.y})
	}
}
