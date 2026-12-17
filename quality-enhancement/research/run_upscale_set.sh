#!/bin/sh
# Runs the upscaling benchmark on the set made by make_upscale_set.sh. SR runs are serialised through the GPU lock.
# usage: run_upscale_set.sh SETDIR
set -e
S=$1
R=/Users/air/frame-booster/quality-enhancement/research
PY=/private/tmp/claude-501/work/venv27/bin/python
W=/private/tmp/claude-501/work/swinir
GPU=/private/tmp/claude-501/work/gpu_run.sh
cd "$S"
CLIPS=${2:-ref300 ref420 beach}
for m in $CLIPS; do
  for c in c23 c30; do
    in=c360_${m}_${c}.mkv
    ffmpeg -v error -y -i $in -vf "scale=1280:720:flags=lanczos" -c:v ffv1 lz_x2_${m}_${c}.mkv
    $GPU $PY $R/swinir_upscale.py $in sr_x2_${m}_${c}.mkv $W/swinir_S_x2.pth $W
  done
  if true; then
    in=c480_${m}_c23.mkv
    ffmpeg -v error -y -i $in -vf "scale=1280:720:flags=lanczos" -c:v ffv1 lz_x15_${m}_c23.mkv
    $GPU $PY $R/swinir_upscale.py $in sr960_${m}_c23.mkv $W/swinir_S_x2.pth $W
    ffmpeg -v error -y -i sr960_${m}_c23.mkv -vf "scale=1280:720:flags=lanczos" -c:v ffv1 sr_x15_${m}_c23.mkv
  fi
done
echo "all runs done"
