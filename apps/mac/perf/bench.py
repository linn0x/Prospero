import os,sys,time,tty,json,pathlib
g=pathlib.Path(sys.argv[1]);old=__import__('termios').tcgetattr(0);tty.setraw(0)
def w(b):
    m=memoryview(b)
    while m: m=m[os.write(1,m):]
w(b'READY\r\n');(g/'ready').write_text('1')
t0=time.time()
while not (g/'go').exists():
    if time.time()-t0>40: sys.exit(1)
    time.sleep(.01)
time.sleep(.3);r={'grid':list(os.get_terminal_size(0))};r['start']=time.clock_gettime(time.CLOCK_UPTIME_RAW);n=300;late=0;wb=[]
for i in range(n):
    d=r['start']+i/60
    while True:
        x=d-time.clock_gettime(time.CLOCK_UPTIME_RAW)
        if x<=0: break
        if x>.002: time.sleep(x-.002)
    late=max(late,-x);a=time.perf_counter()
    w(b'\x1b[?2026h\x1b[H'+b''.join((b'%06d '%(i*7+k))*11+b'\x1b[K\r\n' for k in range(22))+b'\x1b[?2026l');wb.append(time.perf_counter()-a)
r['end']=time.clock_gettime(time.CLOCK_UPTIME_RAW);r['srcLateMs']=late*1e3;r['writeMaxMs']=max(wb)*1e3
time.sleep(.3);line=b''.join(b'\x1b[3%dmcell%d \x1b[0m'%(i%8,i) for i in range(5))+b'\r\n';blob=line*(20*1024*1024//len(line))
blob=blob*int(os.environ.get('BLOBS','1'));(g/'drain').write_text('1');time.sleep(.25 if len(blob)>30e6 else 0);a=time.perf_counter();w(blob);r['drain20MBms']=(time.perf_counter()-a)*1e3
(g/'res.tmp').write_text(json.dumps(r));os.rename(g/'res.tmp',g/'res');__import__('termios').tcsetattr(0,0,old)
