import sys
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/research")
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/tools")
from proto import temporal_mc, run
from sweep2_helpers import chambolle_tv
from qmetrics import probe, luma_frames
base = "/Users/air/frame-booster/quality-enhancement/data/ctl720/"
bad_path, ref_path = base + "bad720_crf30.mkv", base + "ref720_10.mkv"
w, h, _ = probe(bad_path)
N = 48
gb, gr = luma_frames(bad_path, w, h), luma_frames(ref_path, w, h)
bad, ref = [], []
for i in range(N + 1):
    bad.append(next(gb)); ref.append(next(gr))
run("720 control baseline", lambda i: bad[i], bad, ref, N)
run("720 TV lam=6", lambda i: chambolle_tv(bad[i], 6.0), bad, ref, N)
run("720 temporal r1 h12", lambda i: temporal_mc(bad, i, radius=1, h=12.0), bad, ref, N)
run("720 temporal + TV lam=6", lambda i: chambolle_tv(temporal_mc(bad, i, radius=1, h=12.0), 6.0), bad, ref, N)
