# Cascadeur rig slots -> VRoid bone names

Cascadeur's Rigging tool asks for its own generic humanoid slots. When the
skeleton being rigged is a VRoid export, each slot maps onto one `J_Bip_*`
bone as follows.

| Cascadeur slot | VRoid bone |
|---|---|
| `pelvis` | `J_Bip_C_Hips` |
| `stomach` | `J_Bip_C_Spine` |
| `chest` | `J_Bip_C_Chest` |
| `neck` | `J_Bip_C_Neck` |
| `head` | `J_Bip_C_Head` |
| `clavicle_l` / `clavicle_r` | `J_Bip_L_Shoulder` / `J_Bip_R_Shoulder` |
| `arm_l` / `arm_r` | `J_Bip_L_UpperArm` / `J_Bip_R_UpperArm` |
| `forearm_l` / `forearm_r` | `J_Bip_L_LowerArm` / `J_Bip_R_LowerArm` |
| `hand_l` / `hand_r` | `J_Bip_L_Hand` / `J_Bip_R_Hand` |
| `weapon_l` / `weapon_r` | leave `None` -- Cascadeur's own prop socket, no VRoid equivalent |
| `thigh_l` / `thigh_r` | `J_Bip_L_UpperLeg` / `J_Bip_R_UpperLeg` |
| `calf_l` / `calf_r` | `J_Bip_L_LowerLeg` / `J_Bip_R_LowerLeg` |
| `foot_l` / `foot_r` | `J_Bip_L_Foot` / `J_Bip_R_Foot` |
| `toe_l` / `toe_r` | `J_Bip_L_ToeBase` / `J_Bip_R_ToeBase` |
| `thumb_l/r_1/2/3` | `J_Bip_L/R_Thumb1/2/3` |
| `index_finger_l/r_1/2/3` | `J_Bip_L/R_Index1/2/3` |
| `middle_finger_l/r_1/2/3` | `J_Bip_L/R_Middle1/2/3` |
| `ring_finger_l/r_1/2/3` | `J_Bip_L/R_Ring1/2/3` |
| `pinky_l/r_1/2/3` | `J_Bip_L/R_Little1/2/3` |

VRoid also exports `J_Bip_C_UpperChest`, which has no matching Cascadeur
slot -- that bone simply goes unused inside Cascadeur's rig.

## Getting the clips onto the character

The table above only drives Cascadeur's own rig. Matchbox matches the exported clip's bones by the names in the exported file. The character's
side needs none: a `.vrm` says which of its nodes is which (`map_humanoid_bones`), whatever they are called.

`retarget_animations` looks for `UNREAL_BONE_NAMES` in the clip file (`upperarm_l`, `lowerarm_l`, `ball_l`, `thumb_01_l`). Cascadeur's slot
names (`arm_l`, `forearm_l`, `toe_l`, `thumb_l_1`) are not those, so check what the export really holds: load it as a model and call
`print_skeleton`. It may have kept the `J_Bip_*` names. Then either:

1. write a `[]Humanoid_Bone_Name` for the names it has, and pass it as `Retarget_Options{names = ...}`, or
2. rename the joints in Cascadeur's export to match `UNREAL_BONE_NAMES`.

## Rest pose

The clip file's rest pose must be the same physical pose as the character's, a T-pose, or the clips come out distorted however well
the names match (docs/vrm.md, "The premise the maths rests on"). If Cascadeur's bind pose differs, export the same rig on its own in
a T-pose and give that file to `load_animation_source` as `rest_pose_path`.
