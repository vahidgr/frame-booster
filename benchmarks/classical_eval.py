#!/usr/bin/env python3
"""Scores the classical method on a fixed clip set with the lossless protocol.

Sets: "six" (default) is the fixed six-clip research set: three 720p Mixkit clips, one 1080p, one 1440p (derived
from 4K) and one 4K clip. "football" is the four held-out clips in benchmarks/footage/football_*.mp4, sorted.
The sets are fixed so experiments stay comparable. Input = even frames, score = RGB PSNR of the odd frames against
the original. Output is lossless (FFV1), so the score measures the synthesis; the H.264 encoder adds error that is
not part of the method. Environment variables are passed through to the SDK, so an experiment is just an env setting.
Each clip's CLI wall time in seconds (the CLI run only, not the scoring) is stored as "seconds".
--reference PATH compares the run with a frozen reference: a JSON object with "clips" (and "mean"), as written by
--json, or a JSON list of {clip, psnr}. It prints the per-clip difference (run minus reference) and the mean.
Usage: PYTHON=<python with numpy> python3 benchmarks/classical_eval.py [--set six|football] [--method classical]
       [--json out.json] [--reference ref.json]
"""
import glob, json, os, re, subprocess, sys, time
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
CLI = os.path.join(ROOT, "sdk", "build", "frame-booster-cli")
EVAL = os.path.join(ROOT, "sdk", "tools", "eval_rgb.py")
WORK = os.path.join(ROOT, "benchmarks", ".work", "classical_set")
PYTHON = os.environ.get("PYTHON", sys.executable)
CORPUS = os.path.join(ROOT, "benchmarks", "footage", "corpus")
FOOTBALL = os.path.join(ROOT, "benchmarks", "footage")
SET = [
    ("720p", "mixkit_720p_aerial_overhead_view_of_a_small_soccer_court_35934"),
    ("720p", "mixkit_720p_father_and_son_enjoying_football_6237"),
    ("720p", "mixkit_720p_throw_in_in_a_semi_professional_soccer_game_43498"),
    ("1080p", None),  # first 1080p clip of the manifest
    ("1440p", None),  # first 1440p (derived from 4K) clip of the manifest
    ("4k", None),     # first 4K clip of the manifest
]

def option(name, default=None):
    return sys.argv[sys.argv.index(name) + 1] if name in sys.argv else default

def clips(set_name):
    if set_name == "football":
        out = []
        for src in sorted(glob.glob(os.path.join(FOOTBALL, "football_*.mp4"))):
            clip = os.path.splitext(os.path.basename(src))[0]
            out.append((clip.split("_")[1], clip, src))
        return out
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

def load_reference(path):
    data = json.load(open(path))
    if isinstance(data, dict):
        entries = data["clips"]
        ref_mean = data.get("mean")
    else:
        entries = data
        ref_mean = None
    ref = {e["clip"]: e["psnr"] for e in entries}
    if ref_mean is None:
        ref_mean = round(sum(ref.values()) / len(ref), 3)
    return ref, ref_mean

def main():
    method = option("--method", "classical")
    if method != "classical":
        sys.exit("--method accepts only classical")
    set_name = option("--set", "six")
    if set_name not in ("six", "football"):
        sys.exit("--set must be six or football")
    ref, ref_mean = load_reference(option("--reference")) if "--reference" in sys.argv else (None, None)
    results = []
    for size, clip, src in clips(set_name):
        half = half_of(src, clip)
        out = os.path.join(WORK, clip + "_" + method + "_out.mkv")
        # --lossless: score the synthesis itself, not the H.264 encoder (CRF 18 costs about 1-4 dB here).
        t0 = time.monotonic()
        cli = subprocess.run([CLI, "--" + method, "--lossless", half, out, "1"], capture_output=True, text=True)
        seconds = round(time.monotonic() - t0, 2)
        if cli.returncode != 0:
            results.append(dict(size=size, clip=clip, error=cli.stderr[-200:], seconds=seconds))
            continue
        score = subprocess.run([PYTHON, EVAL, out, src], capture_output=True, text=True).stdout
        m = re.search(r"mean PSNR-RGB\s+([\d.]+) dB", score)
        results.append(dict(size=size, clip=clip, psnr=float(m.group(1)), seconds=seconds))
        os.remove(out)
    ok = [r["psnr"] for r in results if "psnr" in r]
    summary = dict(method=method, mean=round(sum(ok) / len(ok), 3) if ok else None,
                   env={k: v for k, v in os.environ.items() if k.startswith("FB_")}, clips=results)
    for r in results:
        line = f"{r['size']:>5} {r['clip'][:60]:60s} " + (f"{r['psnr']:6.2f} dB" if "psnr" in r else "FAILED")
        line += f"  {r['seconds']:8.2f} s"
        if ref is not None and "psnr" in r:
            line += f"  diff {r['psnr'] - ref[r['clip']]:+.2f} dB" if r["clip"] in ref else "  diff n/a (clip not in reference)"
        print(line)
    print(f"mean over {len(ok)} clips: {summary['mean']} dB  env={summary['env']}")
    if ref is not None and summary["mean"] is not None:
        print(f"reference mean {ref_mean} dB  diff {summary['mean'] - ref_mean:+.3f} dB")
    if "--json" in sys.argv:
        json.dump(summary, open(option("--json"), "w"), indent=1)

if __name__ == "__main__":
    main()
