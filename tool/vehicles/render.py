"""Simple 3D shapes of the cars and bikes: what from_sheet.py starts from before it bends them to the reference sheet and
paints them. The app doesn't show these; running this file alone would overwrite assets/vehicles with them, in an older layout
that the app no longer reads.
"""
import math, os, sys, tempfile
import bpy  # first: it brings bmesh and mathutils
import bmesh, cv2
import numpy as np
from PIL import Image
from mathutils import Matrix, Vector
from mathutils.bvhtree import BVHTree

def reset():
    bpy.ops.wm.read_factory_settings(use_empty=True)
def mat(n,c,rough=.4,metal=0,coat=0,emit=0,alpha=1):
    m=bpy.data.materials.new(n); m.use_nodes=True
    b=next(x for x in m.node_tree.nodes if x.type=='BSDF_PRINCIPLED')
    b.inputs['Base Color'].default_value=(*c,1); b.inputs['Roughness'].default_value=rough; b.inputs['Metallic'].default_value=metal
    b.inputs['Coat Weight'].default_value=coat; b.inputs['Coat Roughness'].default_value=.05
    if emit: b.inputs['Emission Color'].default_value=(*c,1); b.inputs['Emission Strength'].default_value=emit
    return m
ROOT=None
def add(o,m,smooth=True):
    o.data.materials.append(m)
    if smooth:
        for p in o.data.polygons: p.use_smooth=True
    o.parent=ROOT; return o
def mesh(n,v,f,m,sub=0,mirror=False,smooth=True):
    me=bpy.data.meshes.new(n); me.from_pydata(v,[],f); me.update()
    o=bpy.data.objects.new(n,me); bpy.context.collection.objects.link(o); add(o,m,smooth)
    if sub:
        s=o.modifiers.new('s','SUBSURF'); s.levels=s.render_levels=sub
    bpy.context.view_layer.objects.active=o
    o.select_set(True); bpy.ops.object.mode_set(mode='EDIT'); bpy.ops.mesh.select_all(action='SELECT'); bpy.ops.mesh.normals_make_consistent(inside=False); bpy.ops.object.mode_set(mode='OBJECT'); o.select_set(False)
    return o
def loft(n,secs,m,sub=2,cap=True):
    k=len(secs[0]); v=[p for s in secs for p in s]; f=[]
    for i in range(len(secs)-1):
        for j in range(k): f.append((i*k+j,i*k+(j+1)%k,(i+1)*k+(j+1)%k,(i+1)*k+j))
    if cap: f+= [tuple(range(k)),tuple(range((len(secs)-1)*k,len(secs)*k))]
    return mesh(n,v,f,m,sub)
def box(n,c,s,m,bev=.02,rot=(0,0,0)):
    bpy.ops.mesh.primitive_cube_add(size=1,location=c,rotation=rot); o=bpy.context.object; o.scale=s
    bpy.ops.object.transform_apply(location=False,rotation=False,scale=True)
    if bev: b=o.modifiers.new('b','BEVEL'); b.width=min(bev,min(s)*.45); b.segments=3
    return add(o,m)
def cyl(n,p,q,r,m,r2=None,vs=24):
    p,q=Vector(p),Vector(q); d=q-p
    bpy.ops.mesh.primitive_cone_add(vertices=vs,radius1=r,radius2=r if r2 is None else r2,depth=d.length,location=(p+q)/2)
    o=bpy.context.object; o.rotation_mode='QUATERNION'; o.rotation_quaternion=d.to_track_quat('Z','Y'); return add(o,m)
def ball(c,r,m,s=(1,1,1),rot=(0,0,0)):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=32,ring_count=20,radius=r,location=c,rotation=rot); o=bpy.context.object; o.scale=s; return add(o,m)
def cap(p,q,r,m,r2=None):
    r2=r if r2 is None else r2; cyl('c',p,q,r,m,r2); ball(p,r,m); ball(q,r2,m)
def torus(c,R,r,m,w=1):
    bpy.ops.mesh.primitive_torus_add(major_radius=R,minor_radius=r,major_segments=48,minor_segments=16,location=c,rotation=(0,math.pi/2,0)); o=bpy.context.object; o.scale=(1,1,w); return add(o,m)

def scene(kind,span,px,samples):
    s=bpy.context.scene; s.render.engine='CYCLES'; s.cycles.samples=samples; s.cycles.use_denoising=True; s.cycles.device='CPU'; s.cycles.max_bounces=5
    s.render.film_transparent=True; s.render.resolution_x=s.render.resolution_y=px; s.render.use_persistent_data=True
    s.view_settings.view_transform='Standard'; s.render.image_settings.file_format='PNG'; s.render.image_settings.color_mode='RGBA'
    w=bpy.data.worlds.new('w'); s.world=w; w.use_nodes=True; nt=w.node_tree; bg=next(x for x in nt.nodes if x.type=='BACKGROUND')
    tc=nt.nodes.new('ShaderNodeTexCoord'); sp=nt.nodes.new('ShaderNodeSeparateXYZ'); rp=nt.nodes.new('ShaderNodeValToRGB'); nt.links.new(tc.outputs['Generated'],sp.inputs[0]); nt.links.new(sp.outputs['Z'],rp.inputs[0]); nt.links.new(rp.outputs[0],bg.inputs[0])
    e=rp.color_ramp.elements; e[0].position=.0; e[0].color=(.16,.17,.19,1); e[1].position=1; e[1].color=(.30,.36,.46,1); m_=e.new(.30); m_.color=(.50,.54,.60,1); m2=e.new(.55); m2.color=(.12,.14,.18,1); bg.inputs[1].default_value=.55
    def area(loc,size,e,gl=True):
        l=bpy.data.lights.new('a','AREA'); l.energy=e; l.size=size; o=bpy.data.objects.new('a',l); o.location=loc; o.rotation_mode='QUATERNION'; o.rotation_quaternion=(Vector((0,0,.5))-Vector(loc)).to_track_quat('-Z','Y'); o.visible_glossy=gl; bpy.context.collection.objects.link(o)
    area((0,-.4,7),2.6,330,False); area((-5.5,-2.5,4.5),2.2,130); area((5.5,-2.5,4.5),2.2,130); area((0,-7,4),2.5,110,False)
    bpy.ops.mesh.primitive_plane_add(size=40); g=bpy.context.object; g.is_shadow_catcher=True
    c=bpy.data.cameras.new('c'); c.type='ORTHO'; c.ortho_scale=span; o=bpy.data.objects.new('c',c); bpy.context.collection.objects.link(o); s.camera=o
    e=math.radians(35); o.location=(0,-12*math.cos(e),12*math.sin(e)); o.rotation_euler=(math.radians(55),0,0)
    # the point on the ground under the vehicle sits a fixed way below the picture's middle
    c.shift_y={'car':.09,'bike':.20}[kind]
def bvh(objs):
    dg=bpy.context.evaluated_depsgraph_get(); bm=bmesh.new()
    for o in objs:
        e=o.evaluated_get(dg); me=e.to_mesh(); me.transform(o.matrix_world); bm.from_mesh(me); e.to_mesh_clear()
    return BVHTree.FromBMesh(bm)
def inside(P,x,y):
    c=False;n=len(P)
    for i in range(n):
        (x1,y1),(x2,y2)=P[i],P[i-1]
        if (y1>y)!=(y2>y) and x<(x2-x1)*(y-y1)/(y2-y1)+x1: c=not c
    return c
