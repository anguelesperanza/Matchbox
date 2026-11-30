#+build windows

package matchbox

/*
	Data files: the target's folder wins, the shared one is the fallback, subfolders are kept, a missing file
	is a no from the _checked loaders, and a byte-order mark is dropped from text. Run on a folder tree under
	the temp directory, with mbi's asset paths pointed at it under the same locks the asset tests take
*/

import "core:fmt"
import "core:os"
import "core:sync"
import "core:testing"

@(private = "file")
write_tree_file :: proc(root, file:string, contents:[]u8) {
	path := fmt.tprintf("%s%s", root, file)
	last_slash := 0
	for character, index in path do if character == '/' do last_slash = index
	_ = os.make_directory_all(path[:last_slash])
	_ = os.write_entire_file(path, contents)
}

@(test)
data_files_are_found_like_other_assets :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved_asset, saved_target := mbi.asset_path, mbi.target_asset_path
	defer mbi.asset_path, mbi.target_asset_path = saved_asset, saved_target

	root := fmt.tprintf("%s/matchbox_data_files_test/", os.get_env_alloc("TEMP", context.temp_allocator))
	defer os.remove_all(root)
	os.remove_all(root)
	write_tree_file(root, "shared/data/both.txt", transmute([]u8)string("shared"))
	write_tree_file(root, "pc/data/both.txt", transmute([]u8)string("pc"))
	write_tree_file(root, "shared/data/dialogue/intro.txt", transmute([]u8)string("hello"))
	write_tree_file(root, "shared/data/notepad.txt", {0xEF, 0xBB, 0xBF, 'h', 'i'})
	write_tree_file(root, "shared/data/empty.txt", {})
	mbi.asset_path = fmt.tprintf("%sshared/", root)
	mbi.target_asset_path = fmt.tprintf("%spc/", root)

	text := load_data_text("both.txt")
	testing.expect_value(t, text, "pc")
	destroy(text)

	text = load_data_text("dialogue/intro.txt")
	testing.expect_value(t, text, "hello")
	destroy(text)

	text = load_data_text("notepad.txt")
	testing.expect_value(t, text, "hi")
	destroy(text)

	// Bytes are the file as it is: the mark stays
	bytes := load_data_bytes("notepad.txt")
	testing.expect_value(t, len(bytes), 5)
	destroy(bytes)

	ok:bool
	text, ok = load_data_text_checked("empty.txt")
	testing.expect(t, ok, "an empty file was not ok")
	testing.expect_value(t, text, "")
	destroy(text)

	_, ok = load_data_bytes_checked("missing.txt")
	testing.expect(t, !ok, "a missing data file was ok")
	_, ok = load_data_text_checked("missing.txt")
	testing.expect(t, !ok, "a missing data file was ok as text")

	names := get_asset_names(.DATA)
	testing.expect_value(t, len(names), 4)
}
