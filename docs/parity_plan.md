# Plan: feature parity across PC, the 3DS and the Vita

Status: **proposed 2026-11-28**, from the audit of `full-rewrite` at `f5c2e28`. The decisions in section 1 are the
user's. All six (P-D1 to P-D6) were decided on 2026-11-28. The steps in section 3 are proposed, not
ticked.

The goal, in the user's words: *feature parity between all three targets first.* This plan says what that means, where
the code is short of it today, and the order in which to close the gaps.

## Paused 2026-11-29: one target at a time

The user paused this plan after P5, with a new order: **PC first, ironed out, then the 3DS, then the Vita last.** The steps
here were done for both handhelds at once. From now on, each target is finished before the next one starts.

Where it was left:
- **Done and committed:** P0 (`7196dee`), P1 (`7d4ca0d`), P2 (`40326ba`), P3 (`d1e0851`), sprite and text batching on
  the handhelds (`380d9a2`), P4 (`9365ff7`, `ad3c5dd`), and P5 (`75f8141` for the Vita, `8953407` for the 3DS). All of it
  is verified in emulators only.
- **Hardware test not run:** builds HW1 to HW9 were uploaded to both consoles (3DS `sdmc:/3ds`, Vita
  `ux0:downloads/`). The test order and the pass/fail checklist are in `build/hardware/hardware_test_order.md`, and the
  scratch build scripts that made them were in the session's scratchpad. There are no results yet. When the 3DS turn
  comes, rebuild them rather than trust the copies on the console.
- **Waiting on the user:**
  - the PC lit scene is about 38% darker after P4, and nothing was retuned;
  - the Vita's finish decodes with a 2.2 power, not the exact sRGB curve (the error is stated under P5);
  - the Vita's tonemap cost (177 to 313 fragment instructions) needs measuring on hardware;
  - an `intensity` on `mb.Light` would remove the sRGB curve copied into `level/draw.odin`.
- **Not started:** P6 to P11.

## 0. Where things stood at the audit

- **What works on all three:**
  - sprites, animation, text, shapes, render targets and the internal resolution;
  - models, lighting both per pixel and per vertex, cameras, billboards and skinning;
  - game shaders, touch as the mouse, and the bottom screen.
  
  All of it passed on the New 3DS LL and the real Vita during Phase G.
- **Builds and tests (2026-11-28):**
  - `matchbox` checks clean on all three targets.
  - Tests pass: 283 in `matchbox`, 59 in `level`, 13 in `ui`, 142 in `mbsc`.
  - Two problems print during the test runs: a bad free in `destroy_level` (`level.odin:402`) and a leak in mbsc's
    `the_report_says_what_compiles_where`.
- **Recent direction:** since Phase G merged (2026-11-26), about 30 commits have added PC-only features (the Stargate
  requests). The handhelds got stubs, panics, or no declaration at all.

## 1. Decisions to make first (the user's)

**P-D1. Which rule holds: "done on all three" or "PC-only is allowed".**
- `render_plan.md` says: "every later step is 'done' only when it works on all three".
- `light.odin` records the opposite (2026-11-25): "Matchbox need not target all three".
- **Decided 2026-11-28: done on all three.** A PC-only feature is allowed only when the hardware cannot do it (section 4
  lists those). It must be named as PC-only in its doc comment and in `docs/api.md`. This replaces the 2026-11-25 note
  in `light.odin`, which should be reworded when that file is next touched.

**P-D2. What a target does when it cannot do a feature.** Today there are three behaviours:
- it silently does nothing (clip, 3D lines, fog);
- it panics (skybox);
- the name is not declared, so the game fails to compile (`load_*_checked`, `uses`, retargeting, `get_asset_names`,
  `create_line_mesh`, `calculate_screen_position_from_window_pixels`).