AX={'side':lambda a,b:((3,a,b),(-1,0,0)),'top':lambda a,b:((a,b,3),(0,0,-1)),'rear':lambda a,b:((a,-4,b),(0,1,0)),'front':lambda a,b:((a,4,b),(0,-1,0))}
def decal(T,ax,P,m,mirror=True,off=.006,res=.012,maxd=9):
    """a painted / dark panel lying on the body: polygon P seen along axis ax"""
    x0,x1=min(p[0] for p in P),max(p[0] for p in P); y0,y1=min(p[1] for p in P),max(p[1] for p in P)
    nx,ny=max(2,int((x1-x0)/res)+1),max(2,int((y1-y0)/res)+1); v=[];idx={};f=[]
    def vert(i,j):
        if (i,j) in idx: return idx[i,j]
        a,b=x0+(x1-x0)*i/nx,y0+(y1-y0)*j/ny; o,d=AX[ax](a,b); h=T.ray_cast(Vector(o),Vector(d))
        r=None
        if h[0] is not None and h[3]<maxd: q=h[0]+h[1]*(off if h[1].dot(Vector(d))<0 else -off); v.append(tuple(q)); r=len(v)-1
        idx[i,j]=r; return r
    for i in range(nx):
        for j in range(ny):
            if inside(P,x0+(x1-x0)*(i+.5)/nx,y0+(y1-y0)*(j+.5)/ny):
                q=[vert(i,j),vert(i+1,j),vert(i+1,j+1),vert(i,j+1)]
                if None not in q and max((Vector(v[q[0]])-Vector(v[t])).length for t in q)<.12: f.append(q)
    if not f: return
    for s in((1,-1) if mirror else (1,)):
        me=bpy.data.meshes.new('d'); me.from_pydata([(p[0]*s,p[1],p[2]) for p in v],[],[t if s>0 else t[::-1] for t in f]); o=bpy.data.objects.new('d',me); bpy.context.collection.objects.link(o); add(o,m)
