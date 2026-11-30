# Data files plan

2026-11-29. Built: `matchbox/data.odin`, `examples/data-check`. It passed on PC, in Azahar and in Vita3K
(7 checks, failures 0). Azahar does not find a name in the wrong case; Vita3K does, because it reads
the host's folders. The real consoles are untested.

## The gap

A game can load images, audio, models and shaders by name, and Matchbox finds each one
in the right folder on every target. It can't do that for its own data: dialogue,
item tables, config, wave lists or tile maps as `.txt`, `.json` or `.csv`.

Most of the pieces already exist:

- `read_file_bytes(path)` reads a whole file on PC, 3DS and Vita, with the same
  signature on each (`util_windows.odin`, `util_handheld_freestanding_arm32.odin`).
- `level` already reads JSON on all three targets. `core:encoding/json` builds for
  `freestanding_arm32`, and `load_level` is the proof.
- Both handheld builds already copy one kind of loose file into the package as it is:
  `copy_levels` in `3ds_build.bat` and `vita_build.bat`.

What's missing is the lookup. `read_file_bytes` takes a raw path, so a game would
have to write `romfs:/...` on the 3DS, `app0:/assets/...` on the Vita and
`assets/...` on PC itself. That's the per-target branching Matchbox exists to remove.

## Proposal

### 1. A `data` asset folder

```
assets/
  data/            shared by every target
  pc/data/         PC only; wins over a shared file with the same name
  3ds/data/
  vita/data/
```

This follows the pattern `images/`, `audio/` and `models/` already use (`assets.md`).
Subfolders are kept, so `load_data_text("dialogue/intro.txt")` means the same file on
every target.

| Target | Where the file ends up |
|---|---|
| PC | read in place: `assets/pc/data/` first, then `assets/data/` (`find_asset`) |
| 3DS | `romfs:/data/<path>`; `3ds_build.bat` copies shared, then `3ds/data` over it |
| Vita | `app0:/assets/data/<path>`; `vita_build.bat` does the same |

Files are copied byte for byte with no conversion step. Unlike images, no target
needs a different format, so there's nothing for a build tool to do.

### 2. `Asset_Type.DATA`

Add a `DATA` value to the three `Asset_Type` enums, `"data/"` to
`get_asset_folder_name`, and a `.DATA` case to the 3DS and Vita `get_asset`. That
makes `get_asset`, `find_asset` and `get_asset_names(.DATA)` work with no new lookup
code. On the handhelds, `get_asset_names` stays empty until P7, as it is for every
other type.

### 3. Public API

Under the naming rules, these are `load_` procedures: the file arrives whole. They
follow the `load_texture` / `load_texture_checked` pair: the plain one stops on a
missing file, and the `_checked` one returns `ok = false`.

```odin
// The raw bytes. A missing file stops with its name. Free with destroy_data_bytes
load_data_bytes         :: proc(filename:string, allocator := context.allocator) -> []u8
load_data_bytes_checked :: proc(filename:string, allocator := context.allocator) -> (bytes:[]u8, ok:bool)

// The same, as a string. A UTF-8 byte-order mark is dropped; line endings are left as they are
load_data_text          :: proc(filename:string, allocator := context.allocator) -> string
load_data_text_checked  :: proc(filename:string, allocator := context.allocator) -> (text:string, ok:bool)

destroy_data_bytes :: proc(bytes:[]u8, allocator := context.allocator)
destroy_data_text  :: proc(text:string, allocator := context.allocator)
// both join the `destroy` group in destroy.odin
```

There's no JSON helper. `level` unmarshals its own file with `core:encoding/json`, and
core `matchbox` doesn't wrap that library, so a game does the same:
`json.unmarshal(mb.load_data_bytes("items.json"), &items)`.

These go in one new shared file, `matchbox/data.odin`, built on `get_asset` and
`read_file_bytes`. There's no per-target code apart from the `get_asset` cases above.

A text-lines helper (`load_data_lines`) is left out on purpose: `strings.split_lines`
on the result of `load_data_text` does the same thing, and every extra procedure is
one more to keep the same on three targets.

### 4. Build scripts

- `3ds_build.bat` and `vita_build.bat`: add a `copy_data` step next to `copy_levels`
  that copies every file, with subfolders, from shared first and then the target's
  own folder, plus the `%SRC%` example folders as levels do. Empty the target folder
  first, as `romfs\levels` is, so a deleted file doesn't linger in the next build.
- `assets.md`: add `data/` to the folder layout.
- farlite and spirit-game: farlite has to copy `assets/data` too. That's the same
  follow-up the opt-in game shaders already owe, and it isn't part of this change.

### 5. Checks

- `odin test matchbox`: path tests for `.DATA` in the style of
  `assets_windows_test.odin` (target folder wins, shared fallback, missing file is
  `ok = false` from `_checked`), and a BOM test for `load_data_text`.
- `examples/data-check`: loads one `.txt` and one `.json` (shared), plus one file that
  exists only in `<target>/data` to prove the override. It shows the values with
  `render_text` and reports `failures 0`. Run it on PC, in Azahar and in Vita3K.
- 3DS and Vita checks from the CLAUDE.md list, plus `odin check matchbox/level` on both.

## Decisions (settled 2026-11-29: follow what's established)

1. **Missing file:** the plain load stops, and `_checked` returns `ok = false`, as
   `load_texture` and `load_texture_checked` do.
2. **No `load_data_json`:** the game calls `json.unmarshal`, as `level` does.
   Core `matchbox` stays free of `core:encoding/json`.
3. **`destroy_data_bytes` and `destroy_data_text`:** both join the `destroy` group,
   because every public `destroy_x` does.
4. **The folder is `data/`:** a plain name, like `images/`, `audio/`, `models/` and
   `levels/`.

## Out of scope

- **Writing files** (saves, settings). That's a separate design: the PC writes next
  to the game or in AppData, the 3DS writes to `sdmc:/` or save data through FS, and
  the Vita writes to `ux0:data/`. None of them can write into romfs or `app0:`. It
  deserves its own plan.
- **Listing data files on the handhelds.** This waits for P7 with the other asset types.
- **Hot reload.** Nothing in Matchbox reloads today.

## Risks

- **Case sensitivity.** Windows paths ignore case, but romfs and the Vita's file
  system may not. `Intro.txt` that works on PC could fail on a console. The PC test
  can't catch this, so `data-check` names one file with mixed case to check the rule
  on Azahar and Vita3K.
- **Path length.** The handheld `read_file_bytes` builds into a 512-byte buffer, and
  deep subfolders still fit comfortably. Worth noting only.
