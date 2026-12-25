> **Copied from the `main` branch on 2026-11-21 so the style rules are in this branch.** The rules about naming,
> grouping data in structs, no callbacks, constants and globals, comments that explain why, and verifying by measuring
> apply here unchanged. Parts of the text describe `main`'s setup and do not describe `full-rewrite`: SDL3 and `stb` as
> dependencies, the four packages (`matchbox`), `build_shaders.bat` with committed `.spv` / `.dxil`,
> and `refactor.md`. This branch targets PC (Windows, through NRI: D3D12, Vulkan or D3D11), the New 3DS LL, the PS Vita and Android (NRI's Vulkan);
> its build and check commands are at the end of "Practical notes", under "Building and checking `full-rewrite`". The body below is left as it was on `main`, except
> for the rules changed here on 2026-11-21: procedure names read action then thing, one verb per action (`render_`),
> full words rather than shorthand, the wider `get_` and the new `calculate_` prefix, settings structs in `mbi`, and
> how tests share `mbi`; on 2026-11-29 that build section was added and the `main`-only cheatsheet note dropped; and on
> 2026-12-07 the build section was brought up to date for NRI; on 2026-12-13 the logging note in "Practical notes" changed;
> on 2026-12-16 Android (NRI's Vulkan, sharing the PC's `*_nri.odin` files) joined the build section;
> on 2026-12-23 the user decided `eko`, `tether` and `Guidebook` become part of `package matchbox` here, not packages of their
> own as the body below says. Audio (`audio*.odin`) and physics (`physics.odin`), their state in `mbi`, are done that way.

# Working in Matchbox

House style. Follow it for new code and when touching old code; `refactor.md`
tracks bringing the rest of the package into line.

## Naming

- **Procedures are `snake_case`** and read **action, then the thing acted on**
  -- `render_sprite`, `update_animation`, `destroy_texture`. The action comes
  first, so the procedures that do the same thing line up: every
  `render_*` draws, every `destroy_*` frees.
- **One verb per action across the package.** Matchbox draws with `render_`
  (`render_sprite`, `render_text`, `render_rectangle`), never a mix of `render_`
  and `draw_` -- two words for one action make a reader wonder what the
  difference is, and there is none.
- **Full words, not shorthand** -- `position` not `pos`, `camera` not `cam`,
  `delta_time` not `dt`, `rectangle` not `rect`, `description` not `desc`. A
  name should say what it is without the reader guessing what an abbreviation
  stands for. This covers procedures, parameters, fields and locals. Names that
  belong to someone else stay as they come: an API's own fields (`wParam`,
  D3D11's `DESC` types), a file format's keys (`ppu` in a `.meta` file).
- **Types -- structs, enums and unions -- are `Pascal_Snake_Case`** --
  `Animated_Sprite`, `Render_Target`, `Model_Part`, `Key_State`. This is Odin's
  own convention, and what `core:` and `vendor:` use.
- **Enum *values* are `SCREAMING_CASE`** -- the type name follows the rule
  above, the values inside it do not:

```odin
Player_State :: enum {
	LEFT,
	RIGHT,
	UP,
	DOWN,
}
```

- **One value per line**, as above -- never several to a line, however short
  they are.

Single-word type names need no separator, so `Sprite`, `Camera`, `Font` and
`Mesh` are already right. It is the multi-word ones to watch: the separator is
not optional, so `Animated_Sprite` and `Vertex_Data` rather than running the
words together. The same goes for constants: `LIGHT_GRAY`, not `LIGHTGRAY`.

SDL's own enums are used as they come -- Matchbox leans on `sdl.Scancode`,
`sdl.GamepadButton` and `sdl.MouseButtonFlag` rather than wrapping them, and
those are SDL's types to name.

### Procedure prefixes

- **`create_x`** makes one -- `create_sprite`. **`load_x`** imports a thing
  that already exists whole -- `load_model`. The difference is real: a model
  arrives finished, a sprite is an image plus values set here.
- **`destroy_x`** gives one back, never `x_destroy`. Every public one joins
  the `destroy :: proc{...}` group in `destroy.odin`, so `matchbox.destroy(&x)`
  resolves.
- **`is_x`** asks a question and answers `bool` -- `is_key_pressed`,
  `is_mouse_captured`, `is_dropdown_open`.
- **`get_x`** returns data that is not a `bool` (a `bool` is an `is_x`) --
  `get_delta_time`, `get_mouse_position`, `get_window_size`. It does not matter
  whether the value was stored or put together on the spot; what matters is
  that the caller is asking for a thing.
- **`calculate_x`** works a value out with maths -- `calculate_model_matrix`,
  `calculate_sprite_bounds`, `calculate_line_height`,
  `calculate_mouse_world_position`. When a procedure could be either, maths
  wins: `calculate_` tells the caller the answer is computed each call, so it
  is not free in a hot loop and may differ from one frame to the next.

One carve-out, because the prefixes describe *asking*:

- A procedure that **does** something and reports what happened keeps its verb.
  `button` draws a button and answers whether it was clicked; `is_button` would
  be a lie. Same for `button_confirm`, `dropdown`, `slider`, `modal_start`,
  `hover_dwell`.

And one exception to action-then-thing:

- **Paired scope procedures are `<thing>_start` / `<thing>_end`** --
  `camera_start` / `camera_end`, `clip_start` / `clip_end`, ui's
  `frame_start` / `frame_end`. Never `begin_` / `end_`: the pair reads as
  one bracket, and every game already opens its frame with `render_start`.

**Why it matters here:** the package used to carry both spellings, and the
worst of it was inside one family in one file -- the uniform blocks in
`types.odin` were split between `Sprite_Frag_Data` and a run-together form,
same purpose and same file. That has been swept, so the rules above describe
what is there now rather than an aspiration. Keep it that way: a single new
type in the old shape puts the file back to two conventions.

## Group like data into structs

State that has to agree with itself belongs in one struct, not in loose
variables a caller keeps in step. A game holding a `Camera3D`, a yaw and a pitch
as three variables is a game that will one day update two of them.

The pattern, as `Third_Person_Camera` and `First_Person_Camera` do it:

- one struct holding the state
- one `create_` constructor named after it, with every argument defaulted
- procedures taking a pointer to it

```odin
rig := mb.create_first_person_camera(position = spawn, facing = -math.PI * 0.5)
mb.first_person_walk(&rig, &player, speed, dt)
```

Nest sub-structs when a group has its own job -- `Animator` holds
`Animation_Blend` and `Animation_Pose` -- and reach for `using` when a field was
already public and moving it would break callers (`Animator` embeds
`Animation_Playback` that way, so `animator.playing` still resolves).

**Why:** it is easier to hold in your head. One name to pass, one place to look,
and no chance of half-updated state.

## No callbacks

Matchbox does not hand a game's procedure back to it later. Nothing here takes
an `on_finished`, a listener, or a handler, and nothing should.

Ask instead. The framework is immediate-mode from end to end -- `is_key_pressed`
is polled rather than delivered, `render_sprite` retains nothing -- so anything
that wants to know a thing happened asks on the frame it cares:

```odin
if !sprite.playing        { /* the one-shot finished */ }
if mb.is_key_pressed(.D)  { /* the key went down */ }
```

**Why:** a callback is tedious out of proportion to what it buys. It inverts
control, so the game reads inside-out; it drags in lifetimes, because a handler
outliving the thing it points at is a crash rather than a mistake; and it needs
answers about ordering and re-entrancy -- what happens when a handler starts an
animation, or destroys the sprite that called it -- that polling never has to
ask. The one thing callbacks genuinely give you is not missing an event on a
frame nobody looked, and that is cheaper to solve by keeping the answer
readable for the frame it belongs to.

This is a rule about Matchbox's own API, not about what a game does internally.

## No new package-level constants or globals

Configuration rides in as a defaulted struct, not as a top-level constant:

```odin
create_animator :: proc(
	model: Model,
	blend := Animation_Blend{enabled = true, duration = 0.2},
) -> Animator
```

Odin accepts all three of these as default parameter values, so there is no
excuse to reach for a loose constant:

```odin
proc(s := Settings{a = 1})        // a struct literal
proc(s := DEFAULTS)               // a named constant of struct type
proc(d: f32 = DEFAULTS.duration)  // a field of one
```

`BUTTON_STYLE :: Button_Style{...}` in `ui.odin` is the existing precedent.

### Fixed values the engine itself works with

A value the engine uses internally -- not one a caller passes -- goes in a
settings struct named after what it belongs to (`Font_Settings`,
`Screen_Settings`, `Shader_Format`), held as a field of `mbi`
(`mbi.font_settings.line_spacing`). The struct is declared next to the code it
serves, with a comment on each field saying what it is for.

The values are written where `mbi` is declared (`mbi := Matchbox_Info{...}`),
**not** set in `init`. A value given there is right from the first line of the
program and under `odin test`, where `init` never runs; set in `init`, a test
would see zero. A default parameter can read one directly
(`spacing:f32 = mbi.font_settings.line_spacing`): Odin evaluates it at the call.

### The exceptions, and they are narrow

- **Array sizes.** Odin needs a compile-time constant for a fixed array bound.
  `MAX_LIGHTS`, `MAX_TOUCHES`, `MAX_GAMEPADS`, `MAX_TEXT_INPUT`,
  `MAX_CLIP_DEPTH`, `FONT_GLYPH_COUNT`, `STATUS_MAX_BYTES` all size arrays and
  stay as they are. (`MAX_JOINTS` was one of these and is gone: the joint
  palette moved to a storage buffer, which has no fixed size to declare --
  see `refactor.md`.)
- **Embedded data.** `DEFAULT_FONT_BYTES` is a `#load` and cannot be anything
  else
- **Colours.** `WHITE`, `BLACK`, `MAROON` and the rest stay loose on purpose.
  Wrapping them in a struct buys nothing and complicates every call site. They
  are constants (`::`), never variables: a game could otherwise assign to
  `WHITE` and change what every later use of it means
- **`mbi`.** The one sanctioned global -- see below

## `mbi` is the only global -- one per package, and only where it is earned

Matchbox is an immediate-mode API: `render_rectangle` cannot take a renderer
argument without every call site carrying one. `mbi` is that state, and it stays.

`mbi` is a deliberate god struct: everything the engine holds lives in it --
device handles, input, timing (`mbi.timestamp`), and the settings structs
above. Everything else that has crept out to package scope belongs *inside* it.
Adding a new top-level `var` is not the answer; adding a field to the right
struct under `mbi` is. Keep it navigable by grouping: a new concern gets its
own struct and one field, not a dozen loose fields.

**The sibling packages each have exactly one of their own**, for the same
reason and under the same rule: `tether.tpi` holds the one physics world, and
`eko.mac` the one audio engine. Every body and every ray belongs to a world, and
threading a world id through `create_box_body` and `cast_ray` would put an
argument at every call site that no game has ever wanted to vary.

The rule is therefore **one per package, and only where an immediate-mode API
makes an explicit handle pure cost** -- not "a global per subsystem". A second
one in any of these packages is the same mistake `mbi` was created to stop, and
a new package that wants one has to make the same case Matchbox made: that the
thing is genuinely single, and that passing it would be an argument everywhere
and a choice nowhere.

## Write the reasoning, not the mechanics

Comments here explain **why**, and especially why the obvious thing is wrong.
The code already says what it does. What it cannot say is that
`enable_depth_bias` is silently ignored for lines, that a cube map is sampled
left-handed, or that a glTF file's rest pose is not its bind pose -- and every
one of those cost hours to find.

When a decision was made against a plausible alternative, say which alternative
and what it would have broken.

## Verify by measuring, not by looking

Claims about behaviour want evidence:

- drive it with synthetic input (`mbi.input.keys[.W].pressing = true`) rather
  than by hand
- check maths against an independent implementation where one is cheap -- the
  skinning palettes and the skybox sampling were both checked against numpy
- for anything visual, simulate what the hardware will do and assert on the
  numbers

Report what was actually verified and what was not. "I have not seen it render"
is a useful sentence.

## Practical notes

- **Shaders.** Edit the HLSL in `matchbox/shaders`, then run `build_shaders.bat`
  (or `.sh`). Both the `.spv` and `.dxil` are committed; a change to one without
  the other is a broken build for somebody
- **Logging.** `init` installs a logger on its own context, which does not reach
  the caller. Matchbox's own messages go through `log_message`, which falls back
  to `mbi.logger` when the caller's logger drops everything, so a game sees them
  with no line. Only a game's own `log` calls need `context.logger = mb.mbi.logger`,
  the same line on every target
- **Vendored code.** Patches to `matchbox/gltf2` are marked `MATCHBOX PATCH` so a
  package refresh can find them
- **Check everything.** Every package, then the examples:

  ```
  odin check matchbox -no-entry-point
  odin check matchbox/level -no-entry-point
  odin check tether -no-entry-point
  odin check eko -no-entry-point
  ```

  `odin check matchbox` does **not** reach the others -- they are four separate
  packages, none of them under `matchbox/`. A change to `Entity` that breaks
  `level` passes the first line
- **Tests.** `odin test matchbox`, `odin test matchbox/level` and
  `odin test tether -define:ODIN_TEST_THREADS=1`. **Tether's want the define**: in tether
  every test there makes and destroys the one world in `tpi`, and the runner
  otherwise runs them side by side against that same global. `matchbox`'s do
  not: most only read `mbi`, and the few that write it take a lock (next item).
  The UI's widget tests are among those (they write `mbi.ui`); until #126 they
  were their own package and wanted the define
- **Tests run in parallel and share the one `mbi`** (this is where
  `full-rewrite` differs from `main`, which made `mbi` thread-local under
  `odin test`). Odin refuses an initial value on a thread-local variable, and
  `mbi`'s settings structs need theirs (see "Fixed values the engine itself
  works with"), so `mbi` is an ordinary global here. A test that only reads
  `mbi` needs nothing. A test that **writes** to it takes a lock first and puts
  the fields back before letting go -- `save_state` / `restore_state` in
  `bottom_screen_windows_test.odin` is the pattern. `init` never runs in a
  test, so only the values written in `mbi`'s declaration are there; anything
  `init` sets is still zero

### Building and checking `full-rewrite`

The notes above describe `main`'s packages and shader build. These are this
branch's, for PC, the 3DS, the Vita and Android. They lived in the session handoff and in
the G2 brief until 2026-11-29; they are kept here because the handoff is now
rewritten for each session and would lose them.

**Check everything.** Run these after any change, on every target. The
counts are from 2026-12-09, the PC's from 2026-12-18 (`odin test matchbox` from 2026-12-23, with audio, VRM and physics).

```
PC:    odin check matchbox -no-entry-point          (clean; -vet stops in the vendored NRI bindings, matchbox/nri)
       odin test matchbox                           (524 pass)
       odin test tools/mbsc                         (151 pass; needs an Odin with commit dc767b601, December 2026, whose core:odin/ast has Range_Stmt.unroll)
       odin test matchbox/level                     (72 pass)
       odin build examples/audio-check              -> plays a tone 6 ways and a stream, and times them; "check: audio-check, failures 0"
       odin check examples/animation-layers         (a VRoid character with a reload over its walk; its two files are not committed, see its main.odin)
       odin check examples/vrm-animation            (plays .vrma clips on a VRM character given on the command line; wave.vrma is beside it)
       odin build examples/shia-test ; odin check demo.odin -file
3DS:   3ds_check.bat                                (the demo at the root)
       odin check matchbox/level -target:freestanding_arm32 -no-entry-point -no-thread-local
       3ds_check.bat examples\handheld-boot
       3ds_build.bat examples\handheld-boot         -> app.3dsx; four boot: lines in Azahar
       3ds_build.bat examples\render-check          -> app.3dsx; "check: 28 probes, 2 bottom, 11 facts, text, failures 0" on Azahar's bottom screen
       3ds_build.bat examples\audio-check           -> app.3dsx; "check: audio-check, failures 0". Sound needs /3ds/dspfirm.cdc on the SD card (the DSP1 app); in Azahar any file of that name will do
       3ds_build.bat examples\shia-test             -> app.3dsx; idles at 60 FPS in Azahar, SELECT quits
Vita:  vita_check.bat
       odin check matchbox/level -target:freestanding_arm32 -no-entry-point -no-thread-local -define:MATCHBOX_VITA=true
       vita_check.bat examples\handheld-boot
       vita_build.bat examples\audio-check          -> MyGame.vpk; "check: audio-check, failures 0" in ux0:data/matchbox.log
       vita_build.bat examples\handheld-boot        -> MyGame.vpk; four boot: lines in Vita3K
Android: odin check matchbox -no-entry-point -target:linux_arm64 -subtarget:android -minimum-os-version:29 -define:BOX3D_SHARED=true   (ODIN_ANDROID_NDK set; the define since physics: Odin has no Box3D for Android)
       android_build.bat examples\android-check     -> androidcheck.apk; add `install` to put it on the phone adb has
       android_build.bat examples\android-ui        -> androidui.apk; the UI widgets (ui*.odin), the soft keyboard, clipboard, a link, rumble
       android_build.bat examples\audio-check       -> audiocheck.apk; the same tones on the phone, "failures 0" on screen (audio_android.odin)
       android_build.bat examples\touch-check       -> touchcheck.apk; every finger (touch.odin): a ring a finger, the pinch
       android_build.bat examples\touch-controls    -> touchcontrols.apk; on-screen stick, d-pad and buttons as pad 0 (ui.odin)
       physics-check (every target) -> Box3D's answers and step times; "check: physics-check, failures 0", and the "ended" numbers the same on every target
       save-check (every target; 3ds_build, vita_build, android_build) -> run it twice: the second says "run 2" (save.odin)
```

**PC and Android share the NRI code.** A file that is NRI or plain Odin is `<name>_nri.odin` with
`#+build windows, linux:android`; what only one OS has is `_windows.odin` or `_android.odin` (with
`#+build linux:android`: `_android` is not a file-name tag). `Backend_State` (backend_nri.odin) embeds each
one's `Platform_State`. In shared untagged files, `when NRI_TARGET` (target.odin) is the PC-and-Android branch.
The Android check needs Odin's stb built once per Odin install (`vendor\stb\src\build_stb_android.bat`).

**`tools/` is for games, `development/` for Matchbox.** `farlite init` and `farlite update` copy all of `tools/` into a game, so only what a
game uses goes there. Test models and what makes them, scripts that check the numbers in a test, and anything else only
Matchbox needs go in `development/`.

**Handheld-only examples.** Five examples read a handheld's own libraries, so `odin check` on PC fails for them and that
is not a breakage: check them on their target instead. A build tag can't skip them on PC (every file excluded gives
"Undefined entry point"). `examples/shader-language` holds only an `.mbs` and has nothing to check.

