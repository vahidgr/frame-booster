"""Scores every upscaled output in a set against its 720p master: PSNR, SSIM, blockiness, sharpness, VMAF.
usage: score_set.py SETDIR   -> writes SETDIR/results.csv and prints it."""
import csv, glob, json, os, subprocess, sys
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/tools")
from qmetrics import probe
import qmetrics

SET = sys.argv[1]
MASTER = {"ref300": "m_ref300.mkv", "ref420": "m_ref420.mkv", "beach": "m_beach.mkv"}

def score(out, master):
    w, h, _ = probe(out)
    import numpy as np
    gd = qmetrics.luma_frames(out, w, h)
    gr = qmetrics.luma_frames(master, w, h)
    acc = np.zeros(4); n = 0
    for d in gd:
        r = next(gr)
        acc += [qmetrics.psnr(d, r), qmetrics.ssim(d, r), qmetrics.blockiness(d), qmetrics.sharpness(d)]
        n += 1
    return acc / n

def vmaf(out, master):
    log = os.path.join(SET, "vmaf_tmp.json")
    subprocess.run(["ffmpeg", "-hide_banner", "-i", out, "-i", master, "-lavfi",
                    f"[0:v][1:v]libvmaf=log_fmt=json:log_path={log}", "-f", "null", "-"],
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
    return json.load(open(log))["pooled_metrics"]["vmaf"]["mean"]

rows = []
os.chdir(SET)
for out in sorted(glob.glob("lz_x2_*.mkv") + glob.glob("sr_x2_*.mkv") + glob.glob("lz_x15_*.mkv") + glob.glob("sr_x15_*.mkv")):
    stem = out[:-4]
    parts = stem.split("_")  # method, scale, clip, crf
    method = "lanczos" if parts[0] == "lz" else "swinir"
    scale = "x2" if parts[1] == "x2" else "x1.5"
    clip, crf = parts[2], parts[3]
    m = MASTER[clip]
    p, s, b, sh = score(out, m)
    v = vmaf(out, m)
    rows.append([clip, scale, crf, method, round(p, 3), round(s, 5), round(b, 4), round(sh, 2), round(v, 3)])
    print(rows[-1], flush=True)
with open("results.csv", "w", newline="") as f:
    wr = csv.writer(f)
    wr.writerow(["clip", "scale", "crf", "method", "psnr", "ssim", "blockiness", "sharpness", "vmaf"])
    wr.writerows(rows)
print("wrote results.csv")
