#+build windows

package matchbox

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"

@(test)
an_asset_path_matches_a_whole_name_after_a_slash :: proc(t:^testing.T) {
	testing.expect(t, is_asset_path_match("meme.png", "meme.png"))
	testing.expect(t, is_asset_path_match("sprites/meme.png", "meme.png"))
	testing.expect(t, is_asset_path_match("ui/sprites/meme.png", "sprites/meme.png"))
	testing.expect(t, !is_asset_path_match("sprites/my_meme.png", "meme.png"), "part of a name is not the name")
	testing.expect(t, !is_asset_path_match("sprites/Meme.png", "meme.png"), "letters compare exactly, as on the handhelds")
	testing.expect(t, !is_asset_path_match("png", "meme.png"))
}

@(test)
of_several_matches_the_shortest_then_the_first_alphabetically_wins :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	matches := [?]string{"b/deep/meme.png", "z/meme.png", "a/meme.png"}
	chosen, found := choose_asset_match(matches[:], "meme.png")
	testing.expect(t, found)
	testing.expect_value(t, chosen, "a/meme.png")
	_, found = choose_asset_match({}, "meme.png")
	testing.expect(t, !found)
}

@(test)
find_asset_looks_in_subfolders_and_the_target_folder_wins :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved_asset, saved_target := mbi.asset_path, mbi.target_asset_path
	defer mbi.asset_path, mbi.target_asset_path = saved_asset, saved_target

	root := fmt.tprintf("%s/matchbox_find_asset_test/", os.get_env_alloc("TEMP", context.temp_allocator))
	defer os.remove_all(root)
	os.remove_all(root)
	mbi.asset_path = fmt.tprintf("%sshared/", root)
	mbi.target_asset_path = fmt.tprintf("%spc/", root)
	files := [?]string{
		"shared/images/sprites/meme.png",
		"shared/images/ui/buttons/ok.png",
		"shared/images/ui/ok.png", // same name, shorter path: chosen, with a warning
		"shared/images/top.png",
		"pc/images/deep/er/top.png", // the PC's own, nested, beats the shared one at the top
		"shared/data/levels/one.json",
	}
	for file in files {
		path := fmt.tprintf("%s%s", root, file)
		_ = os.make_directory_all(path[:strings.last_index_byte(path, '/')])
		testing.expect(t, os.write_entire_file(path, transmute([]u8)file) == nil, file)
	}
	Case :: struct {
		name:string,
		kind:Asset_Type,
		want:string, // under root; empty for not found
	}
	cases := [?]Case{
		{"meme.png", .IMAGE, "shared/images/sprites/meme.png"},
		{"sprites/meme.png", .IMAGE, "shared/images/sprites/meme.png"}, // the path from the kind's folder, as before
		{"ok.png", .IMAGE, "shared/images/ui/ok.png"},
		{"buttons/ok.png", .IMAGE, "shared/images/ui/buttons/ok.png"}, // more of the path chooses the other
		{"top.png", .IMAGE, "pc/images/deep/er/top.png"},
		{"one.json", .DATA, "shared/data/levels/one.json"},
		{"one.json", .IMAGE, ""}, // only its own kind's folder
		{"eme.png", .IMAGE, ""},
	}
	for entry in cases {
		path, found := find_asset(entry.name, entry.kind)
		defer if found do delete(path)
		if entry.want == "" {
			testing.expectf(t, !found, "%v (%v): found %v, wanted none", entry.name, entry.kind, path)
			continue
		}
		want := fmt.tprintf("%s%s", root, entry.want)
		testing.expectf(t, found && path == want, "%v (%v): %v, wanted %v", entry.name, entry.kind, path, want)
	}
	// What a load reads through it: load_data_bytes finds the nested file by its name
	bytes, ok := load_data_bytes_checked("one.json")
	defer delete(bytes)
	testing.expect(t, ok && string(bytes) == "shared/data/levels/one.json")
}

@(test)
a_handheld_tie_keeps_the_files_the_build_listed_as_the_targets :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	// target_assets.txt as 3ds_build.bat writes it: source paths under assets\3ds, Windows' slashes, CRLF
	list := "images\\x\\y\\meme.png\r\ndata\\notes\\x\\y\\dup2.txt\r\nmodels\\crate.glb\r\n"
	// The 3DS packs images as .t3x: compared without the extension
	kept := keep_target_asset_matches({"meme.t3x", "x/y/meme.t3x"}, .IMAGE, list)
	testing.expectf(t, len(kept) == 1 && kept[0] == "x/y/meme.t3x", "images: %v", kept)
	kept = keep_target_asset_matches({"notes/dup2.txt", "notes/x/y/dup2.txt"}, .DATA, list)
	testing.expectf(t, len(kept) == 1 && kept[0] == "notes/x/y/dup2.txt", "data: %v", kept)
	// Only the kind's own folder counts, and a file not listed is not kept
	kept = keep_target_asset_matches({"x/y/meme.png", "meme.png"}, .DATA, list)
	testing.expectf(t, len(kept) == 0, "another kind's entry: %v", kept)
	testing.expect_value(t, remove_asset_extension("x.y/meme"), "x.y/meme")
	testing.expect_value(t, remove_asset_extension("x/meme.t3x"), "x/meme")
}
