# API audit: what was left alone

The API audit of 2026-12-08 closed its gaps in the work of 2026-12-08/09 (renames in `api_changes_2026-12-09.md`).
These items were deliberately left, or were not verified. Each says why, so it can be picked up later.

## Left alone on purpose

- **Instanced copies are not culled one by one.** `render_mesh_instanced` / `render_model_instanced` draw every copy;
  `render_mesh` does not cull per item either. Worth doing for big scattered instance sets (grass, debris), at least
  against an orthographic view as sprites are.
- **No public float read-back for an RGBA16F target.** Done 2026-12-13 (#24): `read_render_target_values`. Was: `read_render_target_pixels` clamps to 0..1 and sRGB-encodes, so
  it returns what an RGBA8 target would. The raw version, `read_gpu_render_target_values`, exists but is private.
  Make it public (e.g. `read_render_target_values`) if a game or tool needs HDR values on the CPU.
- **Dated plan documents keep the old names.** `render_plan`, the `g3`/`g5` plans and others under
  `docs/` describe what was true when written.
- **Private helpers with older names** (`shape_position`, `instance_key`) and `cleanup` were renamed on 2026-12-13 (#25): `get_shape_position`, `get_instance_key`, and `shutdown`, which pairs with `init` as ui's `shutdown` does.
- **The `Image` allocator choice** follows `main`: an Image keeps the allocator it was made with.
- **PBR materials.** Lighting stays Blinn-Phong plus emissive and normal maps; glTF roughness/metallic are still
  converted to shininess rather than used.
- **Audio** is written for every target (2026-12-23, #148 to #151); an OGG or MP3 streams (#171, #173).
- **MP3 goes through `matchbox/mp3/mp3.c`, not Odin's `vendor:miniaudio`** (2026-12-24, #173). It is miniaudio's decoder all the same:
  `mp3.c` includes Odin's own `miniaudio.h`, turns off all but MP3, and wraps the rest in five functions. The bindings were tried:
  - **3DS and Vita:** they do not compile, as they need `pthread` types Odin does not have there. This is what decided it: the
    consoles need some C either way, and one decoder on every target is less to keep than two.
  - **Android:** everyone would have to run Odin's `build_miniaudio_android.bat` once per Odin install.
  - **PC:** they work, but a small test program was 957 KB with them and 398 KB with `mp3.c`.

  The cost is two committed libraries, for PC and Android, which `development/build_mp3.ps1` rebuilds. If the consoles are ever
  dropped, the bindings (`ma.decoder_init_memory`) are the simpler choice.
- **`odin check -vet` fails, on purpose for now.** The unused `import lib` in nine NRI binding files (`NRIDescs`,
  `NRIImgui`, `NRILowLatency`, `NRIMeshShader`, `NRIRayTracing`, `NRIStreamer`, `NRISwapChain`, `NRIUpscaler`,
  `NRIVideo`) and the unused `import nri` in `render_nri.odin` are extensions that will be used later. Do not
  delete them to make vet pass. spirit-game raised this on 2026-12-09 and was told the same.

## Limits of what was added

- **One sampler per game shader:** textures bound with `set_shader_texture` use the filter and wrap of the draw's
  own texture. The shader's first texture slot is the draw's own and can't be set by name.
- **A depth texture can't be multisampled**, and needs a target with depth: `depth_texture` with `samples > 1` or
  `no_depth` stops with a message (D3D12 can't resolve depth).
- **Batching leaves some draws single:** game-shader draws, skinned items and already-instanced items in the shadow
  and ambient-occlusion passes. A see-through instanced item is sorted as one thing, by its first copy.
- **`render_mesh_instanced` ignores a `set_shader` game shader** for its copies, and refuses skinned meshes.
- **Per-vertex lighting ignores normal maps**, and so do the 3DS and Vita (one-time warning). glTF `TANGENT` is
  ignored: the tangent frame comes from screen-space derivatives.
- **The `.mbm` model file stores no normal map**, and `write_model_file` leaves out parts with u32 indices.
- **`update_texture` on a texture with mipmaps** only accepts the whole texture; its smaller sizes are remade on the CPU.
- **`create_mesh` and friends are proc groups** (u16/u32): an untyped literal like `{0, 1, 2}` is ambiguous and needs a type.
- **Gamepads get an id when they first send input**, not when plugged in (GameInput's device callback would run on
  its own thread). On the handhelds only id 0 answers.
- **`is_window_resized`** reports a resize the game itself makes on the next frame; a restore to the same size doesn't count.
- **On PC, `get_bottom_screen_size`** is the window's size only while the bottom screen layout is `.FULLSCREEN`, else zero.

## Verification

Nothing here had been seen outside tests until 2026-12-13 (#22). The tests named are WARP pixel tests unless the line says otherwise:

- `load_image` with JPEG (RGB and grey), BMP, TGA and QOI: verified, `jpeg_bmp_tga_and_qoi_files_load_like_a_png`.
- Nine-slice border shrinking and `source`: verified, `a_nine_slice_too_small_for_its_borders_shrinks_them_in_proportion`
  and `a_nine_slice_from_an_atlas_uses_only_its_source`. **Linear filtering at slice and tile edges bleeds** into the
  neighbouring slice or tile: #45.
- `update_texture` on a render target's own texture: verified for RGBA8, `update_texture_changes_a_render_targets_own_texture`.
  An RGBA16F target's texture would have taken 4-byte rows into an 8-byte format; it now stops instead.
- `rotation` on `render_rectangle_outline`: verified, `a_turned_rectangle_outline_turns_its_four_strips_together`.
- The all-API comparison frame now has an RGBA16F target (cleared above 1) and a depth texture down its sides; D3D12,
  D3D11 and Vulkan agree.
- Window, seen in a real window on an RTX 5080 under D3D12, D3D11 and Vulkan: the icon shows on the title bar (pixels read
  back, its see-through border included); `is_window_focused` is true before the first frame; `get_gpu_times` gives non-zero
  GPU times on a windowed frame. Not looked at: the taskbar and alt-tab icon (the window does hold the big icon).
- Still open, the user's: gamepads (rumble on a real pad, two pads at once, unplugging, ids being given out).
