# Reads .npz files without numpy: names, types, shapes, and the text arrays.
import zipfile,struct,ast,sys
def arrays(path):
    out={}
    with zipfile.ZipFile(path) as z:
        for n in z.namelist():
            b=z.read(n)
            assert b[:6]==b'\x93NUMPY',n
            major=b[6]; size=struct.unpack('<H',b[8:10])[0] if major==1 else struct.unpack('<I',b[8:12])[0]
            start=10 if major==1 else 12
            h=ast.literal_eval(b[start:start+size].decode('latin1' if major<3 else 'utf8'))
            out[n[:-4]]=(h['descr'],h['shape'],h['fortran_order'],b[start+size:])
    return out
def text(a):
    d,s,f,b=a; assert d[1]=='U',d; n=int(d[2:])*4
    return [b[i:i+n].decode('utf-32-le' if d[0] in '<|' else 'utf-32-be').rstrip('\0') for i in range(0,len(b),n)]
if __name__=='__main__':
    for p in sys.argv[1:]:
        print('==',p.rsplit('/',1)[-1])
        for k,a in arrays(p).items():
            print('  ',k,a[0],a[1],'fortran' if a[2] else '',len(a[3]),'bytes', (text(a)[:6] if a[0][1]=='U' else a[3][:16].hex()))
