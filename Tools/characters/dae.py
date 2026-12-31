"""Reads the mesh, the skin and the skeleton of a Mixamo character from a Collada file."""
import numpy as np, xml.etree.ElementTree as ET, re
N='{http://www.collada.org/2005/11/COLLADASchema}'
def fl(t): return np.array(t.split(),float)
def load(path):
    r=ET.parse(path).getroot(); src={}
    def source(e):
        a=e.find(N+'float_array'); n=e.find(N+'Name_array'); st=int(e.find('.//'+N+'accessor').get('stride','1'))
        return fl(a.text).reshape(-1,st) if a is not None else n.text.split()
    geometries={g.get('id'):g for g in r.iter(N+'geometry')}
    points=[];parts=[];infl=[];bind={}
    for control in r.iter(N+'controller'):
        sk=control.find(N+'skin')
        if sk is None: continue
        g=geometries[sk.get('source')[1:]].find(N+'mesh'); S={e.get('id'):source(e) for e in g.findall(N+'source')}
        v=g.find(N+'vertices'); P=S[[i.get('source')[1:] for i in v.findall(N+'input') if i.get('semantic')=='POSITION'][0]]
        base=sum(map(len,points)); seen=[]
        for pl in g.findall(N+'polylist')+g.findall(N+'triangles'):
            inp={i.get('semantic'):(int(i.get('offset')),i.get('source')[1:]) for i in pl.findall(N+'input')}; k=max(o for o,_ in inp.values())+1
            q=np.array(pl.find(N+'p').text.split(),int).reshape(-1,k); vc=pl.find(N+'vcount'); vc=np.array(vc.text.split(),int) if vc is not None else np.full(len(q)//3,3)
            if any(np.array_equal(q,x) for x in seen): continue  # Mixamo writes the same faces once for every material
            seen.append(q)
            parts.append(dict(piece=geometries[sk.get('source')[1:]].get('name'),mat=pl.get('material'),vc=vc,v=q[:,inp['VERTEX'][0]]+base,n=S[inp['NORMAL'][1]][q[:,inp['NORMAL'][0]]],uv=S[inp['TEXCOORD'][1]][q[:,inp['TEXCOORD'][0]]]))
        C={e.get('id'):source(e) for e in sk.findall(N+'source')}
        bsm=sk.find(N+'bind_shape_matrix'); bsm=fl(bsm.text).reshape(4,4) if bsm is not None else np.eye(4)
        j={i.get('semantic'):i.get('source')[1:] for i in sk.find(N+'joints').findall(N+'input')}
        names=[re.sub(r'^mixamorig\d*[_:]','',x) for x in C[j['JOINT']]]
        for n,m in zip(names,np.array(C[j['INV_BIND_MATRIX']]).reshape(-1,4,4)): bind.setdefault(n,np.linalg.inv(m))
        w=sk.find(N+'vertex_weights'); wi={i.get('semantic'):(int(i.get('offset')),i.get('source')[1:]) for i in w.findall(N+'input')}
        vc=np.array(w.find(N+'vcount').text.split(),int); vv=np.array(w.find(N+'v').text.split(),int).reshape(-1,2); W=C[wi['WEIGHT'][1]][:,0]
        o=0
        for c in vc: q=vv[o:o+c]; o+=c; infl.append([(names[q[a,wi['JOINT'][0]]],W[q[a,wi['WEIGHT'][0]]]) for a in range(c)])
        points.append((np.c_[P,np.ones(len(P))]@bsm.T)[:,:3])
    # hierarchy of the bones
    par={}
    def walk(e,p):
        n=e.get('name') or e.get('id') or ''; m=re.sub(r'^mixamorig\d*[_:]','',n); 
        if m!=n: par[m]=p; p=m
        for c in e.findall(N+'node'): walk(c,p)
    for vs_ in r.findall('.//'+N+'visual_scene'):
        for c in vs_.findall(N+'node'): walk(c,None)
    return dict(P=np.concatenate(points),parts=parts,bind=bind,infl=infl,parent=par)
