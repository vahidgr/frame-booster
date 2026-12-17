#!/bin/sh
# Builds the upscaling test set: 720p masters (4 s, 23.976 fps), coded inputs at 360p (x2) and 480p (x1.5).
# usage: make_upscale_set.sh OUTDIR
set -e
OUT=$1
REF=/Users/air/frame-booster/quality-enhancement/data/ref720
CORP=/Users/air/frame-booster/benchmarks/footage/corpus/1080p/commons_1080p_File_2021_08_29_FIFA_Beach_Soccer_World_Cup_Match_31_Switzer.mp4
mkdir -p "$OUT"
cd "$OUT"
FPS="fps=24000/1001"
# masters (native 720p)
ffmpeg -v error -y -ss 0 -i $REF/ref720_t300.mkv -t 4 -vf "$FPS,format=yuv420p" -c:v ffv1 m_ref300.mkv
ffmpeg -v error -y -ss 0 -i $REF/ref720_t420.mkv -t 4 -vf "$FPS,format=yuv420p" -c:v ffv1 m_ref420.mkv
ffmpeg -v error -y -ss 0 -i "$CORP" -t 4 -vf "$FPS,scale=1280:720:flags=lanczos,format=yuv420p" -c:v ffv1 m_beach.mkv
for m in ref300 ref420 beach; do
  # x2 input: 360p, x1.5 input: 480p (854x480), both from the master, x264 encoded
  ffmpeg -v error -y -i m_$m.mkv -vf "scale=640:360:flags=lanczos" -c:v libx264 -preset medium -crf 23 -pix_fmt yuv420p -x264-params log-level=error c360_${m}_c23.mkv
  ffmpeg -v error -y -i m_$m.mkv -vf "scale=640:360:flags=lanczos" -c:v libx264 -preset medium -crf 30 -pix_fmt yuv420p -x264-params log-level=error c360_${m}_c30.mkv
  ffmpeg -v error -y -i m_$m.mkv -vf "scale=854:480:flags=lanczos" -c:v libx264 -preset medium -crf 23 -pix_fmt yuv420p -x264-params log-level=error c480_${m}_c23.mkv
done
ls -la | awk '{print $5, $9}'
