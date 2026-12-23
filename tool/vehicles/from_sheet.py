"""The 3D bikes and cars of the navigation, made from the reference sheet's own pictures (NAME_ANGLE.webp in views.zip; ANGLE
as on the sheet, 180 = from behind).

  1. fit    the simple model of render.py is bent until its outline matches all 8 pictures of the sheet at once
  2. paint  the sheet's pictures are lined up with each other and projected onto it, so its colours are the sheet's own
  3. sheets the model is photographed from every side, a little from above as the map is tilted while navigating

  assets/vehicles/NAME_3d.webp   the pictures, in the order of VehicleSprites (lib/ui/vehicle_sprites.dart)
  assets/vehicles/NAME.png       the picture for the picker

  pip install bpy opencv-python-headless pillow numpy scipy numba
  python tool/vehicles/from_sheet.py                       # all of them (about 25 minutes)
  python tool/vehicles/from_sheet.py bike_blue             # only one
  python tool/vehicles/from_sheet.py --glb out bike_blue   # also the 3D model itself: out/bike_blue.glb
"""
import math, os, sys, zipfile
HERE=os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0,HERE)
import render as R
import cv2
import numba as nb
import numpy as np
import scipy.sparse as sp
from PIL import Image
from scipy.sparse.linalg import lsqr
from scipy.spatial import cKDTree
VIEWS=zipfile.ZipFile(HERE+'/views.zip')
# yaw (0 = seen from behind, clockwise) -> picture of the sheet, mirrored?
SRC={0:(180,0),45:(225,0),90:(90,0),135:(45,0),180:(0,0),225:(315,0),270:(270,0),315:(135,0)}
def src(n,yaw):
    a,m=SRC[yaw%360]
    if n[0]=='c' and yaw%360==270: a,m=90,1          # the sheet shows the cars' right side twice
    p=cv2.imdecode(np.frombuffer(VIEWS.read(f"{'bike_orange' if n=='bike_red' else n}_{a}.webp"),np.uint8),-1); c,al=p[...,:3],p[...,3]
    if n=='bike_red':                                 # not on the sheet: the orange one, recoloured
        h=cv2.cvtColor(c,cv2.COLOR_BGR2HSV); k=(h[...,0]<24)&(h[...,1]>70); h[...,0]=np.where(k,(h[...,0]*.12).astype(np.uint8),h[...,0]); h[...,1]=np.where(k,np.clip(h[...,1]*1.05,0,255),h[...,1]).astype(np.uint8); h[...,2]=np.where(k,h[...,2]*.92,h[...,2]).astype(np.uint8); c=cv2.cvtColor(h,cv2.COLOR_HSV2BGR)
    if n=='car_white' and a==180: c,al=white_wing(c,al)
    if m: c,al=c[:,::-1],al[:,::-1]
    return c.astype(np.float32),al.astype(np.float32)/255
def white_wing(c,al):
    """the sheet's view from behind leaves out the wing that its other views show: a dark blade on two stays, red tips"""
    pad=40; c=cv2.copyMakeBorder(c,pad,0,0,0,cv2.BORDER_REPLICATE).astype(np.float32); al=cv2.copyMakeBorder(al,pad,0,0,0,cv2.BORDER_CONSTANT,value=0)
    ys,xs=np.where(al[int(al.shape[0]*.72):]>128); x0,x1=xs.min(),xs.max(); w=x1-x0; cx=(x0+x1)/2; top=np.where(al>128)[0].min(); y=top+w*.045
    L=np.zeros(c.shape[:2]+(4,),np.float32); X=lambda u:cx+u*w/2; q=lambda P:(np.array(P)*8).astype(np.int32); H=w*.033
    def poly(P,col): 
        m=np.zeros(L.shape[:2],np.uint8); cv2.fillPoly(m,[q(P)],255,cv2.LINE_AA,3); a=m[...,None]/255.; L[...,:3]=L[...,:3]*(1-a)+np.array(col)*a; L[...,3:]=np.maximum(L[...,3:],a)
    for sx in(-1,1): poly([(X(sx*.30),y+H),(X(sx*.34),y+H),(X(sx*.32),y+w*.17),(X(sx*.285),y+w*.17)],(26,24,24))
    poly([(X(-.97),y-H*.2),(X(0),y-H*.5),(X(.97),y-H*.2),(X(.97),y+H*.85),(X(0),y+H*.75),(X(-.97),y+H*.85)],(34,31,30)); poly([(X(-.97),y-H*.2),(X(0),y-H*.5),(X(.97),y-H*.2),(X(.97),y+H*.12),(X(0),y-H*.15),(X(-.97),y+H*.12)],(74,70,68))
    for sx in(-1,1):
        poly([(X(sx*.80),y-H*.25),(X(sx*.97),y-H*.2),(X(sx*.97),y+H*.35),(X(sx*.82),y+H*.28)],(38,28,150)); poly([(X(sx*.955),y-H*1.0),(X(sx*.995),y-H*1.0),(X(sx*.995),y+H*1.9),(X(sx*.955),y+H*1.7)],(30,26,30))
    L=cv2.GaussianBlur(L,(0,0),.9); a=np.clip(L[...,3:],0,1); c=c*(1-a)+L[...,:3]/np.maximum(L[...,3:],.05)*a; return c,np.maximum(al.astype(np.float32),a[...,0]*255)
