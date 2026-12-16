#!/usr/bin/env python3
"""Turns benchmarks/results.csv and benchmarks/manifest.csv into benchmarks/REPORT.md.

For each frame size: per-method mean, median and spread of PSNR, wins (clips where the method scored highest),
mean difference to the default ensemble on the same clips with a 95% bootstrap interval, and mean time.
Usage: python3 benchmarks/report.py   (needs numpy)"""
import csv, os
from collections import defaultdict
import numpy as np

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
RESULTS = os.path.join(ROOT, "benchmarks", "results.csv")
MANIFEST = os.path.join(ROOT, "benchmarks", "manifest.csv")
OUT = os.path.join(ROOT, "benchmarks", "REPORT.md")
METHODS = ["classical", "learned", "hybrid", "ensemble"]
SIZES = ["720p", "1080p", "1440p", "4k"]
BASELINE = "ensemble"
rng = np.random.default_rng(0)

def bootstrap_ci(values, n=10000):
    values = np.asarray(values, float)
    if len(values) < 2:
        return (float("nan"), float("nan"))
    means = rng.choice(values, size=(n, len(values)), replace=True).mean(axis=1)
    return float(np.percentile(means, 2.5)), float(np.percentile(means, 97.5))

def main():
    manifest = {r["clip"]: r for r in csv.DictReader(open(MANIFEST, newline=""))}
    rows = [r for r in csv.DictReader(open(RESULTS, newline=""))]
    ok = [r for r in rows if r["status"] == "ok"]
    failed = [r for r in rows if r["status"] != "ok"]
    psnr = defaultdict(dict)   # (size, clip) -> {method: psnr}
    secs = defaultdict(lambda: defaultdict(list))
    for r in ok:
        psnr[(r["size"], r["clip"])][r["method"]] = float(r["psnr_mean"])
        secs[r["size"]][r["method"]].append(float(r["seconds"]))
    lines = ["# Benchmark report: football corpus", ""]
    lines += ["Protocol: the even frames of each clip are the input (half the frame rate); the interpolated frames are",
              "scored against the original odd frames, RGB PSNR, higher is better. Each row of `results.csv` is one",
              "method on one clip. Wall-clock time includes the process start-up and the model loads.", ""]
    # Corpus summary
    lines += ["## Corpus", "", "| Size | Clips | Native | Derived | Sources | Frame rates (source) |", "|---|---|---|---|---|---|"]
    for size in SIZES:
        clips = [m for m in manifest.values() if m["size"] == size]
        if not clips:
            lines.append(f"| {size} | 0 | 0 | 0 | — | — |")
            continue
        native = sum(1 for m in clips if m["origin"] == "native")
        derived = len(clips) - native
        srcs = sorted({m["source"] for m in clips})
        fps = sorted({round(float(m["fps"]), 1) for m in clips if m["fps"]})
        lines.append(f"| {size} | {len(clips)} | {native} | {derived} | {', '.join(srcs)} | {', '.join(map(str, fps))} |")
    lines += [""]
    for size in SIZES:
        clips = sorted({c for (s, c) in psnr if s == size})
        if not clips:
            lines += [f"## {size}", "", "No clips were benchmarked at this size.", ""]
            continue
        lines += [f"## {size}", "", f"{len(clips)} clips. Mean PSNR per method, with each method's wins and its difference to the default ensemble on the same clips.", ""]
        lines += ["| Method | Clips | Mean PSNR (dB) | Median | Std | Wins | Mean diff. to ensemble (dB) | 95% CI | Mean time (s) |",
                  "|---|---|---|---|---|---|---|---|---|"]
        wins = defaultdict(int)
        for c in clips:
            scores = psnr[(size, c)]
            if len(scores) == len(METHODS):
                best = max(scores, key=scores.get)
                wins[best] += 1
        for method in METHODS:
            vals = [psnr[(size, c)][method] for c in clips if method in psnr[(size, c)]]
            if not vals:
                lines.append(f"| {method} | 0 | — | — | — | — | — | — | — |")
                continue
            paired = [psnr[(size, c)][method] - psnr[(size, c)][BASELINE] for c in clips
                      if method in psnr[(size, c)] and BASELINE in psnr[(size, c)]]
            diff = f"{np.mean(paired):+.2f}" if paired and method != BASELINE else "—"
            lo, hi = bootstrap_ci(paired) if paired and method != BASELINE else (float("nan"), float("nan"))
            ci = f"[{lo:+.2f}, {hi:+.2f}]" if paired and method != BASELINE else "—"
            t = np.mean(secs[size][method]) if secs[size][method] else float("nan")
            lines.append(f"| {method} | {len(vals)} | {np.mean(vals):.2f} | {np.median(vals):.2f} | {np.std(vals):.2f} | "
                         f"{wins[method]} | {diff} | {ci} | {t:.1f} |")
        lines.append("")
    if failed:
        lines += ["## Failed runs", "", "| Clip | Method | Error |", "|---|---|---|"]
        for r in failed:
            lines.append(f"| {r['clip']} | {r['method']} | {r['error'][:120].replace('|', '/')} |")
        lines.append("")
    lines += ["## Method notes", "",
              "- classical: Metal dense optical flow only. learned: RIFE v4 (half-resolution flow) only.",
              "- hybrid: learned and classical averaged. ensemble: learned, classical and AMT-S averaged (the default).",
              "- A method's 'Wins' counts the clips on which it scored highest among the four.",
              "- 95% CI: bootstrap over clips of the mean paired difference to the ensemble (10,000 resamples).",
              "- 1440p clips are downscaled from the 4K clips, so they share content with the 4K row.",
              "- 4K clips from the same source match share a camera and a game, so they are not independent.", ""]
    with open(OUT, "w") as fh:
        fh.write("\n".join(lines))
    print(f"wrote {OUT}: {len(ok)} scored runs, {len(failed)} failed")

if __name__ == "__main__":
    main()
