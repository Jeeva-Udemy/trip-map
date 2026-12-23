"""Makes the 3D cars and bikes shown while navigating (assets/vehicles/NAME_3d.webp and the picture for the picker, NAME.png).

Each sheet holds the vehicle seen from behind and above, like the tilted navigation map, turned to every side; the bikes also
leaning into the bend. The order of the pictures is the one in lib/ui/vehicle_sprites.dart (VehicleSprites.frames).

  pip install bpy opencv-python-headless pillow numpy
  python tool/vehicles/render.py                 # all of them (about 15 minutes)
  python tool/vehicles/render.py bike_red        # only one
"""
import math, os, sys, tempfile
import bpy, cv2
import numpy as np
from PIL import Image
from mathutils import Vector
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

def car(paint,accent,wing,rimc):
    P=mat('paint',paint,.28,.35,1); G=mat('glass',(.012,.016,.022),.04,0,1); K=mat('black',(.012,.012,.013),.45); T=mat('tyre',(.012,.012,.012),.8)
    R=mat('rim',rimc,.25,.9); L=mat('tail',(1,.02,.015),.3,emit=1.6); H=mat('head',(.9,.95,1),.2,emit=2); A=mat('acc',accent,.3,.2,1); S=mat('steel',(.5,.5,.5),.2,1)
    # y, half width, bottom z, shoulder z, centre z (rear -> front)
    st=[(-2.22,.70,.38,.78,.80),(-2.15,.90,.24,.90,.93),(-1.85,.985,.18,.95,.97),(-1.35,1.0,.16,.95,.96),(-.8,.955,.15,.88,.92),(0,.93,.15,.83,.88),(.7,.945,.15,.82,.86),(1.3,.975,.15,.80,.80),(1.75,.93,.16,.68,.70),(2.1,.80,.20,.55,.57),(2.26,.52,.27,.46,.47)]
    secs=[]
    for y,w,b,s,t in st:
        h=[(0,b),(w*.80,b),(w*.96,b+.10),(w,(b+s)/2),(w*.965,s-.06),(w*.82,s),(w*.45,t+.005),(0,t)]
        secs.append([(x,y,z) for x,z in h]+[(-x,y,z) for x,z in h[-2:0:-1]])
    body=loft('body',secs,P)
    for y in(-1.36,1.36):
        for sx in(-1,1):
            bpy.ops.mesh.primitive_cylinder_add(vertices=48,radius=.40,depth=.5,location=(sx*.95,y,.35),rotation=(0,math.pi/2,0)); c=bpy.context.object; c.hide_render=True; c.data.materials.append(K); c.parent=ROOT
            m=body.modifiers.new('w','BOOLEAN'); m.object=c; m.operation='DIFFERENCE'; m.solver='EXACT'
            try: m.material_mode='TRANSFER'
            except: pass
            x=sx*.84; torus((x,y,.35),.255,.095,T,1.35)
            cyl('r',(x-.1,y,.35),(x+.1,y,.35),.235,K)
            cyl('hub',(x+sx*.10,y,.35),(x+sx*.125,y,.35),.05,R)
            for a in range(5):
                t=a*2*math.pi/5; cyl('sp',(x+sx*.11,y,.35),(x+sx*.11,y+.225*math.cos(t),.35+.225*math.sin(t)),.028,R,vs=8)
            torus((x+sx*.10,y,.35),.225,.017,R)
    # glasshouse: dark glass, painted roof panel on top
    g=[(-1.55,.62,.90,.95),(-1.15,.70,.86,1.09),(-.6,.74,.84,1.24),(-.1,.745,.82,1.27),(.3,.74,.80,1.21),(.8,.74,.78,1.0),(1.15,.66,.74,.84)]
    sec=[]
    for y,w,b,t in g:
        h=[(0,b),(w,b),(w*.97,b+(t-b)*.3),(w*.80,b+(t-b)*.88),(w*.55,t),(0,t+.012)]
        sec.append([(x,y,z) for x,z in h]+[(-x,y,z) for x,z in h[-2:0:-1]])
    loft('glass',sec,G)
    rf=[(-.78,.50,1.205),(-.55,.545,1.258),(-.1,.56,1.292),(.22,.54,1.25),(.32,.50,1.222)]
    sec=[]
    for y,w,z in rf: sec.append([(0,y,z-.05),(w*1.06,y,z-.08),(w*1.0,y,z-.015),(w*.6,y,z+.012),(0,y,z+.02),(-w*.6,y,z+.012),(-w,y,z-.015),(-w*1.06,y,z-.08)])
    loft('roof',sec,P)
    for sx in(-1,1): # pillars, rear haunch
        cap((sx*.535,-.70,1.20),(sx*.70,-1.75,.93),.045,P,.05)
        cap((sx*.55,.25,1.21),(sx*.72,1.12,.80),.022,P)
        ball((sx*1.02,.62,.93),.10,P,(1.1,.7,.62)); cap((sx*.88,.66,.86),(sx*1.0,.63,.92),.02,K)
        # tail lamps (wrapping), head lamps
        box('tl',(sx*.60,-2.165,.775),(.46,.10,.052),L,.02,(0,0,sx*.20)); 
        box('hl',(sx*.70,1.93,.585),(.26,.20,.05),H,.02,(-.42,sx*.1,-sx*.55))
        cyl('ex',(sx*.42,-2.27,.33),(sx*.42,-2.0,.33),.062,S); cyl('ex',(sx*.42,-2.275,.33),(sx*.42,-2.1,.33),.046,K)
        box('vent',(sx*.80,-2.08,.50),(.16,.14,.16),K,.03,(0,0,sx*.4))
    box('bar',(0,-2.215,.785),(.86,.05,.022),L,.008)
    box('diff',(0,-2.10,.30),(1.25,.24,.17),K,.05)
    for x in(-.24,-.08,.08,.24): box('fin',(x,-2.22,.28),(.018,.12,.14),K,.004)
    box('plate',(0,-2.235,.57),(.40,.03,.11),mat('pl',(.8,.8,.75),.5),.01,(.12,0,0))
    box('grille',(0,2.16,.33),(.95,.14,.11),K,.04)
    # engine cover slats
    for i in range(4): box('sl',(0,-1.18-.12*i,1.075-.05*i),(.78-.05*i,.05,.02),K,.008,(-.36,0,0))
    if accent!=paint:
        for sx in(-1,1): box('st',(sx*.955,-.05,.24),(.05,1.9,.05),A,.02)
        box('st',(0,-2.2,.42),(1.1,.05,.02),A,.006)
    if wing:
        w=[]
        for x in(-.98,-.5,0,.5,.98):
            z=1.20+.02*math.cos(x*1.5); w.append([(x,-2.30,z+.045),(x,-2.18,z+.045),(x,-1.96,z),(x,-1.94,z-.015),(x,-2.16,z+.012),(x,-2.30,z+.028)])
        loft('wing',w,K if accent==paint else P,1)
        for sx in(-1,1):
            box('ep',(sx*.99,-2.12,1.20),(.025,.40,.15),A if accent!=paint else P,.01); box('stay',(sx*.42,-2.03,1.07),(.03,.12,.28),K,.008,(-.15,0,0))
    else:
        w=[]
        for x in(-.80,-.4,0,.4,.80): w.append([(x,-2.26,.965),(x,-2.02,.945),(x,-1.98,.92),(x,-2.22,.90)])
        loft('lip',w,P,1)

