"""Says which garment every spot of a character's texture belongs to, for the wardrobe.

    python3 Tools/characters/garments.py <name> <folder that fit.py was given>

Run fit.py first. The numbers are the ones in Pet/Wardrobe/Outfit.swift.
"""
import sys, zlib
import numpy as np
from PIL import Image
from scipy import ndimage as nd
from scipy.sparse import coo_matrix
from scipy.sparse.csgraph import connected_components

G = dict(skin=0,hat=1,hatBadge=2,top=3,sleeves=4,trim=5,shoulders=6,badge=7,patch=8,waist=9,trousers=10,cuffs=11,shins=12,socks=13,sockBand=14,shoes=15,toes=16,laces=17,soles=18,goggles=19,lenses=20,pouch=21,hair=22,pins=23,belt=24,choker=25)
name, folder = sys.argv[1], sys.argv[2]
N = 2048
z=np.load(folder+'/mesh.npz',allow_pickle=True); P,UV,T,pc,names=z['points'],z['uv'],z['tris'],z['piece'],z['pieces']
key=np.c_[pc,np.round(P*100),np.round(UV*20000)].astype(np.int64); _,k=np.unique(key,axis=0,return_inverse=True); k=k.reshape(-1)[T]
g=coo_matrix((np.ones(2*len(k)),(np.r_[k[:,0],k[:,0]],np.r_[k[:,1],k[:,2]])),(k.max()+1,)*2); l=connected_components(g,False)[1][k[:,0]]
order=np.argsort(-np.bincount(l)); rank=np.empty_like(order); rank[order]=np.arange(len(order)); lab=rank[l]
isl=np.full((N,N),-1,np.int16); pos=np.zeros((N,N,3),np.float32)
for t,(tri,i) in enumerate(zip(T,lab)):
    uv=UV[tri]*N-.5; p=P[tri]; lo=np.maximum(np.floor(uv.min(0)).astype(int),0); hi=np.minimum(np.ceil(uv.max(0)).astype(int)+1,N)
    if (hi<=lo).any(): continue
    a,b,d=uv; den=(b[1]-d[1])*(a[0]-d[0])+(d[0]-b[0])*(a[1]-d[1])
    if abs(den)<1e-9: continue
    x,y=np.meshgrid(np.arange(lo[0],hi[0]),np.arange(lo[1],hi[1])); w0=((b[1]-d[1])*(x-d[0])+(d[0]-b[0])*(y-d[1]))/den; w1=((d[1]-a[1])*(x-d[0])+(a[0]-d[0])*(y-d[1]))/den; w2=1-w0-w1
    q=(w0>=-1e-3)&(w1>=-1e-3)&(w2>=-1e-3); X,Y=x[q],y[q]; isl[Y,X]=i; pos[Y,X]=w0[q][:,None]*p[0]+w1[q][:,None]*p[1]+w2[q][:,None]*p[2]

