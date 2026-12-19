#!/bin/sh
# Export-cost benchmark (single-threaded), as recorded in bench_output.txt.
# usage: bench_run.sh BENCH_BINARY INPUT MAX_FRAMES OUTPUT_FILE
# Off and on runs are interleaved, each a separate process, so every line reads run=0 (the index is per process).
# The first run of each setting is the warm-up.
BIN=$1; IN=$2; N=$3; OUT=$4
{
  echo "# Export cost, single-threaded, input $IN, $N frames per run (probe/bench_export.c, run by probe/bench_run.sh)."
  echo "# Off and on runs interleaved; the first run of each setting is the warm-up and is excluded by bench_summary.py."
  echo "# machine: $(uname -sm), $(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo unknown CPU), $(sysctl -n hw.ncpu) logical CPUs, $(sysctl -n hw.memsize | awk '{print $1/1073741824 " GiB"}') RAM"
  echo "# library: patched FFmpeg 9.0.2 at commit 2cf0c40 (build23.log, patch series 0001-0011)"
  echo "# date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  $BIN "$IN" "$N" 0 1
  $BIN "$IN" "$N" 1 1
  for i in 1 2 3 4 5; do
    $BIN "$IN" "$N" 0 1
    $BIN "$IN" "$N" 1 1
  done
} > "$OUT"