def bike(paint,accent,suit,suit2,helm):
    P=mat('paint',paint,.28,.3,1); A=mat('acc',accent,.3,.2,1); K=mat('black',(.014,.014,.015),.45); T=mat('tyre',(.012,.012,.012),.8); S=mat('steel',(.55,.55,.55),.25,1)
    L=mat('tail',(1,.02,.015),.3,emit=1.8); H=mat('head',(.9,.95,1),.2,emit=3); G=mat('vis',(.012,.016,.022),.05,0,1); U=mat('suit',suit,.5); U2=mat('suit2',suit2,.45); M=mat('helm',helm,.2,0,1)
    seat=mat('seat',(.02,.02,.02),.7); Rm=mat('rim',(.05,.05,.05) if accent==paint else accent,.3,.7)
    for y,w in((-.70,1.35),(.72,.95)):
        torus((0,y,.31),.235,.075,T,w); torus((0,y,.31),.19,.016,Rm,2.2)
        cyl('hub',(-.06,y,.31),(.06,y,.31),.05,K); cyl('disc',(-.05,y,.31),(.05,y,.31),.12,S)
        for a in range(5):
            t=a*2*math.pi/5; cyl('sp',(0,y,.31),(0,y+.19*math.cos(t),.31+.19*math.sin(t)),.016,Rm,vs=8)
    for sx in(-1,1):
        cap((sx*.09,-.70,.31),(sx*.11,-.18,.42),.03,K); cap((sx*.085,.72,.31),(sx*.09,.46,.88),.026,S if sx>0 else S)
    # engine / belly, fairing, tank, tail
    def sec(rows): return [[(x,y,z) for x,z in h]+[(-x,y,z) for x,z in h[-2:0:-1]] for y,h in rows]
    loft('belly',sec([(-.30,[(0,.24),(.10,.25),(.14,.42),(.12,.58),(0,.60)]),(.0,[(0,.17),(.13,.20),(.18,.42),(.17,.66),(0,.70)]),(.32,[(0,.19),(.13,.23),(.20,.46),(.21,.74),(0,.80)]),(.55,[(0,.36),(.09,.40),(.18,.62),(.20,.86),(0,.95)])]),P)
    loft('nose',sec([(.36,[(0,.70),(.14,.72),(.215,.85),(.17,.98),(0,1.02)]),(.58,[(0,.66),(.13,.70),(.205,.84),(.15,.97),(0,1.02)]),(.80,[(0,.70),(.08,.73),(.13,.82),(.09,.90),(0,.93)]),(.93,[(0,.77),(.03,.78),(.05,.80),(.03,.83),(0,.84)])]),P)
    loft('tank',sec([(-.20,[(0,.70),(.09,.72),(.11,.78),(.08,.85),(0,.87)]),(.0,[(0,.70),(.13,.73),(.16,.84),(.12,.95),(0,.985)]),(.24,[(0,.72),(.14,.76),(.17,.88),(.12,.98),(0,1.01)]),(.42,[(0,.76),(.10,.80),(.12,.86),(.08,.92),(0,.94)])]),P)
    loft('tailc',sec([(-.16,[(0,.68),(.09,.69),(.12,.74),(.10,.79),(0,.80)]),(-.45,[(0,.74),(.09,.76),(.125,.82),(.10,.87),(0,.885)]),(-.72,[(0,.86),(.06,.87),(.095,.91),(.07,.95),(0,.965)]),(-.92,[(0,.955),(.03,.955),(.045,.965),(.03,.98),(0,.985)])]),P)
    box('seat',(0,-.22,.835),(.22,.36,.05),seat,.02,(-.18,0,0)); box('pill',(0,-.60,.955),(.13,.22,.035),seat,.015,(-.28,0,0))
    box('tl',(0,-.915,.925),(.15,.05,.035),L,.012); box('stripe',(0,-.74,.972),(.045,.22,.012),A,.004,(-.3,0,0))
    cap((0,-.80,.88),(0,-.98,.70),.018,K); box('plate',(0,-1.0,.66),(.17,.02,.10),mat('pl',(.8,.8,.75),.5),.006,(-.35,0,0))
    for sx in(-1,1): ball((sx*.11,-.93,.80),.022,mat('ind',(1,.35,.02),.3,emit=.5)); cap((sx*.02,-.90,.81),(sx*.09,-.93,.80),.008,K)
    for q in(-1,1):
        cap((q*.15,-.10,.30),(q*.18,-.45,.40),.03,S); cyl('muf',(q*.18,-.42,.39),(q*.205,-.78,.56),.048,K,.054); cyl('muf2',(q*.205,-.78,.56),(q*.207,-.805,.571),.056,S); cyl('muf3',(q*.207,-.802,.57),(q*.209,-.815,.576),.038,K)
    loft('hug',sec([(-.95,[(0,.52),(.07,.50),(.085,.46),(.08,.45),(0,.50)]),(-.70,[(0,.66),(.08,.63),(.09,.56),(.08,.55),(0,.64)]),(-.45,[(0,.52),(.07,.50),(.085,.46),(.08,.45),(0,.50)])]),K,1)
    loft('scr',sec([(.38,[(0,1.0),(.10,1.0),(.115,1.03),(.07,1.12),(0,1.15)]),(.60,[(0,.98),(.10,.96),(.11,.98),(.07,1.02),(0,1.04)]),(.74,[(0,.92),(.06,.90),(.07,.91),(.04,.93),(0,.945)])]),G)
    for sx in(-1,1):
        box('hl',(sx*.075,.865,.80),(.07,.06,.028),H,.01,(0,0,-sx*.5)); box('side',(sx*.205,.36,.66),(.02,.34,.05),A,.008,(.35,0,0))
        cap((sx*.10,.46,.93),(sx*.31,.36,.93),.017,K); cap((sx*.24,.385,.93),(sx*.335,.35,.93),.023,K)
        cap((sx*.15,.62,.97),(sx*.31,.58,1.09),.010,K); ball((sx*.335,.57,1.10),.052,K,(1.15,.35,.72))
    loft('ff',sec([(.50,[(0,.60),(.05,.58),(.06,.52),(.05,.51),(0,.58)]),(.72,[(0,.655),(.055,.635),(.068,.56),(.055,.55),(0,.635)]),(.96,[(0,.56),(.04,.545),(.05,.50),(.04,.49),(0,.54)])]),P,1)
    # rider, tucked a little forward
    loft('torso',sec([(-.30,[(0,.86),(.13,.87),(.175,.97),(.13,1.06),(0,1.08)]),(-.17,[(0,.90),(.13,.93),(.17,1.07),(.13,1.19),(0,1.215)]),(.0,[(0,1.00),(.15,1.04),(.205,1.18),(.16,1.315),(0,1.35)]),(.13,[(0,1.10),(.15,1.14),(.215,1.27),(.15,1.375),(0,1.40)]),(.24,[(0,1.20),(.08,1.23),(.11,1.29),(.08,1.35),(0,1.365)])]),U)
    ball((0,-.27,.955),.165,U,(1.15,.95,.85))
    loft('hump',sec([(-.12,[(0,1.20),(.05,1.20),(.06,1.23),(.04,1.255),(0,1.26)]),(.03,[(0,1.33),(.07,1.32),(.085,1.36),(.05,1.405),(0,1.415)]),(.15,[(0,1.36),(.05,1.36),(.06,1.39),(.04,1.415),(0,1.42)])]),U2)
    for sx in(-1,1):
        cap((sx*.20,.10,1.28),(sx*.315,.17,1.08),.066,U,.054); cap((sx*.315,.17,1.08),(sx*.29,.36,.955),.052,U2,.042); ball((sx*.29,.365,.95),.05,K)
        cap((sx*.12,-.22,.93),(sx*.235,.10,.80),.092,U,.070); cap((sx*.235,.10,.80),(sx*.185,-.20,.47),.064,U,.050); ball((sx*.238,.125,.80),.072,U2); cap((sx*.19,-.24,.42),(sx*.20,-.05,.38),.046,K)
        box('sline',(sx*.155,-.03,1.275),(.03,.26,.02),U2,.008,(.62,-sx*.6,0)); ball((sx*.205,.09,1.30),.074,U2,(.9,1,.75))
    cap((0,.17,1.33),(0,.24,1.42),.065,K)
    ball((0,.27,1.50),.135,M,(.94,1.12,1.02)); ball((0,.325,1.495),.118,G,(.98,1.0,.62)); box('hs',(0,.235,1.632),(.035,.18,.012),A if helm!=accent else K,.004)
    ball((0,.13,1.51),.05,M,(1.1,.9,.5))

