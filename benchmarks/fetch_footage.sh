#!/bin/sh
# Downloads the football source clips and rebuilds the four benchmark clips in benchmarks/footage.
# Each source goes into its own folder; nothing downloaded is executed. Requires curl, ffmpeg, ffprobe.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RAW="$ROOT/benchmarks/.raw"
OUT="$ROOT/benchmarks/footage"
mkdir -p "$RAW" "$OUT"

fetch() {  # fetch NAME URL: download into its own folder and print its real format
  dir="$RAW/$1"; rm -rf "$dir"; mkdir -p "$dir"
  curl -sSfL -o "$dir/source.mp4" "$2"
  ffprobe -v error -select_streams v:0 -show_entries stream=width,height,avg_frame_rate -of csv=p=0 "$dir/source.mp4"
}
echo "720p source:  $(fetch mixkit-43481 'https://assets.mixkit.co/videos/43481/43481-720.mp4')"
echo "1080p source: $(fetch pexels-15448985 'https://videos.pexels.com/video-files/15448985/15448985-hd_1920_1080_60fps.mp4')"
echo "1440p source: $(fetch pexels-11474931 'https://videos.pexels.com/video-files/11474931/11474931-uhd_2560_1440_30fps.mp4')"

# Four 4-second clips. The 4K clip is upscaled from the 1440p source: no native 4K file was found at a
# verified address (the 3840x2160 URL serves the 2560x1440 file).
ffmpeg -v error -y -i "$RAW/mixkit-43481/source.mp4" -t 4 -an -c:v libx264 -crf 16 -preset medium -pix_fmt yuv420p "$OUT/football_720p_1280x720_24fps.mp4"
ffmpeg -v error -y -i "$RAW/pexels-15448985/source.mp4" -t 4 -vf "fps=30" -an -c:v libx264 -crf 16 -preset medium -pix_fmt yuv420p "$OUT/football_1080p_1920x1080_30fps.mp4"
ffmpeg -v error -y -i "$RAW/pexels-11474931/source.mp4" -t 4 -an -c:v libx264 -crf 16 -preset medium -pix_fmt yuv420p "$OUT/football_1440p_2560x1440_30fps.mp4"
ffmpeg -v error -y -i "$RAW/pexels-11474931/source.mp4" -t 4 -vf "scale=3840:2160:flags=lanczos" -an -c:v libx264 -crf 16 -preset medium -pix_fmt yuv420p "$OUT/football_4k_3840x2160_30fps_upscaled.mp4"
echo "Wrote the four clips to $OUT"