def sym(h): return h+[(-x,y,z) for x,y,z in h[-2:0:-1]]
def wheel(x,y,r,w,sx,T,K,R,n=10,cal=None):
    """x: outer face"""
    c=x-sx*w/2; prof=[(-.5,.70),(-.5,.90),(-.42,.985),(-.2,1),(.2,1),(.42,.985),(.5,.90),(.5,.70)]; k=48; v=[];f=[]
    for i in range(k):
        a=2*math.pi*i/k
        for u,q in prof: v.append((c+u*w,y+math.cos(a)*q*r,r+math.sin(a)*q*r))
    m=len(prof)
    for i in range(k):
        for j in range(m-1): f.append((i*m+j,i*m+j+1,((i+1)%k)*m+j+1,((i+1)%k)*m+j))
    mesh('tyre',v,f,T); cyl('dish',(c-w*.3,y,r),(x-sx*.07,y,r),.72*r,K); torus((x-sx*.012,y,r),.70*r,.020,R)
    cyl('hub',(x-sx*.06,y,r),(x-sx*.02,y,r),.13*r,R)
    if cal: box('cal',(x-sx*.075,y-.10,r+.12),(.03,.10,.16),cal,.02,(.5,0,0))
    for i in range(n):
        a=2*math.pi*(i//2*2+(.28 if i%2 else -.28)+.5)/n if n>=10 else 2*math.pi*i/n
        b=2*math.pi*(i//2*2+.5+(.5 if i%2 else -.5)*.9)/n if n>=10 else a
        cap((x-sx*.05,y+math.cos(a)*.12*r,r+math.sin(a)*.12*r),(x-sx*.022,y+math.cos(b)*.68*r,r+math.sin(b)*.68*r),.017,R,.013)
DEF=dict(
 st=[(-2.20,.80,.25,.80,.82,.82),(-2.08,.93,.20,.91,.92,.92),(-1.75,.985,.19,.97,.95,.94),(-1.36,1.0,.16,.99,.94,.92),(-.9,.965,.14,.91,.90,.90),(-.3,.90,.13,.80,.86,.88),(.4,.90,.13,.76,.84,.86),(.9,.95,.13,.81,.79,.79),(1.3,.98,.14,.84,.73,.71),(1.7,.95,.15,.73,.61,.59),(2.05,.84,.18,.54,.48,.47),(2.24,.60,.22,.40,.38,.37)],
 gh=[(-1.70,.42,.90,.955),(-1.2,.60,.86,1.08),(-.6,.71,.82,1.19),(-.1,.735,.80,1.215),(.35,.72,.78,1.13),(.85,.67,.75,.93),(1.22,.55,.70,.755)],
 roof=[(-.80,.46,1.148),(-.5,.535,1.20),(-.1,.555,1.232),(.16,.53,1.19),(.27,.49,1.155)],yr=-1.36,yf=1.33,r=.345,crease=0)
def car(c):
    D={**DEF,**c}; root=ROOT
    P=mat('paint',D['paint'],.28,D.get('metal',.25),1); G=mat('glass',(.010,.014,.020),.05,0,1); K=mat('black',(.013,.013,.014),.42); KG=mat('gloss',(.010,.010,.011),.18,0,1); T=mat('tyre',(.012,.012,.012),.85)
    R=mat('rim',D['rim'],.3,.85); L=mat('tail',(.80,.010,.010),.25,0,1,emit=.45); H=mat('head',(.80,.88,1),.15,emit=.9); A=mat('acc',D.get('acc',(.6,.02,.02)),.3,.1,1); S=mat('steel',(.55,.55,.56),.22,1); RP=mat('roofp',D.get('roofc',D['paint']),.2,.3,1)
    M=dict(PL=mat('plate',(.10,.10,.11),.4),PLW=mat('platew',(.75,.75,.74),.5),S2=mat('trim',tuple(min(1,v*1.7+.012) for v in D['paint']),.3,.3,1),CR=mat('cal',(.65,.02,.015),.35),CY=mat('caly',(.85,.42,.01),.35),P=P,G=G,K=K,KG=KG,L=L,H=H,A=A,S=S,RP=RP,R=R)
    secs=[]
    for y,w,b,zs,zi,zc in D['st']: secs.append(sym([(0,y,b),(w*.80,y,b),(w*.955,y,b+.07),(w,y,b+(zs-b)*.48),(w*.985,y,zs-.10),(w*.90,y,zs),(w*.66,y,zi),(w*.33,y,zc),(0,y,zc)]))
    body=loft('body',secs,P,2)
    if D['crease']:
        at=body.data.attributes.new('crease_edge','FLOAT','EDGE')
        for e in at.data: e.value=D['crease']
    bpy.context.view_layer.update(); TB=bvh([body])
    for y in(D['yr'],D['yf']):
        for sx in(-1,1):
            bpy.ops.mesh.primitive_cylinder_add(vertices=64,radius=D['r']+.045,depth=.62,location=(sx*.92,y,D['r']),rotation=(0,math.pi/2,0)); o=bpy.context.object; o.hide_render=True; o.data.materials.append(K); o.parent=root
            m=body.modifiers.new('w','BOOLEAN'); m.object=o; m.operation='DIFFERENCE'; m.solver='EXACT'
            try: m.material_mode='TRANSFER'
            except Exception: pass
            wheel(sx*.965 if y==D['yr'] else sx*.945,y,D['r'],.30 if y==D['yr'] else .25,sx,T,K,R,D.get('spokes',10),M[D['cal']] if 'cal' in D else None)
    sec=[]
    for y,w,b,t in D['gh']: sec.append(sym([(0,y,b-.05),(w,y,b-.05),(w*.985,y,b+(t-b)*.28),(w*.86,y,b+(t-b)*.80),(w*.66,y,t-.01),(w*.33,y,t+.006),(0,y,t+.010)]))
    gl=loft('glass',sec,G)
    sec=[]
    for y,w,z in D['roof']: sec.append(sym([(0,y,z-.07),(w*1.17,y,z-.115),(w*1.10,y,z-.055),(w*.92,y,z-.012),(w*.5,y,z+.014),(0,y,z+.020)]))
    rf=loft('roof',sec,RP); bpy.context.view_layer.update()
    TA=bvh([body,gl,rf]); D['f'](TB,TA,M)
def pillars(M,rear,front,m='P',r=.045):
    for sx in(-1,1):
        for a,b,ra,rb in rear:
            if ra<.03: cap((sx*a[0],a[1],a[2]),(sx*b[0],b[1],b[2]),ra,M[m],rb); continue
            q=[]                                  # a flat sail from the roof down to the tail, its outer side falling to the shoulder
            for t in(0,.33,.66,1):
                x,y,z=[a[i]+(b[i]-a[i])*t for i in range(3)]; z-=.035*math.sin(t*math.pi); w=.055+.05*t; d=.10+.02*t
                q.append([(sx*(x-w),y,z-.05),(sx*(x-w),y,z+.012),(sx*x,y,z+.022),(sx*(x+w*.8),y,z-.012),(sx*(x+w+.07),y,z-d)])
            loft('sail',q,M[m],2)
        for a,b in front: cap((sx*a[0],a[1],a[2]),(sx*b[0],b[1],b[2]),.026,M[m],.022)
def mirrors(M,y,m,z=.90,x=1.02,stalk=.84):
    for sx in(-1,1): ball((sx*x,y,z),.095,M[m],(1.15,.62,.62)); cap((sx*stalk,y+.06,z-.10),(sx*(x-.05),y,z-.03),.018,M['K'])
def wing(M,y,z,w,ch,m='K',end=.16,stays=(.42,),fwd=.22,sweep=.10,dip=0,sm='K'):
    s=[]
    for i in range(9):
        x=-w+2*w*i/8; q=abs(x)/w; yy=y+sweep*(-q*q)*0-sweep*q*q*-1; zz=z-dip*q*q
        s.append([(x,yy-ch,zz+.055),(x,yy-ch*.55,zz+.045),(x,yy,zz),(x,yy+.01,zz-.018),(x,yy-ch*.55,zz+.018),(x,yy-ch,zz+.035)])
    loft('wing',s,M[m],1)
    for sx in(-1,1):
        if end: box('ep',(sx*w,y+sweep-ch*.5,z-dip-.01),(.022,ch*1.25,end),M[m],.01,(.10,0,0))
        for x in stays: loft('stay',[[(sx*x-.014,y-ch*.55+a,b),(sx*x+.014,y-ch*.55+a,b),(sx*x+.014,y-ch*.55+a+q,b),(sx*x-.014,y-ch*.55+a+q,b)] for a,b,q in((fwd,.86,.20),(fwd*.6,.98,.15),(0,z+.03,.13))],M[sm],0)
def exhaust(M,ps,y,r=.06):
    for x,z in ps:
        cyl('ex',(x,y,z),(x,y+.25,z),r,M['S']); cyl('ex',(x,y-.004,z),(x,y+.1,z),r*.80,M['K'])
def fins(M,xs,y,z,h=.13,l=.22):
    for x in xs: box('fin',(x,y,z),(.016,l,h),M['K'],.004)
def slats(M,n,y,z,dy,dz,w,dw,rot=-.3,m='K',d=.05):
    for i in range(n): box('sl',(0,y-dy*i,z-dz*i),(w-dw*i,d,.016),M[m],.006,(rot,0,0))
def lamp(TB,M,sx,P=((.50,1.86),(.60,2.06),(.80,1.98),(.90,1.72),(.86,1.50),(.76,1.62))):
    if sx<0: return
    decal(TB,'top',list(P),M['KG'])
    def on(x,y): h=TB.ray_cast(Vector((x,y,3)),Vector((0,0,-1))); return h[0]+h[1]*.012
    for s in(-1,1):
        q=[on(x,y) for x,y in((.60,1.96),(.72,1.90),(.80,1.78),(.83,1.62))]
        for a,b in zip(q,q[1:]): cap((a.x*s,a.y,a.z),(b.x*s,b.y,b.z),.013,M['H'])
        a=on(.70,1.80); ball((a.x*s,a.y,a.z),.035,M['S'],(1,1,.6))
# ---- the five cars ----
def lens(TB,M,P,rim=.025,m='L'):
    """a tail lamp: a red lens in a black surround, seen from behind (both sides)"""
    cx=sum(p[0] for p in P)/len(P); cz=sum(p[1] for p in P)/len(P)
    decal(TB,'rear',[(x+(rim if x>cx else -rim),z+(rim*.8 if z>cz else -rim*.8)) for x,z in P],M['KG'],True,.006); decal(TB,'rear',P,M[m],True,.012,.008)
def f_black(TB,TA,M):
    # four-door fastback: dark red lamps joined by a thin line, a small lip instead of a wing
    pillars(M,[((.50,-.75,1.20),(.62,-1.75,.985),.05,.05),((.60,-.30,1.19),(.72,-.32,.86),.018,.018)],[((.52,.22,1.17),(.70,1.02,.80))])
    decal(TA,'top',[(-.52,-.86),(.52,-.86),(.60,-1.62),(-.60,-1.62)],M['G'],False)
    decal(TB,'rear',[(-.92,.765),(.92,.765),(.92,.835),(-.92,.835)],M['KG'],False); lens(TB,M,[(.40,.785),(.86,.775),(.88,.83),(.44,.822)],.012); decal(TB,'rear',[(-.42,.80),(.42,.80),(.42,.812),(-.42,.812)],M['L'],False,.012,.006)
    decal(TB,'rear',[(-.90,.50),(.90,.50),(.88,.525),(-.88,.525)],M['S2'],False); decal(TB,'rear',[(-.90,.18),(.90,.18),(.80,.40),(-.80,.40)],M['KG'],False); fins(M,(-.30,-.1,.1,.30),-2.19,.24)
    for sx in(-1,1): cap((sx*.55,-2.23,.36),(sx*.72,-2.19,.37),.012,M['L']); lamp(TB,M,sx)
    decal(TB,'rear',[(-.24,.33),(.24,.33),(.24,.43),(-.24,.43)],M['PL'],False,.014)
    s=[[(x,-2.24,1.0-.04*x*x),(x,-2.02,.955),(x,-1.98,.93),(x,-2.21,.945)] for x in(-.72,-.36,0,.36,.72)]; loft('lip',s,M['KG'],1)
    decal(TB,'side',[(-1.0,.30),(.95,.28),(.95,.32),(-1.0,.35)],M['KG']); decal(TB,'front',[(-.55,.24),(.55,.24),(.62,.33),(-.62,.33)],M['K'],False)
    mirrors(M,.70,'P')
def f_blue(TB,TA,M):
    # mid-engined coupe: glass over the engine, deep round lamps, an air scoop behind each door
    pillars(M,[((.50,-.72,1.16),(.72,-1.72,.955),.075,.09)],[((.52,.22,1.17),(.70,1.05,.79))])
    decal(TA,'top',[(-.46,-.84),(.46,-.84),(.50,-1.60),(-.50,-1.60)],M['G'],False,.010)
    decal(TB,'side',[(-1.02,.80),(-.92,.68),(-.60,.70),(-.42,.79),(-.70,.83)],M['K']); decal(TB,'side',[(-.95,.20),(.95,.18),(.95,.23),(-.95,.26)],M['K'])
    for sx in(-1,1):
        ball((sx*.72,-2.115,.755),.115,M['KG'],(1.45,.40,.80),(0,0,sx*.35)); ball((sx*.72,-2.142,.757),.085,M['L'],(1.45,.34,.72),(0,0,sx*.35)); ball((sx*.72,-2.165,.757),.040,M['KG'],(1.6,.35,.62),(0,0,sx*.35))
        decal(TB,'front',[(sx*.50,.20),(sx*.86,.24),(sx*.84,.40),(sx*.62,.34)],M['K'],False); lamp(TB,M,sx)
    decal(TB,'rear',[(-.34,.52),(.34,.52),(.40,.64),(-.40,.64)],M['S2'],False,.008); decal(TB,'rear',[(-.95,.18),(.95,.18),(.90,.36),(.60,.44),(.40,.33),(-.40,.33),(-.60,.44),(-.90,.36)],M['K'],False)
    fins(M,(-.36,-.18,0,.18,.36),-2.20,.25); exhaust(M,((-.62,.35),(-.49,.35),(.49,.35),(.62,.35)),-2.25,.055)
    s=[[(x,-2.25,.965+.03*abs(x)),(x,-2.06,.93),(x,-2.03,.90),(x,-2.22,.92)] for x in(-.82,-.4,0,.4,.82)]; loft('lip',s,M['P'],1)
    decal(TB,'front',[(-.45,.20),(.45,.20),(.40,.30),(-.40,.30)],M['K'],False); mirrors(M,.62,'P')
def f_green(TB,TA,M):
    # front-engined GT: dark roof, a slim lamp curving round each corner, wide black diffuser
    pillars(M,[((.52,-.85,1.225),(.74,-1.80,.98),.07,.09)],[((.53,.02,1.225),(.72,.80,.86))])
    decal(TA,'top',[(-.46,-1.10),(.46,-1.10),(.52,-1.72),(-.52,-1.72)],M['G'],False)
    decal(TB,'top',[(.26,1.02),(.31,1.02),(.40,1.42),(.35,1.42)],M['K'])
    s=[[(x,-2.25,1.02-.05*x*x),(x,-2.0,.955),(x,-1.97,.93),(x,-2.21,.945)] for x in(-.86,-.43,0,.43,.86)]; loft('lip',s,M['P'],1)
    for sx in(-1,1):
        q=[(.44,-2.235,.845),(.66,-2.19,.835),(.82,-2.10,.82),(.93,-1.96,.80)]
        for (x,y,z),(x2,y2,z2) in zip(q,q[1:]): cap((sx*x,y,z),(sx*x2,y2,z2),.030,M['KG']); cap((sx*x,y-.016,z),(sx*(x2+.006),y2-.014,z2),.019,M['L'])
        lamp(TB,M,sx)
    decal(TB,'rear',[(-.32,.55),(.32,.55),(.36,.68),(-.36,.68)],M['S2'],False,.008)
    decal(TB,'rear',[(-.97,.18),(.97,.18),(.95,.44),(.62,.50),(.42,.38),(-.42,.38),(-.62,.50),(-.95,.44)],M['K'],False); fins(M,(-.28,-.1,.1,.28),-2.21,.25); exhaust(M,((-.68,.37),(-.54,.36),(.54,.36),(.68,.37)),-2.22,.058)
    decal(TB,'front',[(-.60,.26),(.60,.26),(.70,.42),(.52,.50),(-.52,.50),(-.70,.42)],M['K'],False)
    decal(TB,'side',[(.86,.60),(.90,.64),(.42,.68),(.40,.65)],M['K']); decal(TB,'side',[(-.95,.20),(.90,.18),(.90,.23),(-.95,.25)],M['K']); mirrors(M,.52,'P',.94)
def f_white(TB,TA,M):
    # hypercar: engine under glass between two humps, high wing with red tips, red corner lamps, black tail
    pillars(M,[((.46,-.62,1.20),(.70,-1.60,.99),.085,.10)],[((.52,.26,1.16),(.70,1.10,.78))])
    decal(TA,'top',[(-.36,-.74),(.36,-.74),(.42,-1.20),(.34,-1.66),(-.34,-1.66),(-.42,-1.20)],M['KG'],False,.012); box('eng',(0,-1.18,1.085),(.34,.44,.03),M['S'],.02,(-.22,0,0)); slats(M,3,-1.0,1.135,.17,.036,.30,.02,-.22,'KG',.06)
    decal(TB,'top',[(-.30,.98),(.30,.98),(.22,1.30),(-.22,1.30)],M['A'],False,.006); decal(TB,'top',[(-.22,1.02),(.22,1.02),(.15,1.24),(-.15,1.24)],M['K'],False,.010)
    for sx in(-1,1):
        decal(TB,'front',[(sx*.45,.18),(sx*.90,.22),(sx*.86,.42),(sx*.60,.36)],M['K'],False); lamp(TB,M,sx); cap((sx*.60,-2.24,.30),(sx*.78,-2.17,.32),.013,M['A'])
    lens(TB,M,[(.52,.80),(.88,.68),(.92,.86),(.74,.90)],.020)
    decal(TB,'side',[(-1.0,.88),(-.86,.50),(-.40,.46),(-.62,.62),(-.40,.80)],M['K']); decal(TB,'side',[(-1.0,.86),(-.92,.68),(-.66,.66),(-.52,.76)],M['A'],True,.012)
    decal(TB,'side',[(-1.0,.16),(1.0,.16),(.98,.24),(-.9,.27)],M['K']); decal(TB,'side',[(-.95,.27),(.95,.24),(.95,.255),(-.95,.285)],M['A'])
    decal(TB,'rear',[(-.95,.18),(.95,.18),(.90,.46),(.84,.62),(.44,.70),(-.44,.70),(-.84,.62),(-.90,.46)],M['K'],False); decal(TB,'rear',[(-.90,.44),(.90,.44),(.88,.48),(-.88,.48)],M['P'],False,.012)
    decal(TB,'rear',[(-.20,.33),(.20,.33),(.20,.42),(-.20,.42)],M['PLW'],False,.020); fins(M,(-.45,-.27,.27,.45),-2.21,.26,.16,.24); exhaust(M,((-.12,.58),(.12,.58)),-2.26,.06)
    wing(M,-2.02,1.34,.96,.30,'KG',.20,(.34,),.24,.10,.0); mirrors(M,.60,'K')
    for sx in(-1,1): box('tip',(sx*.89,-2.02,1.392),(.14,.24,.014),M['A'],.004,(.10,0,0)); box('epr',(sx*.973,-2.07,1.43),(.028,.36,.05),M['A'],.004,(.10,0,0))
def f_yellow(TB,TA,M):
    pillars(M,[((.50,-.74,1.165),(.74,-1.78,.97),.075,.09)],[((.52,.22,1.17),(.70,1.05,.79))])
    decal(TA,'top',[(-.36,-.84),(.36,-.84),(.42,-1.10),(.30,-1.62),(-.30,-1.62),(-.42,-1.10)],M['K'],False,.010); slats(M,4,-1.02,1.12,.16,.032,.60,.06,-.3,'KG')
    # the black blade behind the door
    decal(TB,'side',[(-1.0,.86),(-.80,.40),(-.70,.42),(-.68,.66),(-.10,.80),(-.40,.80),(-.78,.74)],M['K']); decal(TB,'side',[(-1.0,.17),(1.0,.17),(.98,.25),(-.95,.28)],M['K'])
    decal(TB,'top',[(-.32,1.22),(.32,1.22),(.42,1.42),(.10,1.35),(-.10,1.35),(-.42,1.42)],M['K'],False)
    lens(TB,M,[(.38,.74),(.62,.72),(.62,.84),(.42,.86)],.022); lens(TB,M,[(.66,.72),(.90,.71),(.90,.82),(.66,.84)],.022)
    decal(TB,'rear',[(.52,.53),(.90,.52),(.92,.63),(.62,.63)],M['K']); decal(TB,'rear',[(-.30,.68),(.30,.68),(.30,.72),(-.30,.72)],M['K'],False)
    for sx in(-1,1): decal(TB,'front',[(sx*.45,.20),(sx*.86,.24),(sx*.84,.38),(sx*.55,.36)],M['K'],False); lamp(TB,M,sx)
    decal(TB,'rear',[(-.95,.18),(.95,.18),(.90,.40),(.34,.42),(.26,.50),(-.26,.50),(-.34,.42),(-.90,.40)],M['K'],False); fins(M,(-.62,-.44,.44,.62),-2.20,.27); exhaust(M,((-.21,.40),(-.07,.40),(.07,.40),(.21,.40)),-2.26,.06)
    decal(TB,'front',[(-.40,.20),(.40,.20),(.36,.30),(-.36,.30)],M['K'],False)
    wing(M,-2.0,1.27,.98,.30,'K',.22,(.30,),.20,.08,.03); mirrors(M,.62,'K')
W=(.50,.50,.53)
CARS={
 'car_black':dict(paint=(.006,.007,.010),rim=(.03,.03,.032),cal='CR',f=f_black,spokes=10,
   st=[(-2.22,.78,.25,.80,.84,.84),(-2.10,.92,.20,.92,.95,.95),(-1.75,.975,.19,.98,.98,.985),(-1.36,.99,.16,.985,.96,.97),(-.8,.955,.15,.90,.90,.90),(-.2,.935,.15,.86,.87,.88),(.4,.935,.15,.84,.85,.87),(.9,.95,.15,.83,.82,.83),(1.3,.97,.16,.83,.76,.76),(1.7,.94,.17,.74,.66,.65),(2.05,.84,.19,.57,.52,.51),(2.24,.60,.24,.42,.41,.40)],
   gh=[(-1.80,.50,.94,.985),(-1.3,.63,.88,1.10),(-.7,.70,.85,1.22),(-.15,.73,.84,1.25),(.3,.72,.83,1.17),(.8,.68,.80,.97),(1.15,.56,.76,.80)],
   roof=[(-.82,.48,1.185),(-.5,.53,1.235),(-.12,.545,1.262),(.12,.53,1.225),(.24,.49,1.185)]),
 'car_blue':dict(paint=(.006,.045,.30),rim=(.42,.42,.45),f=f_blue,spokes=10),
 'car_green':dict(paint=(.008,.215,.160),rim=(.20,.13,.065),cal='CY',roofc=(.012,.012,.013),f=f_green,spokes=10,
   st=[(-2.22,.78,.25,.80,.85,.86),(-2.10,.93,.20,.93,.96,.96),(-1.75,.995,.19,1.0,.98,.98),(-1.36,1.01,.16,1.01,.96,.96),(-.8,.95,.15,.90,.90,.90),(-.2,.915,.15,.84,.87,.88),(.4,.92,.15,.83,.86,.88),(.9,.955,.15,.86,.85,.87),(1.3,.98,.16,.87,.81,.83),(1.7,.95,.17,.79,.73,.74),(2.05,.86,.19,.62,.60,.60),(2.22,.66,.24,.46,.46,.46)],
   gh=[(-1.90,.46,.92,.975),(-1.4,.62,.88,1.09),(-.85,.71,.85,1.22),(-.35,.735,.84,1.265),(.1,.725,.84,1.20),(.6,.68,.83,1.02),(.98,.56,.82,.865)],
   roof=[(-1.02,.47,1.185),(-.65,.535,1.248),(-.3,.55,1.282),(-.05,.53,1.245),(.06,.49,1.21)]),
 'car_white':dict(metal=0,paint=(.74,.76,.80),rim=(.03,.03,.032),cal='CR',acc=(.62,.020,.012),f=f_white,spokes=10,crease=.12,
   st=[(-2.20,.84,.24,.80,.82,.82),(-2.08,.97,.20,.93,.92,.90),(-1.75,1.01,.19,1.0,.95,.92),(-1.36,1.02,.16,1.01,.94,.92),(-.9,.98,.14,.93,.90,.90),(-.3,.90,.13,.80,.85,.87),(.4,.90,.13,.75,.83,.85),(.9,.96,.13,.80,.77,.77),(1.3,1.0,.14,.82,.70,.68),(1.7,.97,.14,.69,.58,.56),(2.05,.88,.15,.50,.45,.44),(2.26,.62,.17,.33,.32,.31)]),
 'car_yellow':dict(metal=0,paint=(.84,.50,.012),rim=(.10,.085,.065),cal='CY',roofc=(.012,.012,.013),f=f_yellow,spokes=10)}
def build_car(n,px=256,samples=12,span=5.3):
    global ROOT
    reset(); ROOT=bpy.data.objects.new('root',None); bpy.context.collection.objects.link(ROOT); car(CARS[n]); scene('car',span,px,samples)
def turn(yaw,lean=0):
    from mathutils import Matrix
    ROOT.matrix_world=Matrix.Rotation(math.radians(-yaw),4,'Z')@Matrix.Rotation(math.radians(lean),4,'Y')
def shot(yaw,lean,path):
    turn(yaw,lean); bpy.context.scene.render.filepath=path; bpy.ops.render.render(write_still=True)
def sec(rows): return [[(x,y,z) for x,z in h]+[(-x,y,z) for x,z in h[-2:0:-1]] for y,h in rows]
def limb(p,q,r,r2,m,bands=()):
    p,q=Vector(p),Vector(q); cap(p,q,r,m,r2)
    for a,b,mm in bands: ra=r+(r2-r)*a; rb=r+(r2-r)*b; cyl('band',p+(q-p)*a,p+(q-p)*b,ra*1.05,mm,rb*1.05,32)
def bike(c):
    D=c; P=mat('paint',D['paint'],D.get('rough',.25),D.get('metal',.1),1); A=mat('acc',D['acc'],.3,.1,1); B=mat('acc2',D['acc2'],.3,.1,1)
    K=mat('black',(.013,.013,.014),.45); KG=mat('gloss',(.010,.010,.011),.2,0,1); T=mat('tyre',(.012,.012,.012),.85); S=mat('steel',(.55,.54,.52),.25,1); F=mat('fork',D.get('fork',(.45,.45,.46)),.25,.9); E=mat('eng',(.16,.15,.13),.35,.8)
    L=mat('tail',(.80,.010,.010),.25,0,1,emit=.45); H=mat('head',(.8,.9,1),.2,emit=1.4); G=mat('vis',(.010,.014,.020),.05,0,1); GL=mat('scr',(.10,.13,.16),.05,0,1); R=mat('rim',D['rim'],.3,.7); RL=mat('riml',D.get('riml',D['rim']),.3,.6); O=mat('ind',(1,.32,.02),.3,emit=.4)
    U=mat('suit',D['suit'],.42,0,.3); V=mat('suit2',D['suit2'],.40,0,.3); W=mat('suit3',D['suit3'],.40,0,.3); M=mat('helm',D['helm'],.18,0,1); N=mat('helm2',D['helm2'],.18,0,1); Z=mat('leather',(.018,.018,.020),.5,0,.2); ST=mat('seat',(.018,.018,.018),.7)
    yr,yf=-.70,.72
    for y,w,r in((yr,.185,.315),(yf,.125,.31)):
        k=48; prof=[(-.5,.74),(-.5,.82),(-.36,.93),(-.15,.995),(.15,.995),(.36,.93),(.5,.82),(.5,.74)]; v=[];f=[]
        for i in range(k):
            a=2*math.pi*i/k
            for u,q in prof: v.append((u*w,y+math.cos(a)*q*r,r+math.sin(a)*q*r))
        for i in range(k):
            for j in range(7): f.append((i*8+j,i*8+j+1,((i+1)%k)*8+j+1,((i+1)%k)*8+j))
        mesh('tyre',v,f,T); torus((0,y,r),.735*r,.017,R,w/.034*.9)
        for sx in(-1,1): torus((sx*w*.46,y,r),.80*r,.006,RL)
        cyl('hub',(-.075,y,r),(.075,y,r),.045,K); cyl('disc',(-.062,y,r),(.062,y,r),.145 if y>0 else .10,S)
        for a in range(5):
            t=a*2*math.pi/5
            for d in(-.13,.13): cap((0,y+.05*math.cos(t),r+.05*math.sin(t)),(0,y+.71*r*math.cos(t+d),r+.71*r*math.sin(t+d)),.013,R,.010)
    for sx in(-1,1):
        loft('arm',[[(sx*.085,-.74,.27),(sx*.115,-.74,.27),(sx*.115,-.74,.35),(sx*.085,-.74,.35)],[(sx*.09,-.45,.30),(sx*.13,-.45,.30),(sx*.13,-.45,.42),(sx*.09,-.45,.42)],[(sx*.09,-.18,.33),(sx*.14,-.18,.33),(sx*.14,-.18,.52),(sx*.09,-.18,.52)]],K,1)
        cap((sx*.085,.735,.31),(sx*.09,.60,.62),.030,F,.028); cap((sx*.09,.60,.62),(sx*.09,.47,.90),.024,F); box('cal',(sx*.075,.665,.40),(.04,.06,.12),K,.012,(-.4,0,0))
        cap((sx*.13,-.05,.27),(sx*.165,-.42,.33),.034,S); cyl('muf',(sx*.165,-.38,.32),(sx*.205,-.80,.53),.050,S,.056); cyl('muf2',(sx*.205,-.80,.53),(sx*.207,-.822,.541),.058,K); cyl('muf3',(sx*.207,-.818,.540),(sx*.208,-.828,.545),.040,mat('hole',(0,0,0),.9))
    loft('eng',sec([(-.25,[(0,.30),(.13,.32),(.17,.45),(.14,.60),(0,.62)]),(.08,[(0,.24),(.15,.27),(.19,.45),(.17,.66),(0,.70)]),(.34,[(0,.28),(.13,.30),(.17,.46),(.16,.66),(0,.72)])]),E); 
    for sx in(-1,1): cyl('cov',(sx*.15,.02,.42),(sx*.205,.02,.42),.085,mat('cov',D.get('cov',(.20,.19,.17)),.3,.8))
    fair=[loft('belly',sec([(-.26,[(0,.21),(.10,.22),(.15,.30),(.13,.36),(0,.37)]),(.02,[(0,.15),(.13,.18),(.195,.32),(.19,.44),(0,.46)]),(.30,[(0,.17),(.13,.20),(.215,.42),(.225,.66),(0,.72)]),(.50,[(0,.30),(.10,.34),(.20,.56),(.225,.84),(0,.92)]),(.60,[(0,.48),(.07,.52),(.16,.68),(.20,.88),(0,.96)])]),P),
     loft('nose',sec([(.32,[(0,.70),(.14,.72),(.235,.86),(.19,.98),(0,1.02)]),(.56,[(0,.66),(.13,.70),(.225,.85),(.165,.97),(0,1.02)]),(.78,[(0,.70),(.09,.73),(.15,.82),(.10,.90),(0,.93)]),(.93,[(0,.76),(.035,.77),(.06,.80),(.035,.83),(0,.845)])]),P)]
    tank=loft('tank',sec([(-.20,[(0,.70),(.08,.72),(.10,.78),(.07,.85),(0,.87)]),(-.04,[(0,.70),(.12,.73),(.15,.83),(.11,.94),(0,.975)]),(.20,[(0,.72),(.14,.76),(.18,.88),(.13,.99),(0,1.02)]),(.42,[(0,.76),(.10,.80),(.13,.87),(.09,.93),(0,.95)])]),P)
    tail=loft('tailc',sec([(-.14,[(0,.68),(.09,.69),(.13,.74),(.11,.79),(0,.80)]),(-.42,[(0,.74),(.09,.76),(.14,.82),(.115,.875),(0,.885)]),(-.68,[(0,.86),(.06,.87),(.115,.915),(.09,.955),(0,.965)]),(-.90,[(0,.965),(.03,.965),(.055,.98),(.035,.995),(0,1.0)])]),P)
    bpy.context.view_layer.update(); TF=bvh(fair); TT=bvh([tail])
    box('seat',(0,-.22,.838),(.24,.36,.05),ST,.022,(-.20,0,0)); box('pill',(0,-.58,.955),(.15,.24,.04),ST,.018,(-.32,0,0))
    for sx in(-1,1): cap((sx*.015,-.905,.965),(sx*.075,-.80,.935),.014,L)
    # tail tidy: indicators and plate holder
    cap((0,-.78,.89),(0,-1.0,.72),.020,K,.016); box('pl',(0,-1.02,.665),(.15,.018,.11),KG,.008,(-.35,0,0))
    for sx in(-1,1): cap((0,-.95,.77),(sx*.10,-.965,.785),.009,K); ball((sx*.115,-.965,.785),.020,O,(1.3,.8,.8))
    loft('hug',sec([(-.92,[(0,.545),(.075,.52),(.095,.47),(.09,.46),(0,.53)]),(-.70,[(0,.675),(.085,.645),(.10,.57),(.09,.56),(0,.655)]),(-.45,[(0,.56),(.075,.53),(.09,.49),(.085,.48),(0,.54)])]),K,1)
    loft('scr',sec([(.36,[(0,1.0),(.11,1.0),(.13,1.04),(.08,1.13),(0,1.165)]),(.60,[(0,.98),(.11,.96),(.125,.985),(.08,1.03),(0,1.05)]),(.76,[(0,.92),(.06,.90),(.075,.915),(.04,.935),(0,.95)])]),GL)
    loft('ff',sec([(.46,[(0,.60),(.055,.58),(.072,.51),(.06,.50),(0,.58)]),(.70,[(0,.665),(.062,.645),(.080,.56),(.066,.55),(0,.645)]),(.97,[(0,.57),(.045,.55),(.058,.49),(.046,.48),(0,.55)])]),D.get('ffk') and K or P,1)
    for sx in(-1,1):
        cap((sx*.06,.905,.80),(sx*.135,.80,.825),.016,H); cap((sx*.10,.46,.93),(sx*.33,.36,.925),.017,K); cap((sx*.25,.385,.93),(sx*.355,.35,.925),.023,K); cap((sx*.33,.40,.93),(sx*.24,.47,.95),.008,S)
        cap((sx*.15,.60,.98),(sx*.34,.55,1.10),.011,K); ball((sx*.375,.54,1.115),.060,K,(1.2,.32,.75)); ball((sx*.375,.527,1.115),.050,S,(1.2,.25,.72))
        if D.get('wings'): box('wl',(sx*.27,.66,.80),(.13,.13,.012),K,.005,(0,sx*.25,0))
    D['f'](TF,TT,dict(P=P,A=A,B=B,K=K,KG=KG,S=S,R=R,RL=RL))
    # ---- rider ----
    torso=loft('torso',sec([(-.36,[(0,.86),(.12,.87),(.175,.96),(.125,1.05),(0,1.07)]),(-.20,[(0,.88),(.13,.91),(.185,1.03),(.14,1.14),(0,1.165)]),(-.04,[(0,.98),(.14,1.01),(.215,1.14),(.175,1.265),(0,1.30)]),(.10,[(0,1.08),(.15,1.12),(.245,1.245),(.19,1.365),(0,1.395)]),(.22,[(0,1.18),(.09,1.21),(.15,1.28),(.12,1.36),(0,1.38)])]),D['torso'] and U or Z)
    bpy.context.view_layer.update(); TB=bvh([torso]); hip=Z if D.get('hipk') else U
    ball((0,-.30,.945),.150,hip,(1.12,.95,.80))
    D['suitf'](TB,dict(U=U,V=V,W=W,Z=Z))
    loft('hump',sec([(-.14,[(0,1.20),(.045,1.20),(.06,1.225),(.04,1.25),(0,1.255)]),(.03,[(0,1.33),(.07,1.32),(.09,1.36),(.055,1.415),(0,1.425)]),(.15,[(0,1.37),(.05,1.37),(.065,1.40),(.045,1.43),(0,1.435)])]),dict(V=V,W=W,U=U).get(D['hump'],Z))
    arm,fore,thigh,shin=D['limbs']; m={'U':U,'V':V,'W':W,'Z':Z}
    for sx in(-1,1):
        sh,el,ha=(sx*.205,.09,1.27),(sx*.335,.13,1.07),(sx*.30,.355,.955); hp,kn,an=(sx*.12,-.24,.925),(sx*.255,.10,.80),(sx*.185,-.22,.44)
        ball(sh,.080,m[arm[0]],(1,1,.95)); ball((sx*.235,.075,1.295),.052,S if D.get('caps',1) else m['W'],(1,1,.6),(0,sx*.7,0))
        limb(sh,el,.070,.056,m[arm[0]],[(a,b,m[q]) for a,b,q in arm[1]]); ball(el,.057,m['Z']); limb(el,ha,.054,.042,m[fore[0]],[(a,b,m[q]) for a,b,q in fore[1]])
        ball(ha,.050,Z,(1,1.2,.8)); limb(ha,(ha[0]+sx*.03,ha[1]-.03,ha[2]-.03),.036,.034,m[fore[0]])
        limb(hp,kn,.098,.072,m[thigh[0]],[(a,b,m[q]) for a,b,q in thigh[1]]); ball(kn,.074,m['Z']); ball((sx*.30,.115,.80),.046,S,(.6,1,1)); limb(kn,an,.068,.050,m[shin[0]],[(a,b,m[q]) for a,b,q in shin[1]])
        limb((sx*.19,-.26,.40),(sx*.20,-.06,.365),.046,.036,Z); limb((sx*.187,-.225,.46),(sx*.19,-.25,.40),.054,.048,Z); cap((sx*.12,-.12,.35),(sx*.24,-.10,.35),.012,S)
    cap((0,.16,1.33),(0,.235,1.43),.062,Z)
    hl=ball((0,.265,1.505),.138,M,(.93,1.14,1.02)); bpy.context.view_layer.update(); TH=bvh([hl])
    ball((0,.32,1.498),.121,G,(.99,1.0,.60)); ball((0,.135,1.52),.045,K,(1.3,.9,.4))
    for ax,Q,m in D['lid']: decal(TH,ax,Q,dict(M=M,N=N,K=K,V=V,W=W)[m],True,.004,.006)
    decal(TH,'rear',[(-.05,1.40),(.05,1.40),(.035,1.45),(-.035,1.45)],K,False,.004,.006)
def b_black(TF,TT,M):
    decal(TF,'side',[(.52,.60),(.34,.42),(.30,.52),(.46,.72)],M['K'],True,.004,.006); decal(TF,'front',[(-.05,.72),(.05,.72),(.09,.78),(-.09,.78)],M['K'],False,.004,.006)
    decal(TT,'side',[(-.72,.915),(-.42,.83),(-.42,.80),(-.70,.89)],M['KG'],True,.004,.006)
    for sx in(-1,1): cap((sx*.05,.90,.765),(sx*.19,.70,.79),.007,M['A'])
def b_green(TF,TT,M):
    for a in(0,.10,.20): decal(TF,'side',[(.10+a,.36+a*.7),(.14+a,.36+a*.7),(.10+a,.52+a*.7),(.06+a,.52+a*.7)],M['K'],True,.004,.006)
    decal(TT,'side',[(-.80,.955),(-.40,.86),(-.40,.845),(-.80,.94)],M['B'],True,.004,.006)
def b_red(TF,TT,M):
    decal(TF,'side',[(-.24,.24),(.30,.30),(.58,.66),(.58,.60),(.32,.235),(-.24,.21)],M['B'],True,.004,.006); decal(TF,'side',[(-.24,.275),(.28,.34),(.57,.72),(.58,.66),(.30,.30),(-.24,.24)],M['A'],True,.005,.006)
    decal(TF,'side',[(.36,.90),(.72,.78),(.80,.80),(.40,.95)],M['A'],True,.005,.006); decal(TF,'side',[(.36,.86),(.70,.755),(.72,.78),(.36,.90)],M['B'],True,.005,.006)
    decal(TT,'side',[(-.80,.955),(-.40,.85),(-.40,.815),(-.76,.925)],M['A'],True,.004,.006); decal(TT,'side',[(-.76,.925),(-.40,.815),(-.40,.795),(-.74,.91)],M['B'],True,.004,.006)
def b_blue(TF,TT,M):
    decal(TF,'side',[(.30,.62),(.36,.52),(.42,.60),(.40,.72)],M['K'],True,.004,.006); decal(TF,'side',[(-.20,.20),(.30,.21),(.30,.235),(-.20,.225)],M['A'],True,.004,.006)
    decal(TT,'side',[(-.80,.955),(-.40,.86),(-.40,.845),(-.80,.94)],M['A'],True,.004,.006)
def b_orange(TF,TT,M):
    decal(TF,'side',[(.30,.62),(.36,.52),(.42,.60),(.40,.72)],M['K'],True,.004,.006); decal(TF,'side',[(-.24,.20),(.30,.21),(.40,.32),(.30,.28),(-.24,.25)],M['K'],True,.004,.006)
    decal(TT,'side',[(-.70,.90),(-.36,.81),(-.36,.76),(-.62,.86)],M['K'],True,.004,.006)
def b_white(TF,TT,M):
    decal(TF,'side',[(-.24,.24),(.30,.30),(.58,.68),(.58,.58),(.32,.22),(-.24,.20)],M['K'],True,.004,.006); decal(TF,'side',[(-.10,.29),(.28,.36),(.56,.76),(.58,.68),(.30,.30),(-.10,.255)],M['A'],True,.005,.006)
    decal(TF,'side',[(.36,.86),(.70,.755),(.76,.785),(.38,.92)],M['A'],True,.005,.006); decal(TF,'top',[(-.05,.62),(.05,.62),(.03,.90),(-.03,.90)],M['A'],False,.005,.006)
    decal(TT,'side',[(-.80,.955),(-.40,.85),(-.40,.80),(-.74,.91)],M['A'],True,.004,.006)
def back(TB,panels):
    for ax,P,m in panels: decal(TB,ax,P,m,True,.004,.008)
# the back of the suit: a panel with an outline, wide at the shoulders, narrow at the waist
def outline(TB,M,o,fill=None,w=.022):
    Q=[(0,-.24),(.075,-.24),(.115,-.10),(.165,.10),(.135,.17),(0,.17)]
    decal(TB,'top',[(0,-.24-w),(.075+w,-.24-w),(.115+w,-.10),(.165+w,.10),(.135+w,.17+w),(0,.17+w)],M[o],True,.004,.007)
    if fill: decal(TB,'top',Q,M[fill],True,.008,.007)
def s_black(TB,M): outline(TB,M,'V','U',.012)
def s_green(TB,M): outline(TB,M,'W','U')
def s_blue(TB,M): outline(TB,M,'W','U')
def s_orange(TB,M): outline(TB,M,'W','V',.024)
def s_red(TB,M): outline(TB,M,'W','V',.016)
def s_white(TB,M): outline(TB,M,'V','W',.018)
STRIPE=[('top',[(.0,.06),(.0,.44),(.030,.44),(.034,.06)],'N')]; SIDE=[('side',[(.13,1.47),(.16,1.43),(.30,1.42),(.30,1.45)],'N')]
WH,BK=(.74,.75,.77),(.018,.018,.020); RD=(.62,.022,.016)
BIKES={
 'bike_black':dict(paint=(.050,.052,.058),rough=.38,metal=.45,acc=(.40,.26,.10),acc2=BK,rim=(.03,.03,.031),riml=(.10,.10,.10),fork=(.62,.38,.08),wings=1,ffk=0,f=b_black,suit=(.026,.026,.028),suit2=(.34,.23,.10),suit3=(.40,.40,.42),helm=(.022,.022,.024),helm2=(.30,.21,.10),torso=1,hump='U',lid=[('side',[(.13,1.47),(.16,1.455),(.30,1.445),(.30,1.455)],'N')],suitf=s_black,
   limbs=(('U',[(.55,.70,'V')]),('U',[(.35,.42,'V')]),('U',[(.52,.58,'V')]),('U',[(.45,.50,'V')]))),
 'bike_green':dict(paint=(.020,.150,.070),acc=WH,acc2=WH,rim=(.22,.12,.045),fork=(.72,.42,.08),cov=(.50,.36,.14),wings=1,ffk=1,f=b_green,suit=(.022,.125,.055),suit2=WH,suit3=WH,helm=(.025,.150,.070),helm2=WH,torso=1,hump='U',lid=SIDE,suitf=s_green,
   limbs=(('U',[(.45,.75,'W')]),('W',[(.45,.90,'U')]),('U',[(.45,.85,'W')]),('U',[(.10,.30,'W')]))),
 'bike_red':dict(paint=(.66,.018,.012),acc=(.015,.22,.42),acc2=WH,rim=(.02,.02,.021),riml=(.10,.10,.105),cov=(.36,.30,.18),f=b_red,suit=BK,suit2=RD,suit3=WH,helm=(.030,.030,.033),helm2=RD,torso=1,hump='V',hipk=1,lid=STRIPE+SIDE,suitf=s_red,
   limbs=(('V',[(.42,.60,'W')]),('V',[(.10,.28,'W'),(.55,.70,'Z')]),('Z',[(.45,.60,'V'),(.60,.68,'W')]),('V',[(.10,.26,'W')]))),
 'bike_white':dict(paint=(.76,.77,.79),acc=(.62,.018,.014),acc2=BK,rim=(.02,.02,.021),riml=(.10,.10,.105),cov=(.36,.30,.18),f=b_white,suit=BK,suit2=RD,suit3=WH,helm=(.70,.70,.72),helm2=RD,torso=1,hump='W',hipk=1,lid=[('top',[(.0,.06),(.0,.44),(.030,.44),(.034,.06)],'V'),('top',[(.050,.08),(.050,.42),(.085,.40),(.090,.10)],'K')]+SIDE,suitf=s_white,
   limbs=(('W',[(.45,.70,'V')]),('W',[(.30,.42,'V')]),('W',[(.40,.60,'V')]),('W',[(.12,.28,'V')])))}
BIKES['bike_blue']=dict(paint=(.010,.060,.52),acc=WH,acc2=WH,rim=(.45,.45,.47),riml=(.012,.07,.60),fork=(.02,.10,.62),cov=(.36,.30,.18),f=b_blue,suit=(.010,.055,.46),suit2=WH,suit3=WH,helm=(.012,.065,.55),helm2=WH,torso=1,hump='U',lid=STRIPE+SIDE,suitf=s_blue,
   limbs=(('U',[(.40,.80,'W')]),('W',[(.50,.90,'U')]),('U',[(.35,.85,'W')]),('U',[(.10,.45,'W')])))
BIKES['bike_orange']=dict(paint=(.82,.180,.010),acc=BK,acc2=WH,rim=(.45,.45,.47),riml=(.80,.20,.02),fork=(.72,.20,.03),cov=(.36,.30,.18),f=b_orange,suit=BK,suit2=(.82,.180,.010),suit3=WH,helm=(.82,.185,.012),helm2=BK,torso=1,hump='V',hipk=1,lid=STRIPE+SIDE,suitf=s_orange,
   limbs=(('V',[(.45,.75,'W')]),('Z',[(.10,.45,'V')]),('V',[(.35,.60,'W')]),('V',[(.10,.30,'W')])))
def build_bike(n,px=256,samples=12,span=2.95):
    global ROOT
    reset(); ROOT=bpy.data.objects.new('root',None); bpy.context.collection.objects.link(ROOT); bike(BIKES[n]); scene('bike',span,px,samples)

TMP=os.path.join(tempfile.gettempdir(),'vehicle_frames')
OUT=os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..','assets','vehicles')
CW,CH,COLS=256,224,12; OFF={'car':16,'bike':14}   # rows cut off the top of a picture
def post(p):
    im=cv2.imread(p,cv2.IMREAD_UNCHANGED); a=im[...,3].astype(np.float32)/255; lum=im[...,:3].max(2)
    sh=(lum<6)&(a<.93)                       # shadow only: keep the dark part under the vehicle, drop the faint spread
    solid=cv2.dilate(((a>.93)).astype(np.uint8),np.ones((3,3),np.uint8))>0
    b=np.clip((a-.30)/.70,0,1)*.85
    a=np.where(sh&~solid,b,a)
    im[...,3]=(a*255).astype(np.uint8); im[im[...,3]==0]=0
    return im
def get(n,y,l):
    y=(y+180)%360-180; fl=y<0 or (y==0 and l<0)
    if y==-180: y=180; fl=False
    im=post(f'{TMP}/{n}_{abs(y)}_{-l if fl else l}.png'); w=np.clip(np.minimum(np.arange(256),255-np.arange(256))/10,0,1); im[...,3]=(im[...,3]*w[None]).astype(np.uint8)
    gain={'car_white':1.2,'bike_white':1.12}.get(n,1.08); im[...,:3]=np.clip(im[...,:3]*gain,0,255).astype(np.uint8)
    return im[:,::-1] if fl else im
def sheet(n):
    k=n.split('_')[0]; near=range(-40,41,4) if k=='bike' else range(-48,49,2)
    fr=[(y,l) for l in([-24,-12,0,12,24] if k=='bike' else [0]) for y in near]+[(y,0) for y in range(50,311,10)]
    A=np.zeros((-(-len(fr)//COLS)*CH,COLS*CW,4),np.uint8); o=OFF[k]; lost=0
    for i,(y,l) in enumerate(fr):
        im=get(n,y,l); lost=max(lost,im[:o,:,3].max(),im[o+CH:,:,3].max()); A[i//COLS*CH:i//COLS*CH+CH,i%COLS*CW:i%COLS*CW+CW]=im[o:o+CH]
    p=f'{OUT}/{n}_3d.webp'; Image.fromarray(cv2.cvtColor(A,cv2.COLOR_BGRA2RGBA)).save(p,quality=88,method=6,alpha_quality=95)
    pv=get(n,140,0); ys,xs=np.where(pv[...,3]>20); c=pv[ys.min():ys.max()+1,xs.min():xs.max()+1]; s=max(c.shape[:2])+8; q=np.zeros((s,s,4),np.uint8); a,b=(s-c.shape[0])//2,(s-c.shape[1])//2; q[a:a+c.shape[0],b:b+c.shape[1]]=c
    cv2.imwrite(f'{OUT}/{n}.png',q); print(n,len(fr),os.path.getsize(p)//1024,'KB cut',lost)

CY=[*range(0,49,2),*range(50,181,10)]; BY=[*range(0,41,4),*range(50,181,10)]
def render(n):
    """Only turns to the right: the vehicles are the same on both sides, the others are mirrored."""
    b=n in BIKES; (build_bike if b else build_car)(n)
    for y in (BY if b else CY):
        for l in ([0] if not b or y>40 else [0,12,24] if y==0 else [-24,-12,0,12,24]): shot(y,l,f'{TMP}/{n}_{y}_{l}.png')
if __name__=='__main__':
    os.makedirs(TMP,exist_ok=True); a=[x for x in sys.argv[1:] if x!='--glb'] or [*CARS,*BIKES]
    for n in a:
        print(n,flush=True)
        if '--glb' in sys.argv: (build_bike if n in BIKES else build_car)(n); bpy.ops.export_scene.gltf(filepath=os.path.abspath(n+'.glb'),export_apply=True,export_draco_mesh_compression_enable=True)
        else: render(n); sheet(n)