A game cannot tell from the API which one it will hit. **Decided 2026-11-28, as follows:**
- **Everything public is declared on every target.** A game written against the API always compiles.
- **A real gap logs once and does the nearest thing.** For example, an area light becomes a point light. The first call
  writes one warning through the logger (3DS: the bottom screen; Vita: `matchbox.log`), so the gap is visible.
  Nothing is skipped silently.
- **Panic only where carrying on would be worse than stopping.** None of today's gaps qualify.
- **The "PC only" choice of `MAX_PC_LIGHTS` stays as it is.** It is a name that exists only on PC, used on purpose: a
  game that uses it has chosen PC-only in its own code.

**P-D3. Colour space.**
- PC draws into an sRGB swapchain and treats `[4]f32` colours as linear.
- The handhelds write colours straight out.
- Since `f5c2e28`, textures match on all three. Flat colours, tints, the clear colour and lit results do not. Measured:
  a 0.5 grey is 188 on PC and 128 on the handhelds.

The options:
- (a) **Colours in the API are sRGB, like a picture.**
  - PC decodes them to linear before using them: the clear colour, tints, vertex colours and light colours.
  - The handhelds keep doing what they do.
  - What a game writes then looks the same everywhere.
  - PC lighting stays physically right.
- (b) **PC gives up the sRGB swapchain.** The targets match, but PC's lighting is in gamma space like the handhelds'.
  This undoes `f5c2e28`.
- (c) **Accept the difference** and document it.

**Decided 2026-11-28: (a).**

**Decided 2026-11-29, what (a) means for colours that come from files:**
- **Stargate levels: read as sRGB, the same as the API.** PC then matches the handhelds.
  - The fields are `Level_Settings.background`, `Sky_Settings.tint`, `Model_Component.tint`, `Light_Component.color`,
    `Level_Ambient.color` and `.ground_color`, `Level_Fog.color`, and `Shape_Component.color`.
  - Existing levels look darker on PC than before. Nothing is migrated.
- **glTF colours: the handhelds encode them to sRGB to match PC.** glTF stores its colours as linear; PC encodes them
  so the draw-time decode gives them back. In progress (another agent, 2026-11-29).
- **A light's `intensity` is applied in linear space.** `level` used to multiply it into the colour before PC decoded
  it, which gave decode(c·i) instead of decode(c)·i. Fixed 2026-11-29 in `level/draw.odin`
  (`calculate_scaled_light_color`): PC decodes, scales and encodes again; the handhelds keep c·i, as before.
  `mb.Light` has no intensity of its own, and adding one is a public API change, so it was not made.

**P-D4. Text.**
- The handhelds ignore the TTF passed to `create_font` and use the console's system font (decided 2026-11-22).
- So `calculate_text_size`, `wrap_text` and every layout built on them give different numbers on each target.

The options:
- (a) Keep native text and document the difference.
- (b) Bake the game's TTF on the handhelds as well, through the shared atlas path PC uses, and keep the system font as
  an opt-in.
  - `stb_truetype` is one C file. It would be compiled with the console toolchains the way `vito/vorbis` already
    compiles `stb_vorbis.c` for the Vita.
  - Only `bake_font_atlas` changes per target; layout and drawing are shared already.
  - The atlas holds 95 ASCII glyphs, so memory is small even on the 3DS.

**Decided 2026-11-28: neither, for now.**
- Matchbox will get its own font parser, written by hand by the user. Work on it starts once the rendering API is
  stable.
- Until then, native text stays as it is, and the layout difference between targets is a known, documented gap.
- This plan does not touch the font code. Option (b) is kept above only as a record.
- A game that needs the same layout on all three should, for now, leave room for text to wrap differently, and check
  its menus on each target.

**P-D5. Audio. Decided 2026-11-28: as written below.**
- It is stubbed on all three targets, which is parity at zero.
- It is the user's to write (README, handoff rule 6).
- This plan does not touch it. It only notes that "a game on all three" is not possible without it.

