# VRoid characters: VRM 0.0 and 1.0, and retargeting onto them

Brought over from `main`'s `vrm.md` on 2026-12-23, with its names changed to this branch's, its plan and API sections
dropped (the code is the record now) and its facing corrected. The code is `matchbox/vrm_nri.odin` (the file),
`humanoid_nri.odin` (the bone map) and `retarget_nri.odin` (the clips). `examples/animation-layers` uses all three.

## In use

```odin
model := mb.load_model("character.vrm")
humanoid, _ := mb.map_humanoid_bones(model) // the file's own map: no names
source, ok := mb.load_animation_source("clips.glb")
mb.retarget_animations(&model, humanoid, source)
animator := mb.create_animator(model)
mb.play_animation(&animator, model, "Walk")
// drawn with rotation = mb.calculate_facing_rotation(yaw, .POS_Z)
```

A `.vrm` is a `.glb` with extra JSON under `extensions`, and carries no clips. Load it as VRoid Studio exported it: a round trip
through another tool renames the bones, drops the hair and clothing joints and can damage the mesh.

## The file

| | VRM 0.0 | VRM 1.0 |
|---|---|---|
| Block in `extensions` | `VRM` | `VRMC_vrm` |
| `humanoid.humanBones` | array of `{"bone": "hips", "node": 5}` | object, `"hips": {"node": 5}` |
| Faces | **-Z** | **+Z**, as glTF does |
| Thumb, from the base | Proximal, Intermediate, Distal | Metacarpal, Proximal, Distal |

**The facing is the reverse of what `main` wrote down.** Measured on one character exported both ways, from ankle to toe
along z, beside the other rigs in use:

```
character.vrm  (0.0)            -0.110     left arm at x = -0.109
character1.vrm (1.0)            +0.111     left arm at x = +0.109
retargeted_animations.glb       +0.138     left arm at x = +0.156
psx_humanoid_male.glb           +0.132     left arm at x = +0.149
```

So a 0.0 model is turned half way round as it loads, and every character then faces +Z. After it the two exports agree on
bounds, foot direction and arm position to six digits.

**`main`'s turn did not reach the screen.** It turned the scene's root nodes. VRoid's Face, Body and Hair meshes hang off roots of
their own, and a skinning palette divides the mesh node's transform out, so the turn cancelled: the retarget maths saw a turned
character and the player saw one facing away. Here the whole model changes axes instead (x and z change sign in the vertices,
every node, the bind matrices and the clips), which has no special case for roots.

## A clip made on the character itself (`.vrma`)

VRM Animation is a file of its own for one clip that any VRM character plays. The `.vrm` stays as VRoid Studio exported it, since only the
movement is written out:

```odin
clip, ok := mb.load_animation_source("bow.vrma")
mb.retarget_animations(&model, humanoid, clip) // no bone names: the file says
mb.destroy_animation_source(clip)
mb.play_animation(&animator, model, "bow") // an unnamed clip goes by its file's name
```

To make one, in Blender with the VRM Add-on (tried with Blender 5.3 and add-on 4.7.1):

1. File > Import > VRM, a **VRM 1.0** export. The clip then plays on the 0.0 export of a character too.
2. Key the bones in Pose Mode. The clip is the scene's frame range, a key a frame at the scene's frame rate.
3. For the face, key the Preview sliders of the expressions in the add-on's panel. **They need an action of their own**, set on the armature's data. Since
   4.4 Blender puts them in the same action as the bones, and the add-on then writes no face at all, without a word.
4. File > Export > VRM Animation (.vrma). `examples/vrm-animation` plays it: `odin run examples/vrm-animation -- character.vrm clip.vrma`

- **Checked against Blender.** A two-second clip turning the hips, spine, head, an arm, a leg and fingers: at seven frames all 54 bones are within 0.01 mm of
  where Blender has them on the 1.0 export, and 0.4 mm on the 0.0 one, whose rest pose differs by as much. The face matches to six digits.
