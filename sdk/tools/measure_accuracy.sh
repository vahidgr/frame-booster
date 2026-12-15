#!/bin/sh
# Measures how closely frame-booster reconstructs frames it did not receive.
#
# The clip is cut to SECONDS, every other frame is dropped to make a half-rate
# input, and the CLI restores the full rate. The restored odd frames are
# compared with the untouched originals. The original (even) frames went
# through the same lossy encode, so their PSNR is the encode-only reference.
#
# usage: sdk/tools/measure_accuracy.sh INPUT_VIDEO [SECONDS] [CLI]
set -eu

input="$1"
seconds="${2:-4}"
cli="${3:-$(dirname "$0")/../build/frame-booster-cli}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

ffmpeg -v error -y -i "$input" -t "$seconds" -c:v ffv1 -an "$work/truth.mkv"
ffmpeg -v error -y -i "$work/truth.mkv" -vf "select=not(mod(n\,2)),setpts=N/12.5/TB" \
    -r 12.5 -c:v ffv1 -an "$work/half.mkv"
"$cli" "$work/half.mkv" "$work/restored.mkv" 1

ffmpeg -v error -i "$work/restored.mkv" -i "$work/truth.mkv" \
    -lavfi "[0:v]format=yuv420p[a];[1:v]format=yuv420p[b];[a][b]psnr=stats_file=$work/psnr.log" \
    -f null -

python3 - "$work/psnr.log" <<'PY'
import re, sys
interpolated, original = [], []
for line in open(sys.argv[1]):
    m = re.search(r'n:(\d+) .*psnr_y:([\d.inf]+)', line)
    if not m:
        continue
    # psnr numbers frames from 1, so even n is an odd frame index: an interpolated frame.
    value = 100.0 if m.group(2) == 'inf' else float(m.group(2))
    (interpolated if int(m.group(1)) % 2 == 0 else original).append(value)
mean = lambda values: sum(values) / len(values) if values else float('nan')
print(f"interpolated frames: {len(interpolated):3d}  mean PSNR-Y {mean(interpolated):6.2f} dB  min {min(interpolated):6.2f} dB")
print(f"original frames:     {len(original):3d}  mean PSNR-Y {mean(original):6.2f} dB  (encode-only reference)")
PY
