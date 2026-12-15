# PC backend: D3D11 to NRI (plan)

Written 2026-12-07. Status: **N0–N7 done 2026-12-07.** What is left is tracked in Billet: #14 (Intel GPU), #15 (a skinned model on NRI), #17 (ray tracing), #21 (Android).

Rollback point: the tag `d3d11-backend` and the branch `d3d11-backend-snapshot` (both commit `38b9ddf`) are `full-rewrite` with the
D3D11 backend complete, before any port work. `git checkout d3d11-backend -- matchbox/` brings the old files back into a working tree.

Why: ray tracing (D3D11 can't do it) and Android (NRI's Vulkan backend). Order agreed 2026-12-07: PC is finished on NRI before
the 3DS and the Vita are touched again, and Android comes after PC. Plain Vulkan was ruled out: a friend's Intel GPU and past Vulkan
shader-extension trouble mean NRI's ability to switch between D3D12, Vulkan and D3D11 is the point.

Evidence so far: `../nri-testing/android` (NRI device and a swapchain triangle on the test phone, from Odin, with dxc's SPIR-V and with
shokado's). The 2026-12-06 static-link check: NRI v192 links into Odin with only system DLLs, and makes D3D11, D3D12 and Vulkan devices.

## What this branch has now

The PC backend is immediate-mode D3D11: one device context, state objects made once, constant buffers rewritten before every draw,
HLSL compiled at start-up by `d3d_compiler` (`vs_5_0` / `ps_5_0`). The rest of the PC code (window, Win32 input, GameInput, audio,
assets) has no D3D11 in it and is out of scope.

| File | Lines | What uses D3D11 |
|---|---|---|
| `render_windows.odin` | 857 | meshes (immutable buffers), the per-draw path (`render_item`), state objects, constant buffers, frame start and end, swapchain resize, `set_window_samples`, runtime HLSL compile, pipelines and input layouts, `camera_start` / `camera_end` |
| `skybox_windows.odin` | 297 | cubemap and panorama textures, its own hand-written `skybox.pc.hlsl` (three entry points), its draw |
| `render_target_windows.odin` | 213 | targets with optional MSAA, `ResolveSubresource`, viewports, read-back through a staging texture (`read_render_target_pixels`, `read_window_pixels`) |
| `window_windows.odin` | 266 | device and swapchain creation in `init` (the rest is Win32) |
| `backend_windows.odin` | 163 | `Backend_State`'s D3D11 fields, `Backend_Render_Target`, `Backend_Texture` |
| `shadow_windows.odin` | 158 | the shadow map texture and pass |
| `texture_windows.odin` | 149 | texture upload and views |
| `shader_windows.odin` | 198 | game shaders: reads `<name>.pc.hlsl` + `.pc.refl` at run time and compiles them |
| `reflection_windows.odin` | 421 | parses `.pc.refl`; only `dxgi.FORMAT` in `Vertex_Attribute` ties it to D3D |
| `clip_windows.odin` | 15 | `RSSetScissorRects` |

About 2,700 lines in these files, not all of them D3D11. Tests that make their own D3D11 device on WARP and read pixels back:
`render_target_windows_test.odin` (33), `screen_pass_windows_test.odin` (29), `shader_windows_test.odin` (25), `skybox_windows_test.odin` (14),
and mbsc's `gpu_windows_test.odin`, `hlsl_compile_windows_test.odin`, `reflection_d3d_windows_test.odin`, `cg_finish_windows_test.odin`.

Shaders: mbsc writes `mesh`, `mesh_lit`, `mesh_vertex_lit`, `mesh_skinned`, `mesh_skinned_lit` as `.pc.hlsl` + `.pc.refl`; `skybox.pc.hlsl`
is hand-written. The engine `#load`s the HLSL and compiles it at `init`. Game shaders (`optional/shaders`, a game's `assets/shaders`) are
the same two files, compiled by `load_shader`.

## What changes in kind, not just in name

D3D11 hides five things NRI makes the engine do. These are where the work and the bugs are, not the call-for-call translation.

1. **Frames in flight.** D3D11 lets the CPU overwrite a constant buffer the GPU is still reading. With NRI, everything written per frame
   (constants, the skin palette, the lights block) needs one copy per queued frame, and a fence before it is reused.
2. **Per-draw constants.** `render_item` rewrites `Render_Constants` before every draw. In NRI that becomes one upload buffer per frame,
   written front to back, with each draw binding its slice by offset (a dynamic constant buffer), or root constants for the small part.
3. **Pipeline objects.** D3D11 mixes shaders, input layout, depth, blend, cull and topology freely at draw time. NRI bakes them into one
   pipeline, so `set_render_state`'s choices, line versus triangle, the target's formats and its sample count become a key into a pipeline
   cache, built on first use.
4. **Barriers and layouts.** Render targets, the shadow map and the swapchain move between "drawn into" and "read" states explicitly. Every
   `bind_render_target` / `unbind_render_target`, shadow pass and present needs the right barrier.
5. **Shaders compiled ahead of time.** NRI takes bytecode: DXIL for D3D12, SPIR-V for Vulkan, DXBC for its D3D11 backend. Nothing compiles
   HLSL at run time any more (see decision 3).

Smaller ones: the swapchain can't be multisampled in D3D12 or Vulkan, so `set_window_samples` draws into an MSAA target and resolves it
before present. The swapchain is `UNORM` (this branch's is `B8G8R8A8_UNORM_SRGB`), so the sRGB encode moves (decision 5). NRI flips Y on
Vulkan by default (`Viewport.originBottomLeft = false` gives a negative-height viewport), so the D3D conventions and `GL_TO_D3D_DEPTH` hold
on every NRI backend; check it rather than trust it (N2).

## Decisions (the user's)

1. **Default graphics API on Windows. Decided:** D3D12 by default, D3D11 when D3D12 can't start. Vulkan is not in the automatic order:
   a game asks for it. Asking needs a public setting, which is an API change: shown for approval before it lands.
2. **How NRI is vendored. Decided:** the bindings go under `matchbox/nri/` (as `o3dx` and `vito` are). They are the NRI-Odin bindings we
   have now (v192, generated against NRI commit `06ff6f6`); no newer NRI is chased. The static libraries are built from that same commit
   by a script (Windows x64, and Android arm64 with the NDK) and committed. NRI changes structs without bumping v192, so a later update
   means regenerating the bindings and rebuilding the libraries together.
3. **Shader bytecode: ahead of time or at run time. Decided:** ahead of time, committed. mbsc stays the shader compiler for this port;
   shokado is a separate question. mbsc keeps writing HLSL, a build step runs dxc (DXIL and SPIR-V) and `d3d_compiler` (DXBC), and the
   blobs are committed next to the `.pc.hlsl`, with the same "stale generated file fails a test" rule. Turned down: compiling at start-up
   with `dxcompiler.dll` (a ~20 MB DLL per game, start-up time, errors on the player's machine, and Android would still need
   precompiled SPIR-V); compiling at build time without committing (every build needs a script and dxc installed); mbsc writing
   bytecode itself (a compiler project of its own).
4. **Game shaders. Decided:** `load_shader` reads precompiled files (`<name>.pc.dxil`, `.pc.dxbc` for the D3D11 fallback, `.pc.spv` for
   Vulkan) beside `.pc.refl`, and mbsc writes them. No change to `load_shader`'s signature.
5. **sRGB and MSAA. Decided:** every frame is drawn into a frame target the engine owns, `RGBA8_SRGB`, with a depth buffer at the
   same sample count. It is multisampled when `set_window_samples` asks; MSAA stays, with `set_window_samples` and
   `Render_Target_Settings.samples` unchanged. At `render_end` a multisampled frame is resolved (the hardware averages sRGB in linear,
   as D3D11 does today), then one final pass copies it to the swapchain: RGBA to BGRA, the screen size, and internal resolution's
   upscale, so MSAA on or off and internal resolution on or off share one path.
   - Why 8-bit sRGB: it is what the PC draws into today (linear blending, a clamp and an sRGB rounding after every draw), so the look
     and the pixel tests' numbers stay the same. `RGBA16F` would look the same but shift test values by about one step in places.
   - The format is one setting, not spread through the code: HDR, bloom and post effects later switch it to `RGBA16F` and move the
     tonemap into the final pass. With HDR and MSAA together the tonemap then has to come before the resolve, or bright edges stay
     jagged.
   - Turned down: an sRGB view straight onto the swapchain (no extra copy, but it depends on Vulkan's mutable swapchain format through
     NRI, and MSAA would still need its own target, so two paths); the sRGB encode in every shader (blending in gamma space looks wrong
     and changes every generated shader).
   - Later, not in this port: when ray tracing is designed, decide whether MSAA stays alongside it or TAA replaces it (TAA also gives
     temporal upscaling, tied to the render-resolution work). Keeping MSAA now does not block either: a game is at 1 sample unless it
     asks.
6. **Keep a D3D11 path. Decided:** yes, through NRI's D3D11 backend, as the fallback in decision 1. It needs DXBC and has no ray tracing,
   so a game on it draws without ray-traced effects.
7. **Tests without a GPU. Decided:** the WARP tests run through NRI's D3D12 backend on the WARP adapter, if NRI can be pointed at it (N0
   checks this); otherwise they stay on a small D3D11 path that only the tests use.

## Phases

Each phase ends with the PC check list from CLAUDE.md passing, and leaves the PC drawing. Nothing on the 3DS or the Vita changes, but
`3ds_check.bat` and `vita_check.bat` run at the end of every phase anyway, since shared files move.

### N0: groundwork, no engine change

- Capture the reference images: every PC example (`examples/*-check`, `shia-test`, the root demo) through `tools/capture_window.ps1` on
  D3D11, kept outside the repository. N7 compares against them.
- Vendor NRI (decision 2): copy the NRI-Odin bindings into `matchbox/nri/`, build the static libraries from NRI `06ff6f6` with a script
  (Windows x64; Android arm64 is the same script with the NDK), place them beside the bindings.
- A spike outside `matchbox/`: an NRI device, a swapchain on a Win32 window and the triangle, on D3D12, Vulkan and D3D11, on this PC.
  Confirms the window handle path, the Y flip on Vulkan, and whether NRI's adapter list has WARP (decision 7).
- Done when: the spike draws on all three APIs and the bindings compile with `odin check`.

**Done 2026-12-07.**
- **Bindings and libraries.** The bindings are in `matchbox/nri/`, their `foreign import` blocks marked `MATCHBOX PATCH`. The libraries
  are in `matchbox/nri/lib/windows` and `lib/android`, from `tools/build_nri.ps1`. The build leaves out AGS, NVAPI and the Agility
  SDK, since each would be a DLL or a download a game has to ship, and uses the static CRT. `odin check` passes for Windows and for
  Android.
- **Spike.** It lives outside the repository, in `nri-testing/windows`. It draws on D3D12, D3D11 and Vulkan with no NRI validation
  messages, and the captured pixels agree on all three: NRI's Vulkan flip gives D3D's orientation.
  - Vulkan: the Vulkan SDK's layer here (1.4.321) is older than the driver and calls its newer structures errors. Update the SDK
    before relying on Vulkan API validation.
  - D3D11: the swapchain reports 1 texture, not 3.
  - Every swapchain is `RGBA8_UNORM`, so decision 5's final pass writes to UNORM.
- **WARP (decision 7).** NRI's adapter list includes WARP as `Architecture.SOFTWARE`, and the spike draws on it through D3D12, so the
  tests can go through NRI. The D3D11 backend also runs on WARP, emulating deferred contexts.
- **References.** These are in `nri-testing/d3d11-reference` (18 images plus msaa-check's printout; its README lists what is missing,
  and why).
  - animation-check is missing: it needs `test_arm.glb`, which no checkout has.
  - skybox-check's image was copied from the screen, because PrintWindow returns black for that window.

### N1: shader bytecode

- mbsc: a `--emit-bytecode` step (or a script around it) that runs dxc for DXIL (`-T vs_6_0`, `ps_6_0`) and SPIR-V (`-spirv`, with
  `-fvk-*-shift` matching NRI's `VKBindingOffsets`), and `d3d_compiler` for DXBC. Low shader models on purpose: the newest the
  friend's GPU and old drivers can run.
- Check the HLSL mbsc writes compiles under dxc (it has only been fed to `d3d_compiler`): the `cbuffer` layouts, `register` spaces and
  semantics. Fix the generator, not the output.
- `skybox.pc.hlsl` goes through the same step.
- Commit the bytecode for the five built-in shaders, the skybox and `optional/shaders`, and extend the staleness test to cover it.
- Done when: the staleness test passes, and the existing WARP tests still pass on D3D11 (nothing in the engine has moved yet).

**Done 2026-12-07.**
- **The command.** `mbsc <name>.pc.hlsl --emit-bytecode -o:<name>` writes `<name>.pc.dxil`, `.pc.dxbc` and `.pc.spv`. It also
  takes a `.mbs` with `-target:pc`. The code is in `tools/mbsc/bytecode*.odin`, with the file format described at the top of
  `bytecode.odin`.
- **The file.** Each file is a small container ("MBBC") holding every entry point. Entry points are the functions named `vertex_*`
  and `fragment_*`, which is how the skybox's three fit in one file.
- **The compilers.** DXIL and SPIR-V come from the dxc Odin ships in `vendor/directx/dxc`. It is loaded at run time, so no DLL
  has to sit beside mbsc or its test binaries, and `dxil.dll` is loaded first so the DXIL is signed. DXBC comes from
  d3dcompiler, with the engine's current flags.
  - Turned down: the Windows SDK's and the Vulkan SDK's `dxc.exe`, which mean two installs and two versions, and only the
    Vulkan SDK's writes SPIR-V.
- **What was checked.**
  - Every committed `.pc.hlsl` compiles under dxc with no generator change. That is 20 shaders: the five built-in ones, the
    skybox and the optional ones, including psx.
  - Compiling twice gives identical bytes, every DXIL entry is signed, and every SPIR-V entry passes `spirv-val` for Vulkan 1.2.
- **SPIR-V bindings.** Registers move by s +100, t +200, b +300, u +400, the numbers NRI's ShaderMake uses. The file records
  them, and **N2 must set `VKBindingOffsets` to the same numbers.** `-fvk-use-dx-layout` keeps D3D's cbuffer packing, so the
  `.pc.refl` offsets still hold.
- **Tests.** `the_committed_bytecode_is_what_mbsc_writes_now` reads both shader folders with `#load_directory`, so a shader
  committed without bytecode fails too. A new Odin bringing a new dxc fails it until the bytecode is rebuilt.
- **Builds.** `build_shaders.bat` and CLAUDE.md's shader commands now include the step.
- **Still to do.** `matchbox/optional/shaders/README.md` still says to copy `.pc.hlsl`; change it when `load_shader` switches (N4).

### N2: device, swapchain, frame loop

- `Backend_State`: the D3D11 fields go, NRI's come in (device, interfaces, queue, swapchain, per-frame command allocators and buffers,
  the frame fence, the frame colour and depth targets from decision 5).
- `init` creates a D3D12 device, falls back to D3D11, and logs which API it got (decision 1); Vulkan only when asked for. `render_start` / `render_end` become acquire, record,
  submit, present. Window resize and `set_window_samples` rebuild the swapchain and the frame targets.
- `clear_background` and an empty frame only. No meshes yet.
- Done when: every API shows the clear colour, survives resize and minimise, and `set_window_samples` changes nothing visible yet.

**Done 2026-12-07, with one change of approach.** Removing the D3D11 fields here, as written above, would have left the PC
able only to clear until N4, against "each phase leaves the PC drawing". So NRI is built beside D3D11 instead:
- **The switch.** `-define:MATCHBOX_NRI=true` builds the NRI path. Without it the PC is D3D11, exactly as before.
  `-define:MATCHBOX_GRAPHICS_API=d3d12|d3d11|vulkan` forced one API, standing in for decision 1's public setting. It was
  replaced on 2026-12-07 by `set_graphics_api(.D3D12 | .D3D11 | .VULKAN)`, called before `init` (`graphics_api.odin`): the
  user's call, so a game can force any API NRI has on Windows. Left alone, D3D12, falling back to D3D11; a forced API that
  will not start stops `init` instead of falling back. `MATCHBOX_NRI` is in `target.odin` and goes in N7, with the D3D11 code.
- **The code.**
  - `gpu_windows.odin` has the device (D3D12, then D3D11, never WARP), the swapchain, two frames in flight and the frame
    target from decision 5: `RGBA8_SRGB` plus `D32_SFLOAT`, multisampled when `set_window_samples` asks, and resolved at the
    end.
  - The last step is a copy rather than a shader pass: the frame target matches the swapchain's size and channel order, and
    sRGB and UNORM of one layout copy as bytes. A shader pass waits for a reason to exist (a tonemap, a different size).
  - `init`, `cleanup`, `render_start`, `render_end`, `set_window_samples` and `clear_background` branch on the switch.
  - NRI's messages go to the game's logger, and in debug builds a validation error stops the program, as D3D11's debug layer did.
- **Checked.** `examples/frame-check` clears to a fixed sRGB {0.2, 0.4, 0.6}. Captured, it reads (51, 102, 153) on D3D11 today
  and on NRI's D3D12, D3D11 and Vulkan.
  - A scripted run on all four: sample counts 4, 8, 2, 1, 4, then four resizes with 4× on, then minimise, restore and Escape.
    Every build survives and quits cleanly, NRI logs nothing above INFO, and the window is filled at its new size.
- **Found on the way.**
  - D3D11 today spins while minimised: 3.5 s of CPU in 2 s. The NRI path sleeps instead.
  - With `-debug`, building against the NRI libraries prints a "Fatal Exception 0xc000001d" from the step that turns the PDB
    into `.rdi` debug info. The `.exe` is written and runs; only that converter crashes.
- **Not done yet.** Render targets and internal resolution stop with a message on the NRI path until N5, and `read_window_pixels`
  until then too. Anything that draws a mesh needs N3 and N4.

### N3: resources

- Meshes: device-local vertex and index buffers through `UploadData`. Textures: `load_texture`, `create_texture_from_pixels`, the white
  texture, samplers per `Filter_Mode`. `Backend_Texture` holds an NRI texture and descriptor.
- Per-frame upload memory for constants (point 2 above), sized from the queue's high-water mark and grown between frames.
- Done when: the unit tests that build meshes and textures pass, and nothing leaks across 1,000 create/destroy cycles under NRI's
  validation.

**Done 2026-12-07.**
- **The code.** `gpu_resource_windows.odin`, called by `create_mesh`, `create_texture_from_pixels` (so `load_texture`),
  `destroy_mesh` and `destroy_texture` under the switch. `Mesh` and `Backend_Texture` hold NRI handles beside the D3D11 ones
  until N7.
  - Buffers and textures are placed with no memory given, so NRI places them through VMA on D3D12 and Vulkan and makes them
    committed on D3D11. Data goes up through `UploadData`, which waits.
  - Destroying is deferred: an object a frame in flight may use is retired with the fence value that frame signals, and
    released at a later frame's start. With no frame in flight it goes at once.
  - Upload memory: one chunk list per frame in flight, in `HOST_UPLOAD`, aligned to `constantBufferOffset`. A full chunk adds
    another (at least `gpu_settings.upload_chunk_size`, 256 KB); the slot's next frame merges them into one. Chunks are mapped
    from the first write until submit, because D3D11 has no persistent mapping. Nothing writes constants until N4.
  - Samplers per `Filter_Mode` (clamped) and the white texture are made with the device. The built-in meshes moved out of
    the D3D11 setup into `create_built_in_meshes`, which both paths call.
- **Checked.** `gpu_resource_windows_test.odin`, five tests on D3D12/WARP with NRI's validation on, in the default build:
  - A mesh's vertex and index buffers and a 3 × 2 texture are read back from the GPU and match byte for byte.
  - Upload memory gives aligned offsets, grows to two chunks, and resets to one of twice the size.
  - 1,000 mesh-and-texture cycles leave `QueryVideoMemoryInfo`'s usage unchanged. The resources are 256 KB each on purpose:
    1,000 leaked 16 × 16 textures fit in a block VMA already holds and went unseen. With 256 KB, leaving out
    `destroy_gpu_mesh` or `destroy_gpu_texture` fails the test (to 4.5 GB and 331 MB).
  - frame-check, which now uploads the built-in meshes at init, gets through the scripted run on NRI's D3D12, D3D11 and
    Vulkan with nothing above INFO.
- **Found on the way.** NRI's validation checks parameters, not resource states: a zero-size buffer stops the program, but a
  missing barrier or an unaligned readback row pitch passes silently on WARP. State mistakes will show as wrong pixels, so N4's
  pixel tests are the check for those.

### N4: the draw path

- The pipeline cache: key = shader pipeline + depth mode + blend + cull + topology + colour format + depth format + samples. The input
  layout comes from the reflection as now (`find_vertex_attribute`); `Vertex_Attribute.format` becomes an NRI format.
- `render_item` binds descriptor sets for the blocks and textures the reflection lists, the per-draw constant slice, and draws.
  `set_render_state` picks the pipeline instead of setting states. Scissor (`clip_windows.odin`) maps over directly.
- Game shaders: `shader_windows.odin` loads bytecode per decision 4.
- Done when: `model-check`, `line-check`, `clip-check`, `colour-check`, `text-check`, `ui-check` and `shia-test` match their reference images
  on D3D12 (N7 does the full comparison).

**Done 2026-12-07, with two changes to the list.** `line-check` and `colour-check` read the window back for their probes, so
`read_window_pixels` came forward from N5; `clip-check` and `ui-check` draw into render targets, so they moved to N5's list.
- **Binding** (`gpu_draw_windows.odin`). One pipeline layout for every shader:
  - Constant blocks are root descriptors, index = `Block_Kind` = the `b` register (checked as a shader loads). Each draw's
    blocks are written into the frame's upload memory and bound by offset; each chunk has one constant-buffer view, and is
    64 KB longer than it hands out, so Vulkan's range never runs past the end.
  - Textures are descriptor set 0 (space 1), t0..t7: the draw's texture at the shader's first texture, white elsewhere.
    Samplers are set 1 (space 2), s0..s7. Sets come from per-frame pools; one is made when the texture changes.
  - **mbsc changed for it** (310d430): under dxc, textures and samplers are in spaces 1 and 2, because Vulkan makes each space
    a set number and push descriptors cannot share space 0 with a set. A macro leaves fxc's SM5 flat, and the DXBC came out
    byte-identical. dxc's Vulkan shifts now apply in every space.
- **Pipelines** are made on first use, keyed on shader, stride, depth, blend, cull, topology, formats and samples.
- **Shaders.** The built-ins embed all three bytecode formats and use the one for the API in use. Game shaders load
  `<name>.pc.dxil` / `.dxbc` / `.spv` plus `.pc.refl` (decision 4); `matchbox/optional/shaders/README.md` says to ship all three.
- **`read_window_pixels`** splits the frame: it submits what was recorded with a copy of the frame target, waits, and carries
  on drawing with the picture loaded.
- **`set_graphics_api`** (2f0c2b3) replaced the `MATCHBOX_GRAPHICS_API` define: the user's call, see N2's note.
- **Checked**, against the N0 references on D3D12:
  - colour-check is byte-identical. On NRI's D3D11 and Vulkan it is within 1 level.
  - line-check is within 2 levels (line edges).
  - model-check, text-check and shia-test differ only where they animate (rotating models, the frame counter, a sprite's
    frame); the still parts are within a few levels.
  - The default D3D11 build still matches after `render_item` was split.
  - `gpu_draw_windows_test.odin` makes a pipeline for each built-in and each optional shader on D3D12/WARP with validation.
    It found a double destroy of pipelines at shutdown, now fixed.
  - model-check with `-debug` (validation on) survives resizes, minimise and restore with nothing logged.
- **Not yet, on NRI:** render targets and internal resolution, the skybox and shadows (all N5, now done).

### N5: passes

- Render targets with MSAA and resolve, `bind_render_target` / `unbind_render_target` barriers, `read_render_target_pixels` and
  `read_window_pixels` through a read-back buffer.
- The shadow map (depth target, its pass, the comparison sampler), the skybox (cubemap and panorama), window MSAA through the frame target.
- Done when: `render-target-check`, `msaa-check`, `skybox-check`, `fog-check`, `level-check`, `clip-check`, `ui-check` and the lit and
  skinned models match (`clip-check` and `ui-check` moved here from N4: they draw into render targets).

**N5 done (2026-12-07).** What was built:
- `gpu_target_windows.odin`: what is drawn into is a `Gpu_Pass` (the frame target, a render target or the shadow map), and
  switching ends one and begins the next. Pipelines take their formats and sample count from the pass. A texture keeps one
  layout between passes (a target's colour and the shadow map rest as SHADER_RESOURCE), so no barrier needs a record of
  what happened before.
- Render targets with MSAA and resolve, `read_render_target_pixels` (it splits the frame as `read_window_pixels` does,
  or lends the next frame's command buffer between frames), internal resolution, `clear_background` into a target.
- The shadow map: a depth-only pass with the unlit shader's vertex stage, D32 sampled through a comparison sampler,
  which sits at s7 in every sampler set.
- The skybox, from `skybox.pc`'s bytecode, its fragment entry picked by name; its sampler is a third sampler set.

**Checked**, against the N0 references on D3D12:
- msaa-check prints exactly the reference's numbers. fog-check, level-check, colour-check and line-check are within
  2 levels.
- render-target-check passes all 14 of its checks; it differs only in its timings and a moving marker. clip-check
  differs only in the title bar, ui-check only where the mouse is, skybox-check only at the screen copy's edges, and
  model-check and text-check where they animate.
- No example shows a shadow at capture time, so a still scene (a sun casting from two cubes onto a floor) was
  captured on the D3D11 build and on NRI's D3D12, Vulkan and D3D11. The drawn area is byte-identical on all three.
- The shadow scene, render-target-check and skybox-check run with `-debug` (validation on) without an abort.
- PrintWindow hangs on some windows (skybox-check, the shadow scene) on both D3D11 and NRI. Those were copied from the
  screen instead.
- **Not seen:** a skinned model, since animation-check needs `test_arm.glb` and no checkout has it. The skinned shaders do
  make pipelines in `gpu_draw_windows_test.odin`.

### N6: tests

- Move the WARP pixel tests to NRI per decision 7, keeping their numbers. mbsc's GPU tests follow.
- Add a test that runs the same frame on every API the machine has and compares the read-back pixels, so a backend that drifts is
  caught here and not by eye.
- Done when: `odin test matchbox` and `odin test tools/mbsc` pass at today's counts or higher.

**N6 done (2026-12-07).** What was built:
- The pixel tests (render_target_, screen_pass_, shader_ and skybox_windows_test.odin) check NRI when run as
  `odin test matchbox -define:MATCHBOX_NRI=true`, and D3D11 in the default build, with the same numbers. Their device is
  D3D12 on WARP with NRI's validation on (`gpu_test_device_windows_test.odin`), and a test runs inside a windowless frame
  (`begin_gpu_windowless_frame`: a frame target with no swapchain, submitted without a present).
- `every_graphics_api_draws_the_same_frame` draws one frame (an MSAA target, a lit cube with its shadow, a skybox, 2D
  shapes, the target drawn back) on D3D12 and D3D11 on WARP and Vulkan on the GPU, and compares each with the first.
  A pixel passes when it is within the reference's 3x3 neighbourhood: WARP and a GPU put edges a pixel apart. Measured:
  D3D11 matches D3D12 byte for byte; Vulkan is within 1 level.
- mbsc's GPU tests draw through NRI's D3D12 on WARP with DXIL from dxc, on one device shared by the process under a lock
  (one device each took 2 min 17 s; shared, 5 s). `mesh_handwritten.hlsl` moved its texture and sampler to spaces 1 and 2,
  where the layout has them.
- Fixed on the way: with lighting off, NRI writes an empty LIGHTS block (a lit game shader still reads it), and the
  collision test turns off view culling a camera test had left on (it failed single-threaded on D3D11 too).

**Checked:** 307 tests pass on NRI and on D3D11, 147 in mbsc, no leaks; check and vet clean on both builds apart from the
vendored NRI bindings; shia-test and the demo build; the 3DS and Vita checks are clean.

### N7: switch-over and clean-up

- The full reference comparison from N0, on D3D12, D3D11 and Vulkan.
- `vendor:directx/d3d11` and `d3d_compiler` leave the engine; `dxgi` stays only if NRI's window path needs it.
- CLAUDE.md's "Building and checking" section: the new shader step, the NRI library rebuild, the new counts.
- The friend's Intel GPU: a build for them to run, which reports the API it chose (a hardware check for the user to arrange).
- Done when: everything above passes and the old files have no D3D11 left.

**N7 done (2026-12-07), but for the friend's Intel GPU, which waits on the user.** What changed:
- NRI is the only PC path: the `MATCHBOX_NRI` define is gone, and the engine's D3D11 code with it (about 1500 lines). No
  engine file imports `vendor:directx` any more, `dxgi` included: the vertex attribute formats are NRI's own. mbsc keeps
  `d3d_compiler`, which makes the DXBC NRI's D3D11 backend draws with.
- The pixel tests run on NRI with no define. `is_same_texture` (one per target) replaces a comparison of D3D11 texture
  pointers in `destroy_render_target`, which was always unequal on NRI.
- CLAUDE.md's build section: the counts, the bytecode being what the engine loads, the NRI library rebuild, the API choice.

**Checked**, every PC example captured as N0 did, on D3D12, D3D11 and Vulkan, against `nri-testing/d3d11-reference`
(the window frame and title bar left out):
- Identical on all three APIs: camera-check (Vulkan within 1 level), clip-check, colour-check, data-check, fog-check,
  handheld-boot, level-check.
- msaa-check prints the reference's numbers exactly on D3D12 and D3D11. Vulkan counts 560 half-covered pixels in the
  window and 321 in the target, against 568 and 324: the same GPU places its Vulkan samples a little differently.
- line-check and ui-check on Vulkan: one-pixel lines step differently (520 and 1460 pixels along the lines);
  line-check's probes still pass 9 of 9. Identical on D3D12 and D3D11.
- What moves with time or frame count differs where it moves, and only there, on all three: billboard-check's coin,
  gate-check's quad, model-check, text-check's and demo's counters, demo's square, render-target-check's timings and
  marker, shia-test's idle frame, and ui-bench, whose load steps by frame. skybox-check, copied from the screen, differs
  only at its edges.
- 307 tests and mbsc's 147 pass, no leaks. Check and vet are clean apart from the vendored bindings. shia-test and the demo
  build, and the 3DS and Vita checks are clean.
- **Not done:** the Intel GPU build for the friend. **Not seen:** a skinned model (no `test_arm.glb`), as in N5.

## After this plan, not in it

- **Ray tracing.** NRI's `NRIRayTracing` extension on D3D12 and Vulkan. Needs raygen, hit and miss stages from the shader front end:
  mbsc grows them (emitted as HLSL for dxc), or shokado once it has them (its roadmap lists ray tracing under "Later").
- **Android.** A backend of its own: `native_app_glue` for the window and input, NRI's Vulkan backend for drawing (proved on the phone),
  the SPIR-V from N1. Gamma in a shader (the phone's swapchain was `RGBA8_UNORM`), a swapchain that can vanish at any time.
- **GPU timing.** `get_gpu_times` answers `{0, 0}` on PC; NRI's timestamp queries could fill it in.

## Risks

- **NRI's struct churn.** Updating NRI means regenerating the bindings; a mismatch is silent memory corruption, not a compile error. The
  pin plus "bindings and libraries rebuilt together" is the guard, and NRI's validation layer stays on in debug builds.
- **mbsc's HLSL under dxc.** It was written for `d3d_compiler`'s rules; dxc is stricter about some implicit conversions and register spaces.
  N1 finds out before the engine depends on it.
- **The pipeline cache's size.** A key per state combination could grow large with game shaders. It's built lazily, so only what is drawn
  is made, but the first frame that draws something new will stall while its pipeline compiles.
- **Ordering inside a frame.** D3D11 tracks hazards; NRI doesn't. A missing barrier works on one driver and corrupts on another, which is
  why N6 compares APIs against each other.

## How N7 checked the picture (to repeat after big changes)

- The D3D11 reference images are in `../nri-testing/d3d11-reference` (18 images plus msaa-check's printout; its README says how
  they were taken).
- Examples have no API switch. N7 patched `create_gpu` for the run to read `MATCHBOX_CAPTURE_API` (`d3d12`, `d3d11`, `vulkan`),
  built every example, ran each three times through `tools/capture_window.ps1`, then removed the patch. PrintWindow can hang
  (skybox-check): copy from the screen instead.
- Expected to differ, so not mistaken for a bug: anything animated or timed, one-pixel lines on Vulkan, and msaa-check on Vulkan
  (560/321 half-covered pixels against 568/324).
