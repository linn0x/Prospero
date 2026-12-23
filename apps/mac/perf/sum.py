import json,sys
lab,d=sys.argv[1:3];r=json.load(open(d+'/res'));x=json.load(open(d+'/rec'))
t=[v for v in x['t'] if r['start']<=v<=r['end']+.03];g=sorted((b-a)*1e3 for a,b in zip(t,t[1:]))
print('%-9s win=%s grid=%s frames=%d p50=%.1f p99=%.1f max=%.1f missed(>25ms)=%d | writeMax=%.1fms srcLate=%.1f drain20MB=%.0fms'%(lab,x['win'],r['grid'],len(t),g[len(g)//2] if g else 0,g[int(len(g)*.99)] if g else 0,g[-1] if g else 0,sum(v>25 for v in g),r['writeMaxMs'],r['srcLateMs'],r['drain20MBms']))
