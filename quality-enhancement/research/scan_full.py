"""Scan the full video once per second and report the frames with the strongest grid signal (period 8 and 16)."""
import sys, subprocess, json
import numpy as np
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/tools")
from qmetrics import probe, blockiness
path = sys.argv[1]
w, h, _ = probe(path)
fps = 24000 / 1001
frame_bytes = w * h * 3 // 2 * 2
# one frame per second: select every 24th frame, keep timestamps
proc = subprocess.Popen(["ffmpeg", "-v", "error", "-i", path, "-vf", "select=not(mod(n\\,24))", "-fps_mode", "passthrough",
                         "-f", "rawvideo", "-pix_fmt", "yuv420p10le", "-"], stdout=subprocess.PIPE)
rows = []
k = 0
while True:
    buf = proc.stdout.read(frame_bytes)
    if len(buf) < frame_bytes:
        break
    y = np.frombuffer(buf, np.uint16, count=w * h).reshape(h, w).astype(np.float32)
    rows.append((k, blockiness(y, 8), blockiness(y, 16)))
    k += 1
proc.wait()
arr = np.array(rows)
print(json.dumps({"samples": len(rows), "mean8": round(float(arr[:, 1].mean()), 4), "mean16": round(float(arr[:, 2].mean()), 4),
                  "p99_8": round(float(np.percentile(arr[:, 1], 99)), 4), "p99_16": round(float(np.percentile(arr[:, 2], 99)), 4)}))
for col, name in [(1, "period8"), (2, "period16")]:
    idx = np.argsort(-arr[:, col])[:8]
    print(name, "top seconds:", [(int(arr[i, 0]), round(float(arr[i, col]), 3)) for i in idx])