def scene(kind,span,px,samples):
    s=bpy.context.scene; s.render.engine='CYCLES'; s.cycles.samples=samples; s.cycles.use_denoising=True; s.cycles.device='CPU'; s.cycles.max_bounces=5
    s.render.film_transparent=True; s.render.resolution_x=s.render.resolution_y=px; s.render.use_persistent_data=True
    s.view_settings.view_transform='Standard'; s.render.image_settings.file_format='PNG'; s.render.image_settings.color_mode='RGBA'
    w=bpy.data.worlds.new('w'); s.world=w; w.use_nodes=True; bg=next(x for x in w.node_tree.nodes if x.type=='BACKGROUND'); bg.inputs[0].default_value=(.75,.85,1,1); bg.inputs[1].default_value=.42
    def area(loc,size,e):
        l=bpy.data.lights.new('a','AREA'); l.energy=e; l.size=size; o=bpy.data.objects.new('a',l); o.location=loc; o.rotation_mode='QUATERNION'; o.rotation_quaternion=(Vector((0,0,.5))-Vector(loc)).to_track_quat('-Z','Y'); bpy.context.collection.objects.link(o)
    area((0,-1.5,8),2.2,330); area((-5,-2,5),2,95); area((5,-2,5),2,95)
    bpy.ops.mesh.primitive_plane_add(size=40); g=bpy.context.object; g.is_shadow_catcher=True
    c=bpy.data.cameras.new('c'); c.type='ORTHO'; c.ortho_scale=span; o=bpy.data.objects.new('c',c); bpy.context.collection.objects.link(o); s.camera=o
    e=math.radians(35); o.location=(0,-12*math.cos(e),12*math.sin(e)); o.rotation_euler=(math.radians(55),0,0)
    # the point on the ground under the vehicle sits a fixed way below the picture's middle
    c.shift_y={'car':.09,'bike':.20}[kind]
