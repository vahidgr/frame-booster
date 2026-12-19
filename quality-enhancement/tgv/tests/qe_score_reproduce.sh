#!/bin/sh
# Milestone 5 check: the C++ scorer reproduces the recorded Python scores of the R1 V0 variants (ROADMAPS section 9).
# The variants and pristine sources are the gate work files (R1_WORK, default below; not in the repository).
# usage: qe_score_reproduce.sh OUTPUT_DIR
# The scorer is built with -ffp-contract=off (see build_tests.sh): the float32 statistics must not be fused by the compiler.
set -e
OUT=${1:-"${TMPDIR:-/tmp}"}
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=${R1_WORK:-/private/tmp/claude-501/work/gate}
TMPD=$(mktemp -d "${TMPDIR:-/tmp}/qe_reproduce.XXXXXX")
trap 'rm -rf "$TMPD"' EXIT
c++ -std=c++17 -O2 -ffp-contract=off -Wall -Wextra -o "$OUT/qe_score_check" "$HERE/qe_score_check.cpp" "$HERE/../src/qe_score.cpp"
FAILED=0
run() {  # name variant_mkv pristine_yuv frames fps expected_json
  ffmpeg -v error -y -i "$2" -frames:v "$4" -f rawvideo -pix_fmt yuv420p10le "$TMPD/$1.yuv"
  echo "== $1"
  if "$OUT/qe_score_check" "$TMPD/$1.yuv" "$3" 1280 720 "$4" "$5" "$6" > "$TMPD/$1.txt"; then
    tail -1 "$TMPD/$1.txt"
  else
    FAILED=1
    cat "$TMPD/$1.txt"
  fi
}
run sweep_A "$WORK/sweep/A_v0_none.mkv" "$WORK/PA.yuv" 24 24000/1001 "$HERE/expected/r1_v0_sweep_A.json"
run full_A "$WORK/full/A_v0_none.mkv" "$WORK/PA.yuv" 96 24000/1001 "$HERE/expected/r1_v0_full_A.json"
run full_B "$WORK/full/B_v0_none.mkv" "$WORK/PB.yuv" 100 25 "$HERE/expected/r1_v0_full_B.json"
run full_C "$WORK/full/C_v0_none.mkv" "$WORK/PC.yuv" 100 25 "$HERE/expected/r1_v0_full_C.json"
exit $FAILED
