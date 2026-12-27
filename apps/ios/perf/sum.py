#!/usr/bin/env python3
"""perf/sum.py <folder>: for each marked part, how long it took and how late frames came."""
import sys, pathlib
d = pathlib.Path(sys.argv[1])
for m in sorted(d.glob("marks-*.txt")):
    kind = m.stem.split("-", 1)[1]; t = []
    for f in sorted(d.glob(f"frames-{kind}*.txt")):
        born = None
        for l in f.read_text().splitlines():
            if l.startswith("#"):
                w = l.split()
                if w[1] == "born": born = float(w[2])
                elif born: print(f"{kind:9}{f.stem[-1]} +{float(w[2])-born:6.2f}s {w[1]}")
            else: t.append(float(l))
    for line in m.read_text().splitlines():
        name, a, b = line.split(); a = float(a); b = float(b)
        w = [x for x in t if a <= x <= b]; g = sorted((y - x) * 1e3 for x, y in zip(w, w[1:]))
        if not g: print(f"{kind:9}{name:24}{b-a:6.2f}s  no frames"); continue
        late = sum(x - 16.7 for x in g if x > 25)
        print(f"{kind:9}{name:24}{b-a:6.2f}s frames={len(w):5} p50={g[len(g)//2]:5.1f} p99={g[int(len(g)*.99)]:6.1f} max={g[-1]:7.1f} >25ms={sum(x>25 for x in g):4} >50ms={sum(x>50 for x in g):3} >100ms={sum(x>100 for x in g):3} late={late/1e3:5.2f}s")