**P-D6. The two packages beside `matchbox`.**
- `matchbox/level` should load on all three.
- `matchbox/ui` is PC-only today (`#+build windows`). **The user asked on 2026-11-28 whether it can be on all three.**
  - Measured: with the build tags removed, it compiles for both handhelds with one error. `MAX_TEXT_INPUT` is declared
    on PC only.
  - The real work is making it usable there, not making it build: step P11.
- **Decided 2026-11-28: both `level` and `ui` work on all three targets.**
- **Level data is made by Stargate, an external tool that runs on PC only.** The targets only read it. Creating and
  saving levels is Stargate's job, not the game's, so `save_level` is PC-only by design rather than a parity gap. It is
  declared PC-only per P-D1.

## 2. The gaps

Each gap has a proposed step number (section 3). "Hardware can" is what the GPU or SDK offers, checked against the
bindings already in `matchbox/o3dx` and `matchbox/vito`.

| Gap | PC | 3DS / Vita today | Hardware can | Step |
|---|---|---|---|---|
| `matchbox/level` loads | yes | **does not compile** (calls `load_model_checked` and `load_skybox_*_checked`, reads `Skybox.texture`, imports `core:os`) | yes | P1 |
| Names declared on every target | yes | 8 public procs missing | n/a | P1 |
| Clipping (`clip_start`) | scissor | does nothing | yes: `C3D_SetScissor` (`o3dx/c3d/base.odin:47`) and `sceGxmSetRegionClip` (`vito/sce/gxm.odin:1503`) | P2 |
| 3D lines (`render_line_3d`, `render_grid`, `render_bounds_wires`) | yes | draw nothing | yes: as thin quads, the way `render_line` draws already | P3 |
| Colour space | sRGB | straight out | see P-D3 | P4 |
| Fog | yes | ignored | 3DS: hardware fog (`C3D_FogGasMode`, `FogLut_Exp`, bound). Vita: in `mesh.mbs` | P5 |
| Hemisphere ambient | yes | ignored | Vita: yes, in shader code. 3DS: per vertex in the vertex shader; per pixel maybe not (the light unit has one ambient) | P5 |
| Exposure, tonemap | yes | ignored | Vita: yes. 3DS: exposure as a scale on the lit colour; tonemap probably not | P5 |
| Skybox | yes | panics | yes: cube textures on both (`C3D_TexInitWithParams` with a `C3D_TexCube`, `sceGxmTextureInitCube`) | P6 |
| `load_*_checked` loaders | yes | not declared | yes: the same loaders, returning `ok` instead of panicking | P1 |
| `get_asset_names` | yes | not declared | 3DS: romfs can be listed. Vita: `sceIoDopen` | P7 |
| `uses(Block_Kind)` | yes | not declared | yes: the handhelds read `.refl` for game shaders already | P7 |
| `create_line_mesh` | yes | not declared | after P3 | P3 |
| `calculate_screen_position_from_window_pixels` | yes | not declared | yes (window = screen) | P1 |
| Retargeting (`map_humanoid_bones`, ...) | runtime | not declared | CPU work, so it could run, but slowly; better at build time | P8 |
| Shadows | one sun or spot | none | Vita: a depth render target and a comparison, if the cost is acceptable. 3DS: shadow textures exist (`GPU_TEXFACE` shadow mode) but are hard | section 4 |
| Area lights | yes | point light | not on the 3DS's light unit; the Vita could in shader code | section 4 |
| MSAA | yes | 1 sample | Vita: 4x MSAA in GXM (V8, deferred). 3DS: no | section 4 |
| Lights / joints / layers | 64 / 256 / 4 | 8 / 22 or 64 / 2 | the limits are real | section 4 |
| Text | the TTF | the system font | the user's own font parser, later (P-D4) | — |
| Audio | stub | stub | see P-D5 | — |

## 3. Proposed steps, in order

