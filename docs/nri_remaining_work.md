# NRI port: what is left (handoff)

Written 2026-12-07, after N7. The port in `docs/nri_port_plan.md` is done: the PC draws only through NRI (D3D12 by
default, D3D11 as the fallback, Vulkan on request), and the engine has no D3D11 code left. This file lists what remains
and what a new session needs to know to pick it up. Read `nri_port_plan.md` too: its decisions and N0–N7 notes are the
history this builds on.

**Paused on purpose.** The user is trying the new Matchbox out before any of this starts. Ask what they found first:
problems they hit go before the work below.

## Where things are

- Branch `full-rewrite`. The port's commits: N3 `f6110f8`, set_graphics_api `2f0c2b3`, N4 `ae442d9`, N5 `e07a6c2`,
  N6 `0f5b8c0`, N7 `7b12638`. Not pushed as of this writing.
- Rollback: tag `d3d11-backend` (`38b9ddf`) is the branch before the port; `git checkout d3d11-backend -- matchbox/`
  brings the D3D11 files back.
- NRI is pinned at `06ff6f6`: bindings in `matchbox/nri/`, static libraries in `matchbox/nri/lib/windows` and
  `lib/android`, rebuilt with `tools/build_nri.ps1`. The bindings and libraries must come from one commit.
- The PC files: `gpu_windows.odin` (device, swapchain, frame loop), `gpu_draw_windows.odin` (pipelines, binding,
  draws), `gpu_resource_windows.odin` (meshes, textures, samplers, upload memory), `gpu_target_windows.odin` (passes,
  render targets, read-backs). `render_windows.odin`, `shadow_windows.odin`, `skybox_windows.odin` and the rest call into
  them.
- Shaders: the engine `#load`s `.pc.dxil` (D3D12), `.pc.dxbc` (D3D11) and `.pc.spv` (Vulkan), made by
  `mbsc <name>.pc.hlsl --emit-bytecode`. CLAUDE.md's "Building and checking `full-rewrite`" has every command and the
  counts (307 matchbox tests, 147 mbsc).

## Left from the port itself

1. **The friend's Intel GPU.** The last item of N7, for the user to arrange. Make a build (shia-test, or a small scene
   with a lit mesh, a shadow and a render target) that logs which API init got (`create_gpu_device` logs
   "matchbox: drawing with ... on ...") and writes it somewhere the friend can send back, since they will not have a
   console open. Give it its own file name (see the "unique names for test builds" habit). What to learn: does D3D12
   start, and if not, does the D3D11 fallback draw correctly.
2. **A skinned model on NRI.** Never seen drawing: `examples/animation-check` needs `test_arm.glb`, which no checkout
   has. The skinned pipelines are made in `gpu_draw_windows_test.odin`, so they compile; whether the joint palette
   reaches the shader right is unchecked. Ask the user for the file, or for a skinned `.glb` of theirs, and compare with
   the D3D11 build at the `d3d11-backend` tag.

## After the port (the plan's "After this plan, not in it")

### Ray tracing (the reason for the port)

- NRI's `NRIRayTracing` extension, on D3D12 and Vulkan only: D3D11 has none, so a game on the D3D11 fallback draws
  without ray-traced effects (decision 6).
- **Blocked on a decision for the user:** the shader front end needs raygen, closest-hit, any-hit and miss stages. Either
  mbsc grows them (emitted as HLSL, compiled by dxc to DXIL lib_6_3+ and SPIR-V), or the user's shokado fork
  (github.com/anguelesperanza/shokado-fork-ae) gets them; shokado's roadmap lists ray tracing under "Later", and its
  DXIL is SM 6.9/6.10 only with no DXBC. Ask before starting.
- Engine side, roughly: bottom- and top-level acceleration structures from `Mesh`es (built once, rebuilt for skinned
  ones), a shader table, a dispatch, and the result reaching a draw (a texture, or shadows/reflections fed to the lit
  shaders). The API shape is the user's to review (they review public API changes), and it must follow CLAUDE.md: no
  callbacks, settings structs with defaults, `create_`/`destroy_` pairs.
- The user's phone reported NRI ray tracing tier 1 (Adreno 750), so Android could have it later too.

### Android

- A backend of its own: `native_app_glue` for the window, input and lifecycle; NRI's Vulkan for drawing; the SPIR-V
  the PC already builds.
- Proven on the phone already (`../nri-testing/android`, with a README and `build.ps1`): NRI device, a swapchain
  triangle, 1200+ frames, two window losses survived. What it found: the swapchain is `RGBA8_UNORM`, not sRGB, so gamma
  is done in a shader; the driver clamps the swapchain to 4 textures; the window can vanish at any time.
- Tooling notes (NDK path, adb over wireless, why logcat is unusable on that phone) are in the user's memory notes and
  in that README.

### GPU timing

- `get_gpu_times` answers `{0, 0}` on the PC. NRI's timestamp queries could fill it in, as the 3DS does. Small, and
  useful for the render-resolution performance work the user wants later.

## How N7 checked the picture (to repeat after big changes)

- The D3D11 reference images are in `../nri-testing/d3d11-reference` (18 images plus msaa-check's printout; its README
  says how they were taken).
- Examples have no API switch. N7 added a temporary patch to `create_gpu` reading an environment variable
  (`MATCHBOX_CAPTURE_API` = `d3d12`, `d3d11`, `vulkan`), built every example once, ran each three times through
  `tools/capture_window.ps1`, then removed the patch. PrintWindow can hang (skybox-check): copy from the screen instead.
- What is expected to differ, so it is not mistaken for a bug: anything animated or timed (billboard's coin, gate's
  quad, model, text and demo counters, render-target-check timings, shia-test's idle frame, ui-bench's frame-stepped
  load), one-pixel lines on Vulkan, and msaa-check on Vulkan (560/321 half-covered pixels against 568/324).
- `every_graphics_api_draws_the_same_frame` (in `odin test matchbox`) compares D3D12, D3D11 and Vulkan on one frame
  every run, within a pixel's neighbourhood.

## Risks to keep in mind

- NRI's structs change without a version bump: a binding mismatch is memory corruption, not a compile error. Keep the
  pin; rebuild bindings and libraries together; keep validation on in debug builds and in the tests.
- NRI tracks no hazards: a missing barrier works on one driver and breaks on another. The cross-API test is the guard.
- The pipeline cache is built lazily: the first frame that draws a new combination stalls while it compiles.
