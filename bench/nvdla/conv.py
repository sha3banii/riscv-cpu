# NVDLA's trace (.cfg) -> the harness' format
import re,json,sys,os,zlib
R=json.load(open('regs.json')); d,o=sys.argv[1:3]; os.makedirs(o,exist_ok=True)
out=[];s=False
for l in open([d+'/'+f for f in os.listdir(d) if f.endswith('.cfg')][0]):
    l=l.split('//')[0]
    if m:=re.match(r'mem_load\(\w+,\s*(0x\w+),\s*"([^"]+)"',l):
        b=bytearray()
        for x in re.finditer(r'offset:(0x\w+), size:(\d+), payload:([^}]*)',open(d+'/'+m[2]).read()):
            a=int(x[1],16);p=bytes(int(y,16) for y in x[3].split());b+=bytes(max(0,a+len(p)-len(b)));b[a:a+len(p)]=p
        open(f'{o}/{m[2]}','wb').write(b);out.append(f'F {m[1][2:]} {o}/{m[2]}')
    elif m:=re.match(r'reg_write\(([\w.]+),\s*(0x\w+)',l):
        if 'OP_ENABLE' in m[1] and not s:s=True;out.append('S')
        out.append(f'W {R[m[1]]:x} {m[2][2:]}')
    elif m:=re.match(r'poll_reg_equal\(([\w.]+),\s*(0x\w+)',l):out.append(f'P {R[m[1]]:x} {m[2][2:]}')
    elif l.startswith('intr_notify'):out.append('I')
    elif m:=re.match(r'check_crc\(\w+,\s*\w+,\s*(0x\w+),\s*(0x\w+),\s*(0x\w+)',l):out.append(f'D {m[1][2:]} {m[2][2:]} {o}/out.bin');open(o+'/crc','w').write(m[3])
open(o+'/t','w').write('\n'.join(out)+'\n')