```
3ds_check.bat examples\render-check         (imports o3dx/ctru; on PC: "Redeclaration of foreign procedure 'socket'")
3ds_check.bat examples\shader-3ds-all
3ds_check.bat examples\shader-3ds-check
vita_check.bat examples\vita-check          (imports vito; on PC: "size_of(IoDevInfo) == 0x18")
vita_check.bat examples\shader-vita-check
```

The `.bat` files run from PowerShell only, as `cmd /c ".\3ds_check.bat
examples\model-check"`, from the repository root:

```
odin check matchbox -no-entry-point
odin test matchbox
odin test tools/mbsc
odin build tools/mbsc -out:tools/mbsc/mbsc.exe
cmd /c ".\3ds_check.bat examples\model-check"      (also examples\handheld-boot, and no argument)
cmd /c ".\vita_check.bat examples\model-check"     (also examples\vita-check, examples\handheld-boot, none)
```

**Generating a shader** after editing an `.mbs` (or mbsc), for `<name>` in
`mesh`, `mesh_lit`, `mesh_vertex_lit`. A test fails when committed generated
files are stale, so regenerate rather than hand-edit:

```
mbsc matchbox/shaders/<name>.mbs -target:pc --emit-hlsl -o:matchbox/shaders/<name>.pc.hlsl
mbsc matchbox/shaders/<name>.mbs -target:pc --emit-reflection -o:matchbox/shaders/<name>.pc.refl
mbsc matchbox/shaders/<name>.pc.hlsl --emit-bytecode -o:matchbox/shaders/<name>
mbsc matchbox/shaders/<name>.mbs -target:vita --emit-cg -o:matchbox/shaders/<name>
mbsc matchbox/shaders/<name>.mbs -target:vita --emit-reflection -o:matchbox/shaders/<name>.vita.refl
mbsc matchbox/shaders/<name>.mbs -target:3ds --emit-pica -o:matchbox/shaders/<name>.3ds
../vito/tools/psp2cgc.exe -profile sce_vp_psp2 -W4 -nocolor -o matchbox/shaders/<name>_v.gxp matchbox/shaders/<name>_v.cg
../vito/tools/psp2cgc.exe -profile sce_fp_psp2 -W4 -nocolor -o matchbox/shaders/<name>_f.gxp matchbox/shaders/<name>_f.cg
```

