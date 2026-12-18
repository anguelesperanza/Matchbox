#+build windows

package matchbox

/*
	save.odin on PC, against a folder of the test's own: `mbi.save_folder` is pointed at a fresh temporary folder under
	mbi_lock (init never runs in a test, so there is none otherwise) and put back after. The handhelds' swap is the same
	steps through their own calls, and is checked by examples/save-check on Azahar and Vita3K
*/

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

// A new empty folder for one test, ending in a slash, and mbi.save_folder pointed at it. Undo with end_save_test
@(private = "file")
start_save_test :: proc() -> (folder, saved:string) {
	sync.mutex_lock(&mbi_lock)
	temporary, _ := os.temp_directory(context.temp_allocator)
	folder = fmt.tprintf("%s/matchbox_save_test_%v/", temporary, time.now()._nsec)
	saved = mbi.save_folder
	mbi.save_folder = folder
	return
}

@(private = "file")
end_save_test :: proc(folder, saved:string) {
	os.remove_all(strings.trim_right(folder, "/"))
	mbi.save_folder = saved
	sync.mutex_unlock(&mbi_lock)
}

@(test)
a_save_comes_back_and_a_second_replaces_it :: proc(t: ^testing.T) {
	folder, saved := start_save_test()
	defer end_save_test(folder, saved)

	_, found := load_save_bytes("profile.json", context.temp_allocator)
	testing.expect(t, !found, "a save that was never written was found")

	// The folder does not exist yet: the first save makes it
	testing.expect(t, save_bytes("profile.json", transmute([]u8)string(`{"level": 1}`)), "the first save failed")
	bytes, ok := load_save_bytes("profile.json", context.temp_allocator)
	testing.expect(t, ok && string(bytes) == `{"level": 1}`, "the first save did not come back")

	testing.expect(t, save_bytes("profile.json", transmute([]u8)string(`{"level": 22}`)), "the second save failed")
	bytes, ok = load_save_bytes("profile.json", context.temp_allocator)
	testing.expectf(t, ok && string(bytes) == `{"level": 22}`, "the second save did not replace the first: %q", string(bytes))

	// Nothing left beside it: the .new was renamed, not copied
	testing.expect(t, !os.exists(strings.concatenate({folder, "profile.json.new"}, context.temp_allocator)), "a .new was left behind")

	// An empty save is a save
	testing.expect(t, save_bytes("empty", nil), "an empty save failed")
	bytes, ok = load_save_bytes("empty", context.temp_allocator)
	testing.expect(t, ok && len(bytes) == 0, "an empty save did not come back empty")
}

@(test)
a_save_stopped_mid_swap_loads_the_one_before :: proc(t: ^testing.T) {
	folder, saved := start_save_test()
	defer end_save_test(folder, saved)

	// What the handhelds' swap leaves when stopped after moving the old save aside: a .old and a .new, no file at the name.
	// The .new may be half a file, so the .old is what comes back
	os.make_directory_all(folder)
	_ = os.write_entire_file(strings.concatenate({folder, "slot.dat.old"}, context.temp_allocator), transmute([]u8)string("before"))
	_ = os.write_entire_file(strings.concatenate({folder, "slot.dat.new"}, context.temp_allocator), transmute([]u8)string("hal"))
	bytes, ok := load_save_bytes("slot.dat", context.temp_allocator)
	testing.expectf(t, ok && string(bytes) == "before", "loaded %q, %v rather than the save before", string(bytes), ok)

	// A .new alone is never read: it may be the half a crash left of a first save
	_ = os.write_entire_file(strings.concatenate({folder, "first.dat.new"}, context.temp_allocator), transmute([]u8)string("hal"))
	_, found := load_save_bytes("first.dat", context.temp_allocator)
	testing.expect(t, !found, "a lone .new was loaded")
}

@(test)
a_save_name_with_a_folder_in_it_is_refused :: proc(t: ^testing.T) {
	folder, saved := start_save_test()
	defer end_save_test(folder, saved)

	for name in ([]string{"", ".", "..", "../escape.txt", "saves/one.txt", `saves\one.txt`, "C:one.txt"}) {
		testing.expectf(t, !save_bytes(name, transmute([]u8)string("x")), "%q was saved", name)
	}
	testing.expect(t, !os.exists(strings.concatenate({folder, "../escape.txt"}, context.temp_allocator)), "a save escaped its folder")

	// No folder (before init) is a false, not a stop
	mbi.save_folder = ""
	testing.expect(t, !save_bytes("profile.json", transmute([]u8)string("x")), "a save with no folder succeeded")
	_, found := load_save_bytes("profile.json", context.temp_allocator)
	testing.expect(t, !found, "a load with no folder found something")
}

@(test)
a_title_becomes_a_folder_name_a_file_system_takes :: proc(t: ^testing.T) {
	cases := [][2]string{
		{"Dungeon Game", "Dungeon Game"}, // dungeon-game's existing PC folder, unchanged
		{"Level 2: The Return", "Level 2_ The Return"},
		{`a/b\c<d>e"f|g?h*`, "a_b_c_d_e_f_g_h_"},
		{"Trailing dots...", "Trailing dots"},
		{"  ", "Matchbox Game"},
		{"", "Matchbox Game"},
	}
	for entry in cases {
		name := calculate_save_folder_name(entry[0], context.temp_allocator)
		testing.expectf(t, name == entry[1], "%q became %q, not %q", entry[0], name, entry[1])
	}
}
