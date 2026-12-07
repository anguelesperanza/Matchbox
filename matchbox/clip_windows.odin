#+build windows

package matchbox

import win "core:sys/windows"

/*Tells the GPU which pixels may be drawn: the clip of an item, or the whole target for one with none*/
@(private)
set_scissor :: proc(item_clip: Clip_Rectangle, clipped: bool, target: [2]i32) {
	rectangle := win.RECT{0, 0, target.x, target.y}
	if clipped {
		rectangle = {item_clip.left, item_clip.top, item_clip.right, item_clip.bottom}
	}
	when NRI {
		set_gpu_scissor({rectangle.left, rectangle.top, rectangle.right, rectangle.bottom})
		return
	}
	mbi.device_context->RSSetScissorRects(1, &rectangle)
}