psp2cgc doesn't reproduce a `.gxp` byte for byte: rebuild one only when its
Cg's program changed.

`--emit-bytecode` compiles the HLSL for NRI's three backends: `.pc.dxil`
(D3D12), `.pc.dxbc` (D3D11) and `.pc.spv` (Vulkan), with Odin's own dxc and
d3dcompiler. Run it after the HLSL changes, and for `skybox.pc.hlsl`, which is
written by hand. It is byte for byte repeatable, and a test fails on stale
bytecode, including after an Odin upgrade brings a new dxc. The engine
`#load`s the bytecode, not the HLSL: a changed `.pc.hlsl` draws nothing new
until this step has run.

**Box3D on the handhelds and Android.** The three build scripts run `tools/build_box3d.ps1` for a game that calls Box3D, and link nothing for
one that does not. It builds Odin's copy of the C source into `native/` (git-ignored), again after an Odin upgrade. Its header says what it
changes so that Odin can call it: without that, positions come back as garbage with no error.

**The MP3 decoder** (`matchbox/mp3/mp3.c`) comes out of Odin's own miniaudio source. The two console builds compile it; for the PC and
Android its libraries are committed, so after editing it run `pwsh -NoProfile -File development/build_mp3.ps1`.

**The NRI libraries** in `matchbox/nri/lib/windows` and `lib/android` are
committed, built from NRI `06ff6f6`, the commit the bindings in `matchbox/nri`
match. Rebuild them only when moving NRI to a new commit, and then the bindings
too: NRI changes its structs without changing its version number.

