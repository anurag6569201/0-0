"""Prepares a Mixamo character so that it can use all the moves made for the first one.

    python3 Tools/characters/fit.py <name> <folder with the downloaded .dae and its textures>

The character keeps its own proportions. Its joints are only turned to point the same way at rest as the joints of
the first character, and body.dat says how far each joint is from where the first character has it.
Needs numpy, scipy and Pillow. Run it from the top of the repository.
"""
import glob, json, os, struct, sys, zlib
import numpy as np
from PIL import Image
from scipy import ndimage as nd
from scipy.sparse import coo_matrix
from scipy.sparse.csgraph import connected_components
sys.path.insert(0, os.path.dirname(__file__))
import dae

A = 'Pet/Assets.scnassets/'
name, folder = sys.argv[1], sys.argv[2]
out = f'{A}characters/{name}/'
os.makedirs(out, exist_ok=True)
first = dae.load(A + 'character.dae')
own = dae.load(glob.glob(folder + '/*.dae')[0])

def turn(a, b):
    """The smallest rotation that takes direction a to direction b."""
    a, b = a / np.linalg.norm(a), b / np.linalg.norm(b)
    v, c = np.cross(a, b), a @ b
    k = np.array([[0, -v[2], v[1]], [v[2], 0, -v[0]], [-v[1], v[0], 0]])
    return np.eye(3) + k + k @ k / (1 + c)

def unscaled(m):
    u, _, w = np.linalg.svd(m[:3, :3])
    return u @ w

floor = own['P'][:, 1].min()
size = first['bind']['Hips'][1, 3] / (own['bind']['Hips'][1, 3] - floor)
# Broad characters are made a little leaner, so they go with the others. The legs keep their length.
lean = {'aj': 0.75, 'ninja': 0.88, 'copzombie': 0.88}.get(name, 1)
middle = np.array([0, first['bind']['Hips'][1, 3], (own['bind']['Hips'][2, 3]) * size])
def at(p):
    q = (np.asarray(p, float) - [0, floor, 0]) * size - middle
    return np.stack([q[..., 0] * lean, np.where(q[..., 1] > 0, q[..., 1] * lean, q[..., 1]), q[..., 2] * lean], -1) + middle
bones = [n for n in first['bind'] if n in own['bind']]
small = {'aj': 0.84}.get(name, 1)
spot = {n: at(own['bind'][n][:3, 3]) for n in own['bind']}
spot0 = {n: first['bind'][n][:3, 3] for n in first['bind']}

next_joint = {'Arm': 'ForeArm', 'ForeArm': 'Hand', 'UpLeg': 'Leg', 'Leg': 'Foot'}
rest = {}
for n in sorted(bones, key=lambda n: len(n)):
    side = 'Left' if n.startswith('Left') else 'Right' if n.startswith('Right') else ''
    part = n[len(side):]
    to = side + next_joint[part] if part in next_joint else None
    if part.startswith('Hand') and part[-1].isdigit():
        to = n[:-1] + str(int(part[-1]) + 1)
    r = np.eye(3)
    if to in spot and to in spot0:
        r = turn(spot0[to] - spot0[n], spot[to] - spot[n])
    rest[n] = r
for side in ('Left', 'Right'):
    rest[side + 'Hand'] = rest[side + 'ForeArm']
    for n in bones:  # The last joint of a finger goes on the way the one before it does.
        if n.startswith(side + 'Hand') and n[-1].isdigit() and np.allclose(rest[n], np.eye(3)):
            rest[n] = rest.get(n[:-1] + str(int(n[-1]) - 1), rest[side + 'Hand'])
frame = {n: rest[n] @ unscaled(first['bind'][n]) for n in bones}

def parent(n):
    p = first['parent'].get(n)
    while p is not None and p not in bones: p = first['parent'].get(p)
    return p

shift = {}
for n in bones:
    p = parent(n)
    if p is None: shift[n] = np.zeros(3); continue
    shift[n] = frame[p].T @ (spot[n] - spot[p]) - unscaled(first['bind'][p]).T @ (spot0[n] - spot0[p])

