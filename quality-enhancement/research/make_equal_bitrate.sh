#!/bin/sh
# For each clip and scale input (360, 480, 576), pick the x264 CRF whose bitrate is closest to the 360p CRF 23 input.
# Writes eq_<src>_<clip>.mkv and prints the chosen CRF and bitrate. Equal coded bytes per second across scales.
set -e
SET=/Users/air/frame-booster/quality-enhancement/data/upscale_set
OUT=$SET/eq
mkdir -p $OUT
TMP=/private/tmp/claude-501/work/enhance-build/eqtmp
mkdir -p $TMP
for m in ref300 ref420 beach; do
  target_bytes=$(stat -f %z $SET/c360_${m}_c23.mkv)
  for src in 360 480 576; do
    case $src in 360) w=640; h=360;; 480) w=854; h=480;; 576) w=1024; h=576;; esac
    best=""; bestdiff=999999999
    for crf in 23 25 27 29 31 33 35; do
      ffmpeg -v error -y -i $SET/m_$m.mkv -vf "scale=$w:$h:flags=lanczos" -c:v libx264 -preset medium -crf $crf -pix_fmt yuv420p -x264-params log-level=error $TMP/t.mkv
      b=$(stat -f %z $TMP/t.mkv)
      d=$(( b > target_bytes ? b - target_bytes : target_bytes - b ))
      if [ $d -lt $bestdiff ]; then bestdiff=$d; best=$crf; bestsize=$b; fi
    done
    ffmpeg -v error -y -i $SET/m_$m.mkv -vf "scale=$w:$h:flags=lanczos" -c:v libx264 -preset medium -crf $best -pix_fmt yuv420p -x264-params log-level=error $OUT/eq_${src}_${m}.mkv
    echo "$m src=$src crf=$best kbps=$(( bestsize * 8 / 4 / 1000 )) target_kbps=$(( target_bytes * 8 / 4 / 1000 ))"
  done
done
