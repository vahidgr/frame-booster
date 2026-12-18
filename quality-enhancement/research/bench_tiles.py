"""Timing and memory of the super-resolution model on tiles, and FBCNN after warm-up."""
import sys, time
import numpy as np
import torch
import torch.nn.functional as F
torch.set_grad_enabled(False)
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/research")
from sr_pipeline import load_sr, load_pre, run_model

dev = torch.device("mps")

def sync():
    torch.mps.synchronize()

def timed(fn, n=2):
    fn(); sync()
    t = time.time()
    for _ in range(n):
        out = fn()
    sync()
    return (time.time() - t) / n, out

pre = load_pre("fbcnn_gray", dev)
x720 = torch.rand(1, 1, 720, 1280, device=dev)
t, _ = timed(lambda: run_model("fbcnn", pre, x720))
print(f"FBCNN gray 720p (warm): {t*1000:.0f} ms/frame", flush=True)

sr = load_sr("swinir_real_psnr", dev)

def sr_tiled(x, tile=256, overlap=32):
    """SR x2 on overlapping tiles; each tile's valid centre is kept, overlap is cropped, no blending needed for the centre."""
    _, _, h, w = x.shape
    out = torch.zeros(1, 1, 2 * h, 2 * w, device=x.device)
    step = tile - 2 * overlap
    for y0 in range(0, h, step):
        for x0 in range(0, w, step):
            ys, xs = max(0, y0 - overlap), max(0, x0 - overlap)
            ye, xe = min(h, y0 + step + overlap), min(w, x0 + step + overlap)
            tile_out = run_model("swinir", sr, x[:, :, ys:ye, xs:xe])
            # keep the centre of this tile in the output
            cy0, cx0 = (y0 - ys) * 2, (x0 - xs) * 2
            cy1 = cy0 + min(step, h - y0) * 2
            cx1 = cx0 + min(step, w - x0) * 2
            out[:, :, y0 * 2:y0 * 2 + (cy1 - cy0), x0 * 2:x0 * 2 + (cx1 - cx0)] = tile_out[:, :, cy0:cy1, cx0:cx1]
    return out

torch.mps.empty_cache()
t, y = timed(lambda: sr_tiled(x720, tile=256, overlap=32), n=1)
print(f"SwinIR real x2, 720p input, tiles 256 overlap 32: {t*1000:.0f} ms/frame, output {tuple(y.shape)}", flush=True)
print(f"MPS allocated after tiling: {torch.mps.current_allocated_memory()/1e9:.2f} GB", flush=True)
