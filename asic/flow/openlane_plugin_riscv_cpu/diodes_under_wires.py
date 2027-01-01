# diodes_under_wires.py <routed.odb> <report of check_antennas> <out.odb>
# Antenna repair that leaves every other wire where it is. For each violation: a diode on free sites under (or
# beside) a wire of that net, tied to it by a stack of vias and a stub of a few um if needed; where that isn't
# enough, a short piece of the wire is lifted to the next layer (a jumper). Every new shape is checked against all
# wires, vias, pins and straps nearby. OpenROAD's repair_antennas instead deletes the whole wire of every violating
# net, and laying them again took longer than the first routing (docs/handoff_layout_flow.md, item 31).
# Run it before filler cells go in: it needs the free sites. What it can't fix is listed; the router's loop gets it.
# Made for sky130 (layers, spacings, antenna limits below). Every edit is written to <out.odb>.edits.
# Environment: LEFS=files with the cells' antenna areas; MARGIN=share of the limit to use (.85); STUB=longest stub in
# um (4); FORBID=file of boxes in nm where no diode may go; PLAN=diode, jumper or both.
import odb,sys,os,time,collections,re,math
from openroad import Tech, Design
src,rep,out=sys.argv[1:4]; T0=time.time(); MARGIN=float(os.environ.get('MARGIN','.85')); STUB=int(float(os.environ.get('STUB','4'))*1000)
tt=Tech(); des=Design(tt); des.readDb(src); db=tt.getDB(); b=db.getChip().getBlock(); tech=db.getTech()
M=['li1','met1','met2','met3','met4','met5']; LI={l:i for i,l in enumerate(M)}; SP=[170,140,140,300,300,1600]; WID=[170,140,140,300,300,1600]
DIO=[db.findMaster('sky130_fd_sc_hd__diode_2')][0]; DT=[t for t in DIO.getMTerms() if t.getSigType()=='SIGNAL'][0]; DW,DH=DIO.getWidth(),DIO.getHeight(); DIFF=.4347
def limit(layer,d):                       # sky130 side area ratio limit with diode area d
    for (x0,y0),(x1,y1) in zip([(0,400),(.0125,400),(.0225,2609)],[(.0125,400),(.0225,2609),(22.5,11600)]):
        if d<=x1: return y0+(y1-y0)*(d-x0)/(x1-x0)
AREA={}
for fn in os.environ['LEFS'].split():
    for l in open(fn):
        t=l.split()
        if len(t)<2: continue
        if t[0]=='MACRO': mac=t[1]
        elif t[0]=='PIN': pi=t[1]
        elif t[0] in('ANTENNAGATEAREA','ANTENNADIFFAREA'): AREA.setdefault((mac,pi),[0,0])[t[0]=='ANTENNADIFFAREA']=float(t[1])
# ---- violations from OpenROAD's report: net -> [(pin, layer, ratio)]
viol=collections.defaultdict(list); net=pin=lay=None
for l in open(rep):
    t=l.split()
    if not t: continue
    if t[0]=='Net:': net=t[1]
    elif t[0]=='Pin:': pin=t[1]
    elif t[0]=='Layer:': lay=t[1]
    elif t[0]=='Partial': par_=float(t[3])
    elif 'VIOL' in l: viol[net].append((pin,lay,par_,float(t[2]),l.split('(')[1][:4]))
print('violating nets',len(viol),'entries',sum(map(len,viol.values())))
# ---- decode wires into rectangles
VB={}
def viabox(v):
    k=v.getName()
    if k not in VB: VB[k]=[(x.getTechLayer().getName(),x.xMin(),x.yMin(),x.xMax(),x.yMax()) for x in v.getBoxes()]
    return VB[k]