BIKES={'bike_black':((.02,.021,.024),(.75,.28,.03),(.022,.022,.024),(.55,.20,.03),(.03,.03,.033)),'bike_red':((.62,.012,.014),(.85,.85,.85),(.028,.028,.03),(.60,.02,.02),(.60,.015,.018)),
 'bike_green':((.02,.20,.075),(.80,.80,.78),(.03,.10,.05),(.72,.74,.72),(.02,.20,.08)),'bike_white':((.80,.80,.80),(.70,.015,.02),(.03,.03,.032),(.80,.80,.80),(.85,.85,.85))}
W=(.6,.6,.62)
CARS={'car_black':((.012,.013,.016),(.012,.013,.016),True,(.25,.25,.27)),'car_white':((.80,.80,.80),(.70,.015,.015),True,(.65,.03,.03)),'car_blue':((.012,.035,.42),(.012,.035,.42),False,W),'car_green':((.0,.22,.17),(.0,.22,.17),False,(.2,.2,.2)),'car_yellow':((.86,.50,.0),(.02,.02,.02),True,(.03,.03,.03))}
def build(n,px=256,samples=12):
    global ROOT
    reset(); kind=n.split('_')[0]; ROOT=bpy.data.objects.new('root',None); bpy.context.collection.objects.link(ROOT)
    (bike(*BIKES[n]) if kind=='bike' else car(*CARS[n])); scene(kind,{'car':5.3,'bike':2.95}[kind],px,samples)
