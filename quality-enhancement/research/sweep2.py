import sys
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/research")
from proto import deblock, temporal_mc, run
import numpy as np
import importlib.util
spec = importlib.util.spec_from_file_location("s1", "/Users/air/frame-booster/quality-enhancement/research/sweep1.py")
src = open("/Users/air/frame-booster/quality-enhancement/research/sweep1.py").read().split("for mult in")[0]
ns = {}
exec(src, ns)
bad, clean, N, chambolle_tv = ns["bad"], ns["clean"], ns["N"], ns["chambolle_tv"]

# deblock: thresholds as multiples of the median inside-block step; tc = tc_scale * q (q = median step)
for mult in [2, 4, 8]:
    for tc in [1.0, 3.0]:
        def fn(i, m=mult, t=tc):
            y = bad[i]
            med = np.median(np.abs(np.diff(y, axis=1))) + 1e-3
            return deblock(y, alpha=m * med, beta=m * med / 2, tc_scale=t)
        run(f"deblock(fixed) mult={mult} tc={tc}", fn, bad, clean, N)

for lam in [2.0, 3.0, 4.0, 6.0]:
    run(f"TV lam={lam}", lambda i, l=lam: chambolle_tv(bad[i], l), bad, clean, N)

for lam in [4.0]:
    run(f"temporal r1 h12 + TV lam={lam}", lambda i, l=lam: chambolle_tv(temporal_mc(bad, i, radius=1, h=12.0), l), bad, clean, N)