ELS={}
def shapes(w,key=None):                            # [(layer, x0,y0,x1,y1, id of via or -1, centre line or None)]
    L=w.length(); rq=[[w.getData(i+k) for k in range(4)] for i in range(L) if w.getOpcode(i)&31==14]; rq.reverse(); O=[w.getOpcode(i)&31 for i in range(L)]; eq=[w.getData(i+1) for i in range(L-1) if O[i] in(4,5) and O[i+1]==11]; eq.reverse()
    d=odb.dbWireDecoder(); d.begin(w); res=[]; els=[]; prev=None; lay=None; nv=0; ext=None
    while True:
        o=d.next()
        if o==d.END_DECODE: break
        if o in(d.PATH,d.JUNCTION,d.SHORT,d.VWIRE): prev=None; lay=d.getLayer().getName()
        elif o in(d.POINT,d.POINT_EXT):
            p=d.getPoint(); lay=d.getLayer().getName(); h=WID[LI[lay]]//2; e=eq.pop() if o==d.POINT_EXT else h; p=(p[0],p[1])
            if prev and prev[0]!=p:
                (q,qe)=prev; lo,hi=(q,p) if q<p else (p,q); el,eh=(qe,e) if q<p else (e,qe)
                els.append(('seg',lay,lo,hi,el,eh,len(res))); res.append((lay,lo[0]-(el if lo[1]==hi[1] else h),lo[1]-(el if lo[0]==hi[0] else h),hi[0]+(eh if lo[1]==hi[1] else h),hi[1]+(eh if lo[0]==hi[0] else h),-1,(lo,hi)))
            prev=(p,e)
        elif o==d.TECH_VIA or o==d.VIA:
            v=d.getTechVia() if o==d.TECH_VIA else d.getVia(); x,y=prev[0]; nv+=1; els.append(('via',v.getName(),(x,y)))
            for l,a,c,e,f in viabox(v): res.append((l,a+x,c+y,e+x,f+y,nv,None))
            tl=d.getLayer(); prev=((x,y),None); prev=(prev[0],0)
        elif o==d.RECT:
            r=rq.pop(); x,y=prev[0]; els.append(('rect',lay,(x,y),r)); res.append((lay,r[0]+x,r[1]+y,r[2]+x,r[3]+y,-1,None))
    if key: ELS[key]=els
    return res
