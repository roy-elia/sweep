import subprocess,time,sys,re
# cpulog.py <regex> <seconds> <out>: every 0.25 s, total CPU seconds of processes whose command matches
pat=re.compile(sys.argv[1]); end=time.time()+float(sys.argv[2]); out=open(sys.argv[3],'w')
def secs(t):
    p=t.replace('-',':').split(':'); v=0
    for x in p: v=v*60+float(x)
    return v
t0=time.time()
while time.time()<end:
    tot=0; rss=0
    for line in subprocess.run(['ps','-axo','time=,rss=,command='],capture_output=True,text=True).stdout.splitlines():
        parts=line.split(None,2)
        if len(parts)==3 and pat.search(parts[2]): tot+=secs(parts[0]); rss+=int(parts[1])
    out.write(f"{time.time()-t0:.2f} {tot:.2f} {rss//1024}\n"); out.flush()
    time.sleep(0.25)