YAWS=[0,45,90,135,180,225,270,315]
@nb.njit(cache=True)
def raster(P,T,W,H):
    """P: n x 3 (px, py, depth: larger = further)"""
    Z=np.full((H,W),1e9,np.float32); I=np.full((H,W),-1,np.int32); B=np.zeros((H,W,2),np.float32)
    for t in range(len(T)):
        a,b,c=P[T[t,0]],P[T[t,1]],P[T[t,2]]
        d=(b[0]-a[0])*(c[1]-a[1])-(b[1]-a[1])*(c[0]-a[0])
        if abs(d)<1e-9: continue
        x0=max(0,int(math.ceil(min(a[0],b[0],c[0])-.5))); x1=min(W-1,int(math.floor(max(a[0],b[0],c[0])-.5)))
        y0=max(0,int(math.ceil(min(a[1],b[1],c[1])-.5))); y1=min(H-1,int(math.floor(max(a[1],b[1],c[1])-.5)))
        for y in range(y0,y1+1):
            for x in range(x0,x1+1):
                px,py=x+.5,y+.5
                u=((px-a[0])*(c[1]-a[1])-(py-a[1])*(c[0]-a[0]))/d; v=((b[0]-a[0])*(py-a[1])-(b[1]-a[1])*(px-a[0]))/d
                if u<-1e-6 or v<-1e-6 or u+v>1+1e-6: continue
                z=a[2]+u*(b[2]-a[2])+v*(c[2]-a[2])
                if z<Z[y,x]: Z[y,x]=z; I[y,x]=t; B[y,x,0]=u; B[y,x,1]=v
    return Z,I,B
def base(n):
    (R.build_car if n[0]=='c' else R.build_bike)(n); bpy=R.bpy; bpy.context.view_layer.update(); dg=bpy.context.evaluated_depsgraph_get()
    V=[];T=[];C=[];O=[];k=0;names=[]
    for o in bpy.context.scene.objects:
        if o.type!='MESH' or not o.parent or o.hide_render: continue
        e=o.evaluated_get(dg); me=e.data; me.calc_loop_triangles(); m=np.array(o.matrix_world); v=np.array([x.co[:] for x in me.vertices])
        if not len(v): continue
        v=v@m[:3,:3].T+m[:3,3]; t=np.array([x.vertices[:] for x in me.loop_triangles]); mi=[x.material_index for x in me.loop_triangles]
        cols=[]
        for s in o.material_slots:
            c=(.5,.5,.5)
            if s.material and s.material.node_tree:
                b=[q for q in s.material.node_tree.nodes if q.type=='BSDF_PRINCIPLED']
                if b: c=tuple(b[0].inputs['Base Color'].default_value)[:3]
            cols.append(c)
        cols=np.array(cols or [(.5,.5,.5)]); T.append(t+k); V.append(v); C.append(cols[np.clip(mi,0,len(cols)-1)]); O.append(np.full(len(t),len(names))); names.append(o.name); k+=len(v)
    return np.concatenate(V),np.concatenate(T),np.concatenate(C),np.concatenate(O),names
def split(V,T,C,O,L):
    """cut long triangles so the shape can bend"""
    for _ in range(12):
        e=np.linalg.norm(V[T]-V[np.roll(T,-1,1)],axis=2); i=e.argmax(1); big=np.where(e.max(1)>L)[0]
        if not len(big): break
        a=T[big,i[big]]; b=T[big,(i[big]+1)%3]; c=T[big,(i[big]+2)%3]; m=len(V)+np.arange(len(big)); V=np.concatenate([V,(V[a]+V[b])/2])
        T=T.copy(); T[big]=np.stack([a,m,c],1); T=np.concatenate([T,np.stack([m,b,c],1)]); C=np.concatenate([C,C[big]]); O=np.concatenate([O,O[big]])
    return V,T,C,O
