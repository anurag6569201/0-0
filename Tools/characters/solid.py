"""Measures how thick a body is, so that the app can keep its arms and legs out of it.

    python3 Tools/characters/solid.py

Run it from the top of the repository, after fit.py. For every character it writes solid.json: the outline of the
trunk and the head, which fit.py has worked out already, and the thickness of every part of the arms and legs.
"""
import glob, json, os, struct, sys, zlib
import numpy as np
sys.path.insert(0, os.path.dirname(__file__))
import dae

A = 'Pet/Assets.scnassets/'
NEXT = {'Arm': 'ForeArm', 'ForeArm': 'Hand', 'Hand': 'HandMiddle1', 'UpLeg': 'Leg', 'Leg': 'Foot', 'Foot': 'ToeBase'}

def limbs(points, share, joint):
    """Half the thickness at both ends of every bone, the middle of left and right."""
    out = {}
    for part, to in NEXT.items():
        ends = [[], []]
        for side in ('Left', 'Right'):
            a, b = joint[side + part], joint[side + to]
            p = points[share(side + part) > 0.6] - a
            d = b - a; long = np.linalg.norm(d); d = d / long
            t = p @ d / long; r = np.linalg.norm(p - (p @ d)[:, None] * d, axis=1)
            for e, (low, high) in enumerate(((0.0, 0.45), (0.55, 1.0))):
                m = (t > low) & (t < high)
                if m.sum() > 5: ends[e].append(np.median(r[m]))
        near, far = [float(np.mean(e)) if e else None for e in ends]
        out[part] = [near or far, far or near]
    return out

def save(folder, shape, parts):
    os.makedirs(A + folder, exist_ok=True)
    json.dump(dict(shape=shape, limbs=parts), open(f'{A}{folder}/solid.json', 'w'))
    print(folder, {k: [round(x, 1) for x in v] for k, v in parts.items()})

for path in sorted(glob.glob(A + 'characters/*/body.dat')):
    data = zlib.decompress(open(path, 'rb').read(), -15)
    length = struct.unpack('<I', data[:4])[0]; info = json.loads(data[4:4 + length])
    at, n = 4 + length + (4 - (length + 4) % 4) % 4, info['points']
    P = np.frombuffer(data, '<f4', n * 3, at).reshape(-1, 3)
    W = np.frombuffer(data, '<f4', n * 4, at + n * 32).reshape(-1, 4); B = np.frombuffer(data, '<u2', n * 4, at + n * 48).reshape(-1, 4)
    names = [b['name'] for b in info['bones']]
    joint = {b['name']: np.linalg.inv(np.array(b['inverse']).reshape(4, 4).T)[:3, 3] for b in info['bones']}
    save(os.path.relpath(os.path.dirname(path), A), info['shape'], limbs(P, lambda name: (W * (B == names.index(name))).sum(1), joint))
first = dae.load(A + 'character.dae')
save('characters/jackie', info['firstShape'], limbs(
    first['P'], lambda name: np.array([sum(w for n, w in i if n == name) for i in first['infl']]), {n: m[:3, 3] for n, m in first['bind'].items()}))
