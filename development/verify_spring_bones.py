"""The VRM 1.0 specification's spring bone step, in world space and with rotation matrices, for the rig in
matchbox/spring_bones_windows_test.odin. That code works in the model's space with quaternions, so the two agree only if both are right.
Run it to print the numbers the test expects: python development/verify_spring_bones.py"""
import numpy as np

def turn(axis, angle):
    x, y, z = np.array(axis, float) / np.linalg.norm(axis)
    k = np.array([[0, -z, y], [z, 0, -x], [-y, x, 0]])
    return np.eye(3) + np.sin(angle) * k + (1 - np.cos(angle)) * (k @ k)

def between(a, b):  # the shortest turn from a to b
    a, b = a / np.linalg.norm(a), b / np.linalg.norm(b)
    axis = np.cross(a, b)
    return np.eye(3) if np.linalg.norm(axis) < 1e-12 else turn(axis, np.arctan2(np.linalg.norm(axis), a @ b))

HEAD = np.array([0, 1, 0.0])
JOINTS = [  # position under the parent, rest rotation, far end
    (np.array([0, 0.2, -0.1]), np.eye(3), np.array([0, -0.1, 0])),
    (np.array([0, -0.1, 0]), turn([1, 0, 0], np.radians(20)), np.array([0, -0.12, 0.02])),
]
STIFFNESS, GRAVITY, DRAG, RADIUS = 0.8, np.array([0, -0.3, 0]), 0.4, 0.02
BALL, BALL_RADIUS = np.array([0, 0.08, 0.0]), 0.15
DT = 1 / 60

def pose(frame, tails, step):
    t = frame * DT
    rotation, position = turn([0, 1, 0], 2 * t), np.array([0.5 * t, 0, 1.5 * t])
    ball = position + rotation @ (HEAD + BALL)
    parent_rotation, parent_position = rotation, position + rotation @ HEAD
    ends = []
    for index, (offset, rest, end) in enumerate(JOINTS):
        head = parent_position + parent_rotation @ offset
        home, length = parent_rotation @ rest @ end, np.linalg.norm(end)
        if not step:
            tails.append([head + home, head + home])
        else:
            current, previous = tails[index]
            new = current + (current - previous) * (1 - DRAG) + DT * home / length * STIFFNESS + DT * GRAVITY
            new = head + (new - head) / np.linalg.norm(new - head) * length
            away = new - ball
            if np.linalg.norm(away) < BALL_RADIUS + RADIUS:
                new = ball + away / np.linalg.norm(away) * (BALL_RADIUS + RADIUS)
                new = head + (new - head) / np.linalg.norm(new - head) * length
                pose.hits += 1
            tails[index] = [new, current]
        local = (parent_rotation @ rest).T @ (tails[index][0] - head)
        parent_rotation, parent_position = parent_rotation @ rest @ between(end, local), head
        ends.append(rotation.T @ (tails[index][0] - position))  # in the model's space, as the test sees them
    return ends

pose.hits = 0
tails = []
pose(0, tails, False)
for frame in range(1, 41):
    ends = pose(frame, tails, True)
    if frame in (5, 15, 40):
        print(frame, " ".join("{%.6f, %.6f, %.6f}" % tuple(end) for end in ends), "collisions so far", pose.hits)