# Every corner of the mesh once. Some characters have two sets of textures, side by side in the texture coordinates.
def files(kind):
    # Some come with a spare picture of the body without clothes.
    return sorted(f for f in glob.glob(folder + '/textures/*.*g') if kind in f.lower() and '_body' not in f.lower().rsplit('/', 1)[-1])
pages = len(files('diffuse'))
# Aj's eyes, mouth and brows are cards with a picture of their own that has many faces. The first row is used.
faces = glob.glob(folder + '/textures/*FacialAnimMap.png')
def is_face(piece): return bool(faces) and any(k in piece for k in ('Eyes', 'h_Geo', 'Brows'))
if faces:
    pages = 2
    for p in own['parts']:
        if is_face(p['piece']): p['uv'] = np.c_[p['uv'][:, 0] + 1, (p['uv'][:, 1] - 0.9) * 10]
for p in own['parts']:
    # Hair of its own always uses the second set.
    if pages == 2 and 'Hair' in p['piece'] and p['uv'][:, 0].max() < 1.01: p['uv'] = p['uv'] + [1, 0]
# James's file does not say which faces use his second set. It has his shoes and his cap.
second = {'james': lambda low, high: high[1] < 23 or (low[1] > 170.5 and max(-low[0], high[0]) < 8.5 and high[0] - low[0] > 6)}
if name in second:
    p = own['parts'][0]
    corners = np.arange(len(p['v'])).reshape(-1, 3)
    _, k = np.unique(np.c_[p['v'], np.round(p['uv'] * 20000)].astype(np.int64), axis=0, return_inverse=True)
    k = k.reshape(-1)[corners]
    links = coo_matrix((np.ones(2 * len(k)), (np.r_[k[:, 0], k[:, 0]], np.r_[k[:, 1], k[:, 2]])), (k.max() + 1,) * 2)
    patch = connected_components(links, False)[1][k[:, 0]]
    for i in range(patch.max() + 1):
        q = own['P'][p['v'][corners[patch == i]]].reshape(-1, 3)
        if second[name](q.min(0), q.max(0)): p['uv'][corners[patch == i].reshape(-1)] += [1, 0]
part = {k: np.concatenate([p[k] for p in own['parts']]) for k in ('vc', 'v', 'n', 'uv')}
pieces = sorted({p['piece'] for p in own['parts']})
piece = np.concatenate([np.full(len(p['v']), pieces.index(p['piece'])) for p in own['parts']])
uv = part['uv'].copy()
uv[:, 0] /= pages
uv[:, 1] = 1 - uv[:, 1]
start = np.r_[0, np.cumsum(part['vc'])]
tris = np.concatenate([np.c_[start[:-1][part['vc'] > k + 1], start[:-1][part['vc'] > k + 1] + k, start[:-1][part['vc'] > k + 1] + k + 1] for k in range(1, part['vc'].max() - 1)])
key = np.c_[piece, part['v'], np.round(part['n'] * 200), np.round(uv * 20000)].astype(np.int64)
_, one, inverse = np.unique(key, axis=0, return_index=True, return_inverse=True)
inverse = inverse.reshape(-1)
tris = inverse[tris]

