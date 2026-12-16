import sys, json
import numpy as np
import cv2
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/research")
from proto import deblock, temporal_mc, run
from qmetrics import probe, luma_frames
bad_path = "/Users/air/frame-booster/quality-enhancement/data/bad/test_A_crf39.mkv"
clean_path = "/Users/air/frame-booster/quality-enhancement/data/clean/clean_A_12s.mkv"
w, h, _ = probe(bad_path)
N = 30
bad, clean = [], []
gb, gc = luma_frames(bad_path, w, h), luma_frames(clean_path, w, h)
for i in range(N + 1):
    bad.append(next(gb)); clean.append(next(gc))

def chambolle_tv(f, lam, iters=30, tau=0.125):
    """Chambolle's dual projection for ROF denoising: min 0.5||x-f||^2 + lam*TV(x)."""
    px = np.zeros_like(f); py = np.zeros_like(f)
    for _ in range(iters):
        div = (px - np.roll(px, 1, 1)) + (py - np.roll(py, 1, 0))
        u = div - f / lam
        ux = np.roll(u, -1, 1) - u
        uy = np.roll(u, -1, 0) - u
        norm = np.sqrt(ux * ux + uy * uy)
        px = (px + tau * ux) / (1 + tau * norm)
        py = (py + tau * uy) / (1 + tau * norm)
    div = (px - np.roll(px, 1, 1)) + (py - np.roll(py, 1, 0))
    return f - lam * div

for mult in [4, 8, 16, 32]:
    for tc in [1.0, 2.0]:
        def fn(i, m=mult, t=tc):
            y = bad[i]
            inner = np.median(np.abs(np.diff(y, axis=1))) + 1e-3
            return deblock(y, alpha=m * inner * 2, beta=m * inner, tc_scale=t * 0.5 * m * inner / 4)
        run(f"deblock mult={mult} tc={tc}", fn, bad, clean, N)

for radius in [1, 2]:
    for hh in [3.0, 12.0]:
        run(f"temporal r={radius} h={hh}", lambda i, r=radius, hv=hh: temporal_mc(bad, i, radius=r, h=hv), bad, clean, N)

for lam in [4.0, 10.0, 25.0]:
    run(f"TV denoise lam={lam}", lambda i, l=lam: chambolle_tv(bad[i], l), bad, clean, N)
