#!/bin/sh
# Container regression test: builds one short clip in each supported container, runs the CLI on each, and checks
# that the output exists, has the expected container (MP4 for MP4-family inputs, MKV for the others) and the
# expected frame count (2n - 1 for one inserted frame). Also tests an M3U playlist. Needs ffmpeg and the CLI.
# Usage: sh sdk/tools/test_formats.sh [SOURCE_VIDEO]   (default: a short synthetic clip)
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CLI="$ROOT/sdk/build/frame-booster-cli"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/fb-formats.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
SRC="${1:-}"
if [ -z "$SRC" ]; then
  SRC="$WORK/base.mp4"
  ffmpeg -v error -y -f lavfi -i testsrc2=size=640x360:rate=24:duration=3 -f lavfi -i sine=duration=3 \
    -shortest -c:v libx264 -crf 20 -pix_fmt yuv420p -c:a aac "$SRC"
fi
frames() { ffprobe -v error -count_frames -select_streams v:0 -show_entries stream=nb_read_frames -of default=nw=1:nk=1 "$1" | head -1 | tr -dc 0-9; }
format() { ffprobe -v error -show_entries format=format_name -of csv=p=0 "$1"; }
failures=0
check() {  # check NAME INPUT EXPECTED_EXTENSION
  out="$WORK/out_$1.mp4"
  rm -f "$WORK"/out_"$1".*
  if ! "$CLI" --classical "$2" "$out" 1 > "$WORK/log_$1.txt" 2>&1; then
    echo "FAIL $1: the CLI exited with an error"; failures=$((failures + 1)); return
  fi
  produced=$(ls "$WORK"/out_"$1".* 2>/dev/null | head -1)
  ext="${produced##*.}"
  if [ "${2##*.}" = "m3u" ]; then
    # A playlist has no frames of its own: the expected count is the sum over the files it lists.
    n_in=0
    for entry in $(grep -v '^#' "$2"); do n_in=$((n_in + $(frames "$(dirname "$2")/$entry"))); done
  else
    n_in=$(frames "$2")
  fi
  n_out=$(frames "$produced")
  if [ "$ext" != "$3" ] || [ "$n_out" -ne $((2 * n_in - 1)) ]; then
    echo "FAIL $1: got .$ext with $n_out frames (expected .$3 with $((2 * n_in - 1)))"; failures=$((failures + 1))
  else
    echo "ok   $1: .$ext, $n_out frames [$(format "$produced")]"
  fi
}
# Containers built from the source. MP4-family inputs keep MP4; the rest become MKV.
for spec in "mp4:mp4:-c copy" "mov:mp4:-c copy" "m4v:mp4:-c copy" "mkv:mkv:-c:v libx264 -crf 20 -c:a copy" \
            "webm:mkv:-c:v libvpx-vp9 -b:v 1M -deadline realtime -cpu-used 8 -c:a libopus" \
            "avi:mkv:-c:v mpeg4 -q:v 4 -c:a libmp3lame" "ts:mkv:-c copy" "mpg:mkv:-c:v mpeg2video -q:v 4 -c:a mp2" \
            "flv:mkv:-c:v libx264 -crf 20 -c:a aac" "wmv:mkv:-c:v wmv2 -b:v 2M -c:a wmav2"; do
  name=${spec%%:*}; rest=${spec#*:}; expected=${rest%%:*}; codec=${rest#*:}
  file="$WORK/in_$name.$name"
  # shellcheck disable=SC2086
  ffmpeg -v error -y -i "$SRC" $codec "$file"
  check "$name" "$file" "$expected"
done
# HLS playlist (segments next to the playlist) and an M3U playlist of two files.
hls="$WORK/hls/clip.m3u8"; mkdir -p "$WORK/hls"
ffmpeg -v error -y -i "$SRC" -c copy -hls_time 1 -hls_list_size 0 -f hls "$hls"
check "m3u8" "$hls" "mkv"
printf '#EXTM3U\nin_mp4.mp4\nin_mov.mov\n' > "$WORK/list.m3u"
check "m3u" "$WORK/list.m3u" "mkv"
if [ "$failures" -ne 0 ]; then echo "$failures failure(s)"; exit 1; fi
echo "all container checks passed"
