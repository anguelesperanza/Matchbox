# Tools

Everything here is for making a game with Matchbox. Run the commands from the game's folder, the one that holds `matchbox/` and `tools/`.

| Tool | What it does | Needed for |
|---|---|---|
| [tritex](#tritex) | PNG and JPEG to the 3DS's `.t3x` | Any 3DS build |
| [sheetpack](#sheetpack) | A folder of frames to one sprite sheet | Animated sprites |
| [modelpack](#modelpack) | glTF models to `.mbm` | 3DS and Vita builds with models |
| [mp3towav](#mp3towav) | MP3 and FLAC to WAV | Sounds that are not WAV or OGG |
| [mbsc](#mbsc) | Compiles a `.mbs` shader for every target | Writing your own shaders |
| [build_box3d.ps1](#build_box3dps1) | Builds the physics library | 3DS, Vita and Android builds with physics (runs by itself) |
| [console_deploy](#console_deploy) | Sends a build to a 3DS or Vita over FTP | Testing on a console |

The build scripts look for the `.exe` files in `tools/`. These are the ones they use, built once each:

```bat
odin build tools/tritex.odin -file -out:tools/tritex.exe -o:speed
odin build tools/modelpack.odin -file -out:tools/modelpack.exe -o:speed
odin build tools/mp3towav.odin -file -out:tools/mp3towav.exe -o:speed
```

After a Matchbox update, build `modelpack` and `mbsc` again: they share code and file formats with it.

---

# tritex

**tritex** is a drop-in replacement for the `tex3ds` tool from devkitPro.
It converts PNG / JPEG images to `.t3x` texture files compatible with libcitro3d and citro2d.


This was built due to a bug I encounted while using ImageMagik on Windows that prevented me from using `tex3ds`

This tool was auto generated using AI during an experment to see how AI can be used in larger projects.
Not all `tex3ds` features are available at this time, but the main loading single images and spritesheet features are.
Other features are planned as tool is stress tested and bugs are hammered out.

---

## Building

```bat
odin build tools/tritex.odin -file -out:tools/tritex.exe -o:speed
```

`3ds_build.bat` runs it from there for every image in `assets/`, so most games never call it themselves.

---

## Usage

### Single image → .t3x

```bat
tritex input.png output.t3x
tritex -o output.t3x input.png
tritex -o output.t3x -f rgba8 -z none input.png
```

### Texture atlas (multiple sprites → one .t3x)

```bat
tritex -a -o atlas.t3x sprite1.png sprite2.png sprite3.png
```

Sub-texture indices match input order: `sprite1` = index 0, `sprite2` = index 1, etc.
Use `C2D_SpriteSheetGetImage(sheet, N)` to retrieve them at runtime.

### Using a .t3s options file (same format as tex3ds)

```bat
tritex -a -o atlas.t3x -i sprites.t3s
```

**sprites.t3s**
```
# tritex options file
-f rgba8
-z none
sprites/player.png
sprites/enemy.png
sprites/bullet.png
```

- Lines starting with `#` are comments.
- Flags (`-f`, `-z`, etc.) are accepted and forwarded; currently only RGBA8 / no-compression output is produced regardless of format/compression flags (full format support is planned).
- Filenames are resolved relative to the `.t3s` file's directory.
- Quoted paths (`"path with spaces/foo.png"`) are supported.

The `-i` flag can be combined with additional positional arguments:

```bat
tritex -a -o atlas.t3x -i base.t3s extra1.png extra2.png
```

---

## Flags reference

| Flag | Long form | Description |
|------|-----------|-------------|
| `-a` | `--atlas` | Pack all inputs into one texture atlas |
| `-o` | `--output` | Output `.t3x` filename |
| `-i` | `--include` | Read options/inputs from a `.t3s` file |
| `-f` | `--format` | Texture format (accepted; RGBA8 always output) |
| `-z` | `--compress` | Compression (accepted; uncompressed always output) |
| `-m` | `--mipmap` | Mipmap filter (accepted, ignored) |
| `-d` | `--depends` | Dependency file output (accepted, ignored) |
| `-H` | `--header` | C header output (accepted, ignored) |
| `-p` | `--preview` | Preview PNG output (accepted, ignored) |
| `-q` | `--quality` | ETC1 quality (accepted, ignored) |
| `-r` | `--raw` | Raw output (accepted, ignored) |
| `-t` | `--trim` | Trim whitespace (accepted, ignored) |
| `-h` | `--help` | Show help |
| `-v` | `--version` | Show version |

---

## .t3x format notes

- **No magic bytes** — the file begins directly with the 5-byte header.
- **Header**: `u16 numSubTextures`, `u8 textureParams`, `u8 format`, `u8 mipmapLevels`.
- **Sub-texture entries**: 12 bytes each — `u16 width`, `u16 height`, then four `u16` UV coords × 1024.
- **Pixel data**: 1-byte compression type (`0x00` = none), 3-byte uncompressed size (LE), then RGBA8 pixels Morton-swizzled in 8×8 tiles with a Y-flip.
- Canvas dimensions are always powers of two (min 8), max 1024 × 1024.

---

## Using tritex in build.bat

Set `TRITEX` to the path of your compiled executable:

```bat
set TRITEX=C:\Users\<you>\odin-projects\3dsLib\tools\tritex.exe
```

Single images:

```bat
for %%f in (png_images\*.png) do (
    "%TRITEX%" "%%f" "romfs\%%~nf.t3x"
    if errorlevel 1 goto :fail
)
```

Atlas from a .t3s file:

```bat
"%TRITEX%" -a -o "romfs\gfx\sprites.t3x" -i "gfx\sprites.t3s"
if errorlevel 1 goto :fail
```

---

## Differences from tex3ds

| Feature | tex3ds | tritex |
|---------|--------|--------|
| RGBA8 output | ✅ | ✅ |
| Other formats (RGB8, RGB565, etc.) | ✅ | Accepted, RGBA8 produced |
| Compression (LZ11, RLE, etc.) | ✅ | Accepted, uncompressed produced |
| Texture atlas (`-a`) | ✅ | ✅ |
| `.t3s` include files (`-i`) | ✅ | ✅ |
| Multiple input files | ✅ | ✅ |
| C header output (`-H`) | ✅ | Flag accepted, no file written |
| Dependency file (`-d`) | ✅ | Flag accepted, no file written |
| Mipmaps | ✅ | Not supported |
| ETC1 / ETC1A4 | ✅ | Not supported |
| Cubemaps / skyboxes | ✅ | Not supported |
| Windows / Linux / macOS | ✅ | Build with Odin for your host |


---

# sheetpack

**sheetpack** packs a folder of same-sized frame images into one sprite sheet and writes the `.meta` file
that Matchbox reads (pixels per unit, columns, rows). It can also write smaller sheets for the 3DS and the Vita
with the same grid, so a frame number means the same frame on every target.

Given one finished sheet instead of a folder, it writes that sheet's `.meta` beside it (and any smaller copies),
leaving the sheet itself alone. Use this for a sheet that sits in a folder with other images.

## Building

```bat
odin build tools/sheetpack.odin -file -out:tools/sheetpack.exe -o:speed
```

## Usage

```bat
sheetpack -o assets/images/shia.png -ppu 256 -3ds assets/3ds/images/shia.png -3ds-frame 64 -list path\to\frames
```

One finished sheet, 4 frames across and 2 down:

```bat
sheetpack -columns 4 -rows 2 -ppu 16 -3ds assets/3ds/images/sprites/hero.png -3ds-frame 16 assets/images/sprites/hero.png
```

| Option | Description |
|--------|-------------|
| `-o file.png` | PC sheet to write (required for a folder). `file.meta` is written next to it. For one sheet, optional: a copy written there instead of the `.meta` beside the sheet |
| `-ppu N` | Image pixels per world unit, written to the `.meta` (default 1) |
| `-columns N` | Frames per row (default: `ceil(sqrt(frames))`; required for one sheet) |
| `-rows N` | One sheet only: its rows of frames (default 1) |
| `-frames N` | One sheet only: how many frames, when its last row is not full (default columns × rows) |
| `-3ds file.png` | Also write a 3DS sheet. Needs `-3ds-frame` |
| `-3ds-frame N` | Height in pixels of one frame on the 3DS. The 3DS `.meta` gets `ppu` scaled by the same ratio |
| `-vita file.png` | Also write a Vita sheet. Needs `-vita-frame` |
| `-vita-frame N` | Height in pixels of one frame on the Vita. Its `.meta` gets `ppu` scaled the same way |
| `-list` | Print each frame's number and file name |
| `-h` | Show help |

- The Vita can also use the full-size PC sheet (up to 4096 pixels). `-vita` is for when its GPU memory gets tight.
- Frames are the `.png` files in the folder, in natural order (`walk2` before `walk10`).
- Every frame must be the same size and an 8-bit PNG. A folder with images of other sizes stops; give the sheet's file instead.
- One sheet must divide evenly into its columns and rows (no spacing or margin: add those to the `.meta` by hand).
- The PC sheet can be at most 16384 pixels on a side, and the 3DS sheet at most 1024, and the Vita sheet at most 4096.
- Do not write the output sheet into the frames folder, or the next run will pack it as a frame.
- With the `LINEAR` filter, the edge of a frame can pick up a sliver of its neighbour. `POINT` does not.

---

# modelpack

**modelpack** turns a glTF model (`.gltf`, `.glb` or `.vrm`) into the `.mbm` that Matchbox loads on the 3DS and the Vita.
PC and Android read the glTF itself and do not need it.

`3ds_build.bat` and `vita_build.bat` run it for every `.gltf` and `.glb` in `assets/models` (and `assets/3ds/models` or
`assets/vita/models`, whose copy wins), so most games only have to build it. They do not pick up a `.vrm`.

## Building

```bat
odin build tools/modelpack.odin -file -out:tools/modelpack.exe -o:speed
```

## Usage

```bat
modelpack <model> <model_folder> <image_folder> [joint_limit]
```

To see what a model comes to on the 3DS, without a build:

```bat
tools\modelpack assets\models\hero.glb build\packed build\packed\images 22
```

- It writes `<model_folder>/hero.mbm`, and each picture the model uses as `<image_folder>/models/hero_0.png`, `hero_1.png` and so on.
- It prints the parts, vertices and images, and for a character the joints and clips.
- `joint_limit` is the most joints one draw can use: **22 for the 3DS, 64 for the Vita**. A character with more is cut into parts
  that fit, each one more draw. Left out it is the PC's 256, which neither console can draw.
- Skeletons and clips are kept. Face shapes (morphs) and a VRM's hair springs, expressions and toon settings are not.

---

# mp3towav

**mp3towav** turns an MP3, FLAC or OGG file into a 16-bit WAV. Matchbox plays WAV and OGG on every target, and MP3 on none.
An OGG can be used as it is, and is much smaller than a WAV: better for music.

`3ds_build.bat` runs it for any `.mp3` in `assets/audio`. That only helps the 3DS build, so for a game on other targets
convert the file once and keep the WAV in `assets/audio`.

## Building

```bat
odin build tools/mp3towav.odin -file -out:tools/mp3towav.exe -o:speed
```

## Usage

```bat
tools\mp3towav -i jump.mp3 -o assets\audio\jump.wav
tools\mp3towav -i theme.mp3 -o assets\audio\theme.wav -r 32000 -c 1
```

| Option | Description |
|--------|-------------|
| `-i <path>` | The file to read: MP3, FLAC, OGG or WAV |
| `-o <path>` | The WAV to write |
| `-r <rate>` | Samples a second (default: the same as the input). Lower is smaller |
| `-c <count>` | Channels: 1 is mono and half the size of stereo (default: the same as the input) |
| `--version` | Print the version |

---

# mbsc

**mbsc** is the Matchbox shader compiler. You write one `.mbs` file, and it makes what each target loads.
The language is in `docs/shader_language.md`, and `matchbox/optional/shaders/` has finished shaders to copy or start from.

## Building

It needs `matchbox/` and `docs/` beside `tools/`, as `farlite init` sets them up.

```bat
odin build tools/mbsc -out:tools/mbsc/mbsc.exe -o:speed
```

## Checking a shader

With no target it checks all three and says what compiles where:

```bat
tools\mbsc\mbsc glow.mbs --check
```

A 3DS fragment shader has rules this does not check yet, so "3ds ok" can still be refused by `--emit-pica` below, which says why.

An error has a code. This explains one:

```bat
tools\mbsc\mbsc --explain MBS-E12
```

## Building a shader for the game

For a `glow.mbs` in the game's folder. Make the output folders first; mbsc does not.

**PC and Android** (Windows is needed to build it):

```bat
tools\mbsc\mbsc glow.mbs -target:pc --emit-reflection -o:assets\pc\shaders\glow.pc.refl
tools\mbsc\mbsc glow.mbs -target:pc --emit-bytecode -o:assets\pc\shaders\glow
```

The second writes `glow.pc.dxil`, `glow.pc.dxbc` and `glow.pc.spv`, one for each graphics API. Keep all three.

**3DS** (`picasso` comes with devkitPro, in `C:\devkitPro\tools\bin`):

```bat
tools\mbsc\mbsc glow.mbs -target:3ds --emit-reflection -o:assets\3ds\shaders\glow.3ds.refl
tools\mbsc\mbsc glow.mbs -target:3ds --emit-pica -o:assets\3ds\shaders\glow.3ds
picasso -o assets\3ds\shaders\glow.3ds.shbin assets\3ds\shaders\glow.3ds.v.pica
```

**Vita** (`psp2cgc.exe` is in the `tools` folder of the vito repository):

```bat
tools\mbsc\mbsc glow.mbs -target:vita --emit-reflection -o:assets\vita\shaders\glow.vita.refl
tools\mbsc\mbsc glow.mbs -target:vita --emit-cg -o:assets\vita\shaders\glow
psp2cgc -profile sce_vp_psp2 -o assets\vita\shaders\glow_v.gxp assets\vita\shaders\glow_v.cg
psp2cgc -profile sce_fp_psp2 -o assets\vita\shaders\glow_f.gxp assets\vita\shaders\glow_f.cg
```

The `.v.pica` and `.cg` files are only steps on the way, and can be deleted.

Then, in the game:

```odin
glow := mb.load_shader("glow")
mb.set_shader(glow)
// draw
mb.set_shader({})
```

Run the commands again after every change to the `.mbs`: the game loads what they wrote, not the `.mbs`.
`tools\mbsc\mbsc --help` lists every option.

---

# build_box3d.ps1

**build_box3d.ps1** builds Box3D, the physics library, for the 3DS, the Vita and Android, from the source that comes with Odin.
**You do not normally run it.** The build scripts do, the first time and again after Odin is updated: the 3DS and Vita ones only for a
game that uses physics, the Android one always. On PC, Odin has the library already.

```bat
pwsh -NoProfile -File tools/build_box3d.ps1 -Target 3ds
```

| Option | Description |
|--------|-------------|
| `-Target` | `3ds`, `vita` or `android` |
| `-Force` | Build it even when it is up to date |

- The library goes in `native/<target>/`. That folder can be deleted, and need not be in Git.
- It needs PowerShell 7 (`pwsh`) and the target's own compiler: devkitPro in `C:\devkitPro`, VitaSDK (`VITASDK`, or `C:\vitasdk`), or
  the Android NDK (`ODIN_ANDROID_NDK`).

---

# console_deploy

**console_deploy** uploads a `.3dsx` (New 3DS LL) or `.vpk` (PS Vita) to the console over FTP. Switch the console's FTP server on first.
Settings are in `tools/console_deploy.ini` (a password goes in the gitignored `tools/console_deploy.local.ini`).

```bat
odin build tools/console_deploy.odin -file -out:tools/console_deploy.exe -o:speed
tools\console_deploy build\hardware\some_build.vpk
```

Options: `-target:3ds|vita` (instead of choosing by extension), `-ini:<path>`. Exit code 0 only if every file uploaded.
Tests (against a fake server on 127.0.0.1): `odin test tools/console_deploy.odin -file`.