- **The face becomes tracks for the character's own morphs**, so fades and layers work on it. An expression the character lacks is left out. While the
  clip plays it holds those morphs, and an expression the game sets is added on top.
- **Not carried**: the gaze (`lookAt`), and hair and clothing, which the spring bones move.

## The two skeletons do not share a rest pose

Corresponding bones of a VRoid character and a Mesh2Motion export differ by 100 to 170 degrees at rest, and no single turn fixes it: the
rigs use different axes per bone (VRoid's sit along the world's, Unreal-style bones point down their own length). So copying tracks
across cannot work, and a retarget has to be relative to each rig's rest. Two measurements make that cheap:

- the hierarchies correspond one to one, hand to lower arm to upper arm to shoulder to upper chest, in every chain checked
- almost everything is rotation: across 31 clips, 2046 rotation channels and 31 translation channels, every one on `pelvis`

### The math, and why it is cheap here

A track stores an **absolute local rotation**, and `sample_skeleton_pose` assigns it
outright rather than accumulating. So a source track cannot simply be pointed
at a different bone: it would force that bone into the *source rig's*
orientation instead of performing the source's *motion*.

What transfers is the motion relative to rest. Writing `G` for global rest
rotations and `L(t)` for the animated local rotation, the destination wants
its global to follow the source's delta from rest:

```
G_d(t) = [ G_s(t) · G_s_rest⁻¹ ] · G_d_rest
```

Expanding both sides into locals, and using that the destination bone's parent
is the mapped counterpart of the source bone's parent (**true here -- the
hierarchies were measured to correspond one-to-one**), everything
time-dependent cancels except the source's own local:

```
L_d(t) = [ G_d_parent_rest⁻¹ · G_s_parent_rest ] · L_s(t) · [ G_s_rest⁻¹ · G_d_rest ]
             \_______________  _______________/                \______  ______/
                             \/                                       \/
                      constant, per bone                       constant, per bone
```

Both brackets are **constants computed once from the two rest poses**. So
retargeting a rotation track is a fixed pre- and post-multiply applied to each
keyframe value. No resampling, no hierarchical evaluation at bake time, no
runtime cost: keyframe times and interpolation modes carry across exactly, one
source key to one destination key.

This is worth stating plainly because the obvious alternative -- resample the
source hierarchy at some fixed rate and bake new keys -- is what a general
retargeter has to do, and it costs both fidelity and memory. The 1:1
correspondence measured above is what buys the cheap version.

### The cases that are not that

- **Hips translation.** Measured: every translation track in the source is on
  `pelvis`. Position is not rotation-invariant, so it needs the basis
  correction applied and a scale for the height difference between the two
  rigs (the hips sit at y=0.908 in the VRM and y=0.871 in the converted file;
  the ratio of hips rest height is the natural scale factor). Handle the hips
  as its own small case rather than trying to generalise translation.
- **Scale tracks.** None in the source. Drop them, and log if one appears.
- **A destination bone with no source counterpart** -- every spring-bone hair
  joint, for instance -- simply keeps its rest pose. That is the correct
  inert degrade: visible and still, not wrong.
- **A source bone with no destination counterpart** -- its track is dropped.

### The premise the maths rests on, which this document originally missed

**Corrected after the first render.** The conjugation above is right and was
implemented correctly, and the result was still wrong on screen: the character
walked with its arms held straight out and its legs crossed.

The measurements in *The two skeletons do not share a rest pose* (above) established
that corresponding bones differ by 100-170 degrees, and this document
concluded the conjugation would absorb that. It absorbs the wrong half. What
it absorbs is the two rigs' differing **bone axis conventions**. What it
cannot absorb is the two rests being different **physical poses**, because
transferring a deviation-from-rest only means anything if both rests depict
the same configuration of a body. Measured, they do not:

```
                 arm y, shoulder -> hand        foot x vs thigh x
character.vrm    1.274 -> 1.274  flat, T-pose   0.077 vs 0.077  under the hips
animations.glb   1.301 -> 0.934  falling, down  0.175 vs 0.067  splayed wide
```

