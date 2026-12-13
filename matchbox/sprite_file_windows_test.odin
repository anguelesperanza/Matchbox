#+build windows

package matchbox

/*create_sprite with a file name (sprite.odin), on D3D12 on WARP: the same sprite as from load_texture, freed by destroy_sprite*/

import "core:os"
import "core:sync"
import "core:testing"

@(test)
a_sprite_from_a_file_is_the_sprite_from_its_loaded_texture :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	saved := mbi.backend
	defer mbi.backend = saved
	if !testing.expect(t, start_test_gpu(), "no D3D12 WARP device") do return
	defer stop_test_gpu()

	// Written into the shared images folder, whose contents git ignores, so find_asset looks it up as a game's would
	image := create_image(6, 4, {1, 0, 0, 1})
	defer destroy_image(&image)
	path := "assets/images/sprite_from_file_test.png"
	if !testing.expect(t, write_image_png(image, path), "could not write the test image") do return
	defer os.remove(path)

	from_file := create_sprite("sprite_from_file_test.png", {1, 2, 3}, pixels_per_unit = 2)
	texture := load_texture("sprite_from_file_test.png")
	from_texture := create_sprite(texture, {1, 2, 3}, pixels_per_unit = 2)

	testing.expect_value(t, from_file.texture.width, i32(6))
	testing.expect_value(t, from_file.texture.height, i32(4))
	testing.expect(t, from_file.texture.gpu_texture != nil && from_file.texture.gpu_texture != from_texture.texture.gpu_texture, "each call loads its own texture")
	compared := from_file // a copy, so from_file keeps its own GPU objects to free
	compared.texture.backend = from_texture.texture.backend
	testing.expect_value(t, compared, from_texture)

	destroy_sprite(from_texture)
	destroy(create_sprite("sprite_from_file_test.png")) // the destroy group takes it too
	destroy_sprite(create_sprite("sprite_from_file_test.png", filter = .POINT))
	destroy_sprite(from_file)
}
