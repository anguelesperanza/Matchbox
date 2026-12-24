"""Writes development/testdata/models/test_morph.glb: the model Matchbox's morphs are tested with (matchbox/morph_windows_test.odin).

    python development/make_test_morph_model.py

The arm of make_test_skinned_model.py with two shapes, and a triangle beside it with one of the same name.
  node 0 "face": the arm's ribbon, skinned. Weights start at (0, 0.25)
      "Smile"  the tip (vertices 4, 5) up 0.5, its normals (1, 0, -1) further on
      "Blink"  vertex 2 towards +Z by 0.25: a sparse accessor with no base, as Blender writes one, and no normals
  node 5 "teeth": a triangle with no normals, on a node moved (0, 0, 1), turned 90 degrees about Z and scaled 2. The mesh starts
      its weight at 0 and the node says 0.5, which wins
      "Smile"  vertex 1 towards +Z by 1
  clip "Talk", 2 s:  face LINEAR (0, 1) (1, 0) (0, 1) at 0, 1, 2;  teeth STEP 0, 1 at 0, 1
  clip "Ease", 1 s:  face CUBICSPLINE, Smile 0 -> 1 with a tangent of 2 out of the first key, Blink 0 throughout
  clip "Bytes", 1 s: face as normalised bytes (255, 51)
  clip "Nod", 1 s:   J2 turns; no weights at all
"""
import os, struct
from make_test_skinned_model import Builder, FLOAT, U8, U16, pack, quat_z, skinned_mesh, trs, write_glb
import numpy as np

b = Builder()
positions = [(0, .85, 0), (0, 1.15, 0), (1, .85, 0), (1, 1.15, 0), (2, .85, 0), (2, 1.15, 0)]
joints = [(0, 0, 0, 0), (0, 0, 0, 0), (0, 1, 0, 0), (0, 1, 0, 0), (1, 2, 0, 0), (1, 2, 0, 0)]
weights = [(1, 0, 0, 0), (1, 0, 0, 0), (.5, .5, 0, 0), (.5, .5, 0, 0), (.25, .75, 0, 0), (.25, .75, 0, 0)]
binds = [np.linalg.inv(trs((x, 1, 0), (0, 0, 0, 1), (1, 1, 1))) for x in (0, 1, 2)]
face, ibm = skinned_mesh(b, positions, joints, weights, [0, 2, 1, 2, 3, 1, 2, 4, 3, 4, 5, 3], 3, binds)

def vec3s(rows): return b.accessor(pack("<3f", rows), FLOAT, len(rows), "VEC3")
def floats(values): return b.accessor(struct.pack(f"<{len(values)}f", *values), FLOAT, len(values), "SCALAR", min=[min(values)], max=[max(values)])
b.accessors.append({"componentType": FLOAT, "count": 6, "type": "VEC3", "sparse": {"count": 1,
    "indices": {"bufferView": b.view(struct.pack("<H", 2)), "componentType": U16}, "values": {"bufferView": b.view(struct.pack("<3f", 0, 0, .25))}}})
blink = len(b.accessors) - 1
face["targets"] = [{"POSITION": vec3s([(0, 0, 0)] * 4 + [(0, .5, 0)] * 2), "NORMAL": vec3s([(0, 0, 0)] * 4 + [(1, 0, -1)] * 2)}, {"POSITION": blink}]
teeth = {"attributes": {"POSITION": b.accessor(pack("<3f", [(0, 0, 0), (1, 0, 0), (0, 1, 0)]), FLOAT, 3, "VEC3", 34962, min=[0, 0, 0], max=[1, 1, 0])},
         "targets": [{"POSITION": vec3s([(0, 0, 0), (0, 0, 1), (0, 0, 0)])}]}

def clip(name, *tracks):
    return {"name": name, "samplers": [{"input": i, "output": o, "interpolation": m} for _, _, i, o, m in tracks],
            "channels": [{"sampler": s, "target": {"node": n, "path": p}} for s, (n, p, _, _, _) in enumerate(tracks)]}
clips = [
    clip("Talk", (0, "weights", floats([0, 1, 2]), floats([0, 1, 1, 0, 0, 1]), "LINEAR"), (5, "weights", floats([0, 1]), floats([0, 1]), "STEP")),
    clip("Ease", (0, "weights", floats([0, 1]), floats([0, 0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0]), "CUBICSPLINE")),
    clip("Bytes", (0, "weights", floats([0, 1]), b.accessor(bytes([255, 51, 255, 51]), U8, 4, "SCALAR", normalized=True), "LINEAR")),
    clip("Nod", (4, "rotation", floats([0, 1]), b.accessor(pack("<4f", [quat_z(0), quat_z(30)]), FLOAT, 2, "VEC4"), "LINEAR")),
]
document = {
    "asset": {"version": "2.0", "generator": "development/make_test_morph_model.py"},
    "scene": 0, "scenes": [{"nodes": [0, 1, 5]}],
    "nodes": [{"name": "face", "mesh": 0, "skin": 0}, {"name": "armature", "translation": [0, 1, 0], "children": [2]},
              {"name": "J0", "children": [3]}, {"name": "J1", "translation": [1, 0, 0], "children": [4]}, {"name": "J2", "translation": [1, 0, 0]},
              {"name": "teeth", "mesh": 1, "translation": [0, 0, 1], "rotation": list(quat_z(90)), "scale": [2, 2, 2], "weights": [0.5]}],
    "meshes": [{"primitives": [face], "weights": [0, 0.25], "extras": {"targetNames": ["Smile", "Blink"]}},
               {"primitives": [teeth], "weights": [0], "extras": {"targetNames": ["Smile"]}}],
    "skins": [{"joints": [2, 3, 4], "inverseBindMatrices": ibm, "skeleton": 1}],
    "animations": clips, "bufferViews": b.views, "accessors": b.accessors,
}
write_glb(os.path.join(os.path.dirname(os.path.abspath(__file__)), "testdata", "models", "test_morph.glb"), document, b.blob)
