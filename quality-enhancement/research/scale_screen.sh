#!/bin/sh
# Scale sweep at a fixed super-resolution model and preprocessing. Each output is 720p.
# x2: 360p input -> SR x2 -> 720p.  x1.5: 480p -> SR x2 (960p) -> Lanczos 720p.  x1.25: 576p -> SR x2 (1152p) -> Lanczos 720p.
# usage: scale_screen.sh OUTDIR N SR PRE
set -e
OUT=$1; N=$2; SR=$3; PRE=$4
SET=/Users/air/frame-booster/quality-enhancement/data/upscale_set
R=/Users/air/frame-booster/quality-enhancement/research
PY=/private/tmp/claude-501/work/venv27/bin/python
GPU=/private/tmp/claude-501/work/gpu_run.sh
mkdir -p "$OUT"; cd "$OUT"
for m in ref300 ref420 beach; do
  ffmpeg -v error -y -i $SET/m_$m.mkv -frames:v $N -c:v ffv1 mast_$m.mkv
  for pair in "360:x2" "480:x15" "576:x125"; do
    src=${pair%%:*}; tag=${pair#*:}
    in=$SET/c${src}_${m}_c23.mkv
    [ "$src" = "360" ] && in=$SET/c360_${m}_c23.mkv
    [ "$src" = "480" ] && in=$SET/c480_${m}_c23.mkv
    [ "$src" = "576" ] && in=$SET/c576_${m}_c23.mkv
    $GPU $PY $R/sr_pipeline.py $in sr2_${tag}.tmp.mkv --sr $SR --pre $PRE --frames $N
    if [ "$tag" = "x2" ]; then mv sr2_${tag}.tmp.mkv ${SR}_${tag}__${PRE}__$m.mkv
    else ffmpeg -v error -y -i sr2_${tag}.tmp.mkv -vf "scale=1280:720:flags=lanczos" -c:v ffv1 ${SR}_${tag}__${PRE}__$m.mkv; rm -f sr2_${tag}.tmp.mkv; fi
    ffmpeg -v error -y -i $in -frames:v $N -vf "scale=1280:720:flags=lanczos" -c:v ffv1 lanczos_${tag}__none__$m.mkv
  done
done
echo "scale done" > done.txt
