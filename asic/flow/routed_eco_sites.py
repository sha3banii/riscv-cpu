"""Part of routed_eco.sh, run in its work directory.

Reads cells.txt, rows.txt, widths.txt (the routed layout) and bufs.txt, new buffers to
put behind overloaded outputs: "<cell>/<pin> <master> [x y]", near the output or near
x y (um), or "split <cell>/<pin> <master> <near> <cell>/<pin> ..." for a buffer beside the
load <near> that takes over some of the loads (not in the timing estimate). Finds free sites for them, writes netlist and extracted wires with the buffers
(nl.v, max.spef, min.spef; the short wire from output to buffer is left out), the edit
lines (bufat.txt) and free.txt: the room beside every cell for a wider one.
"""
import re,sys,glob,collections
run=sys.argv[1]
W=dict(l.split() for l in open('widths.txt') if len(l.split())==2)
rows=collections.defaultdict(list); cells=collections.defaultdict(list); big=[]; pos={}; ori={}
for l in open('rows.txt'): a,y,b=map(int,l.split()); rows[y].append((a,b))
for l in open('cells.txt'):
    n,m,x0,y0,x1,y1,o,p=l.split(); x0,y0,x1,y1=map(int,(x0,y0,x1,y1)); pos[n]=(x0,y0)
    if y1-y0>2720: big.append((x0,y0,x1,y1)); continue
    cells[y0].append((x0,x1)); ori[y0]='R0' if o in('R0','MY') else 'MX'
def gaps(y):
    occ=sorted(cells[y]+[(a,b) for a,yy,b,y1 in big if yy<y+2720 and y1>y])
    for s,e in rows[y]:
        c=s
        for a,b in occ:
            if b<=s or a>=e: continue
            if a>c: yield c,a
            c=max(c,b)
        if c<e: yield c,e
nl=open(glob.glob(run+'/*fillinsertion/user_project_wrapper.nl.v')[0]).read()
sp={c:open(glob.glob(f'{run}/*rcx/{c}/*.spef')[0]).read() for c in('max','min')}
out=[]; new=[]; k=0; free=open('cells.txt').read()
for l in open('bufs.txt'):
    if not l.strip() or l[0]=='#': continue
    p=l.split(); split=p[0]=='split' and p[3:]
    if split: p=p[1:3]
    pin,m=p[:2]; n,q=pin.rsplit('/',1); w=int(W['sky130_fd_sc_hd__'+m]); k+=1; b=f'mdl_buf{k}'
    tx,ty=(int(float(p[2])*1000),int(float(p[3])*1000)) if len(p)>2 else pos[split[0] if split else n]
    best=min((abs(min(max(tx,a),e-w)-tx)+abs(y-ty),min(max(tx,a),e-w),y) for y in rows if y in ori and abs(y-ty)<60000 for a,e in gaps(y) if e-a>=w)
    d,x,y=best; cells[y].append((x,x+w)); x0=x
    if split: out.append(f"split {pin} {m} {x} {y} {ori[y]} {' '.join(split)}")
    else: out.append(f'bufat {pin} {m} {x} {y} {ori[y]}'); print(pin,m,'at',x/1000,y/1000,'distance',d/1000)
    free+=f'{b} sky130_fd_sc_hd__{m} {x} {y} {x+w} {y+2720} {ori[y]} PLACED\n'
    if split: continue
    r=re.compile(r'(\s\\?%s\s*\((?:[^;]*?)\.%s\()\s*([^()]*?)\s*(\))'%(re.escape(n),q)); g=r.search(nl); assert g,n
    net=g[2]; nl=nl[:g.start(2)]+f'mdl_net{k}'+nl[g.end(2):]
    e=nl.index(';',g.start())+1
    nl=nl[:e]+f'\n wire mdl_net{k};\n sky130_fd_sc_hd__{m} {b} (.A(mdl_net{k}),\n    .X({net} ));'+nl[e:]
    for c in sp:
        t=sp[c]; i=next(l.split()[0][1:] for l in t.split('*NAME_MAP',1)[1].split('*D_NET',1)[0].split('\n') if l.replace('\\','').endswith(' '+n)); ni=9000000+k
        assert t.count(f'*{i}:{q} '); t=re.sub(r'\*%s:%s(?=\s)'%(i,q),f'*{ni}:X',t)
        t=t.replace('*NAME_MAP\n',f'*NAME_MAP\n*{ni} {b}\n',1); sp[c]=t
open('nl.v','w').write(nl)
for c in sp: open(f'{c}.spef','w').write(sp[c])
open('bufat.txt','w').write('\n'.join(out)+'\n'); open('cells_new.txt','w').write(free)

# room beside every cell: name, left, right, width (nm), master, x, neighbours
rows=collections.defaultdict(list); cells=collections.defaultdict(list)
for l in open('rows.txt'):
    a,y,b=map(int,l.split()); rows[y].append((a,b))
big=[]
for l in open('cells_new.txt'):
    n,m,x0,y0,x1,y1,o,p=l.split(); x0,y0,x1,y1=map(int,(x0,y0,x1,y1))
    if y1-y0>2720: big.append((x0,y0,x1,y1)); continue
    cells[y0].append((x0,x1,n,m))
with open('free.txt','w') as f:
    for y,c in cells.items():
        c+= [(a,b,None,None) for a,yy,b,y1 in big if yy<y+2720 and y1>y]
        c.sort()
        for i,(a,b,n,m) in enumerate(c):
            if n is None or not m.startswith('sky130_fd_sc') : continue
            seg=[r for r in rows[y] if r[0]<=a and b<=r[1]]
            if not seg: continue
            lo,hi=seg[0]; L=R='-'
            if i and c[i-1][1]>lo: lo=c[i-1][1]
            if i and c[i-1][1]==a or i and c[i-1][1]==lo: L=c[i-1][2] or '-'
            if i+1<len(c) and c[i+1][0]<=hi: hi=c[i+1][0]; R=c[i+1][2] or '-'
            f.write(f"{n} {a-lo} {hi-b} {b-a} {m} {a} {L} {R}\n")
