#!/usr/bin/env python3
"""Runs every method on every clip in benchmarks/manifest.csv and appends one row per run to
benchmarks/results.csv. Finished (clip, method) pairs are skipped, so an interrupted run resumes.

Protocol: the even frames of each clip are the input (half the frame rate); the interpolated frames are
scored against the odd frames of the original clip (RGB PSNR, sdk/tools/eval_rgb.py).
Usage: PYTHON=<python with numpy> python3 benchmarks/run_corpus.py [--size 720p|1080p|1440p|4k] [--limit N]
Run it alone: it is heavy (one model at a time, several GB of memory at 4K).
"""
import csv, os, re, subprocess, sys, time

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
CLI = os.path.join(ROOT, "sdk", "build", "frame-booster-cli")
EVAL = os.path.join(ROOT, "sdk", "tools", "eval_rgb.py")
MANIFEST = os.path.join(ROOT, "benchmarks", "manifest.csv")
RESULTS = os.path.join(ROOT, "benchmarks", "results.csv")
WORK = os.path.join(ROOT, "benchmarks", ".work")
PYTHON = os.environ.get("PYTHON", sys.executable)
METHODS = ["classical", "learned", "hybrid", "ensemble"]
FIELDS = ["clip", "size", "origin", "source_fps", "method", "ran_as", "seconds", "psnr_mean", "psnr_min", "status", "error"]

def arg(name):
    return sys.argv[sys.argv.index(name) + 1] if name in sys.argv else None

def clip_path(row):
    """Corpus file for a manifest row: native clips live under footage/corpus/<size>/, derived ones under 1440p_derived/."""
    base = os.path.join(ROOT, "benchmarks", "footage", "corpus")
    if row["size"] == "1440p":
        return os.path.join(base, "1440p_derived", row["clip"] + ".mp4")
    return os.path.join(base, row["size"], row["clip"] + ".mp4")

def done_pairs():
    if not os.path.exists(RESULTS):
        return set()
    with open(RESULTS, newline="") as fh:
        return {(r["clip"], r["method"]) for r in csv.DictReader(fh) if r["status"] == "ok"}

def run_one(clip, src, method):
    os.makedirs(WORK, exist_ok=True)
    half = os.path.join(WORK, clip + "_half.mkv")
    out = os.path.join(WORK, clip + "_" + method + ".mkv")
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", src, "-vf", "select=not(mod(n\\,2))",
                    "-fps_mode", "passthrough", "-c:v", "ffv1", "-pix_fmt", "rgb24", half], check=True)
    start = time.time()
    try:
        cli = subprocess.run([CLI, "--" + method, half, out, "1"], capture_output=True, text=True)
        seconds = time.time() - start
        if cli.returncode != 0:
            return dict(status="failed", error=cli.stderr.strip()[-200:], seconds=round(seconds, 2))
        ran_as = (re.findall(r"\((\w+)\)\s*$", cli.stdout, re.M) or [""])[-1]
        score = subprocess.run([PYTHON, EVAL, out, src], capture_output=True, text=True)
        m = re.search(r"mean PSNR-RGB\s+([\d.]+) dB\s+min\s+([\d.]+) dB", score.stdout)
        if not m:
            return dict(status="failed", error=("score: " + score.stderr.strip())[-200:], seconds=round(seconds, 2), ran_as=ran_as)
        return dict(status="ok", ran_as=ran_as, seconds=round(seconds, 2), psnr_mean=m.group(1), psnr_min=m.group(2), error="")
    finally:
        for f in (half, out):
            if os.path.exists(f):
                os.remove(f)

def main():
    rows = list(csv.DictReader(open(MANIFEST, newline="")))
    if arg("--size"):
        rows = [r for r in rows if r["size"] == arg("--size")]
    if arg("--limit"):
        rows = rows[: int(arg("--limit"))]
    finished = done_pairs()
    new_file = not os.path.exists(RESULTS)
    with open(RESULTS, "a", newline="") as fh:
        writer = csv.DictWriter(fh, fieldnames=FIELDS)
        if new_file:
            writer.writeheader()
        for i, row in enumerate(rows, 1):
            src = clip_path(row)
            if not os.path.exists(src):
                print(f"[{i}/{len(rows)}] missing {src}", flush=True)
                continue
            for method in METHODS:
                if (row["clip"], method) in finished:
                    continue
                res = run_one(row["clip"], src, method)
                line = dict(clip=row["clip"], size=row["size"], origin=row["origin"], source_fps=row["fps"],
                            method=method, ran_as=res.get("ran_as", ""), seconds=res.get("seconds", ""),
                            psnr_mean=res.get("psnr_mean", ""), psnr_min=res.get("psnr_min", ""),
                            status=res["status"], error=res.get("error", ""))
                writer.writerow(line)
                fh.flush()
                print(f"[{i}/{len(rows)}] {row['clip']} {method}: {res['status']} "
                      f"{res.get('psnr_mean', '')} dB in {res.get('seconds', '')} s", flush=True)

if __name__ == "__main__":
    main()
