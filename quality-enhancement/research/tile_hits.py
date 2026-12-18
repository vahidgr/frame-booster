"""How often does a tile repeat from the previous frame, shifted by a few pixels with a small brightness change?
Research measurement (numpy/OpenCV). For each 128x128 tile of frame t, search frame t-1 within +-R pixels for the best
normalised cross-correlation (NCC). A tile is a hit when NCC >= threshold; the residual after a constant brightness
correction is reported for hits."""
import sys, subprocess, json
import numpy as np
import cv2
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/tools")
from qmetrics import luma_frames, probe

PATH = sys.argv[1]
N = int(sys.argv[2]) if len(sys.argv) > 2 else 60
TILE, R = 128, 24
NCC_T = float(sys.argv[3]) if len(sys.argv) > 3 else 0.97
w, h, _ = probe(PATH)
frames = []
for i, y in enumerate(luma_frames(PATH, w, h)):
    if i >= N: break
    frames.append(np.clip(y / 4.0, 0, 255).astype(np.uint8))   # 10-bit reader -> 8-bit levels

tiles_total = hits = 0
res_rms = []
shifts = []
for t in range(1, len(frames)):
    prev, cur = frames[t - 1], frames[t]
    for y0 in range(0, h - TILE + 1, TILE):
        for x0 in range(0, w - TILE + 1, TILE):
            tile = cur[y0:y0 + TILE, x0:x0 + TILE]
            ys, xs = max(0, y0 - R), max(0, x0 - R)
            ye, xe = min(h, y0 + TILE + R), min(w, x0 + TILE + R)
            win = prev[ys:ye, xs:xe]
            if win.shape[0] < TILE or win.shape[1] < TILE:
                continue
            tiles_total += 1
            m = cv2.matchTemplate(win, tile, cv2.TM_CCOEFF_NORMED)
            _, ncc, _, loc = cv2.minMaxLoc(m)
            if ncc >= NCC_T:
                hits += 1
                ref = win[loc[1]:loc[1] + TILE, loc[0]:loc[0] + TILE].astype(np.float32)
                d = tile.astype(np.float32) - ref
                res_rms.append(float(np.sqrt(np.mean((d - d.mean()) ** 2))))
                shifts.append((loc[0] - (x0 - xs), loc[1] - (y0 - ys)))
print(json.dumps({"tiles": tiles_total, "hit_rate": round(hits / max(tiles_total, 1), 3),
                  "ncc_threshold": NCC_T,
                  "residual_rms_after_brightness_correction_median": round(float(np.median(res_rms)), 2) if res_rms else None,
                  "shift_zero_fraction": round(float(np.mean([s == (0, 0) for s in shifts])), 3) if shifts else None}))