Each step is done when:
- it checks clean on all three;
- the PC tests pass;
- it is measured in Azahar and Vita3K, not looked at (an example's printed probes, the way `render-check` does it);
- it waits for a hardware pass by the user.

Hardware builds follow the existing rules: a unique file name and title for each build, and a go-ahead before
`console_deploy`.

### P0. Fix what the audit found broken (small, no API change)
- The bad free in `destroy_level` (`level.odin:402`), seen in the `level` test log.
- The mbsc test leak in `the_report_says_what_compiles_where`.
- The HLSL "potentially uninitialized" warnings in the generated lit shaders (`mbs_light_sample`, `l`). mbsc should
  write code that has none.

### P1. Every public name on every target; `level` loads on the handhelds
- **Declare the missing names on the 3DS and the Vita:**
  - `load_texture_checked`, `load_model_checked`, `load_skybox_panorama_checked` and `load_skybox_cubemap_checked`, as
    real loaders that return `ok` instead of panicking;
  - `calculate_screen_position_from_window_pixels`;
  - `uses`, `get_asset_names` and `create_line_mesh` (filled in properly by P3 and P7; until then they follow P-D2).
- **`level` reads its file through Matchbox, not `core:os`.**
  - Add a public file read that works on every target. It would be one name over what the handhelds already have
    internally (`read_file_bytes`).
  - `load_level` uses it. `save_level` stays PC-only (Stargate writes levels; the targets only read them, P-D6).
- **The handheld builds pack level files.** `3ds_build.bat` and `vita_build.bat` copy images, audio and models today,
  and nothing else. Level files need the same treatment, with the same target-folder-first order.
- **The paths inside a level resolve through `get_asset`,** so a level made on PC finds the 3DS's own copy of a model.
  This means `assets/3ds/models` and the 3DS-packed size. Stargate writes paths like `assets/models/x.glb`, and
  `level` already strips that prefix before loading.
- **`level/sky.odin` stops reading `Skybox.texture`**, which is a PC backend field. Instead, a shared `is_skybox_loaded`,
  or the `ok` from the loader.
- **Add `odin check matchbox/level` for both handhelds** to "Check everything" in the handoff.
- Done when: `level` checks on all three, and a level with models loads and draws in Azahar and Vita3K.

### P2. Clipping on the handhelds
- `clip_start` / `clip_end` set the GPU scissor. The 3DS's screens are rotated, so the rectangle is turned the way
  `render_3ds` already turns the viewport.
- The nested clip stack (`MAX_CLIP_DEPTH`) and `get_clip_rectangle` are shared code already. Only the backend call is
  missing.
- Done when: an example draws a clipped rectangle on each target, and the framebuffer probes show the pixels outside
  the clip untouched.

### P3. 3D lines on the handhelds
- `render_line_3d`, `render_grid` and `render_bounds_wires` draw camera-facing quads one pixel wide. That is the
  nearest thing to PC's line list, and it needs no new shader.
- `create_line_mesh` builds the same quads.
- Watch the 3DS command-buffer limit ("a few hundred draws in one frame"): a grid must be one draw, not one per line.
- Done when: `render_grid` draws in both emulators as one draw call, measured by a draw counter rather than read off a
  screenshot.

### P4. One colour space (after P-D3) -- done (`9365ff7`)
- **If (a):** the PC backend converts every colour the game passes from sRGB to linear: the clear colour, tints,
  vertex colours, light colours, ambient and fog.
- **Test:** a 0.5 grey clear and a 0.5 tinted white rectangle read 128 on all three (`read_window_pixels` on PC,
  `render-check` probes on the 3DS and the Vita).
- **The lit scene needs a second look on PC:** lights were tuned by eye in gamma space and will look different.
- **Measured (2026-11-29):**
  - A 0.5 grey reads 128 on PC and in Azahar, and 127 in Vita3K.
  - The model-check lit scene on PC went from 152 to 94 average brightness. It was not retuned; the user judges the
    look.
- **Follow-ups:** level files and glTF colours, and the light intensity fix, are under P-D3 (decided 2026-11-29).

### P5. Fog and the rest of the lighting finish on the handhelds
- **Vita:** fog, hemisphere ambient and exposure go into `mesh.mbs` for the Vita, as on PC (`light_finish`).
  Tonemap too, if the cost is acceptable at ~30 fps per-pixel (measured on hardware, not guessed).
- **3DS:**
  - fog through the hardware fog unit (`C3D_FogGasMode` and `FogLut_Exp`, a LUT built from `Fog_Settings`);
  - exposure as a scale on the lit colour;
  - hemisphere ambient per vertex only.
  
  What the 3DS cannot do logs once, per P-D2.
- Done when: the same fogged scene drawn on all three gives fog values at known depths within a stated tolerance,
  checked against an f64 model the way per-vertex lighting was.
- **3DS, measured 2026-11-29 (Azahar):**
  - fog through the fog unit on a w-buffered depth even in distance; exposure a TexEnv stage; the hemisphere per vertex in the PICA program, its middle per pixel;
  - fog-check's 22 probes are within 2/255 of the 3DS's f64 model; against PC they differ where the 3DS cannot follow (fog by depth and blended as written, up to ~11/255; the per-pixel hemisphere);
  - tonemaps clamp, and fog and the per-pixel hemisphere warn once (P-D2).

### P6. Skybox on the handhelds
- **Cube map** on both: the 3DS through `C3D_TexCube`, the Vita through `sceGxmTextureInitCube`. A panorama is turned
  into a cube at build time on the 3DS, where texture size is tight.
- **Size limits:** a 3DS face is at most 1024x1024 and wants to be far less. The build packs a smaller copy into
  `assets/3ds/` the way models are packed.
- **Shaders:** a sky shader per target from mbsc (`skybox.mbs` has only a PC output today: `skybox.pc.hlsl`).
- **The CLAUDE.md note that a cube map is sampled left-handed** must hold on each target. Check it with the numpy
  method used for PC.
- Done when: `examples/skybox-check` runs on all three and the face-colour probes match.

### P7. `get_asset_names` and `uses` on the handhelds
- `get_asset_names` lists romfs on the 3DS and `app0:` on the Vita, with the same target-folder-then-shared order PC
  uses.
- `uses` answers from the `.refl` the handhelds already read for game shaders.

### P8. Retargeting off the hardware (proposal, needs the user's view)
- Runtime retargeting on a 3DS is CPU-heavy. Proposal: run the same code in a build tool (next to `modelpack`), which
  writes retargeted clips into the model file the handhelds already load.
- The runtime names would then exist on PC only as a declared PC-only feature (P-D1), and the handhelds would get the
  result through the asset pipeline.

### P9. Doc sweep (after the decisions, so it is written once)
- **`CLAUDE.md`:**
  - fix the camera example (`walk_first_person_camera`, `yaw`, `delta_time`);
  - remove the `cheatsheet.md` / `gen_cheatsheet.py` instructions, or bring the generator over from `main`;
  - write down P-D1 and P-D2 as house rules.
- **`CLAUDE.md`, "Building and checking `full-rewrite`"** (the check list moved there from `docs/next_session_handoff.md`
  on 2026-11-29, as it was):
  - the test counts;
  - `-vet` (clean now).
  The handoff's other items here (the Vita line, the closed items, the commit rule) went with it: it is now written
  fresh for each session. `docs/g2_remaining_work.md` was removed the same day, G2 being done, so its "Nothing of L5
  has run on hardware yet" no longer disagrees with anything.
- **`README.md`:**
  - the Vita is a target;
  - the shader language exists;
  - D3D11, not SDL3_GPU.
- **`shared_api.md`:** the shader language status and `build.bat`.
- **`fixes.md`:** logging and handheld game shaders look done. The user marks them.
- **`docs/api.md`:** every PC-only name marked as PC-only, and nothing listed as a handheld stub that is not declared
  there.

### P11. `matchbox/ui` on the handhelds (decided, P-D6; after P2)
- **Build:** remove `#+build windows`, and declare `MAX_TEXT_INPUT` on the handhelds.
- **Clipping:** scroll views, dropdowns and text fields clip their contents, so this needs P2 first.
- **Touch as the pointer:** the touch screen already answers as the mouse. What touch can't do:
  - there is no hover, so hover colours never show and `hover_dwell` never fires;
  - there is no wheel, so scroll views need drag-to-scroll;
  - one finger, one button, so context menus need a long press.
- **Text entry:** a focused text field opens the console's keyboard. On the 3DS that is `swkbd` (bound in
  `o3dx/ctru/swkbd.odin`). On the Vita it is the IME dialog (bound in `vito/sce/ime_dialog.odin`). The result arrives
  through `get_typed_text`, so widgets don't change.