def shot(yaw,lean,path):
    # lean about its own forward axis at the tyres, then turn
    from mathutils import Matrix
    ROOT.matrix_world=Matrix.Rotation(math.radians(-yaw),4,'Z')@Matrix.Rotation(math.radians(lean),4,'Y')
    bpy.context.scene.render.filepath=path; bpy.ops.render.render(write_still=True)

def post(p):
    im=cv2.imread(p,cv2.IMREAD_UNCHANGED); a=im[...,3].astype(np.float32)/255; lum=im[...,:3].max(2)
    sh=(lum<6)&(a<.93)                       # shadow only: keep the dark part under the vehicle, drop the faint spread
    solid=cv2.dilate(((a>.93)).astype(np.uint8),np.ones((3,3),np.uint8))>0
    b=np.clip((a-.16)/.84,0,1)*.9
    a=np.where(sh&~solid,b,a)
    im[...,3]=(a*255).astype(np.uint8); im[im[...,3]==0]=0
    return im

TMP=os.path.join(tempfile.gettempdir(),'vehicle_frames')
OUT=os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..','assets','vehicles')
CW,CH,COLS=256,224,10; near=list(range(-30,31,5)); far=list(range(40,321,10))
OFF={'car':16,'bike':14}   # rows cut off the top of the 256 px picture

