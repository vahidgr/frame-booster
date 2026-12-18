"""Prototype (research, Python): tiled super-resolution with Hann-weighted blending and a tile cache.

Input: 720p luma frames. Tiles: 128x128 input windows at stride 96, each super-resolved x2 (256x256 output).
Blending: Hann weights (sin^2) over each output tile, normalised by the sum of weights, so overlaps are smooth.
Cache: a window is reused from the previous output frame when the best NCC match in the previous input frame
(search +-16 px) is >= NCC_T and the residual after a mean-brightness correction is small. The reused output is the
previous blended output at the matched position (shifted by 2x the input shift), plus the brightness change.
Modes: full (compute every tile) and cache (reuse on hits)."""
import sys, time, json
import numpy as np
import cv2
import torch
torch.set_grad_enabled(False)
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/research")
from sr_pipeline import load_sr, run_model

WIN, STRIDE, SEARCH, NCC_T, RES_T = 128, 96, 16, 0.97, 4.0
dev = torch.device("mps")
sr = load_sr("swinir_real_psnr", dev)
HANN = (np.sin(np.pi * (np.arange(2 * WIN) + 0.5) / (2 * WIN)) ** 2).astype(np.float32) + 1e-3
W2 = np.outer(HANN, HANN)

def sr_window(win_u8):
    x = torch.from_numpy(win_u8.astype(np.float32) / 255.0)[None, None].to(dev)
    return (run_model("swinir", sr, x)[0, 0].float().cpu().numpy() * 255.0)

def tile_origins(h, w):
    ys = list(range(0, h - WIN + 1, STRIDE)); xs = list(range(0, w - WIN + 1, STRIDE))
    if ys[-1] != h - WIN: ys.append(h - WIN)
    if xs[-1] != w - WIN: xs.append(w - WIN)
    return [(y, x) for y in ys for x in xs]

def blend_full(frame_in, full=True, prev=None, prev_in=None, stats=None):
    h, w = frame_in.shape
    H2, W2_ = 2 * h, 2 * w
    num = np.zeros((H2, W2_), np.float32); den = np.zeros((H2, W2_), np.float32)
    for (y0, x0) in tile_origins(h, w):
        win = frame_in[y0:y0 + WIN, x0:x0 + WIN]
        out = None
        if not full and prev is not None:
            best = None
            ys, xs = max(0, y0 - SEARCH), max(0, x0 - SEARCH)
            ye, xe = min(h, y0 + WIN + SEARCH), min(w, x0 + WIN + SEARCH)
            region = prev_in[ys:ye, xs:xe].astype(np.float32)
            if region.shape[0] >= WIN and region.shape[1] >= WIN:
                m = cv2.matchTemplate(region, win.astype(np.float32), cv2.TM_CCOEFF_NORMED)
                _, ncc, _, loc = cv2.minMaxLoc(m)
                mx, my = xs + loc[0], ys + loc[1]
                ref = prev_in[my:my + WIN, mx:mx + WIN].astype(np.float32)
                d = float(win.mean() - ref.mean())
                res = float(np.std((win.astype(np.float32) - ref) - (win.mean() - ref.mean())))
                if ncc >= NCC_T and res <= RES_T:
                    oy, ox = 2 * my, 2 * mx
                    if oy + 2 * WIN <= H2 and ox + 2 * WIN <= W2_:
                        out = prev[oy:oy + 2 * WIN, ox:ox + 2 * WIN] + d
                        if stats is not None: stats["hits"] += 1
        if out is None:
            out = sr_window(win)
            if stats is not None: stats["computed"] += 1
        oy0, ox0 = 2 * y0, 2 * x0
        num[oy0:oy0 + 2 * WIN, ox0:ox0 + 2 * WIN] += W2 * out
        den[oy0:oy0 + 2 * WIN, ox0:ox0 + 2 * WIN] += W2
    return num / np.maximum(den, 1e-6)

if __name__ == "__main__":
    path, N = sys.argv[1], int(sys.argv[2])
    import subprocess
    sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/tools")
    from qmetrics import luma_frames, probe
    w, h, _ = probe(path)
    frames = []
    for i, y in enumerate(luma_frames(path, w, h)):
        if i >= N: break
        frames.append(np.clip(y / 4.0, 0, 255).astype(np.uint8))
    res = {"full_time": 0.0, "cache_time": 0.0, "hits": 0, "computed": 0, "psnr_cache_vs_full": []}
    prev_full = prev_in_c = prev_out_c = None
    for t, f in enumerate(frames):
        t0 = time.time(); full = blend_full(f, full=True)
        res["full_time"] += time.time() - t0
        st = {"hits": 0, "computed": 0}
        t0 = time.time()
        cached = blend_full(f, full=False, prev=prev_out_c, prev_in=prev_in_c, stats=st) if prev_out_c is not None else full
        res["cache_time"] += time.time() - t0
        res["hits"] += st["hits"]; res["computed"] += st["computed"]
        if prev_out_c is not None:
            mse = np.mean((cached - full) ** 2)
            res["psnr_cache_vs_full"].append(10 * np.log10(255 ** 2 / max(mse, 1e-6)))
        prev_out_c, prev_in_c = cached, f
        print(f"frame {t}: full {time.time()-t0:.1f}s", flush=True)
    res["hit_rate"] = round(res["hits"] / max(res["hits"] + res["computed"], 1), 3)
    res["psnr_cache_vs_full_mean"] = round(float(np.mean(res["psnr_cache_vs_full"])), 2) if res["psnr_cache_vs_full"] else None
    res.pop("psnr_cache_vs_full")
    res["full_time"] = round(res["full_time"], 1); res["cache_time"] = round(res["cache_time"], 1)
    print(json.dumps(res))