- **Buttons:** the d-pad and face buttons move focus and confirm, for screens without touch. The Vita's front panel
  does have touch, but games often expect buttons.
- **Screen size:** the 3DS touch screen is the bottom screen at 320x240, so the UI draws in the bottom-screen pass
  there. The default style sizes need a look at that size.
- **Done when:** `examples/ui-check` runs in Azahar and Vita3K, driven by synthetic touch and button input, with its
  checks printed.

### P10. House-style follow-ups found by the audit (the user's to rename, per "API shape is the user's")
- **Begin/end pairs are written three ways:**
  - `camera_start` / `render_target_start` / `screen_start` / `clip_start` / `bottom_screen_start`;
  - `begin_clip` / `begin_scroll` / `begin_frame` (`ui`);
  - `modal_begin`.
  
  One verb and one order.
- **Other names:**
  - `camera_follow`, `camera_set_pixel_scale` and `animation_range` put the thing first;
  - `uses` returns a `bool` and so wants `is_`;
  - `collider_desc` / `Collider_Desc` in `level` has no verb and is shorthand;
  - `centre` in `calculate_ray_sphere` against `center` everywhere else.
- **The `destroy` group** lacks `destroy_animator`. `destroy_render_target` and `destroy_animator` take a pointer, the
  rest a value.
