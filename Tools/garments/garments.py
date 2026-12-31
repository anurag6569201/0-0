"""Makes the files the wardrobe needs from the character's own model and textures, which are not in this repository.

Needs numpy, scipy and Pillow. Run it from the top of the repository:  python3 Tools/garments/garments.py
Writes garments.dat (which garment every spot belongs to, its shading, and where on the body it is) and
normal-clean.png, and takes the pressed-in prints out of roughness.png.
"""
import os, subprocess, tempfile, zlib
import numpy as np
from PIL import Image
from scipy import ndimage as nd

A = 'Pet/Assets.scnassets/'
N = 2048
mesh = os.path.join(tempfile.mkdtemp(), 'mesh.bin')
subprocess.run(['swift', 'Tools/garments/mesh.swift', mesh], check=True, stdout=subprocess.DEVNULL)
m=np.fromfile(mesh,np.float32).reshape(-1,3,6); n=len(m)

# The patches of the texture: triangles that share corners, largest first.
key=np.round(m[:,:,:5].reshape(-1,5)*np.array([500,500,500,20000,20000])).astype(np.int64)
_,inv=np.unique(key,axis=0,return_inverse=True); inv=inv.reshape(-1,3)
par=np.arange(inv.max()+1)
def f(a):
    while par[a]!=a: par[a]=par[par[a]]; a=par[a]
    return a
for a,b,c in inv: r=f(a); par[f(b)]=r; par[f(c)]=r
root=np.array([f(a) for a in inv[:,0]]); u,c=np.unique(root,return_counts=True); o=u[np.argsort(-c)]
lab=np.zeros(n,int)
for i,r in enumerate(o): lab[root==r]=i

# Which patch every spot belongs to, and where it is on the body.
isl=np.full((N,N),-1,np.int16); pos=np.zeros((N,N,3),np.float32)
for k in range(len(m)):
    uv=m[k][:,3:5]*N-0.5; p=m[k][:,:3]
    lo=np.maximum(np.floor(uv.min(0)).astype(int),0); hi=np.minimum(np.ceil(uv.max(0)).astype(int)+1,N)
    if (hi<=lo).any(): continue
    a,b,c=uv; den=(b[1]-c[1])*(a[0]-c[0])+(c[0]-b[0])*(a[1]-c[1])
    if abs(den)<1e-9: continue
    x,y=np.meshgrid(np.arange(lo[0],hi[0]),np.arange(lo[1],hi[1]))
    w0=((b[1]-c[1])*(x-c[0])+(c[0]-b[0])*(y-c[1]))/den; w1=((c[1]-a[1])*(x-c[0])+(a[0]-c[0])*(y-c[1]))/den; w2=1-w0-w1
    i=(w0>=-1e-3)&(w1>=-1e-3)&(w2>=-1e-3)
    if not i.any(): continue
    X,Y=x[i],y[i]; isl[Y,X]=lab[k]; pos[Y,X]=w0[i][:,None]*p[0]+w1[i][:,None]*p[1]+w2[i][:,None]*p[2]

T=np.array(Image.open(A+'diffuse-clean.png').convert('RGB')).astype(np.float32)
lum=T@np.array([.299,.587,.114],np.float32); mx=T.max(2)+1e-3; mn=T.min(2); sat=(mx-mn)/mx
r,g,b=T[...,0],T[...,1],T[...,2]; X,Y,Z=pos[...,0],pos[...,1],pos[...,2]
yy,xx=np.mgrid[0:N,0:N]; u,v=xx/N,yy/N
G=dict(skin=0,hat=1,hatBadge=2,top=3,sleeves=4,trim=5,shoulders=6,badge=7,patch=8,waist=9,trousers=10,cuffs=11,shins=12,socks=13,sockBand=14,shoes=15,toes=16,laces=17,soles=18,goggles=19,lenses=20,pouch=21,hair=22,pins=23,belt=24,choker=25)
gid=np.zeros((N,N),np.uint8)
def put(mask,name): gid[mask]=G[name]
I=lambda *k: np.isin(isl,k)
def nearest(region,classes):
    # classify by colour where it is clear, and let outlines and shadows take the class next to them
    out=np.full((N,N),-1,int); best=np.full((N,N),1e9)
    c=T/ (T.sum(2,keepdims=True)+1e-3)
    for i,(name,ref) in enumerate(classes):
        q=np.array(ref,float); d=np.abs(c-q/q.sum()).sum(2); m=d<best; best[m]=d[m]; out[m]=i
    clear=region&(lum>70)&(best<0.10)
    idx=nd.distance_transform_edt(~clear,return_distances=False,return_indices=True)
    out=out[idx[0],idx[1]]
    for i,(name,_) in enumerate(classes): put(region&(out==i),name)
put(I(1),'hat'); put(I(1)&(np.hypot(u-.3683,v-.109)<.0185),'hatBadge')
nearest(I(0),[('top',(229,229,229)),('sleeves',(231,143,142)),('trim',(172,52,118))])
top=I(0)
cut=nd.binary_fill_holes
for cx,cy in((.3155,.8145),(.508,.8145)):
    # the skin showing at the shoulders: inside the magenta ring
    box=(abs(u-cx)<.042)&(abs(v-cy)<.055)&top; ring=box&(r-g>60)&(r<215)&(b>60)&(b<170)
    skin=box&(g/mx>.74)&(sat>.04)&(sat<.32)
    lb,n=nd.label(skin); c=lb[int(cy*N),int(cx*N)]
    s=cut(nd.binary_dilation(lb==c,iterations=3)); put(s&top,'shoulders')