Bk=8000
def gap(a,c): return max(a[0]-c[2],c[0]-a[2],a[1]-c[3],c[1]-a[3])      # <0 overlap, 0 touch
ALLL=M+['mcon','via','via2','via3','via4']; CS={'mcon':190,'via':170,'via2':200,'via3':200,'via4':800}
vn={n:b.findNet(n) for n in viol}; miss=[n for n in vn if vn[n] is None]
if miss: print('nets not found',miss[:3],len(miss))
VS={n:shapes(x.getWire(),n) for n,x in vn.items() if x}
near=set(); R=STUB+3000
for s in VS.values():
    for l,x0,y0,x1,y1,*_ in s:
        for i in range((x0-R)//Bk,(x1+R)//Bk+1):
            for j in range((y0-R)//Bk,(y1+R)//Bk+1): near.add((i,j))
IDX=collections.defaultdict(list)          # (layer, bucket) -> (x0,y0,x1,y1,net)
def add(l,r,n):
    for i in range(r[0]//Bk,r[2]//Bk+1):
        for j in range(r[1]//Bk,r[3]//Bk+1):
            if (i,j) in near: IDX[l,i,j].append((*r,n))
def touches(bb): return any((i,j) in near for i in range(bb.xMin()//Bk,bb.xMax()//Bk+1) for j in range(bb.yMin()//Bk,bb.yMax()//Bk+1))
PWR={}
for n in b.getNets():
    nm=n.getName()
    if n.getSigType() in('POWER','GROUND'):
        for w in n.getSWires():
            for s in w.getWires():
                if s.isVia():
                    v=s.getTechVia() or s.getBlockVia(); x,y=s.getViaXY()
                    for l,a,c,e,f in viabox(v):
                        if l in ALLL: add(l,(a+x,c+y,e+x,f+y),nm)
                else: add(s.getTechLayer().getName(),(s.xMin(),s.yMin(),s.xMax(),s.yMax()),nm)
        continue
    if nm in VS: sh=VS[nm]
    else:
        w=n.getWire()
        if not w: continue
        sh=shapes(w)
    for l,x0,y0,x1,y1,*_ in sh: add(l,(x0,y0,x1,y1),nm)
for t in b.getBTerms():
    nm=t.getNet().getName()
    for p in t.getBPins():
        for x in p.getBoxes(): add(x.getTechLayer().getName(),(x.xMin(),x.yMin(),x.xMax(),x.yMax()),nm)
occ=collections.defaultdict(list); pinbox={}
FORB=[tuple(map(int,l.split()[:4])) for l in open(os.environ['FORBID'])] if os.environ.get('FORBID') else []
for i in b.getInsts():
    bb=i.getBBox(); 
    for y in range(bb.yMin()//2720,(bb.yMax()-1)//2720+1): occ[y].append((bb.xMin(),bb.xMax(),bb.yMin(),bb.yMax()))
    if not touches(bb): continue
    tr=(lambda g,X=bb.xMin(),Y=bb.yMin(),XX=bb.xMax(),YY=bb.yMax(),o=i.getOrient(): (*((X+g.xMin(),) if o in('R0','MX') else (XX-g.xMax(),)),*((Y+g.yMin(),) if o in('R0','MY') else (YY-g.yMax(),)),*((X+g.xMax(),) if o in('R0','MX') else (XX-g.xMin(),)),*((Y+g.yMax(),) if o in('R0','MY') else (YY-g.yMin(),))))
    for t in i.getITerms():
        nn=t.getNet(); nm=nn.getName() if nn else '?'+i.getName()
        for p in t.getMTerm().getMPins():
            for g in p.getGeometry():
                if g.isVia(): continue
                l=g.getTechLayer().getName()
                if l not in LI: continue
                q=tr(g)
                if l!='li1': add(l,q,nm)
                if nm in VS and t.getSigType()=='SIGNAL' or nm in VS and t.getSigType()=='CLOCK': pinbox.setdefault((nm,i.getName()+'/'+t.getMTerm().getName()),[]).append((l,*q))
    for g in i.getMaster().getObstructions():
        l=g.getTechLayer().getName()
        if l in LI and l!='li1': add(l,tr(g),'obs')
for x0,y0,x1,y1 in FORB:
    for y in range(y0//2720,(y1-1)//2720+1): occ[y].append((x0,x1,y0,y1))
rows=collections.defaultdict(list)
for r in b.getRows(): bb=r.getBBox(); rows[bb.yMin()].append((bb.xMin(),bb.xMax(),r.getOrient()))
occ2=collections.defaultdict(list)
for v in occ.values():
    for x0,x1,y0,y1 in v: 
        for y in rows if y1-y0>2720 else [y0]:
            if y0<y+2720 and y<y1: occ2[y].append((x0,x1))
ylist=sorted(rows)
print('index built %.0fs'%(time.time()-T0)); import bisect
def slots(x0,x1,y0,y1):                   # free 2-site places whose cell box meets this rectangle
    for k in range(max(0,bisect.bisect(ylist,y0-2720)-1),bisect.bisect(ylist,y1)):
        y=ylist[k]
        if y+2720<y0: continue
        for a,c,o in rows[y]:
            lo=max(a,a+((x0-DW-a)//460)*460); busy=[q for q in occ2[y] if q[0]<x1+DW and q[1]>lo]
            x=lo
            while x+DW<=c and x<=x1:
                if not any(q[0]<x+DW and x<q[1] for q in busy): yield x,y,o
                x+=460
WIDE={'met1':280,'met2':280,'met3':400,'met4':400}
def free(l,r,nm,news):
    for i in range((r[0]-400)//Bk,(r[2]+400)//Bk+1):
        for j in range((r[1]-400)//Bk,(r[3]+400)//Bk+1):
            for q in IDX.get((l,i,j),()):
                g=gap(r,q)
                if l in CS:
                    if g<CS[l] and q!=(*r,nm): return False
                    continue
                if q[4]==nm and g<=0: continue
                s=SP[LI[l]]
                if min(q[2]-q[0],q[3]-q[1])>=3000: s=WIDE.get(l,s)
                if g<s: return False
    return True
via={v.getName():v for v in tech.getVias()}
ROT={'mcon':['L1M1_PR','L1M1_PR_R'],'via':['M1M2_PR','M1M2_PR_R','M1M2_PR_M','M1M2_PR_MR'],'via2':['M2M3_PR','M2M3_PR_R'],'via3':['M3M4_PR','M3M4_PR_R']}
STK=['mcon','via','via2','via3']
def stack(x,y,lo,hi,nm):                  # vias from layer lo up to hi at one point; None if it does not fit
    res=[]
    for k in range(lo,hi):
        for v in ROT[STK[k]]:
            bx=[(l,(a+x,c+y,e+x,f+y)) for l,a,c,e,f in viabox(via[v])]
            if all(free(l,r,nm,0) for l,r in bx if l!='li1'): res.append((v,x,y,bx)); break
        else: return None
    # alone on met3 (.24um2) the pad is too small
    if hi-lo>1 and hi>3 and lo<3: return None
    return res
def wire(l,p,q):
    h=WID[LI[l]]//2; return (min(p[0],q[0])-h,min(p[1],q[1])-h,max(p[0],q[0])+h,max(p[1],q[1])+h)
def tries(sh,comp,k,nm):                  # all diode places for this part of the net, cheapest first
    c=[]
    for ix in comp:
        l,x0,y0,x1,y1,v,cl=sh[ix]
        if cl is None or l=='li1' or LI[l]>min(k,3): continue
        (ax,ay),(bx,by)=cl
        for sx,sy,o in slots(min(ax,bx)-STUB,max(ax,bx)+STUB,min(ay,by)-STUB,max(ay,by)+STUB):
            pb=(sx+85+85,sy+(255 if o in('R0','MY') else 255)+115,sx+835-85,sy+2465-115)     # where the lowest via may sit
            px=min(max((pb[0]+pb[2])//2,min(ax,bx)),max(ax,bx)); py=min(max((pb[1]+pb[3])//2,min(ay,by)),max(ay,by))
            dx=max(pb[0]-px,px-pb[2],0); dy=max(pb[1]-py,py-pb[3],0)
            if dx and dy: continue
            if dx+dy>STUB: continue
            c.append((dx+dy+200*LI[l],ix,sx,sy,o,pb,l,ax,ay,bx,by))
    c.sort(); return c
def points(lo,hi,a,z,step):               # positions inside both ranges
    lo,hi=max(lo,a),min(hi,z); m=(lo+hi)//2//5*5; yield m
    d=step
    while m-d>=lo or m+d<=hi:
        if m-d>=lo: yield m-d
        if m+d<=hi: yield m+d
        d+=step
def realize(t,nm,k):
    _,ix,sx,sy,o,pb,l,ax,ay,bx,by=t; L=LI[l]; hor=ay==by
    lo,hi=(min(ax,bx),max(ax,bx)) if hor else (min(ay,by),max(ay,by)); f=ay if hor else ax
    inside=(pb[1]<=f<=pb[3]) if hor else (pb[0]<=f<=pb[2])
    a,z=(pb[0],pb[2]) if hor else (pb[1],pb[3])
    if inside and min(hi,z)>=max(lo,a):   # straight down under the wire
        for p in points(lo,hi,a,z,100):
            x,y=(p,f) if hor else (f,p); s=stack(x,y,0,L,nm)
            if s: return s,[]
    # a stub on met1 or met2, across the wire (or on from its end), then down
    for sl in ('met1','met2'):
        if LI[sl]>k: continue
        for p in points(lo,hi,a,z,100) if min(hi,z)>=max(lo,a) else ([lo,hi] if inside else []):
            st=(p,f) if hor else (f,p)
            if min(hi,z)>=max(lo,a): en=(p,min(max(f,pb[1]),pb[3])) if hor else (min(max(f,pb[0]),pb[2]),p)
            else: en=(min(max(p,pb[0]),pb[2]),f) if hor else (f,min(max(p,pb[1]),pb[3]))
            if st==en or abs(st[0]-en[0])+abs(st[1]-en[1])>STUB: continue
            r=wire(sl,st,en)
            if not free(sl,r,nm,0): continue
            s1=stack(*en,0,LI[sl],nm); 
            if not s1: continue
            s2=stack(*st,min(L,LI[sl]),max(L,LI[sl]),nm) if L!=LI[sl] else []
            if s2 is None: continue
            if any(l1==l2 and l1 in LI and 0<gap(r1,r2)<SP[LI[l1]] for a1 in s1 for l1,r1 in a1[3] for a2 in s2 for l2,r2 in a2[3]): continue
            return s1+s2,[(sl,st,en,r)]
    return None
pn={}
for i in b.getInsts():
    if not i.isBlock() and i.getMaster().getName().startswith('sky130_fd_sc_hd__') and i.findITerm('VPB') and i.findITerm('VPB').getNet():
        pn={q:i.findITerm(q).getNet() for q in('VPWR','VGND','VPB','VNB')}; break
TH={'met1':.35,'met2':.35,'met3':.8,'met4':.8,'met5':1.2}; JA={1:300,2:330,3:460,4:1000}; JV={1:'M1M2_PR',2:'M2M3_PR',3:'M3M4_PR',4:'M4M5_PR'}
PLAN=os.environ.get('PLAN','both')       # diode, jumper or both
class Net:
    def __init__(s,nm):
        s.nm=nm; s.n=vn[nm]; s.sh=[list(x) for x in VS[nm]]; s.els=ELS[nm]; s.pins={}; s.dead=set(); s.new=[]; s.cut=False; s.dio=[]; s.cal={}; s.dpin=[]
        for p,bx in PB.get(nm,[]):
            s.pins[p]=[]
            for l,*r in bx: s.pins[p].append(len(s.sh)); s.sh.append([l,*r,-1,None])
    def nodes(s,k):
        sh=s.sh; par=list(range(len(sh)))
        def f(x):
            while par[x]!=x: par[x]=par[par[x]]; x=par[x]
            return x
        ly=collections.defaultdict(list); vg={}
        for x,q in enumerate(sh):
            if x in s.dead or q[0] not in LI or LI[q[0]]>k: continue
            ly[q[0]].append(x)
            if q[5]>=0:
                if q[5] in vg: par[f(x)]=f(vg[q[5]])
                else: vg[q[5]]=x
        for p,xs in s.pins.items():
            for x in xs[1:]: 
                if LI[sh[x][0]]<=k and LI[sh[xs[0]][0]]<=k: par[f(x)]=f(xs[0])
        for l,xs in ly.items():
            xs.sort(key=lambda x:sh[x][1]); act=[]
            for x in xs:
                act=[y for y in act if sh[y][3]>=sh[x][1]]
                for y in act:
                    if gap(sh[x][1:5],sh[y][1:5])<=0: par[f(x)]=f(y)
                act.append(x)
        return f
    def ratios(s,k,f=None):               # node -> [metal side area on layer k, gates, diffusion, pins]
        f=f or s.nodes(k); R=collections.defaultdict(lambda:[0,0,0,[]]); l=M[k]
        for x,q in enumerate(s.sh):
            if q[0]==l and q[6] and x not in s.dead: R[f(x)][0]+=2*TH[l]*(abs(q[6][1][0]-q[6][0][0])+abs(q[6][1][1]-q[6][0][1]))/1e3
        for p,xs in s.pins.items():
            xs=[x for x in xs if LI[s.sh[x][0]]<=k]
            if xs: g=AREA.get((b_master(p),p.rsplit('/',1)[1]),(0,0)); r=R[f(xs[0])]; r[1]+=g[0]; r[2]+=g[1]; r[3].append(p)
        for x in s.dio:
            if LI[s.sh[x][0]]<=k: R[f(x)][2]+=DIFF; R[f(x)][1]+=DIFF       # the LEF counts the diode as a gate too
        return f,R
    def bad(s,k,f=None):
        f,R=s.ratios(k,f); return f,{p:v[0]/v[1]/limit(M[k],v[2]) for v in R.values() if v[1]>0 for p in v[3] if AREA.get((b_master(p),p.rsplit('/',1)[1]),(0,0))[0]>0}
MA={}
def b_master(p):
    c=p.rsplit('/',1)[0]
    if c not in MA: MA[c]=b.findInst(c).getMaster().getName()
    return MA[c]
PB=collections.defaultdict(list)
for (q,p),bx in pinbox.items(): PB[q].append((p,bx))
UB=sum(i.getName().startswith('UDIODE_') for i in b.getInsts()); made=jumps=0; left=[]; hist=collections.Counter(); stubs=[]; G=6900; log=open(out+'.edits','w'); calerr=[]
def diode(N,pin,k):                       # one diode into the part of the net that holds the pin
    global made
    sh=N.sh; nm=N.nm; f=N.nodes(k); root=f(N.pins[pin][0]); comp=[x for x in range(len(sh)) if x not in N.dead and sh[x][6] and LI[sh[x][0]]<=k and f(x)==root]
    for t in tries(sh,comp,k,nm):
        _,ix,sx,sy,o=t[:5]
        if any(q[0]<sx+DW and sx<q[1] for q in occ2[sy]): continue
        r=realize(t,nm,k)
        if not r: continue
        vias,wr=r; d=odb.dbInst.create(b,DIO,f'UDIODE_{UB+made}'); d.setOrient(o); d.setLocation(sx,sy); d.setPlacementStatus('PLACED'); made+=1
        d.findITerm('DIODE').connect(N.n)
        for q,z in pn.items(): d.findITerm(q).connect(z)
        occ2[sy].append((sx,sx+DW))
        for l,p,q,rr in wr: N.new.append(('seg',l,p,q)); add(l,rr,nm); stubs.append(abs(p[0]-q[0])+abs(p[1]-q[1])); N.sh.append([l,*rr,-1,(min(p,q),max(p,q))])
        if not wr: stubs.append(0)
        for v,x,y,bx in vias:
            if any((*rr,nm) in IDX.get((l,rr[0]//Bk,rr[1]//Bk),()) for l,rr in bx if l in CS): continue      # the net has a via right here
            N.new.append(('via',v,(x,y)))
            for l,rr in bx: add(l,rr,nm)
        N.dpin.append((sx+85,sy+255,sx+835,sy+2465))
        N.sh.append([t[6],*sh[ix][1:5],-1,None]); N.dio.append(len(N.sh)-1)
        log.write(f'{nm} diode {M[k]} {sx} {sy} {stubs[-1]}\n'); return True
    return False
def jumper(N,pin,k):                      # lift a short piece of a layer k wire to layer k+1
    global jumps
    if k>4: return False
    sh=N.sh; nm=N.nm; f,B0=N.bad(k); root=f(N.pins[pin][0]); a=JA[k]; l=M[k]; u=M[k+1]; tries_=0; best=None
    seg=[x for x in range(len(sh)) if x not in N.dead and sh[x][6] and sh[x][0]==l and f(x)==root]
    pb=sh[N.pins[pin][0]]; pc=((pb[1]+pb[3])//2,(pb[2]+pb[4])//2); cand=[]
    for x in seg:
        (ax,ay),(bx,by)=sh[x][6]; hor=ay==by; lo,hi=(ax,bx) if hor else (ay,by); m=a+(600 if k==4 else 200); p=lo+m
        while p<=hi-m:
            c=(p,ay) if hor else (ax,p); cand.append((abs(c[0]-pc[0])+abs(c[1]-pc[1]),x,hor,c)); p+=500
    cand.sort(); 
    for _,x,hor,c in cand:
        if tries_>60: break
        p0,p1=((c[0]-a,c[1]),(c[0]+a,c[1])) if hor else ((c[0],c[1]-a),(c[0],c[1]+a)); hw=WID[k]//2; clear=SP[k]
        ends=[None,None]
        gp=wire(l,p0,p1); gp=(gp[0]-clear,gp[1]-clear,gp[2]+clear,gp[3]+clear)
        if any(y!=x and y not in N.dead and sh[y][0]==l and gap(gp,sh[y][1:5])<=0 for y in range(len(sh))): continue   # something of its own there
        r=wire(u,p0,p1)
        if not free(u,r,nm,0): continue
        vs=[]
        for p in (p0,p1):
            for v in (JV[k],JV[k]+'_R',JV[k]+'_M',JV[k]+'_MR'):
                if v not in via: continue
                bx=[(q,(A+p[0],C+p[1],E+p[0],F+p[1])) for q,A,C,E,F in viabox(via[v])]
                # the long side of the lower pad along the wire, no wider pad than needed
                lw=[q for q in bx if q[0]==l][0][1]
                if all(free(q,z,nm,0) for q,z in bx): vs.append((v,p,bx)); break
        if len(vs)<2: continue
        pads=[q[1] for v in vs for q in v[2] if q[0]==l]
        if gap(pads[0],pads[1])<SP[k]: continue
        tries_+=1
        S0=len(sh); (A,Z)=sh[x][6]; r0=sh[x]
        L1=[l,r0[1],r0[2],*( (p0[0]+hw,r0[4]) if hor else (r0[3],p0[1]+hw)),-1,(A,p0)]; L2=[l,*((p1[0]-hw,r0[2]) if hor else (r0[1],p1[1]-hw)),r0[3],r0[4],-1,(p1,Z)]
        N.dead.add(x); sh+= [L1,L2,[u,*r,-1,(p0,p1)]]
        base=max([q[5] for q in sh])+1
        for j,v in enumerate(vs):
            for q,z in v[2]: sh.append([q,*z,base+j,None])
        _,B1=N.bad(k); ca=N.cal.get(k,1)
        if B1[pin]*ca<=MARGIN and all(B1[q]*ca<=max(MARGIN,B0.get(q,0)*ca*1.0) for q in B1):
            N.cut=True; jumps+=1
            for q in sh[S0:]: 
                if q[0] in ALLL: add(q[0],tuple(q[1:5]),nm)
            for j,e in enumerate(N.els):
                if e[0]=='seg' and e[6]==x: N.els[j]=('seg',l,A,p0,e[4],hw,S0); N.els.append(('seg',l,p1,Z,hw,e[5],S0+1)); break
            else: raise Exception('segment not found')
            N.new+=[('via',v[0],v[1]) for v in vs]; N.new.append(('seg',u,p0,p1))
            log.write(f'{nm} jumper {l} {c[0]} {c[1]}\n'); return True
        del sh[S0:]; N.dead.discard(x)
    return False
for nm,vs in viol.items():
    if vn[nm] is None: continue
    N=Net(nm)
    for pin,lay,ratio,req,kind in sorted(vs,key=lambda v:LI.get(v[1],9)):
        if lay not in LI: left.append((nm,pin,lay,'cut rule')); continue
        if pin not in N.pins: left.append((nm,pin,lay,'pin not found')); continue
        k=LI[lay]; f,B=N.bad(k)
        if not N.cut and not N.dio: calerr.append(B.get(pin,0)*req/ratio); N.cal[k]=max(1,ratio/req/max(B[pin],1e-9)) if B.get(pin,0)>.5 else 1
        how=''
        for step in range(12):
            ca=N.cal.get(k,1); f,R=N.ratios(k); v=R[f(N.pins[pin][0])]; r=v[0]/v[1]*ca
            if r<=MARGIN*limit(lay,v[2]): break
            def need():
                j=0
                while j<10 and v[0]/(v[1])*ca>MARGIN*limit(lay,v[2]+j*DIFF): j+=1
                return j
            j=need()
            if PLAN!='jumper' and j<=1 and diode(N,pin,k): how+='d'; continue
            if PLAN!='diode' and jumper(N,pin,k): how+='j'; continue
            if PLAN!='jumper' and j<10 and diode(N,pin,k): how+='d'; continue
            left.append((nm,pin,lay,'no way, %.1f x limit'%(r/limit(lay,v[2])))); break
        hist[how]+=1
    if N.cut or N.new:
        enc=odb.dbWireEncoder()
        if N.cut: odb.dbWire.destroy(N.n.getWire()); enc.begin(odb.dbWire.create(N.n,False)); L=N.els+N.new
        else: enc.append(N.n.getWire()); L=N.new
        for e in L:
            if e[0]=='seg':
                enc.newPath(tech.findLayer(e[1]),'ROUTED'); hw=WID[LI[e[1]]]//2; e1,e2=(e[4],e[5]) if len(e)>4 else (hw,hw)
                enc.addPoint(*e[2]) if e1==hw else enc.addPoint(*e[2],e1,0)
                enc.addPoint(*e[3]) if e2==hw else enc.addPoint(*e[3],e2,0)
            elif e[0]=='via': lo=min((q[0] for q in viabox(via[e[1]]) if q[0] in LI),key=LI.get); enc.newPath(tech.findLayer(lo),'ROUTED'); enc.addPoint(*e[2]); enc.addTechVia(via[e[1]])
            else: enc.newPath(tech.findLayer(e[1]),'ROUTED'); enc.addPoint(*e[2]); enc.addRect(*e[3])
        enc.end()
        # the router wants guides that join all pins: add the ones its own wires follow
        gd=set(); cell=lambda x0,y0,x1,y1: (x0//G*G,y0//G*G,x1//G*G+G,y1//G*G+G)
        for e in N.els+N.new:
            if e[0]=='seg': gd.add((e[1],*cell(min(e[2][0],e[3][0]),min(e[2][1],e[3][1]),max(e[2][0],e[3][0]),max(e[2][1],e[3][1]))))
            elif e[0]=='via':
                for q in viabox(via[e[1]]):
                    if q[0] in LI: gd.add((q[0],*cell(*e[2],*e[2])))
        for r in N.dpin: gd|={('li1',*cell(*r)),('met1',*cell(*r))}
        for g in N.n.getGuides(): r=g.getBox(); gd.discard((g.getLayer().getName(),r.xMin(),r.yMin(),r.xMax(),r.yMax()))
        for g in gd: odb.dbGuide.create(N.n,tech.findLayer(g[0]),tech.findLayer(g[0]),odb.Rect(*g[1:]))
calerr.sort()
if calerr: print('own antenna sum / OpenROAD: 5%% %.3f median %.3f 95%% %.3f'%tuple(calerr[int(len(calerr)*q)] for q in(.05,.5,.95)))
print('jumpers',jumps)
print('diodes',made,'fixes per entry',dict(hist)); stubs.sort()
print('no stub',sum(s==0 for s in stubs),'stub median/max um',stubs[len(stubs)//2]/1e3 if stubs else 0,stubs[-1]/1e3 if stubs else 0)
print('not fixed',len(left),'on nets',len({l[0] for l in left}),collections.Counter((l[2],l[3].split(',')[0]) for l in left)); print(left[:10])
odb.write_db(db,out); print('done %.0fs'%(time.time()-T0))
