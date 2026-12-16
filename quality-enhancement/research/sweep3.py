import sys
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/research")
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/tools")
from proto import temporal_mc, run
from sweep2_helpers import chambolle_tv
from qmetrics import probe, luma_frames
import numpy as np
base = "/Users/air/frame-booster/quality-enhancement/data/ref720/"
bad_path, ref_path = base + "bad1080_t300.mkv", base + "ref1080_up_t300.mkv"
w, h, _ = probe(bad_path)
N = 48
gb, gr = luma_frames(bad_path, w, h), luma_frames(ref_path, w, h)
bad, ref = [], []
for i in range(N + 1):
    bad.append(next(gb)); ref.append(next(gr))
run("baseline (1080 encode)", lambda i: bad[i], bad, ref, N)
for lam in [3.0, 6.0]:
    run(f"TV lam={lam}", lambda i, l=lam: chambolle_tv(bad[i], l), bad, ref, N)
run("temporal r1 h12", lambda i: temporal_mc(bad, i, radius=1, h=12.0), bad, ref, N)
run("temporal r1 h12 + TV lam=6", lambda i: chambolle_tv(temporal_mc(bad, i, radius=1, h=12.0), 6.0), bad, ref, N)
