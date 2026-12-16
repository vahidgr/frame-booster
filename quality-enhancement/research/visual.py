import sys
import numpy as np, cv2
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/research")
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/tools")
from proto import temporal_mc
from sweep2_helpers import chambolle_tv
from qmetrics import probe, luma_frames
bad_path = "/Users/air/frame-booster/quality-enhancement/data/bad/test_A_crf39.mkv"
clean_path = "/Users/air/frame-booster/quality-enhancement/data/clean/clean_A_12s.mkv"
w, h, _ = probe(bad_path)
gb, gc = luma_frames(bad_path, w, h), luma_frames(clean_path, w, h)
bad, clean = [], []
for i in range(12):
    bad.append(next(gb)); clean.append(next(gc))
t = 10
enh = chambolle_tv(temporal_mc(bad, t, radius=1, h=12.0), 4.0)
def to8(a): return np.clip(a / 4.0, 0, 255).astype(np.uint8)
y0, x0, s = 400, 900, 180
crops = [to8(clean[t][y0:y0+s, x0:x0+s]), to8(bad[t][y0:y0+s, x0:x0+s]), to8(enh[y0:y0+s, x0:x0+s])]
labels = ["clean reference", "encoded (CRF 39)", "temporal + TV"]
row = []
for c, lab in zip(crops, labels):
    c = cv2.resize(c, (s * 3, s * 3), interpolation=cv2.INTER_NEAREST)
    c = cv2.cvtColor(c, cv2.COLOR_GRAY2BGR)
    cv2.putText(c, lab, (8, 24), cv2.FONT_HERSHEY_SIMPLEX, 0.7, (0, 255, 255), 2)
    row.append(c)
cv2.imwrite("/private/tmp/claude-501/work/qe/compare_t10.png", np.hstack(row))
print("ok")
