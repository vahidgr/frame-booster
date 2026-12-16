"""Correlation of the compression error between consecutive frames (no motion compensation).
err_t = decoded_t - reference_t on luma. Reports the Pearson correlation of err_t with err_{t+1}, and with err_{t+k}."""
import sys
import numpy as np
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/tools")
from qmetrics import probe, luma_frames
dec_path, ref_path = sys.argv[1], sys.argv[2]
w, h, _ = probe(dec_path)
gd, gr = luma_frames(dec_path, w, h), luma_frames(ref_path, w, h)
errs = []
for _ in range(288):
    try:
        d = next(gd); r = next(gr)
    except StopIteration:
        break
    errs.append((d - r).astype(np.float32))
E = np.stack(errs)
print("frames", len(E), "error std (10-bit codes)", round(float(E.std()), 2))
for k in (1, 2, 4):
    a = E[:-k].ravel() - E[:-k].mean()
    b = E[k:].ravel() - E[k:].mean()
    print(f"lag {k}: corr {float(np.dot(a, b) / (np.linalg.norm(a) * np.linalg.norm(b))):.3f}")
