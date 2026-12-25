# Optional shaders

Nothing here is loaded or built into a game by default. A game pays for a shader only when it copies the files into its
assets and calls `mb.load_shader`.

To use one, copy its files, then load it by name:

| Target | Copy to | Files |
|---|---|---|
| PC | `assets/pc/shaders/` | `<name>.pc.refl`, `<name>.pc.dxil`, `.pc.dxbc` and `.pc.spv` (the `.pc.hlsl` is what they are compiled from, and need not be copied) |
| 3DS | `assets/3ds/shaders/` | `<name>.3ds.shbin`, `<name>.3ds.tev`, `<name>.3ds.refl` |
| Vita | `assets/vita/shaders/` | `<name>_v.gxp`, `<name>_f.gxp`, `<name>.vita.refl` |

The PC loads the bytecode for the graphics API it started (D3D12, D3D11 or Vulkan) and never compiles HLSL, so a game
copies all three: it cannot know which API a player's PC will get.

`build_shaders.bat` regenerates those files after a `.mbs` is edited. The comments in each `.mbs` say what the game has to
set with `mb.set_shader_value`. A uniform nobody set is zero.

| Shader | What it does | Notes for the game | On the 3DS |
|---|---|---|---|
| `water` | Waves, fresnel, see-through | Dense grid mesh; part blend `.ALPHA`; `wave_height` | Its own version |
| `dreamcast_water` | Painted sea with shore foam | Part blend `.ALPHA`; `island` (x, z, shore radius) | Its own version |
| `sand` | Wet sand at the waterline | Goes with `dreamcast_water` | |
| `toon` | Banded light and outline | Smooth convex shapes | |
| `dissolve` | Burns a model away | `progress` 0 to 1; one handle per object | |
| `hologram` | Scanlines, rim glow, glitch | Part blend `.ALPHA`; `glitch` | |
| `shield` | Force field with hit ripples | Part blend `.ALPHA`; `hit_a`, `hit_b`, `hit_c` | |
| `lava` | Heaving lava lake | Dense grid mesh; `heat` | Its own version |
| `snow` | Snow settling on top of things | `snow_amount`, `snow_depth` (0 for hard edges) | Its own version |
| `crt` | CRT television, full screen | Post shader; set no uniforms on the 3DS | Flicker only |
| `haze` | Heat haze, full screen | Post shader; set no uniforms on the 3DS | Plain picture |
| `mtoon`, `mtoon_skinned` | VRoid's own toon look, from the character's file | Copy both; nothing to set (docs/vrm.md) | Not built |
| `psx`, `psx_skinned`, `psx_post` | PlayStation 1 look | | Not built |
| `psx_no_dither`, `psx_no_dither_skinned`, `psx_no_dither_post` | The PlayStation look with smooth light: no dither, scanlines or 15-bit colour, and with fog and glow | Copy all three; draw the scene into a small POINT target; `psx_grid` and `grid` are its size; `brightness` | Not built |

The 3DS has no pixel shader, so its results are simpler than the PC's and the Vita's.