So a walk that keeps the source's arms near *its* rest transfers as "keep the
arms near the destination's rest" -- and the destination's rest is a T-pose.
Leg motion measured against a wide stance, applied to a narrow one, pulls the
feet inward past each other. Both reported symptoms fall out of the one cause.

**The fix is to make the premise true rather than to change the maths**:
`load_animation_source` takes an optional `rest_pose_path`, and uses that
file's rest in place of the clip file's own. Mesh2Motion will export the rig
on its own in a T-pose, which is what the example passes. Only the rest is
adopted -- node indices stay the clip file's, so the tracks that name them
stay valid -- and the two files must share a world frame, which was checked:
both put `root` at the same -90-degree X (a Z-up-to-Y-up convention) with
identity above it.

Measured before and after, sampling the retargeted `Walk`:

```
          hand y (shoulder is 1.274)   left foot x   right foot x   crossed
before    1.23 - 1.30  at/above it        -0.08         +0.10       10 of 10
after     0.80 - 0.88  hanging            +0.07         -0.09        0 of 10
```

**What this does not solve.** Adopting a rest works because a T-pose export of
the same rig was available. Two rigs in genuinely different poses with no such
file still need the rest poses aligned per bone -- rotating each source bone's
rest direction onto its destination counterpart's, which is the "T-pose
matching" step a general retargeter has. Direction alignment would fix the
swing; the twist about each bone's own axis needs a second reference axis or
the hand roll stays wrong. Not built, because the file that removes the need
for it exists.

### A second source, checked the same way: Quaternius's Universal Animation Library