put(top&(np.hypot((u-.4085)/.037,(v-.754)/.031)<1),"badge")
put(top&(np.hypot(u-.3805,v-.7755)<.0145),'badge')
put(top&(np.hypot((u-.2295)/.0235,(v-.8355)/.0175)<1),'patch')
put(I(26),'waist'); put(I(7,8),'trousers'); put(I(20,21),'cuffs'); put(I(28,29),'shins')
sock=I(6,13); put(sock,'socks'); put(sock&(b>=r*.98)&(sat<.45)|sock&(v<np.where(u<.7,.0545,.0405)),'sockBand')
shoe=I(16,17,42,43); nearest(shoe,[('shoes',(233,217,149)),('toes',(166,236,250)),('laces',(160,110,140))])
put(I(*range(59,71)),'laces'); put(I(31,32),'soles'); put(I(14,15,56),'goggles'); put(I(71,72),'lenses'); put(I(25,27,30),'pouch')
put(I(2,35,36,73,74),'hair'); put(I(45,47,48,51,52,53,55,57),'pins')
hairskin=I(2)&(r>b*1.02); put(hairskin&(g>90),'skin')
nk=I(24); put(nk&(b>r*1.02),'choker')
# waistband: the painted line round the top of the trousers
tr=I(7,8)
put(tr&(Y>96.5)|I(44,46,49,58),'belt')
for n,i in G.items(): print(n,int((gid==i)[isl>=0].sum()),np.median(T[(gid==i)&(isl>=0)],0) if ((gid==i)&(isl>=0)).any() else None)
shade=np.ones((N,N),np.float32)
for n,i in G.items():
    m=(gid==i)&(isl>=0)
    if not m.any(): continue
    s=lum/np.median(lum[m])
    if n in('hatBadge','badge','patch','shoulders'):
        s=np.ones_like(lum) if n!='shoulders' else np.clip(s,.75,1.1)
        # keep the dark outline round the shoulders out of it as well
    shade[m]=s[m]
# seams: how far from the line down the outside of the legs, and along the top of the arms
seam=np.full((N,N),40.,np.float32)
def line(mask,along,across,outer,step=2.):
    a=along[mask]; k=np.round((a-a.min())/step).astype(int); out=outer[mask]; c=across[mask]
    mid=np.zeros(k.max()+1)
    for j in range(k.max()+1):
        q=k==j
        if q.sum()>5: o=out[q]; e=q.copy(); t=np.quantile(o,.97); mid[j]=np.median(c[q][o>=t])
    mid=nd.gaussian_filter1d(mid,3,mode='nearest'); ot=np.zeros(k.max()+1)
    for j in range(k.max()+1):
        q=k==j
        if q.sum()>5: ot[j]=np.quantile(out[q],.4)
    res=np.abs(c-np.interp((a-a.min())/step,np.arange(k.max()+1),mid)); res[out<ot[k]]=40; return res
for sgn in(1,-1):
    leg=(I(7,8,20,21))&(X*sgn>0); seam[leg]=line(leg,Y,Z,X*sgn)
    arm=top&(X*sgn>15); seam[arm]=line(arm,X*sgn,Z,Y)
# spread everything past the edges of the patches, so nothing old shows along the seams
ind=nd.distance_transform_edt(isl<0,return_distances=False,return_indices=True)
gid=gid[ind[0],ind[1]]; shade=shade[ind[0],ind[1]]; pos=pos[ind[0],ind[1]]; seam=seam[ind[0],ind[1]]
H=N//2; p=np.concatenate([pos,seam[...,None]],2)[::2,::2]
q=np.clip((p+100)/300*65535,0,65535).astype('<u2')
raw=np.stack([gid,np.clip(shade*150,0,255).astype(np.uint8)],2).tobytes()+q.tobytes()
c=zlib.compressobj(9,zlib.DEFLATED,-15); d=c.compress(raw)+c.flush()
open(A+'garments.dat','wb').write(d); print(len(raw),len(d))

# The prints are pressed into the surface as well.
m=(np.hypot((u-.4075)/.043,(v-.754)/.033)<1)|(np.hypot(u-.3805,v-.7755)<.0165)|(np.hypot((u-.2295)/.026,(v-.8355)/.020)<1)|(np.hypot(u-.366,v-.109)<.022)
for src,dst in(('normal.png','normal-clean.png'),('roughness.png','roughness.png')):
    im=np.array(Image.open(A+src).convert('RGB')).astype(np.float32); w=(~m).astype(np.float32)
    k=nd.gaussian_filter(w,30)+1e-6
    for c in range(3):
        f=nd.gaussian_filter(im[...,c]*w,30)/k; im[...,c]=np.where(m,f,im[...,c])
    Image.fromarray(im.astype(np.uint8)).convert('L' if 'rough' in src else 'RGB').save(A+dst)
