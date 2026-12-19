"""Summarise bench_output.txt: medians over the non-warm-up runs, the export cost, and the payload bytes per frame.

usage: bench_summary.py BENCH_OUTPUT WIDTH HEIGHT FRAMES_PER_RUN
The first run of each export setting is the warm-up and is excluded. Payload bytes per frame are computed from the
header layout (libavutil/hevc_coding_info.h): 28 + 20 * min_pu + 2 * min_cb + 4 * bs_grid, with min_pu = (W/4)(H/4),
min_cb = (W/8)(H/8) for 8-sample minimum coding blocks, and bs_grid = ((W>>2)+1)((H>>2)+1).
"""
import re
import statistics
import sys

path, W, H, FRAMES = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
runs = {0: [], 1: []}
seen = {0: 0, 1: 0}
for line in open(path):
    m = re.match(r"run=\d+ export=(\d) frames=\d+ seconds=([\d.]+) fps=([\d.]+)", line)
    if not m:
        continue
    e, fps = int(m.group(1)), float(m.group(3))
    frames = int(re.search(r"frames=(\d+)", line).group(1))
    if frames != FRAMES:
        sys.exit("error: a run decoded %d frames, expected %d: %s" % (frames, FRAMES, line.strip()))
    seen[e] += 1
    if seen[e] > 1:                       # the first run of each setting is the warm-up
        runs[e].append(fps)
off, on = statistics.median(runs[0]), statistics.median(runs[1])
ms_off, ms_on = 1000.0 / off, 1000.0 / on
min_pu = (W // 4) * (H // 4)
min_cb = (W // 8) * (H // 8)
bs = ((W >> 2) + 1) * ((H >> 2) + 1)
payload = 28 + 20 * min_pu + 2 * min_cb + 4 * bs
print("runs per setting after warm-up: export off %d, export on %d" % (len(runs[0]), len(runs[1])))
print("median fps: export off %.1f (min %.1f, max %.1f); export on %.1f (min %.1f, max %.1f)"
      % (off, min(runs[0]), max(runs[0]), on, min(runs[1]), max(runs[1])))
print("ratio export on / export off: %.3f (overhead %.1f%%)" % (on / off, 100.0 * (off / on - 1.0)))
print("overhead per frame: %.3f ms (%.3f ms off, %.3f ms on)" % (ms_on - ms_off, ms_off, ms_on))
print("payload bytes per frame at %dx%d: %d (%.2f MB)" % (W, H, payload, payload / 1e6))
