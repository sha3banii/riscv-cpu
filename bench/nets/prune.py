#!/usr/bin/env python3
"""Removes channels nothing depends on from a TFLite CNN (visual wake words), exactly:   prune.py <vww_96_int8.tflite>
Weights of 0 leave outputs unused (dropped, in multiples of 8) or constant (folded into the last layer's bias).
Runs both versions with TFLite's integer arithmetic and compares every output. Needs ai-edge-litert."""
import sys,math,numpy as np
from ai_edge_litert.interpreter import Interpreter
def load(f):
    it=Interpreter(f,experimental_preserve_all_tensors=True); it.allocate_tensors(); T={t['index']:t for t in it.get_tensor_details()}; L=[]
    q=lambda i:T[i]['quantization_parameters']
    for o in it._get_ops_details():
        n=o['op_name']
        if n=='AVERAGE_POOL_2D': L.append(dict(k='pool')); continue
        if n not in('CONV_2D','DEPTHWISE_CONV_2D','FULLY_CONNECTED'): continue
        a,w,b=o['inputs'][:3]; y=o['outputs'][0]; W=it.get_tensor(w).astype(np.int64); ish,osh=T[a]['shape'],T[y]['shape']
        s=1 if n[0]=='F' else -(-ish[1]//osh[1]); sc=np.asarray(q(a)['scales'][0],np.float64)*q(w)['scales'].astype(np.float64)/np.float64(q(y)['scales'][0])
        oc=osh[-1]; sc=np.broadcast_to(sc,oc) if sc.size==1 else sc; m=np.zeros(oc,np.int64); e=np.zeros(oc,np.int64)
        for i,v in enumerate(sc):
            fr,x=math.frexp(v); mm=round(fr*2**31)
            if mm==2**31: mm//=2; x+=1
            m[i],e[i]=mm,-x
        L.append(dict(k='dw' if n[0]=='D' else 'fc' if n[0]=='F' else 'conv',W=W,b=it.get_tensor(b).astype(np.int64),zi=int(q(a)['zero_points'][0]),zo=int(q(y)['zero_points'][0]),m=m,e=e,s=s,single=n[0]=='F'))
    return it,L
def rq(x,l):
    p=x*l['m']; h=(p+np.where(p>=0,1<<30,1-(1<<30))); h=np.where(h>=0,h>>31,-((-h)>>31)); e=l['e']; mask=(1<<e)-1
    return np.clip((h>>e)+((h&mask)>(mask>>1)+(h<0))+l['zo'],-128,127)
def run(L,x):       # x: N,H,W,C int
    x=x.astype(np.int64)
    for l in L:
        if l['k']=='pool':
            s=x.sum(axis=(1,2)); n=x.shape[1]*x.shape[2]; x=np.where(s>=0,(s+n//2)//n,-((-s+n//2)//n)); continue
        if l['k']=='fc': x=rq((x-l['zi'])@l['W'].T+l['b'],l); continue
        W,s=l['W'],l['s']; kh,kw=W.shape[1:3]; H,Wd=x.shape[1:3]; oh,ow=-(-H//s),-(-Wd//s); ph,pw=max((oh-1)*s+kh-H,0),max((ow-1)*s+kw-Wd,0)
        v=np.pad(x-l['zi'],((0,0),(ph//2,ph-ph//2),(pw//2,pw-pw//2),(0,0))); a=0
        for i in range(kh):
            for j in range(kw):
                t=v[:,i:i+(oh-1)*s+1:s,j:j+(ow-1)*s+1:s]; a=a+(t*W[0,i,j] if l['k']=='dw' else (t.astype(np.float64)@W[:,i,j].T.astype(np.float64)).astype(np.int64))
        x=rq(a+l['b'],l)
    return x
def prune(L,g=1):   # backwards: keep an output channel only if a later layer uses it; g: keep multiples of g channels
    L=[dict(l) for l in L]; need=None
    for l in reversed(L):
        if l['k']=='pool': continue
        if need is not None:
            for k in ('b','m','e'): l[k]=l[k][need]
            l['W']=l['W'][...,need] if l['k']=='dw' else l['W'][need]
        if l['k']=='dw': continue
        W=l['W']; ax=tuple(range(W.ndim-1)); u=(W!=0).any(axis=ax)
        if W.shape[-1]==3: break
        if u.sum()%g:
            z=np.flatnonzero(~u); u[z[:g-u.sum()%g]]=True
        need=np.flatnonzero(u); l['W']=W[...,need]
    return L
def stats(L,h):
    w=par=macs=pk=0; ch=[]; 
    for l in L:
        if l['k']=='pool': continue
        W=l['W']; oc=len(l['b']); ic=W.shape[-1]; H2=h if l['k']=='fc' else -(-h//l['s']); 
        if l['k']=='fc': h=H2=1
        macs+=W.size*H2*H2; w+=W.size; par+=8*oc; pk=max(pk,h*h*ic+H2*H2*oc); h=H2; ch.append(oc)
    return dict(weights=w,params=par,macs=macs,peak_in_out=pk,ch=ch)
def fold(L):       # last convolution: outputs with only zero weights are constants; after pooling they are part of the bias
    L=[dict(l) for l in L]; c,p,f=L[-3],L[-2],L[-1]; dead=(c['W']==0).all(axis=(1,2,3)); n=len(dead)
    const=rq(np.zeros((1,n),np.int64)+c['b'],c)[0]
    f['b']=f['b']+((const-f['zi'])*dead)@f['W'].T; keep=np.flatnonzero(~dead)
    pad=(-len(keep))%8; keep=np.sort(np.concatenate([keep,np.flatnonzero(dead)[:pad]])); d2=np.zeros(n,bool); d2[keep]=True
    f['b']=f['b']-((const-f['zi'])*(dead&d2))@f['W'].T; f['W']=f['W'][:,keep]
    for k in 'bme': c[k]=c[k][keep]
    c['W']=c['W'][keep]; return L
if __name__ == '__main__':
    it, L = load(sys.argv[1]); rng = np.random.default_rng(3); X = rng.integers(-128, 128, (24, 96, 96, 3))
    X[6:] = np.clip(np.cumsum(np.cumsum(rng.normal(0, 6, (18, 96, 96, 3)), 1), 2) / 6, -128, 127).astype(int)
    F = prune(fold(L), 8); print('before', stats(L, 96)); print('after ', stats(F, 96))
    d = int((run(L, X) != run(F, X)).sum()); print(d, 'outputs differ'); sys.exit(d != 0)