A = np.array(Image.open(f'Pet/Assets.scnassets/characters/{name}/diffuse.png').convert('RGB')).astype(np.float32)
lum = nd.gaussian_filter(A @ np.array([.299,.587,.114], np.float32), 0.8)
r, g, b = A[..., 0], A[..., 1], A[..., 2]
X, Y, Z = pos[..., 0], pos[..., 1], pos[..., 2]
hue = np.array(Image.fromarray(A.astype(np.uint8)).convert('HSV')).astype(int)
H, S = hue[..., 0], hue[..., 1]
gid = np.zeros((N, N), np.uint8)
I = lambda *k: np.isin(isl, k)
part = np.array([str(n) for n in names])
of = lambda text: np.isin(isl, [i for i in range(len(order)) if (lab == i).any() and text in part[pc[T[lab == i][0, 0]]]])
on = isl >= 0
def put(mask, what): gid[mask & on] = G[what]
def clean(mask, size=5): return nd.binary_opening(nd.binary_closing(mask, iterations=size // 2), iterations=size // 2)

if name == 'michelle':
    top = I(9, 18); put(top, 'top'); put(top & (lum < 75), 'trim'); put(top & (b > r + 40), 'trim')
    legs = I(12, 20, 22); put(legs, 'trousers'); put(legs & (Y > 60) & clean(S < 90), 'belt'); put(legs & (b > r + 30), 'patch')
    ears = I(3, 4, 7, 8, 10, 11); put(ears, 'hat'); put(ears & (g > 130), 'hatBadge')
    put(I(27, 30), 'goggles'); put(on & (isl > 43) & (r > 190) & (g < 190) & (Y > 131) & (Y < 142) & (Z > 5), 'lenses')
    hair = (I(5, 6) | (on & (isl >= 33) & ~I(39, 40) & (Y > 124) & (S < 90) & (lum < 90))); put(hair, 'hair'); put(on & (Y > 124) & (b > r + 40), 'pins')
    shoe = on & (Y < 13) & (isl != 39) & (isl != 40); put(shoe, 'shoes'); put(shoe & (b > r + 40), 'laces'); put(shoe & (r > 150) & (g < 90), 'toes'); put(shoe & (r > 150) & (g > 150) & (b > 150), 'soles')
    put(on & (Y > 8) & (Y < 26) & (S < 60) & (lum < 80) & (isl > 43), 'cuffs')
elif name == 'ninja':
    cloth = I(2, 4); strap = clean(nd.gaussian_filter(lum, 3) < 43, 7)
    put(cloth, 'top'); put(cloth & (Y < 105), 'waist'); put(cloth & strap, 'belt')
    put(I(17, 18), 'pouch'); put(I(3), 'hat'); put(I(9), 'choker'); put(I(5, 6), 'trousers'); put(I(11, 12), 'socks'); put(I(13, 14), 'shoes')
    put(I(7, 8) & (nd.gaussian_filter(r - b, 3) < 10), 'sleeves')
elif name == 'kachujin':
    red = on & (r > g * 2.2) & (r > 45) & ~I(0, 14, 21, 22, 24, 3); red = clean(red)
    put(I(13), 'sleeves'); put(I(11, 15), 'top'); put(I(11, 13, 15) & (nd.gaussian_filter(r - g, 2) < 25), 'trim')
    put(I(15) & (lum > 95) & (S < 90), 'waist'); put(I(7, 46), 'choker'); put(I(16), 'belt'); put(I(10, 38, 41, 48), 'patch')
    put(I(12, 25), 'hair'); put(I(45, 57, 58), 'pins'); put(I(19, 20, 26, 42), 'laces'); put(I(29, 30, 31, 34, 35), 'hatBadge')
    put(I(1, 2, 8, 9, 49, 50, 51, 52, 53, 54, 55, 56), 'shoes'); put(I(4), 'toes'); put(I(27) & (S < 60), 'cuffs')
    legs = I(3) & (nd.gaussian_filter(r - b, 3) < 25); put(legs & (Y > 70), 'trousers'); put(legs & (Y <= 70), 'socks')
elif name == 'aj':
    orange = clean(nd.gaussian_filter(r - b, 1.5) > 90, 3)
    put(I(12), 'hat'); put(I(0) & (nd.gaussian_filter(lum, 3) > 45), 'top'); put(I(9, 10), 'sleeves'); put(I(0) & orange | on & (Y > 100) & (abs(X) > 34) & (r > g * 1.9) & (r > b * 2.5), 'waist'); put(I(3, 8), 'trousers')
    put(I(11, 20), 'pouch'); put(I(13, 14), 'shoes')
elif name == 'copzombie':
    pale = clean(nd.gaussian_filter(lum, 2) > 75, 5); skin = nd.gaussian_filter(r - b, 4) > 28
    put(I(1) & ~pale & ~skin, 'top'); put(I(5), 'hat'); put(I(2) & ~skin & ~pale, 'trousers'); put(I(6, 7), 'shoes')
    put(I(42, 43, 22, 46), 'patch')

shade = np.ones((N, N), np.float32)
for n, i in G.items():
    m = (gid == i) & on
    if not m.any(): continue
    middle = max(np.median(lum[m]), 1); s = lum / max(middle, 1)
    if name == 'aj' and n == 'top': middle = 122; s = lum / middle  # As light as his sleeves.
    # Very dark cloth has hardly any steps left between its shades. Soften them, or they show when it is light.
    if middle < 45: s = 1 + (nd.gaussian_filter(lum, 2.5) / middle - 1) * 0.45
    if n in ('badge',): s = np.ones_like(lum)
    shade[m] = s[m]
    print(f'{n}:{m.sum()}:{np.median(A[m], 0).astype(int).tolist()}', end='  ')
print()
seam = np.full((N, N), 40., np.float32)
def line(mask, along, across, outer, step=2.):
    if mask.sum() < 50: return
    a, c, o = along[mask], across[mask], outer[mask]; k = np.round((a - a.min()) / step).astype(int)
    mid, edge = np.zeros(k.max() + 1), np.zeros(k.max() + 1)
    for j in range(k.max() + 1):
        q = k == j
        if q.sum() > 5: mid[j] = np.median(c[q][o[q] >= np.quantile(o[q], .97)]); edge[j] = np.quantile(o[q], .4)
        elif j: mid[j], edge[j] = mid[j - 1], edge[j - 1]
    mid = nd.gaussian_filter1d(mid, 3, mode='nearest')
    d = np.abs(c - np.interp((a - a.min()) / step, np.arange(k.max() + 1), mid)); d[o < edge[k]] = 40; seam[mask] = d
for side in (1, -1):
    line((gid == G['trousers']) & on & (X * side > 0), Y, Z, X * side)
    line((gid == G['sleeves']) & on & (X * side > 15), X * side, Z, Y)
near = nd.distance_transform_edt(~on, return_distances=False, return_indices=True)
take = lambda a: a[near[0], near[1]]
places = np.concatenate([take(pos), take(seam)[..., None]], 2)[::2, ::2]
raw = np.stack([take(gid), np.clip(take(shade) * 150, 0, 255).astype(np.uint8)], 2).tobytes() + np.clip((places + 100) / 300 * 65535, 0, 65535).astype('<u2').tobytes()
c = zlib.compressobj(9, zlib.DEFLATED, -15)
open(f'Pet/Assets.scnassets/characters/{name}/garments.dat', 'wb').write(c.compress(raw) + c.flush())
if len(sys.argv) > 3:
    color = np.random.default_rng(5).integers(40, 256, (26, 3)); color[0] = 60
    Image.fromarray(np.clip(color[gid] * np.clip(shade, 0, 1.3)[..., None] * on[..., None], 0, 255).astype(np.uint8)).resize((1024, 1024)).save(sys.argv[3])
