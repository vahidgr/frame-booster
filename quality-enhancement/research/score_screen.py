"""Scores a screening directory. Files: <method>__<pre>__<clip>.mkv and lanczos__<clip>.mkv, masters mast_<clip>.mkv.
usage: score_screen.py DIR [--out results.csv]   Writes DIR/results.csv (sorted by mean VMAF)."""
import csv, glob, json, os, subprocess, sys
import numpy as np
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/tools")
import qmetrics
from qmetrics import probe

DIR = sys.argv[1]
os.chdir(DIR)

def metrics(out, master):
    w, h, _ = probe(out)
    gd = qmetrics.luma_frames(out, w, h)
    gr = qmetrics.luma_frames(master, w, h)
    acc = np.zeros(4); n = 0
    for d in gd:
        r = next(gr)
        acc += [qmetrics.psnr(d, r), qmetrics.ssim(d, r), qmetrics.blockiness(d), qmetrics.sharpness(d)]
        n += 1
    return acc / n

def vmaf(out, master):
    log = os.path.join(DIR, "vmaf_tmp.json")
    subprocess.run(["ffmpeg", "-hide_banner", "-i", out, "-i", master, "-lavfi",
                    f"[0:v][1:v]libvmaf=log_fmt=json:log_path={log}", "-f", "null", "-"],
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
    return json.load(open(log))["pooled_metrics"]["vmaf"]["mean"]

rows = []
for f in sorted(glob.glob("*__*__*.mkv") + glob.glob("lanczos__*.mkv")):
    stem = f[:-4]
    parts = stem.split("__")
    if len(parts) == 3:
        method, pre, clip = parts
    else:
        method, clip = parts; pre = "none"
    master = f"mast_{clip}.mkv"
    p, s, b, sh = metrics(f, master)
    v = vmaf(f, master)
    rows.append([method, pre, clip, round(p, 3), round(s, 5), round(b, 4), round(sh, 2), round(v, 3)])
    print(rows[-1], flush=True)

# master reference values
ref = {}
for m in sorted(glob.glob("mast_*.mkv")):
    _, _, b, sh = metrics(m, m)
    ref[m] = (round(b, 4), round(sh, 2))
with open("results.csv", "w", newline="") as fh:
    wr = csv.writer(fh)
    wr.writerow(["method", "pre", "clip", "psnr", "ssim", "blockiness", "sharpness", "vmaf"])
    wr.writerows(sorted(rows, key=lambda r: -r[-1]))
print("master blockiness/sharpness:", ref)
print("wrote results.csv")
