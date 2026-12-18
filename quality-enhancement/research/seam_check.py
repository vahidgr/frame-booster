"""Seam check: tiled (Hann-blended) super-resolution against whole-frame super-resolution, on one 360p frame where
the whole frame fits in memory. Reports PSNR and the error near tile borders against the interior."""
import sys
import numpy as np
import torch
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/research")
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/tools")
torch.set_grad_enabled(False)
import tile_cache as tc
from qmetrics import luma_frames, probe
path = "/Users/air/frame-booster/quality-enhancement/data/upscale_set/c360_ref300_c23.mkv"
w, h, _ = probe(path)
f = next(luma_frames(path, w, h))
f = np.clip(f / 4.0, 0, 255).astype(np.uint8)
whole = tc.sr_window(f)           # 720 x 1280 luma output, whole frame in one pass
# the tile prototype uses WIN=128: a 360p frame is 640x360, tiles fit
tiled = tc.blend_full(f, full=True)
mse = np.mean((tiled - whole) ** 2)
print(f"tiled vs whole PSNR: {10*np.log10(255**2/mse):.2f} dB", flush=True)
# error by distance from nearest tile border (output pixels); tile stride 96 input = 192 output
yy, xx = np.mgrid[0:tiled.shape[0], 0:tiled.shape[1]]
d = np.minimum.reduce([yy % 192, 192 - yy % 192, xx % 192, 192 - xx % 192])
err = np.abs(tiled - whole)
for lo, hi in [(0, 8), (8, 32), (32, 96)]:
    m = (d >= lo) & (d < hi)
    print(f"mean abs error {lo}-{hi} px from a seam position: {err[m].mean():.3f} levels", flush=True)