- **Settings held as loose constants:**
  - in `ui`: `MODAL_DIM`, `SCROLLBAR_*`, `TEXT_FIELD_*`, `STATUS_COLOR`, and its own `WHITE` and `BLACK`;
  - in `level`: `MISSING_MODEL_COLOR`, `MODEL_PATH_PREFIX`, `SKY_PATH_PREFIX`;
  - `RETARGET_TUNING`.

## 4. Differences proposed to stay (PC-only, declared as such)

These are hardware limits, not unfinished work. Each is named PC-only in `docs/api.md`. Each does the nearest thing on
the handhelds and logs once (P-D2).

- **Shadows:**
  - the 3DS draws none;
  - the Vita is an open question, worth a cost measurement on hardware before deciding.
- **Area lights:** they become point lights on the 3DS. The Vita could do them in shader code if the per-pixel budget
  allows.
- **MSAA:**
  - the 3DS has none;
  - the Vita waits on V8 (deferred).
- **Light, joint and layer limits.** These are real hardware limits.
  - Proposal: a game that passes more lights than a target allows gets a log line and the nearest lights kept, not a
    stop at `set_lights`' check.
  - The joint limit is a build-time check in `modelpack`, so a model that cannot draw on the 3DS fails its build, not
    its run.
- **Writing level files** (`save_level`): Stargate's job, on PC (P-D6).
- **Desktop input** (keys, wheel, cursors, clipboard, file drop, display scale, window size): declared everywhere and
  inert on the handhelds. That is already the case and already documented.

## 5. Keeping parity once it is reached

- **A new public procedure lands for all three in the same change, or it is a declared PC-only name (section 4) with
  its handheld fallback.** It is never a missing name.
- **"Check everything" in the handoff gains:**
  - `matchbox/level` on both handhelds;
  - every example on all three. An example meant for one target says so in its first comment line, and the check
    skips it by that line rather than by memory.
- **A parity table like section 2 lives in `docs/api.md`**, beside each name, so drift shows where the API is read.
