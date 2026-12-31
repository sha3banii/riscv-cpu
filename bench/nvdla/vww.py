# vww.py jobs: each distinct layer of the reduced network, alone and two queued. vww.py sum: per layer, per operation the second one's added cycles.
import sys,re,os
N=[('conv',3,8,96,2)]; h=48; c=8
for o,s in ((16,1),(32,2),(32,1),(64,2),(64,1),(112,2),(64,1),(32,1),(24,1),(24,1),(32,1),(32,2),(24,1)):
    N.append(('dw',c,c,h,s)); h=h//s; N.append(('pw',c,o,h,1)); c=o
N.append(('fc',24,8,1,1)); J={}
for k,i,o,h,s in N:
    nm=f'{k}{i}_{o}_{h}_{s}' if k!='dw' else f'dw_{h}_{s}'
    a={'conv':f'{h} {h} 8 3 3 8 1','dw':f'{h} {h} 8 3 3 8 1','pw':f'{h} {h} {i} 1 1 {o} 0','fc':f'1 1 {i} 1 1 {o} 0'}[k]
    J.setdefault(nm,(a,(' d' if k=='dw' else '')+(' s2' if s==2 else '')))
if sys.argv[1]=='jobs':
    for nm,(a,x) in J.items():
        for n in (1,2): print(f'{nm}n{n} {a} {n} 20{x}')
else:
    T=0; rows=[]
    for k,i,o,h,s in N:
        nm=f'{k}{i}_{o}_{h}_{s}' if k!='dw' else f'dw_{h}_{s}'; t=[]
        for n in (1,2):
            r=open(f'r/{nm}n{n}').read(); assert r.count('wrong outputs: 0 of')==n,(nm,n,r); t.append(int(re.findall(r'(\d+) cycles',r)[-1]))
        ops=i//8 if k=='dw' else 1; st=t[1]-t[0]; out=o*(h//s)**2; mac=out*(9 if k=='dw' else 27 if k=='conv' else i)
        T+=ops*st; rows.append((k,ops*st)); print(f'{k:4} {h:2}x{h:<2} {i:3}>{o:<3} /{s} alone {t[0]:6} added {st:6} x{ops:2} = {ops*st:6}  per output {ops*st/out:5.2f}  multipliers {mac/64/(ops*st):4.0%}')
    for k in ('conv','dw','pw','fc'): print(k,sum(v for a,v in rows if a==k))
    print('total',T,'multipliers',round(3892080/64/T,3))