def cam(c,V):
    yaw,el,s,tx,ty,k,q=c; a=-math.radians(yaw); ca,sa=math.cos(a),math.sin(a); e=math.radians(el)
    x=V[:,0]*ca-V[:,1]*sa; y=V[:,0]*sa+V[:,1]*ca; z=V[:,2]
    d=y*math.cos(e)-(z-.5)*math.sin(e); u=(z-.5)*math.cos(e)+y*math.sin(e); f=s/(1+k*d)
    return np.stack([tx+x*f,ty-u*f*q,d],1)
def pics(n,h=2.0):
    out=[]
    for y in YAWS:
        c,a=src(n,y); p=np.dstack([c*a[...,None],a*255]); p=cv2.copyMakeBorder(p,24,24,24,24,cv2.BORDER_CONSTANT); out.append(cv2.resize(p,None,fx=h,fy=h,interpolation=cv2.INTER_CUBIC))
    return out
def contour(m):
    cs,_=cv2.findContours(m.astype(np.uint8),cv2.RETR_EXTERNAL,cv2.CHAIN_APPROX_NONE); m2=cv2.GaussianBlur(m.astype(np.float32),(0,0),2.5); gx=cv2.Sobel(m2,cv2.CV_32F,1,0); gy=cv2.Sobel(m2,cv2.CV_32F,0,1)
    p=np.concatenate([c[:,0] for c in cs if len(c)>25]); g=np.stack([gx[p[:,1],p[:,0]],gy[p[:,1],p[:,0]]],1); g/=np.linalg.norm(g,axis=1,keepdims=True)+1e-6
    return p.astype(float)+.5,g
class Lat:
    """a box of control points around the vehicle; moving them bends everything inside smoothly"""
    def __init__(s,V,step):
        s.lo=V.min(0)-1e-3; hi=V.max(0)+1e-3; s.n=np.maximum(3,np.ceil((hi-s.lo)/step).astype(int)+1); s.n[0]|=1; s.h=(hi-s.lo)/(s.n-1); s.N=int(np.prod(s.n))
        g=np.stack(np.meshgrid(*[np.arange(k) for k in s.n],indexing='ij'),-1).reshape(-1,3); m=g.copy(); m[:,0]=s.n[0]-1-g[:,0]; ID=lambda g:(g[:,0]*s.n[1]+g[:,1])*s.n[2]+g[:,2]
        i,j=ID(g),ID(m); rows=[];
        for ax,sg in((0,-1),(1,1),(2,1)):
            rows.append(sp.coo_matrix((np.r_[np.ones(s.N),-sg*np.ones(s.N)],(np.r_[np.arange(s.N),np.arange(s.N)],np.r_[i*3+ax,j*3+ax])),(s.N,s.N*3)))
        s.sym=sp.vstack(rows).tocsr(); rows=[]
        for ax in range(3):
            ok=(g[:,ax]>0)&(g[:,ax]<s.n[ax]-1); q=g[ok]; d=np.zeros(3,int); d[ax]=1; a,b,c=ID(q-d),ID(q),ID(q+d); k=len(q)
            for x in range(3): rows.append(sp.coo_matrix((np.r_[np.ones(k),-2*np.ones(k),np.ones(k)],(np.r_[[np.arange(k)]*3].ravel(),np.r_[a*3+x,b*3+x,c*3+x])),(k,s.N*3)))
        s.lap=sp.vstack(rows).tocsr()
    def B(s,V):
        q=(V-s.lo)/s.h; i=np.clip(np.floor(q).astype(int),0,s.n-2); f=q-i; f=f*f*(3-2*f)*.0+f; r=[];c=[];w=[]
        for a in range(8):
            d=np.array([a>>2&1,a>>1&1,a&1]); k=i+d; c.append((k[:,0]*s.n[1]+k[:,1])*s.n[2]+k[:,2]); w.append(np.prod(np.where(d,f,1-f),1)); r.append(np.arange(len(V)))
        return sp.coo_matrix((np.concatenate(w),(np.concatenate(r),np.concatenate(c))),(len(V),s.N)).tocsr()
