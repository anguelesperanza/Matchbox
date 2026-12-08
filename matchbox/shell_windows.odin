#+build windows

package matchbox

/*
	Handing things to Windows' shell: a folder shown in Explorer, a link opened in the browser. Two procedures rather than
	one that opens anything, because ShellExecuteW would also start a program or a script, and a game passing on a path
	from a save file or a level should never be able to do that
*/

import "core:os"
import "core:path/filepath"
import "core:strings"
import win "core:sys/windows"

/*Shows the folder at `path` in Explorer. False when it is not a folder, or Windows would not open it*/
open_folder :: proc(path:string) -> bool {
	if os.is_dir(path) == false do return false
	// Explorer resolves a relative path against its own folder, not the game's
	absolute, error := filepath.abs(path, context.temp_allocator)
	if error != nil do return false
	return shell_open(absolute)
}

/*Opens `url` in the player's browser. Only http:// and https://: anything else is false and nothing is opened*/
open_url :: proc(url:string) -> bool {
	lowered := strings.to_lower(url, context.temp_allocator)
	if strings.has_prefix(lowered, "http://") == false && strings.has_prefix(lowered, "https://") == false do return false
	return shell_open(url)
}

@(private = "file")
shell_open :: proc(target:string) -> bool {
	wide := win.utf8_to_wstring(target, context.temp_allocator)
	// Above 32 is success; 32 and below are ShellExecute's error codes
	result := win.ShellExecuteW(nil, win.L("open"), wide, nil, nil, win.SW_SHOWNORMAL)
	return uintptr(result) > 32
}
