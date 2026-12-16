"""Prototype classical enhancement steps on the luma of a video (research code, numpy + OpenCV).

Each step works on float32 luma in 10-bit code values. The experiment harness scores a step against the
clean reference on the first N frames.
"""
import sys, subprocess, json
import numpy as np
import cv2
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/tools")
from qmetrics import psnr, ssim, sharpness, blockiness, luma_frames, probe

def deblock(y, period=8, alpha=0.0, beta=0.0, tc_scale=1.0):
    """HEVC-style normal filter across 8-pixel grid edges, with thresholds set from the image itself.

    alpha, beta, tc are set from the typical step at the grid (proxy for the quantiser): thresholds are
    multiples of the median inside-block step. Only pixels across grid edges are changed.
    """
    out = y.copy()
    h, w = y.shape
    inner_x = np.abs(np.diff(y, axis=1))
    cols = np.arange(inner_x.shape[1])
    q = np.median(inner_x[:, cols % period != period - 1]) + 1e-3
    a = alpha if alpha > 0 else 4.0 * q
    b = beta if beta > 0 else 2.0 * q
    tc = tc_scale * q
    # vertical edges: between column x-1 (p) and x (q), x multiple of period
    for x in range(period, w - 1, period):
        p1, p0, q0, q1 = y[:, x - 2], y[:, x - 1], y[:, x], y[:, x + 1]
        mask = (np.abs(p0 - q0) < a) & (np.abs(p1 - p0) < b) & (np.abs(q1 - q0) < b)
        d = np.clip((4 * (q0 - p0) + (p1 - q1) + 4) / 8.0, -tc, tc)
        out[:, x - 1] = np.where(mask, p0 + d, p0)
        out[:, x] = np.where(mask, q0 - d, q0)
    for yy in range(period, h - 1, period):
        p1, p0, q0, q1 = y[yy - 2], y[yy - 1], y[yy], y[yy + 1]
        mask = (np.abs(p0 - q0) < a) & (np.abs(p1 - p0) < b) & (np.abs(q1 - q0) < b)
        d = np.clip((4 * (q0 - p0) + (p1 - q1) + 4) / 8.0, -tc, tc)
        out[yy - 1] = np.where(mask, p0 + d, p0)
        out[yy] = np.where(mask, q0 - d, q0)
    return out

def temporal_mc(frames, t, radius=1, block=8, search=6, h=6.0):
    """Motion-compensated weighted average of frame t with its neighbours (Farneback flow, SAD weights)."""
    ref = frames[t]
    acc = ref.copy()
    wsum = np.ones_like(ref)
    base8 = np.clip(ref / 4.0, 0, 255).astype(np.uint8)
    for k in [t - radius, t + radius]:
        if k < 0 or k >= len(frames):
            continue
        other = frames[k]
        flow = cv2.calcOpticalFlowFarneback(base8, np.clip(other / 4.0, 0, 255).astype(np.uint8), None,
                                            0.5, 3, 15, 3, 5, 1.2, 0)
        hh, ww = ref.shape
        gx, gy = np.meshgrid(np.arange(ww, dtype=np.float32), np.arange(hh, dtype=np.float32))
        warped = cv2.remap(other, gx + flow[..., 0], gy + flow[..., 1], cv2.INTER_LINEAR,
                           borderMode=cv2.BORDER_REPLICATE)
        # per-pixel weight from the matching error; large mismatch = occlusion or motion error
        err = np.abs(warped - ref)
        wgt = np.exp(-err / h)
        acc += wgt * warped
        wsum += wgt
    return acc / wsum

def sharpen(y, amount=0.5, sigma=1.0):
    """Unsharp mask (baseline sharpening)."""
    blur = cv2.GaussianBlur(y, (0, 0), sigma)
    return y + amount * (y - blur)

def run(name, fn, bad, clean, n):
    scores = []
    for i in range(n):
        out = fn(i)
        scores.append((psnr(out, clean[i]), ssim(out, clean[i]), sharpness(out), blockiness(out)))
    s = np.mean(scores, axis=0)
    print(json.dumps({"step": name, "psnr": round(s[0], 3), "ssim": round(s[1], 5),
                      "sharpness": round(s[2], 2), "blockiness": round(s[3], 4)}), flush=True)

if __name__ == "__main__":
    bad_path = "/Users/air/frame-booster/quality-enhancement/data/bad/test_A_crf39.mkv"
    clean_path = "/Users/air/frame-booster/quality-enhancement/data/clean/clean_A_12s.mkv"
    w, h, _ = probe(bad_path)
    N = int(sys.argv[1]) if len(sys.argv) > 1 else 30
    bad = []
    clean = []
    gb, gc = luma_frames(bad_path, w, h), luma_frames(clean_path, w, h)
    for i in range(N + 1):
        bad.append(next(gb))
        clean.append(next(gc))
    run("baseline (encoded)", lambda i: bad[i], bad, clean, N)
    run("deblock", lambda i: deblock(bad[i]), bad, clean, N)
    run("temporal MC", lambda i: temporal_mc(bad, i), bad, clean, N)
    run("temporal MC + deblock", lambda i: deblock(temporal_mc(bad, i)), bad, clean, N)
    run("unsharp 0.5", lambda i: sharpen(bad[i], 0.5), bad, clean, N)
    run("deblock + temporal + unsharp 0.5", lambda i: sharpen(deblock(temporal_mc(bad, i)), 0.5), bad, clean, N)
    run("clean (reference itself)", lambda i: clean[i], bad, clean, N)