def render(n):
    """The right-hand half of the directions: the vehicles are the same on both sides, so the rest is mirrored."""
    build(n); bike_=n.startswith('bike')
    for y in [0,5,10,15,20,25,30]+list(range(40,181,10)):
        ls=[0] if not bike_ or y>30 else ([0,12,24] if y==0 else [-24,-12,0,12,24])
        for l in ls: shot(y,l,f'{TMP}/{n}_{y}_{l}.png')

def get(n,y,l):
    y=(y+180)%360-180; fl=y<0 or (y==0 and l<0)
    if y==-180: y=180; fl=False
    im=post(f'{TMP}/{n}_{abs(y)}_{-l if fl else l}.png')
    w=np.clip(np.minimum(np.arange(256),255-np.arange(256))/10,0,1); im[...,3]=(im[...,3]*w[None]).astype(np.uint8)
    return im[:,::-1] if fl else im

def sheet(n):
    k=n.split('_')[0]; fr=[(y,l) for l in ([-24,-12,0,12,24] if k=='bike' else [0]) for y in near]+[(y,0) for y in far]
    A=np.zeros((-(-len(fr)//COLS)*CH,COLS*CW,4),np.uint8)
    for i,(y,l) in enumerate(fr): A[i//COLS*CH:i//COLS*CH+CH,i%COLS*CW:i%COLS*CW+CW]=get(n,y,l)[OFF[k]:OFF[k]+CH]
    Image.fromarray(cv2.cvtColor(A,cv2.COLOR_BGRA2RGBA)).save(f'{OUT}/{n}_3d.webp',quality=88,method=6,alpha_quality=95)
    pv=get(n,140,0); ys,xs=np.where(pv[...,3]>20); c=pv[ys.min():ys.max()+1,xs.min():xs.max()+1]
    s=max(c.shape[:2])+8; q=np.zeros((s,s,4),np.uint8); a,b=(s-c.shape[0])//2,(s-c.shape[1])//2; q[a:a+c.shape[0],b:b+c.shape[1]]=c
    cv2.imwrite(f'{OUT}/{n}.png',q)
    print(n,'ground px below the middle (VehicleSprites.ground*):',round(256*{'car':.09,'bike':.20}[k]+128-OFF[k]-CH/2,1))

if __name__=='__main__':
    os.makedirs(TMP,exist_ok=True)
    for n in sys.argv[1:] or [*CARS,*BIKES]: render(n); sheet(n)
