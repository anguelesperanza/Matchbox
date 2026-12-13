#+build windows

package matchbox

/*A sheet with spacing and margin through load_texture on D3D12 on WARP: the .meta reaches the texture, and a size that does not fit is refused*/

import "core:os"
import "core:sync"
import "core:testing"

@(test)
load_texture_takes_the_spacing_and_margin_from_the_meta :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	saved := mbi.backend
	defer mbi.backend = saved
	if !testing.expect(t, start_test_gpu(), "no D3D12 WARP device") do return
	defer stop_test_gpu()

	// Written into the shared images folder, whose contents git ignores, so the loader finds them as a game's
	meta_path := "assets/images/spaced_sheet_test.meta"
	if !testing.expect(t, os.write_entire_file(meta_path, transmute([]u8)string("columns = 3\nrows = 2\nspacing = 1\nmargin = 2\n")) == nil) do return
	defer os.remove(meta_path)

	fitting := create_image(54, 21, {1, 1, 1, 1})
	defer destroy_image(&fitting)
	image_path := "assets/images/spaced_sheet_test.png"
	if !testing.expect(t, write_image_png(fitting, image_path)) do return
	texture, ok := load_texture_checked("spaced_sheet_test.png")
	testing.expect(t, ok)
	testing.expect_value(t, texture.spacing, 1)
	testing.expect_value(t, texture.margin, 2)
	testing.expect_value(t, calculate_texture_frame_rectangle(texture, 5), [4]f32{36, 11, 16, 8})
	destroy_texture(texture)

	// The size the same grid would have without the spacing and margin no longer fits it
	unspaced := create_image(48, 16, {1, 1, 1, 1})
	defer destroy_image(&unspaced)
	if !testing.expect(t, write_image_png(unspaced, image_path)) do return
	defer os.remove(image_path)
	_, ok = load_texture_checked("spaced_sheet_test.png")
	testing.expect(t, !ok, "a sheet the meta's grid does not fit is refused")
}