def fit(n,step=None,iters=22,log=True,skip=()):
    V0,T,C,O,names=base(n); V0,T,C,O=split(V0,T,C,O,.07 if n[0]=='c' else .05); P=pics(n); car=n[0]=='c'
    M=[p[...,3]>128 for p in P]; Q=[contour(m) for m in M]; cams=[]
    for y,m in zip(YAWS,M):
        c=[y,8.,1.,0.,0.,.06 if car else .1,1.]; p=cam(c,V0); ys,xs=np.where(m); s=(xs.max()-xs.min())/np.ptp(p[:,0]); s=(s+(ys.max()-ys.min())/np.ptp(p[:,1]))/2
        c[2]=s; p=cam(c,V0); c[3]=(xs.max()+xs.min()-p[:,0].max()-p[:,0].min())/2; c[4]=ys.max()-p[:,1].max(); cams.append(c)
    cams=np.array(cams); sc=np.array([3.,3.,cams[:,2].mean()*.05,10.,10.,.03,.05]); c0=cams.copy(); cp=np.array([.25,.25,.15,0,0,1.,.8])
    V1=V0; first=True
    for step,iters in(((.30 if car else .22),26),((.16 if car else .12),22)):
     L=Lat(V1,step); B=L.B(V1); D=np.zeros((L.N,3))
     for it in range(iters):
         V=V1+B@D; free=it>=6 or not first; A=[];b=[];iou=[]
         lam=([20,8,4,2,1.5] if first else [2.5,1.5,1,.7,.5])[min(4,max(0,(it-(6 if first else 0))//4))] if free else 0
         for i in range(8):
             if YAWS[i] in skip: continue
             p=cam(cams[i],V); H,W=M[i].shape; _,I,Bc=raster(p,T,W,H); r=I>=0; iou.append((r&M[i]).sum()/(r|M[i]).sum())
             rp,rg=contour(r); tp,tg=Q[i]; x,y=rp[:,0].astype(int),rp[:,1].astype(int); tr=T[I[y,x]]; uv=Bc[y,x]; w3=np.stack([1-uv.sum(1),uv[:,0],uv[:,1]],1)
             R1=(110 if it<10 else 60 if it<18 else 40) if first else 40
             pairs=[]
             kd=cKDTree(np.c_[tp,tg*14]); dd,j=kd.query(np.c_[rp,rg*14]); ok=dd<R1; pairs.append((np.where(ok)[0],j[ok]))
             kd=cKDTree(np.c_[rp,rg*14]); dd,j=kd.query(np.c_[tp,tg*14]); ok=dd<R1; pairs.append((j[ok],np.where(ok)[0]))
             a=np.concatenate([q[0] for q in pairs]); t=np.concatenate([q[1] for q in pairs]); a,t=a[::2],t[::2]; N=tg[t]; res=((tp[t]-rp[a])*N).sum(1); w=1/np.maximum(1,np.abs(res)/(10 if first else 4))*(1 if YAWS[i] not in(0,45,315) else 1.4)
             bary=sp.coo_matrix((w3[a].ravel(),(np.repeat(np.arange(len(a)),3),tr[a].ravel())),(len(a),len(V))).tocsr(); X=bary@V
             J=[]
             for k in range(7):
                 h=sc[k]*1e-3; c2=cams[i].copy(); c2[k]+=h; J.append((((cam(c2,X)-cam(cams[i],X))[:,:2]*N).sum(1))/h*sc[k])
             J=sp.csr_matrix(np.stack(J,1)*w[:,None]); left=sp.csr_matrix((len(a),7*i)); right=sp.csr_matrix((len(a),7*(7-i))); row=[left,J,right]
             if free:
                 G=[]
                 for k in range(3):
                     X2=X.copy(); X2[:,k]+=1e-3; G.append(((cam(cams[i],X2)-cam(cams[i],X))[:,:2]*N).sum(1)/1e-3*w)
                 S=(bary@B).tocoo(); G=np.stack(G,1); row.append(sp.coo_matrix(((S.data[:,None]*G[S.row]).ravel(),(np.repeat(S.row,3),(S.col[:,None]*3+np.arange(3)).ravel())),(len(a),L.N*3)))
             else: row.append(sp.csr_matrix((len(a),L.N*3)))
             A.append(sp.hstack(row)); b.append(res*w)
         nC=56; z=lambda k:sp.csr_matrix((k,nC)); s=cams[:,2].mean(); d=D.ravel()
         # camera close to what the sheet says
         A.append(sp.hstack([sp.diags(np.tile(cp,8)*30),sp.csr_matrix((nC,L.N*3))])); b.append((np.tile(cp,8)*30)*((c0-cams)/sc).ravel())
         for Mx,wt in((L.sym,s*8),(L.lap,s*(lam or 1)*1.),(sp.identity(L.N*3,format='csr'),s*(.08 if first else .12))): A.append(sp.hstack([z(Mx.shape[0]),Mx*wt])); b.append(-wt*(Mx@d))
         x=lsqr(sp.vstack(A).tocsr(),np.concatenate(b),iter_lim=400)[0]; g=.8; cams+=g*x[:56].reshape(8,7)*sc
         if free: D+=g*x[56:].reshape(-1,3)
         if log and it%7==0 or it==iters-1: print(n,it,'IoU',np.round(iou,3),'move',round(float(np.abs(B@D).max()),3),flush=True)
     V1=V1+B@D; first=False
    return dict(V=V1,V0=V0,T=T,C=C,O=O,names=np.array(names),cams=cams)
def lin(im,x,y,f=cv2.INTER_LINEAR,v=0):
    n=len(x); w=2048; h=-(-n//w); q=np.full((2,h*w),-9,np.float32); q[0,:n]=x-.5; q[1,:n]=y-.5; r=[cv2.remap(im,q[0].reshape(h,w)[k:k+4096],q[1].reshape(h,w)[k:k+4096],f,borderMode=cv2.BORDER_CONSTANT,borderValue=(v,)*4) for k in range(0,h,4096)]
    return np.concatenate(r).reshape((h*w,)+im.shape[2:])[:n]
class Model:
    def __init__(s,n,shape=None):
        s.n=n; s.car=n[0]=='c'; r=shape or fit('bike_orange' if n=='bike_red' else n); s.V=r['V'];s.T=r['T'];s.C=r['C'];s.cams=r['cams']; s.P=pics(n)
        if s.car:                                        # my own diffuser blades are not on the sheet
            O=r['O']; z=np.array([s.V[s.T[O==o]][...,2].max() if (O==o).any() else 9 for o in range(len(r['names']))]); y=np.array([s.V[s.T[O==o]][...,1].max() if (O==o).any() else 9 for o in range(len(r['names']))]); k=~((z<.42)&(y<-1.5))[O]; s.T=s.T[k]; s.C=s.C[k]
        if not s.car: s.fill()
        T,V=s.T,s.V; f=np.cross(V[T[:,1]]-V[T[:,0]],V[T[:,2]]-V[T[:,0]]); N=np.zeros_like(V)
        for k in range(3): np.add.at(N,T[:,k],f)
        s.N=N/(np.linalg.norm(N,axis=1,keepdims=True)+1e-12); s.fn=f/(np.linalg.norm(f,axis=1,keepdims=True)+1e-12)
        s.D=[];s.M=[];s.S=[]
        for i in range(8):
            H,W=s.P[i].shape[:2]; p=cam(s.cams[i],V); Z,I,B=raster(p,T,W,H); s.D.append(cv2.erode(np.where(I>=0,Z,9).astype(np.float32),np.ones((11,11))))
            a=np.clip(s.P[i][...,3]/255,0,1); c=np.clip(s.P[i][...,:3],0,255)
            k=5; m=(cv2.erode((a>.97).astype(np.uint8),np.ones((k,k)))).astype(np.float32); 
            # colours run on past the outline, so the border never picks up the white paper
            q=c*m[...,None]; w=m.copy(); 
            for sg in(2,4,8,16): 
                b=cv2.GaussianBlur(c*m[...,None],(0,0),sg); bw=cv2.GaussianBlur(m,(0,0),sg); need=(w<.5)&(bw>.02); q[need]=(b/np.maximum(bw,1e-6)[...,None])[need]; w[need]=1
            s.S.append(q.astype(np.float32)); d=cv2.distanceTransform((a>.5).astype(np.uint8),cv2.DIST_L2,5); s.M.append(((w>0).astype(np.float32),d))
        s.col=None; s.align()
    def fill(s):
        """a sheet in the middle of the bike closes the gaps between spokes, legs and tank"""
        c=(s.cams[2]+s.cams[2])/2; m=(s.P[2][...,3]>200).astype(np.uint8); m=cv2.erode(m,np.ones((9,9))); st=8; H,W=m.shape; g=-np.ones((H//st,W//st),int); vs=[]
        for j in range(H//st):
            for i in range(W//st):
                if m[j*st,i*st]: g[j,i]=len(vs); vs.append((i*st+.5,j*st+.5))
        vs=np.array(vs); X=np.zeros((len(vs),3)); X[:,2]=.6
        for _ in range(12):                              # which (0,y,z) shows up at this pixel
            p=cam(c,X)[:,:2]; e=vs-p; Jy=(cam(c,X+[0,1e-3,0])[:,:2]-p)/1e-3; Jz=(cam(c,X+[0,0,1e-3])[:,:2]-p)/1e-3; d=Jy[:,0]*Jz[:,1]-Jy[:,1]*Jz[:,0]; X[:,1]+=(e[:,0]*Jz[:,1]-e[:,1]*Jz[:,0])/d; X[:,2]+=(Jy[:,0]*e[:,1]-Jy[:,1]*e[:,0])/d
        t=[]
        for j in range(g.shape[0]-1):
            for i in range(g.shape[1]-1):
                a,b,c2,d=g[j,i],g[j,i+1],g[j+1,i+1],g[j+1,i]
                if min(a,b,c2,d)>=0: t+=[(a,b,c2),(a,c2,d)]
        k=len(s.V); s.sheet0=len(s.T); s.V=np.r_[s.V,X]; s.T=np.r_[s.T,np.array(t)+k]; s.C=np.r_[s.C,np.full((len(t),3),.03)]
    def color(s,X,N,sheet=None,skip=None,only=None):
        """what the sheet's pictures say about the points X"""
        A=np.zeros((len(X),3)); Wt=np.zeros(len(X)); q=[]
        for i in range(8):
            if i==skip: continue
            p=cam(s.cams[i],X); cx=cam(s.cams[i],X+N*1e-3); c=(p[:,2]-cx[:,2])/1e-3; 
            if sheet is not None: c=np.where(sheet,np.abs(c),c)
            x,y=p[:,0].astype(np.float32),p[:,1].astype(np.float32); H,W=s.D[i].shape
            z=lin(s.D[i],x,y,cv2.INTER_NEAREST,9); vis=np.clip(1-(p[:,2]-z-.03)/.04,0,1)
            ok=lin(s.M[i][0],x,y); d=lin(s.M[i][1],x,y); w=np.clip(c,0,1)**s.pw*s.PR[i]*vis*ok*np.clip(d/10,.02,1); q.append((w,i,x,y))
        for w,i,x,y in q: 
            k=w>1e-12; 
            if k.any(): A[k]+=lin(s.S[i],x[k],y[k])*w[k,None]; Wt+=w
        return A/np.maximum(Wt,1e-14)[:,None],Wt
    pw=6; PR=np.array([1.6,1.25,1,.8,.8,.8,1,1.25])
    def align(s,rounds=4):
        """the sheet's pictures don't agree to the millimetre: each one is bent a little towards what the others show"""
        s.pw=3; F0=cv2.DISOpticalFlow_create(cv2.DISOPTICAL_FLOW_PRESET_MEDIUM); acc=[np.zeros(d.shape+(2,),np.float32) for d in s.D]; S0=[q.copy() for q in s.S]; M0=[m for m in s.M]
        for r in range(rounds):
            s.col=None; new=[]
            for i in range(8):
                H,W=s.D[i].shape; o,wt=s.others(i,W,H); m=wt>5e-3; a=cv2.cvtColor(np.where(m[...,None],o,s.S[i]).clip(0,255).astype(np.uint8),cv2.COLOR_BGR2GRAY); b=cv2.cvtColor(s.S[i].clip(0,255).astype(np.uint8),cv2.COLOR_BGR2GRAY)
                f=F0.calc(cv2.GaussianBlur(a,(0,0),2),cv2.GaussianBlur(b,(0,0),2),None); f=np.clip(f,-22,22); k=m.astype(np.float32); sg=[14,10,7,5][min(r,3)]
                f=cv2.GaussianBlur(f*k[...,None],(0,0),sg)/(cv2.GaussianBlur(k,(0,0),sg)+.05)[...,None]; new.append(f*(.25 if i==0 else .6))
            for i in range(8):
                H,W=s.D[i].shape; yy,xx=np.mgrid[:H,:W].astype(np.float32); f=new[i]; acc[i]=f+cv2.remap(acc[i],xx+f[...,0],yy+f[...,1],1,borderMode=1); s.S[i]=cv2.remap(S0[i],xx+acc[i][...,0],yy+acc[i][...,1],cv2.INTER_CUBIC,borderMode=1); s.M[i]=tuple(cv2.remap(q,xx+acc[i][...,0],yy+acc[i][...,1],1) for q in M0[i])
        s.pw=12; s.col=None
    def others(s,i,W,H):
        p=cam(s.cams[i],s.V); Z,I,B=raster(p,s.T,W,H); j,k=np.where(I>=0); t=I[j,k]; b=B[j,k]; w=np.stack([1-b.sum(1),b[:,0],b[:,1]],1); tr=s.T[t]; X=(s.V[tr]*w[...,None]).sum(1); N=(s.N[tr]*w[...,None]).sum(1); N/=np.linalg.norm(N,axis=1,keepdims=True)+1e-9
        c,wt=s.color(X,N,None if s.car else t>=s.sheet0,i); o=np.zeros((H,W,3),np.float32); q=np.zeros((H,W),np.float32); o[j,k]=c; q[j,k]=wt; return o,q
    def verts(s):
        """colour of every corner; corners no picture shows take over their neighbours' colour"""
        sh=np.zeros(len(s.V),bool); 
        if not s.car: sh[s.T[s.sheet0:].ravel()]=True
        c,w=s.color(s.V,s.N,sh); T=s.T; e=np.r_[T[:,[0,1]],T[:,[1,2]],T[:,[2,0]]]; G=sp.coo_matrix((np.ones(len(e)*2),(np.r_[e[:,0],e[:,1]],np.r_[e[:,1],e[:,0]])),(len(s.V),)*2).tocsr()
        G.data[:]=1; good=w>1e-7; c[~good]=0; k=good.astype(float); 
        for _ in range(300):
            a=G@(c*k[:,None]); b=G@k; new=(~good)&(b>0); c[new]=a[new]/b[new][:,None]; k[new]=1
        mc=np.zeros((len(s.V),3)); mc[T[:,0]]=s.C; mc=np.sqrt(np.clip(mc,0,1))[:,::-1]*255; c[k==0]=mc[k==0]; s.col=c; s.good=good
    def render(s,c,W,H,skip=None):
        if s.col is None: s.verts()
        p=cam(c,s.V); Z,I,B=raster(p,s.T,W,H); j,i=np.where(I>=0); t=I[j,i]; b=B[j,i]; w=np.stack([1-b.sum(1),b[:,0],b[:,1]],1); tr=s.T[t]
        X=(s.V[tr]*w[...,None]).sum(1); N=(s.N[tr]*w[...,None]).sum(1); N/=np.linalg.norm(N,axis=1,keepdims=True)+1e-9
        # seen from the wrong side: the surface has two faces
        col,wt=s.color(X,N,None if s.car else t>=s.sheet0,skip); vc=(s.col[tr]*w[...,None]).sum(1); a=np.clip(wt/1e-6,0,1)[:,None]; col=col*a+vc*(1-a)
        out=np.zeros((H,W,4),np.float32); out[j,i,:3]=col; out[j,i,3]=255; return out
def view(m,yaw,el,W,H,px,gy,k,ss=3):
    """vehicle turned `yaw`, camera `el` degrees above; its place on the ground at (W/2, gy)"""
    c=np.array([yaw,el,px*ss,W*ss/2,0,k,1.]); g=cam(c,np.zeros((1,3)))[0]; c[4]=gy*ss-g[1]; c[3]=W*ss/2; o=m.render(c,W*ss,H*ss); return cv2.resize(o,(W,H),interpolation=cv2.INTER_AREA)
def over(o,bg=(224,230,232)): a=o[...,3:]/255; return np.clip(o[...,:3]+np.array(bg)*(1-a),0,255).astype(np.uint8)

COLS=10; ANG=[*range(-48,49,2),*range(50,311,10)]; EL=20
SIZE={'c':(352,208,64,134),'b':(256,256,110,190)}      # width, height, pixels per metre, line of the ground under the middle
def ready(m):
    """standing on the ground, turning about its middle"""
    z=np.percentile(m.V[:,2],.3); y=(m.V[:,1].max()+m.V[:,1].min())/2; m.org=np.array([0,y,z]); return m
def shot(m,yaw,el,W,H,px,gy,ss=3,shadow=True):
    c=np.array([yaw,el,px*ss,W*ss/2,0,.08,1.]); g=cam(c,m.org[None])[0]; c[4]=gy*ss-g[1]; c[3]+=W*ss/2-g[0]; o=m.render(c,W*ss,H*ss); o=cv2.resize(o,(W,H),interpolation=cv2.INTER_AREA)
    f=o+(o-cv2.GaussianBlur(o,(0,0),.8))*.45; f[...,3]=o[...,3]; o=np.clip(f,0,np.maximum(o[...,3:],0))         # a touch crisper
    if shadow:
        w,l=(np.ptp(m.V[:,0])*.36,np.ptp(m.V[:,1])*.43) if m.car else (.15,.80); q=cam(c,m.org+np.array([(-w,-l,0),(w,-l,0),(w,l,0),(-w,l,0)]))[:,:2]/ss; s=np.zeros((H,W),np.float32); cv2.fillPoly(s,[q.round().astype(np.int32)],1.)
        s=(cv2.GaussianBlur(s,(0,0),4)*.30+cv2.GaussianBlur(s,(0,0),9)*.26)*255; o[...,3]+=s*(1-o[...,3]/255)
    a=np.maximum(o[...,3:],1)/255; return np.dstack([np.clip(o[...,:3]/a,0,255),o[...,3]]).astype(np.uint8)
def glb(m,path,N=2048):
    """the model with its paint as one texture"""
    bpy=R.bpy; bpy.ops.wm.read_factory_settings(use_empty=True); me=bpy.data.meshes.new(m.n); me.from_pydata((m.V-m.org).tolist(),[],m.T.tolist()); o=bpy.data.objects.new(m.n,me); bpy.context.collection.objects.link(o); bpy.context.view_layer.objects.active=o; o.select_set(True)
    if m.car: me.validate()
    me.shade_smooth(); bpy.ops.object.mode_set(mode='EDIT'); bpy.ops.mesh.select_all(action='SELECT'); bpy.ops.uv.smart_project(angle_limit=1.15,island_margin=.001); bpy.ops.object.mode_set(mode='OBJECT')
    uv=np.zeros(len(me.loops)*2); me.uv_layers.active.data.foreach_get('uv',uv); uv=uv.reshape(-1,2); T=np.arange(len(uv)).reshape(-1,3); vi=np.zeros(len(uv),int); me.loops.foreach_get('vertex_index',vi)
    Z,I,B=raster(np.c_[uv[:,0]*N,(1-uv[:,1])*N,np.zeros(len(uv))],T,N,N); j,i=np.where(I>=0); t=I[j,i]; b=B[j,i]; w=np.stack([1-b.sum(1),b[:,0],b[:,1]],1); tr=vi[T[t]]
    X=(m.V[tr]*w[...,None]).sum(1); Nn=(m.N[tr]*w[...,None]).sum(1); Nn/=np.linalg.norm(Nn,axis=1,keepdims=True)+1e-9; c,wt=m.color(X,Nn,None if m.car else t>=m.sheet0); a=np.clip(wt/1e-6,0,1)[:,None]; c=c*a+(m.col[tr]*w[...,None]).sum(1)*(1-a)
    im=np.zeros((N,N,3),np.float32); k=np.zeros((N,N),np.float32); im[j,i]=c; k[j,i]=1
    for w in((1,1,1),(1,0,0),(0,1,0),(0,0,1)):          # triangles smaller than a pixel of the texture
        w=np.array(w)/sum(w); u=(uv[T]*w[None,:,None]).sum(1); x=np.clip((u[:,0]*N).astype(int),0,N-1); y=np.clip(((1-u[:,1])*N).astype(int),0,N-1); q=k[y,x]==0; im[y[q],x[q]]=(m.col[vi[T]]*w[None,:,None]).sum(1)[q]; k[y[q],x[q]]=1
    while (k==0).any(): d=cv2.blur(im,(3,3))*9; n=cv2.blur(k,(3,3))*9; q=(k==0)&(n>.5); im[q]=(d/np.maximum(n,1e-6)[...,None])[q]; k[q]=1
    p=path[:-4]+'_paint.png'; cv2.imwrite(p,np.clip(im,0,255).astype(np.uint8)); mt=bpy.data.materials.new('paint'); mt.use_nodes=True; nt=mt.node_tree; bs=nt.nodes['Principled BSDF']; tx=nt.nodes.new('ShaderNodeTexImage'); tx.image=bpy.data.images.load(p); nt.links.new(tx.outputs['Color'],bs.inputs['Base Color']); bs.inputs['Roughness'].default_value=.75
    me.materials.append(mt); bpy.ops.export_scene.gltf(filepath=path,export_format='GLB',export_image_format='JPEG'); os.remove(p)
if __name__=='__main__':
    out=os.path.join(HERE,'..','..','assets','vehicles'); ar=sys.argv[1:]; gd=None
    if ar[:1]==['--glb']: gd=ar[1]; ar=ar[2:]; os.makedirs(gd,exist_ok=True)
    for n in ar or [*R.CARS,*R.BIKES]:
        m=ready(Model(n)); W,H,px,gy=SIZE[n[0]]; A=np.zeros((-(-len(ANG)//COLS)*H,COLS*W,4),np.uint8); cut=0
        for i,a in enumerate(ANG):
            f=shot(m,a%360,EL,W,H,px,gy); cut=max(cut,f[0,:,3].max(),f[-1,:,3].max(),f[:,0,3].max(),f[:,-1,3].max()); A[i//COLS*H:(i//COLS+1)*H,i%COLS*W:(i%COLS+1)*W]=f
            if a==0: r=np.where(f[...,3].max(1)>230)[0]; low=(r.max()+1)/H
        p=f'{out}/{n}_3d.webp'; Image.fromarray(cv2.cvtColor(A,cv2.COLOR_BGRA2RGBA)).save(p,quality=90,method=6,alpha_quality=95)
        q=shot(m,135,12,720,520,130 if m.car else 220,360 if m.car else 420,2,False); ys,xs=np.where(q[...,3]>40); q=q[ys.min():ys.max()+1,xs.min():xs.max()+1]
        z=max(q.shape[:2])+16; b=np.zeros((z,z,4),np.uint8); y,x=(z-q.shape[0])//2,(z-q.shape[1])//2; b[y:y+q.shape[0],x:x+q.shape[1]]=q; Image.fromarray(cv2.cvtColor(b,cv2.COLOR_BGRA2RGBA)).resize((300,300),Image.LANCZOS).save(f'{out}/{n}.png')
        print(n,len(ANG),os.path.getsize(p)//1024,'KB, touching the edge:',cut,'back tyres at',round(low,3),flush=True)
        if gd: glb(m,f'{gd}/{n}.glb')