Mesh2Motion is not the only pipeline `UNREAL_BONE_NAMES` fits. Quaternius's CC0
"Universal Animation Library" packs (`UAL1_Standard.glb`, `UAL2_Standard.glb`,
under each pack's `Unreal-Godot` folder) ship the same community UE-mannequin
rig, measured directly against both files' node names: every bone in the table
matches verbatim except one, `head`, which this pack spells `Head` -- see the
extra entry next to `UNREAL_BONE_NAMES`'s own in `humanoid_nri.odin`.

Unlike the Mesh2Motion export above, this rig's own rest pose did not need
correcting. `examples/animation-layers` was pointed at `UAL1_Standard.glb`
with `REST_POSE_PATH` left empty, and run rather than reasoned about: idle
and walking both came out as a normal standing and walking pose against
`character.vrm`, not the arms-out/legs-crossed failure the section above
documents. Checked by screenshot at each state, not assumed from the bone
names lining up -- matching names says the *mapping* is right, not that the
*rest poses* agree, and those are the two separate things this document's own
history got burned conflating.

**Do not build it for this pair of rigs** (measured 2026-12-24). The character and the Mesh2Motion export wear the same mesh, both
in a T-pose, yet their bones point 11 to 27 degrees apart at the upper arm, hand and thumb. The wrists and elbows agree to 3mm: the
difference is where each rig puts the *shoulder and finger joints* inside the mesh, not the pose. Turning one rest onto the other would
bend a limb that is already straight.

### A turn on the root, which was dropped

`Idle_Subtle` stands on a `root` turned 23 degrees by one constant key. No role is played by `root`, so its track was dropped and the
body stood 23 degrees round from where the clip has it. `fold_turns_above_hips` puts any turning above the hips into the hips. A
translation up there is still dropped: that is root motion, and the game moves its characters.

## Proportions, where two limbs have to meet

**Added after the retarget shipped and was watched rather than reasoned about.** The
clips read as the right motion, and one thing was plainly wrong: in
`Pistol_Reload` the supporting left hand, which belongs under the pistol,
slides past the right hand and ends up outside it.

### What it is, measured

A rotation track carries a joint *angle*, and each limb does come out right
relative to its own shoulder. What no angle carries is where the two
shoulders sit relative to *each other*, and that is proportions -- unevenly,
which is what rules out fixing it with a scale on the skeleton:

```
                      source     vrm    vrm/src
clavicle               0.180    0.087     0.48
shoulder span          0.309    0.217     0.70
upper arm              0.181    0.220     1.21
forearm                0.207    0.215     1.04
hips height            0.816    0.908     1.11
```

The VRM's shoulders sit about 9cm narrower, so both hands come inward with
their own shoulder -- measured at the reload's two-handed hold, the left
shoulder moves 3.8cm to the character's right and the right shoulder 6.6cm to
its left. What is left of that on the gap between the hands, which is the
thing a two-handed pose is about:

```
                     right hand -> left hand, cm, in body axes
                     left     up     forward
source               +4.9   -2.0     +0.0      left hand under the right
retargeted, angles   -1.2   -3.3     -3.6      left hand outside the right
```

5.6cm, and on the wrong side. That is the whole of the reported bug.

**It is not a facing problem**, which was checked three ways before anything
was built -- across the hips, the shoulders and the hands -- and both rigs'
rest facings agree to +1.000. An earlier measurement in chest-local axes
appeared to show the hands mirrored, and that was an artefact of asking the
question in each rig's own bone axes, which the conjugation deliberately does
not preserve.

### Two faults in that fix, corrected later

Both found by laying the retarget beside the clip on its own rig, 2026-12-24, and both fixed in `correct_paired_limbs`:

- **The hands rolled.** The arms were swung to close the gap and the hands' own tracks left alone, so each hand turned with its
  forearm: 4 to 13 degrees in the pistol clips. The tips' tracks are now rewritten to keep the turn they had.
- **The scale was the hips'.** Hip height is 1.113 between these rigs and their bodies are the same size, so the hands were held 11% too
  far apart. The scale is now hand to hand along both arms and across the shoulders, which is 1.002.

Over the 20 clips of third-person-game both hands are now 0.0 degrees and 0.0 cm from the source. What follows describes the pass as it
was first built; read `scale` with that in mind.

### The fix: correct the gap, and only the gap

After the rotation pass, for the two hands, the distance between the tips is
restored to the source's, at this rig's scale, with each tip moving half the
error:

```
error = scale * (tip_left_src - tip_right_src) - (tip_left_dst - tip_right_dst)
```

Then a closed-form two-bone solve puts each tip on its target, keeping the
bend plane the rotation pass already produced. Nothing about either limb's own
shape is asked for, which is the property that makes this safe.

**`scale` is the whole rig's**, the ratio of hip rest heights and the same
number the hips translation already uses. A gap is a distance across the body,
not along a limb, so it belongs to the body's scale -- and the arm's own ratio
is 1.118 against the body's 1.113 anyway, a millimetre over the length of an
arm.

### Two designs that were right in the numbers and wrong on screen

Both earlier attempts measured a tip's offset from a point on the body and
scaled it. Both hit their targets exactly. Both were wrong, and neither
measurement taken before running the game showed it.

**From the chest.** A bone's placement inside a torso is the rigger's
arbitrary choice, and these two disagree: measured, the VRM's shoulders sit
6cm lower and 4cm behind its chest bone relative to where the source's sit
relative to its own. Transferring a chest-to-hand offset carries that
arbitrary difference into the arm. Reported from the running game as *the
right hand is behind the player, and bent a bit*.

**From the midpoint of the two limb roots.** Fixes the height error -- the
idle hand came back to within 3mm of where the angles put it vertically -- and
still carries the clavicle difference. In this idle the source pulls its right
shoulder 9.1cm behind its chest on a clavicle of 0.180; the VRM's 0.087
clavicle manages 1cm. Insisting the hand match makes the arm travel the
distance the shoulder did not, and the hand still ends up ~10cm back.

The lesson generalises: *reproducing a source pose exactly is not the goal
when the destination skeleton cannot hold it honestly.* A relationship between
two limbs asks nothing of either limb's own shape, which is why correcting
that one thing is safe where correcting a position is not.

### Contact, and how it is inferred

Correcting the gap everywhere would do the same damage -- in the idle above,
the source's hands sit 28.7cm apart front-to-back where the angle copy gives
8.8cm, and closing that moves each hand 10cm. But that 20cm is not a grip
coming apart; it is two hands that are nowhere near each other.

Contact is not something a glTF file records, so it is inferred from the only
signal available: how close the source holds the two tips, measured in units
of the limb's own length so it means the same thing on any size of character.
Full correction within 0.30 of a limb length, none beyond 0.75, `smoothstep`
between -- smooth because the weight is evaluated per keyframe and a step in
it would be a step in the pose.

Measured on the real clips, with a 0.435m arm:

```
                                    gap      weight   hands moved
Pistol_Reload, two-handed hold     0.07m      1.00      3.7 cm
Pistol_Aim_Neutral                 0.07m      1.00      3.7 cm
Pistol_Reload, reaching for a mag  0.38m      0.00      0.0 cm
Idle_Subtle, arms hanging          0.45m      0.00      0.0 cm
```

The gap at the hold matches the source exactly; everything else is bit-for-bit
what the rotation-only path produced.

### The knee that swung: a bend plane is not a pole vector

The first version read the bend plane off the joint's offset perpendicular to
the *target* direction. That collapses whenever the target lines up with the
upper bone -- which happens mid-stride with the knee still properly bent -- and
what is left is noise with a direction. The foot stays put, because the foot is
what is being solved for, and the knee swings around the leg.

Taking it from the chain's own geometry, `cross(upper, root_to_tip)`, collapses
only when the chain really is straight, and a straight chain has no plane to
read -- so the previous keyframe's answer is carried forward instead, which
keeps the joint on the side it was already on through the moment of
straightness. Measured on `Walk_Formal`, worst movement of the knee between two
adjacent keys:

```
                          knee step   source
rotation only               5.3 cm     5.4 cm
perpendicular-to-target    10.6 cm     3.9 cm
from the chain's geometry    5.7 cm     5.4 cm
```

### Clamping, and the leg rule that caused it

A target past a limb's reach can only clamp to the straight-limb pose. That is
continuous in *position* and violently discontinuous in *pose*, because the
knee angle near full extension is a near-vertical function of reach: an early
version of this pass held the leg at 179.8 degrees for four keyframes and then
dropped it to 148 in one, which is the "legs briefly snap" this section exists
to record.

The cause was the leg rule, not the clamp. Scaling a foot target by the body
ratio asks a rig whose legs are 1.028x for 1.113x of leg, and it does not have
it -- 76 of 518 leg targets over six clips, out by up to 4.1cm. Scaling by the
leg's own ratio instead puts the feet 6cm off the floor, because the hips they
hang from were placed by the body ratio. There is no scale that fixes both,
which is the real finding: a rig with a long torso and short legs cannot hold
a uniformly scaled pose, and asking it to is how you get a locked knee.

Correcting the gap rather than the position sidesteps the *clamp*. It did not
sidestep the leg rule, and the paragraph that used to stand here said it did:

> The feet are a pair like the hands, the two rigs' hip spans agree to 4mm
> where their shoulder spans differ by 9cm, and so the leg correction is
> nearly nothing -- which is the right answer rather than a missing feature.

**That was checked on the wrong joint, and it was wrong.** Hip spans do agree
to 4mm. The pass is not gated on the hip span; it is gated on the gap between
the **feet**, and `scale` is still the body ratio -- so the same "1.028x legs
asked for 1.113x" mismatch that produced the locked knee is still in `want`,
just measured across the stance instead of along the leg. Measured over every
clip in the Mesh2Motion export, with the pass as shipped:

```
                      |want - have|   foot moved   between adjacent keys
every clip, legs      0.27 - 0.39 m   up to 16.6cm  up to 14.9cm
```

A 0.27-0.39m foot gap also lands in the middle of `calculate_contact_weight`'s leg band
-- 0.231m to 0.576m on this rig -- so the weight was *partial* in nearly every
clip and swung as the stride opened and closed. `Run_Stealth` moves the weight
0.90 between two adjacent keys. That is a snap in every locomotion clip, and it
is the one the game was reporting.

**The legs are out of `HUMANOID_PAIRS`.** Not because the numbers can be
fixed -- a leg-length `scale` would fix `want` and is a real option -- but
because the premise does not hold: two hands on one weapon are a constraint
the source actually holds, and reproducing it is the entire point of this
pass. Two feet hold no constraint with *each other*. What a foot needs to meet
is the ground, which is a different reference, and is the "No ground contact
pass" item below rather than a pair correction.

### A fade is not a rate: the reload that snapped

`calculate_contact_weight` fades on how far apart the source holds the tips, which is
the right signal, and it says nothing about how fast that distance may change.
Where a clip separates the hands quickly -- `Pistol_Reload`, taking the
support hand off the weapon to reach for a magazine -- the weight falls most
of the way inside one keyframe interval and the correction lets go all at
once. Measured as the peak rate the arm correction was asked to move at, in
limb lengths per second:

```
Pistol_Idle    0.02     Pistol_Shoot   0.50
Walk_Carry     0.04     Pistol_Reload  5.69    <- 10.3cm in one interval
```

Everything that is not spiking sits at or under 0.50; the one that is sits an
order of magnitude above. `calculate_limited_shift` clamps the per-keyframe *change*
in the shift to `RETARGET_TUNING.shift_rate_limit` (1.0) limb lengths per second -- a factor
of two above the highest honest clip, a factor of five under the spike.

Clamping the change and not the shift is what keeps it from costing anything
elsewhere: a grip held steady for a whole clip is never dragged toward zero,
and the first keyframe passes through unlimited so a clip that opens mid-grip
is right from frame one. Replayed over the real clips:

```
                jump before   jump after   peak correction kept
Pistol_Reload      10.3cm        1.8cm            68.6%
every other clip    unchanged    unchanged        100.0%
```

The 31% is taken off a transient spike, not off the held grip. The pass now
trails slightly: after a fast separation it keeps correcting for a few
keyframes longer than the weight alone would. That is the right way round --
a grip that releases slightly late reads as a hand lingering, where one that
releases instantly reads as a snap.

### The bend-plane hint has to keep up

`calculate_bend_plane` carries the previous keyframe's plane forward so a limb passing
through straight keeps its joint on the side it was already on. The early-out
for "nothing to correct at this keyframe" returned without updating it, so the
hint went stale across every uncorrected keyframe -- and when a pair came back
into contact on a near-straight chain, the solve was handed a plane from
before the limb moved. That is the knee-swing this section already records,
returning through the door marked *nothing to do here*. The early-out now
updates the hint from the uncorrected pose before returning.

### What it costs, which is less than it sounds

**No fixed-rate resampling.** The solve needs a whole limb at one instant, so
it needs a single time line -- but taking the union of the clip's own key times
gives one for free here. Measured on the Mesh2Motion export: every clip in it
has at most *two* distinct time arrays, a dense LINEAR one for the bones that
move and a two-key STEP one for the bones that do not. So the union is the
dense array, and the retarget's "one source key, one destination key" property
survives for the bones that had keys.

A clip whose pairs are never in contact keeps the tracks it arrived with --
same keys, same interpolation, same values -- rather than a re-baked copy of
itself. A limb the clip never animates is left alone rather than corrected into
the source's rest pose, so a clip that drives nothing below the chest still
drives nothing below the chest, which is what `calculate_animation_mask_below` layering
depends on.

The cost is a hierarchy walk per keyframe at load, and nothing per frame ever.

### Verified, and how the verification failed the first time

The maths was built in numpy against the three real files and the Odin checked
against it: at every keyframe of `Pistol_Reload` the two agree on both hands'
world positions to 0.1mm.

**That was not enough, and it is worth being precise about why.** The numpy
check confirmed the implementation computed what was intended. It could not
confirm the intention, because both wrong designs put the hand exactly where
they were asked to -- the error was in the target, and a check that recomputes
the target cannot see it. What found both was running the game and looking at
the character: once for a hand behind the back, once for a knee that snapped.

The measurements that *do* generalise, and that this pass is now checked
against, are the ones phrased as comparisons against the rotation-only path
rather than against the target: how far a hand moved from where the angles put
it, and how far a joint travelled between two adjacent keyframes against how
far the source's did. A correction that damages a pose shows up in the first;
one that snaps shows up in the second.

### Not done, and why

- **The clavicle is not corrected**, though it is the bone most responsible
  for the error. Asking one at 0.48x the length to travel the whole difference
  reads as a shrug, and the pair correction absorbs the same error without
  moving anything visible.
- **A hand touching the *body*** -- on a hip, on the opposite shoulder -- is
  not corrected. It is the same class of problem and needs the same treatment
  against a different reference; nothing in hand needs it yet.
- **No ground contact pass.** Feet land where the angles put them, which is
  not the same as planted. That wants foot IK against a collision result,
  which is a different subsystem's problem. This is now the *only* thing
  acting on foot placement, since the leg pair came out of `HUMANOID_PAIRS` --
  see "Clamping, and the leg rule that caused it".
- **Fingers.** Three-bone chains, and the pair that would matter is a finger
  against the other hand's prop, which is not a relationship this table can
  name.

## Hair and clothing

`spring_bones.odin` moves them, from the settings `vrm_nri.odin` reads:

```odin
hair := mb.create_spring_bones(model)
mb.update_animator(&animator, model, delta_time)
mb.update_spring_bones(&hair, model, &animator, transform, delta_time)
```

- **The step is the VRM specification's**, checked against `development/verify_spring_bones.py`, collisions included, to a fiftieth of a millimetre.
- **The two versions agree.** The 0.0 and 1.0 exports of one character keep these settings in unlike forms and with unlike axes; walked on the spot
  for three seconds, all 66 joints they share end within a thousandth of a millimetre. (0.0 writes a collider's offset with z the
  other way from the rest of the file.)
- **VRoid ties its springs to the character's root** (`center` is node 0 in both exports), so as written a run or a turn does not move the hair. `travel`
  gives some of that back: 0.25 by default, a soft sway at a walk and swept-back hair at a sprint. At 1 a sprint holds it out flat.
- **Frame rate.** The specification moves by a share a frame, whatever its length. Here its numbers mean what they do at 60, and at 30, 144 or 240 the
  worst joint of a turning walk is up to 2 cm from there at the default travel, a shirt hem in full swing.
- Costs about 10 microseconds a character on the PC, beside 4 for the animator.

### A model whose file has no such bones

A character that is not a VRM often has hair that is one mesh on the head, and clothes that only follow the body. `sway_bones_nri.odin` gives
those meshes bones and springs as the model loads, and the three calls above then move them:

```odin
sway := [?]mb.Model_Sway{{
	meshes = {"Skirt", "Belt"}, anchor = "Hips", top = 0.96, bottom = 0.69, chains = 32, bones = 5,
	stiffness = 6, gravity = 0.3, drag = 0.35, radius = 0.004,
}}
model, ok := mb.load_model_with_sway_checked("character.glb", sway[:])
```

- `meshes` are the names of the nodes the meshes are on, and `top` and `bottom` heights in the model's own space.
- **Hair** (a mesh skinned to nothing) hangs from the anchor and needs `colliders`, capsules between two bones, for what it must stay out of.
- **Cloth** (a skinned mesh) goes on moving as the file's weights have it, with the sway added. It never sways in past where the file has it,
  so it needs no colliders, but one the file lets the body through still does. `radius` holds it that much further out.

## The face

Ask for what the face should mean, and any VRM character of either version answers (`expression.odin`):

```odin
mb.set_expression_weight(&animator, model, .HAPPY, 1)
mb.set_expression_weight(&animator, model, .BLINK, blink)
```

VRoid writes 14: `NEUTRAL`, five moods, `BLINK` with left and right, and the vowels `AA IH OU EE OH`. They add up, so a character can talk and
blink at once. `HAPPY` already shuts VRoid's eyes, so do not blink over it.

Underneath, a VRoid face has 57 shapes, and `morph.odin` blends them. They can be set one at a time too:

```odin
mb.set_morph_weight(&animator, model, "Fcl_ALL_Joy", 1)
```

- `Fcl_ALL_*` are whole expressions; `Fcl_BRW_*`, `Fcl_EYE_*`, `Fcl_MTH_*` and `Fcl_HA_*` the brows, eyes, mouth and teeth alone. `Fcl_MTH_A` to `_O` are the
  vowels, `Fcl_EYE_Close` a blink. `get_morph_names` lists them.
- Both exports hold the same shapes under the same names, to the last digit once the 0.0 one is turned.
- The blend is on the CPU: about 50 microseconds a character on the PC while its face changes, and nothing to speak of while it holds still.
- The 3DS and the Vita have none yet: a `.mbm` leaves them out.

## The toon look

Drawn as it is, a VRoid character takes the ordinary light, which rounds its face and greys its colours. Its own material, MToon, is
one colour in the light and another out of it. The shader is optional: copy `matchbox/optional/shaders/mtoon.pc.*` and
`mtoon_skinned.pc.*` into `assets/pc/shaders`, then

```odin
toon := mb.load_shader("mtoon")
mb.set_shader(toon)
mb.render_model(model, animator, transform)
mb.set_shader({})
```

`render_model` gives the shader each part's own settings, `part.toon` (`Toon_Material`, `toon.odin`), so there is nothing to set. A model that is
not a VRM works too: its parts have none, and are shaded with `mbi.model_settings.default_toon`.

- **`shift`** is why a VRoid face has no shadow across it: 0.71, where its clothes have about 0. The neck and hair keep theirs.
- **Only the first sun shows the shade colour.** Other lights only add, or a second sun would light the side it cannot reach.
- **A cast shadow is the shade colour too**, not a darkening of its own.
- **Without a tonemap a surface gets no brighter than it was painted**, so a strong ambient does not bleach the skin.
- **`rim`** is light along the edges, added on top: a thin one on VRoid's skin, hair and clothes. A matcap (a picture of a lit ball, for a painted-on
  sheen) goes with it; VRoid's are all black, so they add nothing until a game gives a part one.
