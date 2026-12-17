#!/bin/sh
# Screening run: x2 (360p to 720p), CRF 23, first N frames of each clip. SR runs are serialised through the GPU lock.
# usage: screen.sh OUTDIR N "sr1 sr2 ..." "pre1 pre2 ..."
set -e
OUT=$1; N=$2; SRS=$3; PRES=$4
SET=/Users/air/frame-booster/quality-enhancement/data/upscale_set
R=/Users/air/frame-booster/quality-enhancement/research
PY=/private/tmp/claude-501/work/venv27/bin/python
GPU=/private/tmp/claude-501/work/gpu_run.sh
mkdir -p "$OUT"; cd "$OUT"
for m in ref300 ref420 beach; do
  ffmpeg -v error -y -i $SET/m_$m.mkv -frames:v $N -c:v ffv1 mast_$m.mkv
  ffmpeg -v error -y -i $SET/c360_${m}_c23.mkv -frames:v $N -vf "scale=1280:720:flags=lanczos" -c:v ffv1 lanczos__$m.mkv
  for pre in $PRES; do for sr in $SRS; do
    $GPU $PY $R/sr_pipeline.py $SET/c360_${m}_c23.mkv ${sr}__${pre}__$m.mkv --sr $sr --pre $pre --frames $N
  done; done
done
echo "screen done" > done.txt