```
powershell -NoProfile -File development/build_nri.ps1 -Source <nri checkout> -Target windows
powershell -NoProfile -File development/build_nri.ps1 -Source <nri checkout> -Target android
```

**The PC's graphics API.** init tries D3D12, then D3D11; `set_graphics_api`
before init forces one (`.D3D12`, `.D3D11`, `.VULKAN`). The pixel tests run on
D3D12 on WARP; `every_graphics_api_draws_the_same_frame` draws one frame on all
three and compares them.

**Building:** `cmd /c ".\3ds_build.bat examples\<x>"` writes `app.3dsx`;
`cmd /c ".\vita_build.bat examples\<x>"` writes `<TARGET>.vpk`. The 3DS build
needs the untracked `tools/*.exe` (tritex, modelpack) and
`assets/models/test_crate.glb` (git-ignored; `python development/make_test_model.py`
writes it). In a fresh worktree, copy both in, and convert the `.bat` files to
CRLF (the worktree checks them out LF, which cmd can't run). The other tools
(`sheetpack`, `console_deploy` and the rest) are built as `tools/howto.md` says.

**Emulators:**
- Azahar: `Start-Process "C:\Program Files\Azahar\azahar.exe" -ArgumentList "<path>.3dsx"`.
  The 3DS's A is the `A` key, B is `S`; hold ~0.3 s. Prints show on the bottom screen.
- Vita3K: install with `Vita3K.exe -i "<path>.vpk"` (stop it after ~15 s), run
  with `Vita3K.exe -r <TITLE_ID>`. Dismiss its "update available" notice with OK.
  Use build 4397 or later (`C:\Users\King-\Documents\vita3k`): in 4233 (`Documents\windows-latest`) `shutdown` never
  returns on Vulkan, as its sceGxmDestroyContext waits for a thread that is never told to end (#172).
  Cross is `X`.
- PC: `powershell -NoProfile -File development/capture_window.ps1 -exe build/<x>.exe -out shot.png [-keys l]`,
  then read pixels with Python/PIL. **The PC framebuffer is sRGB**; the handhelds are linear.
- Android: the emulator is `C:\Users\King-\other-tools\android\sdk\emulator\emulator.exe -avd matchbox_api35 -gpu host`
  (Android 35, x86_64, runs arm64 apps through ARM translation; `adb root` works, so `/data/tombstones` can be read).
  Its Vulkan has no VK_KHR_push_descriptor, so Matchbox stops at init there (#73); handheld-boot ran before that check.
  The user's phone is over wireless adb (`adb mdns services`, then `adb connect`).
  Its logcat is unreadable, so Matchbox writes `print` and its log to
  `adb shell cat /sdcard/Android/data/org.matchbox.<name>/files/matchbox_log.txt`.

**Reading the prints:**
- **Vita3K** logs `sceClibPrintf` as it is.
- **Citra's command-line build** (`citra.exe`) logs to stderr, but it drops
  `svcOutputDebugString`, which is where `mb.print` goes, unless
  `%APPDATA%\Citra\config\sdl2-config.ini` has
  `log_filter = *:Info Debug.Emulated:Debug`. Set it for the run, then put the
  file back.
- **Azahar's log** loses the game's output when the emulator is killed.
  render-check avoids the log: it prints on the bottom screen and keeps drawing,
  so a screenshot of the Azahar window shows both the scene and the results.
- **Citra is not to be trusted for drawing**: the 2024 nightly hangs on
  `C3D_DrawElements` and ignores vertex uniforms. Its logging notes above still
  hold for print-only checks.
