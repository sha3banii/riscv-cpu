#!/usr/bin/env python3
# Working memory when layers run row by row and every row is dropped once nothing needs it any more.
# tensors: name -> (height, bytes per row); layers in order: (output, [(input, kernel height, stride)])
def peak(T,G,out,store=()):
    use={}
    for o,ins in G:
        for t,k,s in ins: use.setdefault(t,[]).append((o,k,s))
    src=dict(G); done={t:0 for t in T}; live=0; pk=0; freed={t:0 for t in T}
    def pad(o,t,k,s): return max((T[o][0]-1)*s+k-T[t][0],0)//2
    def rel():
        nonlocal live
        for t in T:
            if t in store and done[t]<T[t][0]: continue
            if t==out: continue
            lo=min([max(0,done[o]*s-pad(o,t,k,s)) if done[o]<T[o][0] else T[t][0] for o,k,s in use[t]]); lo=min(lo,done[t])
            if lo>freed[t]: live-=(lo-freed[t])*T[t][1]; freed[t]=lo
    def make(t,n):          # rows 0..n-1 of t
        nonlocal live,pk
        n=min(n,T[t][0])
        while done[t]<n:
            r=done[t]
            for i,k,s in src.get(t,[]): make(i,T[i][0] if i in store else r*s-pad(t,i,k,s)+k)
            live+=T[t][1]; pk=max(pk,live); done[t]+=1; rel()
    make(out,T[out][0]); return pk
def whole(T,G,out): return peak(T,G,out,store=set(T))
ic=({'x':(32,96),'c1':(32,512),'a1':(32,512),'b1':(32,512),'s1':(32,512),'a2':(16,512),'b2':(16,512),'r2':(16,512),'s2':(16,512),'a3':(8,512),'b3':(8,512),'r3':(8,512),'s3':(8,512),'p':(1,256)},
 [('c1',[('x',3,1)]),('a1',[('c1',3,1)]),('b1',[('a1',3,1)]),('s1',[('c1',1,1),('b1',1,1)]),('a2',[('s1',3,2)]),('b2',[('a2',3,1)]),('r2',[('s1',1,2)]),('s2',[('b2',1,1),('r2',1,1)]),
  ('a3',[('s2',3,2)]),('b3',[('a3',3,1)]),('r3',[('s2',1,2)]),('s3',[('b3',1,1),('r3',1,1)]),('p',[('s3',8,8)])])
def vww(ch):
    T={'x':(96,288)}; G=[]; h=96; prev='x'; st=[2,1,1,2,1,1,1,2,1,1,1,2,1]+[1]*10+[2,1,1,1]
    for i,(c,s) in enumerate(zip(ch,st)):
        h=-(-h//s); k=3 if i==0 or i%2 else 1; n=f'l{i}'; T[n]=(h,h*c); G.append((n,[(prev,k,s)])); prev=n
    T['p']=(1,4*ch[-1]); G.append(('p',[(prev,h,h)])); return T,G
kws=({'x':(49,10),'c1':(25,320),**{f'{k}{i}':(25,320) for i in range(4) for k in 'dp'},'p':(1,256)},[('c1',[('x',10,2)])]+[y for i in range(4) for y in ((f'd{i}',[(f'p{i-1}' if i else 'c1',3,1)]),(f'p{i}',[(f'd{i}',1,1)]))]+[('p',[('p3',25,25)])])
A=[8,8,16,16,32,32,32,32,64,64,64,64]+[128]*12+[256]*3; B=[8,8,16,16,32,32,32,32,64,64,64,64,112,112,64,64,32,32,24,24,24,24,32,32,32,32,24]
if __name__ == '__main__':
    for n, (T, G) in dict(image_classification=ic, keyword_spotting=kws, visual_wake_words=vww(A), visual_wake_words_pruned=vww(B)).items():
        print(n, 'layer after layer', whole(T, G, 'p'), 'bytes; row by row', peak(T, G, 'p'))
