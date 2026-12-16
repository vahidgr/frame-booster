#!/usr/bin/env python3
"""Scores the classical method (or any CLI method) on the fixed six-clip research set.

The set is fixed so experiments stay comparable: three 720p Mixkit clips, one 1080p, one 1440p (derived
from 4K) and one 4K clip. Input = even frames, score = RGB PSNR of the odd frames against the original.
Output is lossless (FFV1), so the score measures the synthesis; the H.264 encoder adds error that is not
part of the method. Environment variables are passed through to the SDK, so an experiment is just an env setting.
Usage: PYTHON=<python with numpy> python3 benchmarks/classical_eval.py [--method classical] [--json out.json]
"""
import json, os, re, subprocess, sys
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
CLI = os.path.join(ROOT, "sdk", "build", "frame-booster-cli")
EVAL = os.path.join(ROOT, "sdk", "tools", "eval_rgb.py")
WORK = os.path.join(ROOT, "benchmarks", ".work", "classical_set")
PYTHON = os.environ.get("PYTHON", sys.executable)
CORPUS = os.path.join(ROOT, "benchmarks", "footage", "corpus")
SET = [
    ("720p", "mixkit_720p_aerial_overhead_view_of_a_small_soccer_court_35934"),
    ("720p", "mixkit_720p_father_and_son_enjoying_football_6237"),
    ("720p", "mixkit_720p_throw_in_in_a_semi_professional_soccer_game_43498"),
    ("1080p", None),  # first 1080p clip of the manifest
    ("1440p", None),  # first 1440p (derived from 4K) clip of the manifest
    ("4k", None),     # first 4K clip of the manifest
]

def clips():
    import csv
    rows = list(csv.DictReader(open(os.path.join(ROOT, "benchmarks", "manifest.csv"), newline="")))
    out = []
    for size, clip in SET:
        if clip is None:
            clip = next(r["clip"] for r in rows if r["size"] == size and (r["origin"] == "native" or size == "1440p"))
        folder = "1440p_derived" if size == "1440p" else size
        out.append((size, clip, os.path.join(CORPUS, folder, clip + ".mp4")))
    return out

def half_of(src, clip):
    os.makedirs(WORK, exist_ok=True)
    half = os.path.join(WORK, clip + "_half.mkv")
    if not os.path.exists(half):
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", src, "-vf", "select=not(mod(n\\,2))",
                        "-fps_mode", "passthrough", "-c:v", "ffv1", "-pix_fmt", "rgb24", half], check=True)
    return half

def main():
    method = sys.argv[sys.argv.index("--method") + 1] if "--method" in sys.argv else "classical"
    results = []
    for size, clip, src in clips():
        half = half_of(src, clip)
        out = os.path.join(WORK, clip + "_" + method + "_out.mkv")
        # --lossless: score the synthesis itself, not the H.264 encoder (CRF 18 costs about 1-4 dB here).
        cli = subprocess.run([CLI, "--" + method, "--lossless", half, out, "1"], capture_output=True, text=True)
        if cli.returncode != 0:
            results.append(dict(size=size, clip=clip, error=cli.stderr[-200:]))
            continue
        score = subprocess.run([PYTHON, EVAL, out, src], capture_output=True, text=True).stdout
        m = re.search(r"mean PSNR-RGB\s+([\d.]+) dB", score)
        results.append(dict(size=size, clip=clip, psnr=float(m.group(1))))
        os.remove(out)
    ok = [r["psnr"] for r in results if "psnr" in r]
    summary = dict(method=method, mean=round(sum(ok) / len(ok), 3) if ok else None,
                   env={k: v for k, v in os.environ.items() if k.startswith("FB_")}, clips=results)
    for r in results:
        print(f"{r['size']:>5} {r['clip'][:60]:60s} " + (f"{r['psnr']:6.2f} dB" if "psnr" in r else "FAILED"))
    print(f"mean over {len(ok)} clips: {summary['mean']} dB  env={summary['env']}")
    if "--json" in sys.argv:
        json.dump(summary, open(sys.argv[sys.argv.index("--json") + 1], "w"), indent=1)

if __name__ == "__main__":
    main()
