import sys
import numpy as np
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/tools")
from qmetrics import probe, luma_frames, blockiness
path = sys.argv[1]
N = int(sys.argv[2]) if len(sys.argv) > 2 else 24
w, h, _ = probe(path)
res = {p: [] for p in (8, 16, 32, 64)}
for i, y in enumerate(luma_frames(path, w, h)):
    if i >= N:
        break
    for p in res:
        res[p].append(blockiness(y, period=p))
print(path.split("/")[-1], {p: round(float(np.mean(v)), 4) for p, v in res.items()})