- **`outline`** is a dark line round the part. VRoid gives the skin and clothes one 0.8 mm wide and the hair none, and keeps it off the eyes and mouth with a
  picture. That is thin: at a distance it is less than a pixel. For a line as wide however far off the character is, a game sets
  `mode = .SCREEN` and a `width` that is a share of the picture's height (0.004 is 4 pixels of 1000).
- **An outline is a second draw of the part**, the mesh pushed out along its normals and inside out. It casts no shadow, and a see-through part, a
  part drawn with no depth test and `render_model_instanced`'s copies have none.

0.0's settings are changed to 1.0's as they are read; the two exports of one character come out the same to six digits.

## Not read from the file

- **An expression's colours and texture shifts** (`materialValues`, `materialColorBinds`, `textureTransformBinds`): only its shapes are used. VRoid writes none.
- **The rest of MToon**: the shading shift, shading grade and rim multiply textures, and moving textures.
- **`VRMC_node_constraint`**, twist bones that follow another, and **`meta`**, the author and licence.
- **Where the eyes look**: a character's `lookAt` settings, and a `.vrma`'s gaze.

## Related

- `docs/cascadeur_vroid_mapping.md`: rigging a VRoid export in Cascadeur, and getting its clips back onto the character.
- `development/verify_retarget.py`: the independent check of the maths.