def texture(kind):
    page = Image.new('RGBA', (2048, 2048), (90, 90, 90, 255))
    for i, f in enumerate(files(kind)[:pages]): page.paste(Image.open(f).convert('RGBA').resize((2048 // pages, 2048), Image.LANCZOS), (i * 2048 // pages, 0))
    if faces:
        strip = Image.new('RGBA', (1024, 2048), {'normal': (128, 128, 255, 255), 'glossiness': (110, 110, 110, 255)}.get(kind, (0, 0, 0, 0)))
        if kind == 'diffuse':
            sheet = Image.open(faces[0]).convert('RGBA'); n = sheet.width // 10
            row = sheet.crop((0, 0, sheet.width, n)); row.paste(sheet.crop((n * 6, n, n * 7, n * 2)), (n * 6, 0))  # The smile is in the second row.
            strip = row.resize((1024, 2048), Image.LANCZOS)
        page.paste(strip, (1024, 0))
    return page
diffuse = texture('diffuse')
# Eyelashes are painted on see-through cards. At this size they are only noise.
clear = np.array(diffuse)[..., 3]
mid = uv[one][tris].mean(1)
solid = clear[np.clip((mid[:, 1] * 2048).astype(int), 0, 2047), np.clip((mid[:, 0] * 2048).astype(int), 0, 2047)] > 128
lashes = np.array(['yelash' in p for p in pieces])[piece[one][tris[:, 0]]]
hair = np.array([p.endswith('HairMesh') for p in pieces])[piece[one][tris[:, 0]]]
cards = np.array([is_face(p) for p in pieces])[piece[one][tris[:, 0]]]
solid = (solid | hair | cards) & ~lashes
print(name, 'size %.3f' % size, 'pages', pages, 'corners', len(one), 'triangles', len(tris), 'see-through', int((~solid).sum()))
tris = tris[solid]
keeps_clear = hair.any() or cards.any()
if hair.any():
    # Colour below the see-through parts, so that nothing shines through at the edges of the strands.
    a = np.array(diffuse)
    near = nd.distance_transform_edt(a[..., 3] < 200, return_distances=False, return_indices=True)
    a[..., :3] = a[near[0], near[1], :3]
    # Seen from as far away as the pet is, thin strands have to be fuller or the hair looks like static.
    a[..., 3] = np.clip(nd.gaussian_filter(a[..., 3].astype(float), 1.2) * 3, 0, 255)
    diffuse = Image.fromarray(a)
(diffuse if keeps_clear else diffuse.convert('RGB')).save(out + 'diffuse.png')
texture('normal').convert('RGB').save(out + 'normal.png')
Image.fromarray(255 - np.array(texture('glossiness').convert('L'))).save(out + 'roughness.png')

vertex = part['v'][one]
placed = at(own['P'])
if small != 1:  # A smaller head, from where it sits on the neck.
    part_of_head = np.array([sum(w for n, w in i if n in own['bind'] and (n.startswith('Head') or own['parent'].get(n) == 'Head')) for i in own['infl']])
    placed = placed + ((placed - spot['Head']) * (small - 1)) * part_of_head[:, None]
points = placed[vertex].astype('<f4')
normals = part['n'][one].astype('<f4')
weights, joints = np.zeros((len(one), 4), '<f4'), np.zeros((len(one), 4), '<u2')
def known(n):
    while n not in bones: n = own['parent'].get(n) or 'Hips'
    return bones.index(n)
table = {}
for i, v in enumerate(vertex):
    if v not in table:
        total = {}
        for n, w in own['infl'][v]: k = known(n); total[k] = total.get(k, 0) + w
        best = sorted(total.items(), key=lambda t: -t[1])[:4]
        table[v] = ([k for k, _ in best] + [0] * 4)[:4], ([w / sum(w for _, w in best) for _, w in best] + [0] * 4)[:4]
    joints[i], weights[i] = table[v]

# The shape of the body without the arms, so that hands can stay the same distance from it on everyone.
steps, sectors = 4, 36
def shape(bind, points, faces, infl, scale=lambda p: p):
    place = {n: scale(m[:3, 3]) for n, m in bind.items()}
    arms = np.array([sum(w for n, w in i if any(k in n for k in ('Arm', 'Hand'))) for i in infl])
    def group(*names): return np.array([sum(w for n, w in i if n in names) for i in infl])
    keep = arms[faces].max(1) < 0.35
    f = faces[keep]
    rng = np.random.default_rng(1); a = rng.dirichlet((1, 1, 1), (len(f), 12))
    q = np.einsum('fij,fjk->fik', a, points[f]).reshape(-1, 3)
    q = q[np.abs(q[:, 0]) < abs(place['LeftArm'][0]) * 1.05]
    top = np.percentile(q[:, 1], 99.5)
    marks = [place['LeftLeg'][1], place['LeftUpLeg'][1], place['Spine'][1], place['Spine1'][1], place['Spine2'][1], place['Neck'][1], place['Head'][1], top]
    marks = np.maximum.accumulate(np.array(marks) + np.arange(len(marks)) * 0.01)
    level = np.interp(q[:, 1], marks, np.arange(len(marks))) * steps
    rows = (len(marks) - 1) * steps + 1
    axis, table = np.zeros(rows), np.full((rows, sectors), np.nan)
    for i in range(rows):
        m = np.abs(level - i) < 0.8
        if m.sum() < 20: continue
        z = q[m, 2]; axis[i] = (np.percentile(z, 2) + np.percentile(z, 98)) / 2
    axis = nd.gaussian_filter1d(axis, 1.5, mode='nearest')
    for i in range(rows):
        m = np.abs(level - i) < 0.8
        angle = np.arctan2(q[m, 2] - axis[i], q[m, 0]); far = np.hypot(q[m, 0], q[m, 2] - axis[i]); k = np.floor((angle + np.pi) / (2 * np.pi) * sectors).astype(int) % sectors
        for j in range(sectors):
            if (k == j).sum() > 2: table[i, j] = np.percentile(far[k == j], 92)
        row = table[i]
        if np.isnan(row).all(): table[i] = table[i - 1] if i else 8; continue
        known = np.where(~np.isnan(row))[0]
        table[i] = np.interp(np.arange(sectors), np.r_[known - sectors, known, known + sectors], np.tile(row[known], 3))
    table = nd.gaussian_filter(table, (0.8, 0.8), mode=('nearest', 'wrap'))
    thick = []
    for one_bone, a_, b_ in (('LeftArm', 'LeftArm', 'LeftForeArm'), ('LeftForeArm', 'LeftForeArm', 'LeftHand')):
        v = points[group(one_bone) > 0.7]; d = place[b_] - place[a_]; d = d / np.linalg.norm(d); o = v - place[a_]
        thick.append(float(np.median(np.linalg.norm(o - (o @ d)[:, None] * d, axis=1))))
    return dict(marks=marks.tolist(), axis=axis.tolist(), table=table.reshape(-1).tolist(), arm=thick)
def faces_of(character):
    result = []
    for p in character['parts']:
        s0 = np.r_[0, np.cumsum(p['vc'])]
        for k in range(1, p['vc'].max() - 1):
            m = p['vc'] > k + 1; b = s0[:-1][m]; result.append(np.c_[p['v'][b], p['v'][b + k], p['v'][b + k + 1]])
    return np.concatenate(result)
shapes = [shape(first['bind'], first['P'], faces_of(first), first['infl']), shape(own['bind'], placed, faces_of(own), own['infl'], at)]
# Hands go round a face, not round a big head of hair or a cap.
t0, t1 = [np.array(x['table']).reshape(-1, sectors) for x in shapes]
t1[5 * steps + 2:] = np.minimum(t1[5 * steps + 2:], t0[5 * steps + 2:] + 2)
shapes[1]['table'] = t1.reshape(-1).tolist()
print('  arm thickness', [[round(a, 1) for a in x['arm']] for x in shapes], 'waist', [round(float(np.array(x['table']).reshape(-1, sectors)[2 * steps, 0]), 1) for x in shapes], 'chest', [round(float(np.array(x['table']).reshape(-1, sectors)[4 * steps, 27]), 1) for x in shapes])
info = dict(firstShape=shapes[0], shape=shapes[1], points=len(one), triangles=len(tris), bones=[dict(
    name=n, shift=[float(x) for x in shift[n]],
    # Column by column, the way SceneKit has it.
    inverse=[float(x) for x in np.linalg.inv(np.block([[frame[n], spot[n][:, None]], [np.zeros((1, 3)), np.ones((1, 1))]])).T.reshape(-1)]
) for n in bones])
head = json.dumps(info).encode()
raw = struct.pack('<I', len(head)) + head + b' ' * (-(len(head) + 4) % 4)
raw += points.tobytes() + normals.tobytes() + uv[one].astype('<f4').tobytes() + weights.tobytes() + joints.tobytes() + tris.astype('<u4').tobytes()
np.savez_compressed(os.path.join(folder, 'mesh.npz'), points=points, uv=uv[one], tris=tris, piece=piece[one], pieces=pieces)
c = zlib.compressobj(9, zlib.DEFLATED, -15)
open(out + 'body.dat', 'wb').write(c.compress(raw) + c.flush())
print('  largest shifts', sorted(((round(float(np.linalg.norm(v)), 1), n) for n, v in shift.items()), reverse=True)[:6], 'height %.0f' % points[:, 1].max())
