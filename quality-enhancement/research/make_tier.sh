#!/bin/sh
# Builds a bitrate-matched input tier. usage: make_tier.sh CODEC TARGET_CRF PREFIX
#   CODEC: x264 | x265.  Target = the 360p input encoded with CODEC at TARGET_CRF, per clip.
#   480p and 576p inputs get the CRF (searched over a range) whose size is closest to that target.
set -e
CODEC=$1; TCRF=$2; PFX=$3
SET=/Users/air/frame-booster/quality-enhancement/data/upscale_set
OUT=$SET/eq; TMP=/private/tmp/claude-501/work/enhance-build/tiertmp
mkdir -p $OUT $TMP
if [ "$CODEC" = "x264" ]; then ENC="-c:v libx264 -preset medium -pix_fmt yuv420p -x264-params log-level=error"; CRFS="23 25 27 29 31 33 35 37 39 41"
else ENC="-c:v libx265 -preset medium -pix_fmt yuv420p -x265-params log-level=error"; CRFS="19 21 23 25 27 29 31 33 35 37"; fi
for m in ref300 ref420 beach; do
  ffmpeg -v error -y -i $SET/m_$m.mkv -vf "scale=640:360:flags=lanczos" $ENC -crf $TCRF $TMP/tgt.mkv
  tb=$(stat -f %z $TMP/tgt.mkv)
  for src in 360 480 576; do
    case $src in 360) w=640; h=360;; 480) w=854; h=480;; 576) w=1024; h=576;; esac
    if [ "$src" = "360" ]; then cp $TMP/tgt.mkv $OUT/${PFX}_360_${m}.mkv; echo "$PFX $m src=360 crf=$TCRF kbps=$(( tb * 8 / 4 / 1000 )) target_kbps=$(( tb * 8 / 4 / 1000 ))"; continue; fi
    best=""; bd=999999999999
    for crf in $CRFS; do
      ffmpeg -v error -y -i $SET/m_$m.mkv -vf "scale=$w:$h:flags=lanczos" $ENC -crf $crf $TMP/t.mkv
      b=$(stat -f %z $TMP/t.mkv); d=$(( b > tb ? b - tb : tb - b ))
      if [ $d -lt $bd ]; then bd=$d; best=$crf; bs=$b; fi
    done
    ffmpeg -v error -y -i $SET/m_$m.mkv -vf "scale=$w:$h:flags=lanczos" $ENC -crf $best $OUT/${PFX}_${src}_${m}.mkv
    echo "$PFX $m src=$src crf=$best kbps=$(( bs * 8 / 4 / 1000 )) target_kbps=$(( tb * 8 / 4 / 1000 ))"
  done
done
