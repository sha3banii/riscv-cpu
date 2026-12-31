# One layer on NVDLA nv_small, outputs checked: layer.py <name> <w> <h> <c> <kw> <kh> <K> <pad> <n ops queued: 1|2> <lat> [diag]
import json,subprocess,sys
import numpy as np
R=json.load(open('regs.json')); nm=sys.argv[1]; w,h,c,kw,kh,K,pad,n,lat=map(int,sys.argv[2:11]); diag='d' in sys.argv[11:]; st=2 if 's2' in sys.argv[11:] else 1   # s2: stride 2, padding right and below only
base=[l.split() for l in open('t_dc_8x16x128_3x3x128x32_int8/t')]
inv={v:k for k,v in R.items()}; regs=[(inv[int(l[1],16)],int(l[2],16)) for l in base if l[0]=='W' and 'OP_ENABLE' not in inv[int(l[1],16)]]
p0=pad if st==1 else 0; ow,oh=(w+p0+pad-kw)//st+1,(h+p0+pad-kh)//st+1; rng=np.random.default_rng(3); sh=6
L=[];ops=[]
for i in range(n):
    x=np.clip(rng.normal(0,30,(c,h,w)),-128,127).astype(np.int8); W=np.clip(rng.normal(0,30,(K,c,kh,kw)),-127,127).astype(np.int8)
    if diag: W*=np.eye(K,c,dtype=np.int8)[:,:,None,None]
    fx=x.reshape(c//8,8,h,w).transpose(0,2,3,1).tobytes()
    ww=b''.join(W[g:g+8].reshape(-1,c//8,8,kh,kw).transpose(1,3,4,0,2).tobytes() for g in range(0,K,8)); wb=len(ww); ww+=bytes(-wb%64)
    ax,aw,ao=[0x80000000+0x100000*i+o for o in (0,0x20000,0x40000)]
    open(f'k/{nm}x{i}','wb').write(fx);open(f'k/{nm}w{i}','wb').write(ww); L+=[f'F {ax:x} k/{nm}x{i}',f'F {aw:x} k/{nm}w{i}']
    db=-(-w*h*c//4096); wbk=max(1,-(-len(ww)//4096))
    v={'CDMA.D_DATAIN_SIZE_0_0':(h-1)<<16|(w-1),'CDMA.D_DATAIN_SIZE_1_0':c-1,'CDMA.D_DATAIN_SIZE_EXT_0_0':(h-1)<<16|(w-1),'CDMA.D_LINE_STRIDE_0':w*8,'CDMA.D_SURF_STRIDE_0':w*h*8,
     'CDMA.D_ENTRY_PER_SLICE_0':w*c//8-1,'CDMA.D_ZERO_PADDING_0':pad*0x01000100+p0*0x00010001,'CDMA.D_ZERO_PADDING_VALUE_0':0,'CDMA.D_WEIGHT_BYTES_0':len(ww),'CDMA.D_WEIGHT_SIZE_0_0':kw*kh*c-1,'CDMA.D_WEIGHT_SIZE_1_0':K-1,
     'CDMA.D_BANK_0':(wbk-1)<<16|(db-1),'CDMA.D_DAIN_ADDR_LOW_0_0':ax,'CDMA.D_WEIGHT_ADDR_LOW_0':aw,'CDMA.D_DAIN_MAP_0':0x10001,'CDMA.D_FETCH_GRAIN_0':h-1,'CDMA.D_CONV_STRIDE_0':(st-1)*0x10001,'CSC.D_CONV_STRIDE_EXT_0':(st-1)*0x10001,
     'CSC.D_WEIGHT_SIZE_EXT_0_0':(kh-1)<<16|(kw-1),'CSC.D_WEIGHT_SIZE_EXT_1_0':(K-1)<<16|(c-1),'CSC.D_DATAOUT_SIZE_0_0':(oh-1)<<16|(ow-1),'CSC.D_DATAOUT_SIZE_1_0':K-1,'CSC.D_ATOMICS_0':ow*oh-1,
     'CSC.D_RELEASE_0':h-1,'CSC.D_BANK_0':(wbk-1)<<16|(db-1),'CSC.D_WEIGHT_BYTES_0':len(ww),'CSC.D_ENTRY_PER_SLICE_0':w*c//8-1,'CSC.D_DATAIN_SIZE_EXT_0_0':(h-1)<<16|(w-1),'CSC.D_DATAIN_SIZE_EXT_1_0':c-1,
     'CSC.D_ZERO_PADDING_0':p0<<16|p0,'CSC.D_ZERO_PADDING_VALUE_0':0,
     'CACC.D_DATAOUT_SIZE_0_0':(oh-1)<<16|(ow-1),'CACC.D_DATAOUT_SIZE_1_0':K-1,'CACC.D_LINE_STRIDE_0':ow*8,'CACC.D_SURF_STRIDE_0':ow*oh*8,'CACC.D_DATAOUT_ADDR_0':ao,
     'SDP.D_DATA_CUBE_WIDTH_0':ow-1,'SDP.D_DATA_CUBE_HEIGHT_0':oh-1,'SDP.D_DATA_CUBE_CHANNEL_0':K-1,'SDP.D_DST_LINE_STRIDE_0':ow*8,'SDP.D_DST_SURFACE_STRIDE_0':ow*oh*8,'SDP.D_DST_BASE_ADDR_LOW_0':ao,
     'SDP.D_CVT_SHIFT_0':sh,'SDP.D_CVT_SCALE_0':1,'SDP.D_CVT_OFFSET_0':0}
    v={'NVDLA_'+k:a for k,a in v.items()}
    assert set(v)<={k for k,_ in regs},set(v)-{k for k,_ in regs}
    for k,a in regs:
        if i and '.S_' in k and 'POINTER' not in k: continue
        L.append(f'W {R[k]:x} {i if "S_POINTER" in k else v.get(k,a):x}')
    if not i: L.append(f'P {R["NVDLA_CDMA.S_CBUF_FLUSH_STATUS_0"]:x} 1')
    xp=np.pad(x.astype(np.int64),((0,0),(p0,pad),(p0,pad))); acc=np.zeros((K,oh,ow),np.int64)
    for a in range(kh):
        for b in range(kw): acc+=np.einsum('kc,chw->khw',W[:,:,a,b].astype(np.int64),xp[:,a:a+(oh-1)*st+1:st,b:b+(ow-1)*st+1:st])
    ops.append((ao,np.clip((np.abs(acc)+(1<<sh-1)>>sh)*np.sign(acc),-128,127)))
L.append('S')
for i in range(n):
    for u in 'SDP CACC CMAC_A CMAC_B CSC CDMA'.split(): L+=[f'W {R[f"NVDLA_{u}.S_POINTER_0"]:x} {i}',f'W {R[f"NVDLA_{u}.D_OP_ENABLE_0"]:x} 1']
for i in range(n): L+=['I']
for i,(ao,_) in enumerate(ops): L.append(f'D {ao:x} {K*oh*ow:x} k/{nm}o{i}')
open(f'k/{nm}.t','w').write('\n'.join(L)+'\n')
print(nm,'ideal per op',ow*oh*kw*kh*(c//8)*(K//8)); r=subprocess.run(['obj/VNV_nvdla',f'k/{nm}.t',str(lat)],capture_output=True,text=True,timeout=900); print(r.stdout.strip())
for i,(ao,y) in enumerate(ops):
    o=np.frombuffer(open(f'k/{nm}o{i}','rb').read(),np.int8).reshape(K//8,oh,ow,8).transpose(0,3,1,2).reshape(K,oh,ow); print(' op',i,'wrong outputs:',int((o!=y).sum()),'of',y.size)
