"""Super-resolution x2 on 720p input in tiles (inference only, memory capped by sr_pipeline)."""
import sys, time
import torch
torch.set_grad_enabled(False)
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/research")
from sr_pipeline import load_sr, run_model
dev = torch.device("mps")
sr = load_sr("swinir_real_psnr", dev)
x = torch.rand(1, 1, 720, 1280, device=dev)

def tiled(x, tile, ov):
    _, _, h, w = x.shape
    out = torch.zeros(1, 1, 2 * h, 2 * w, device=x.device)
    st = tile - 2 * ov
    for y0 in range(0, h, st):
        for x0 in range(0, w, st):
            ys, xs = max(0, y0 - ov), max(0, x0 - ov)
            ye, xe = min(h, y0 + st + ov), min(w, x0 + st + ov)
            t = run_model("swinir", sr, x[:, :, ys:ye, xs:xe])
            cy0, cx0 = (y0 - ys) * 2, (x0 - xs) * 2
            ch, cw = min(st, h - y0) * 2, min(st, w - x0) * 2
            out[:, :, y0 * 2:y0 * 2 + ch, x0 * 2:x0 * 2 + cw] = t[:, :, cy0:cy0 + ch, cx0:cx0 + cw]
    return out

for tile in (128,):
    tiled(x[:, :, :256, :256], tile, 16); torch.mps.synchronize()
    t = time.time(); tiled(x, tile, 16); torch.mps.synchronize()
    print(f"tile {tile} overlap 16: {(time.time()-t):.1f} s per 720p frame; mps alloc {torch.mps.current_allocated_memory()/1e9:.2f} GB", flush=True)
