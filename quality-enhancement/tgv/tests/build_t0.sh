#!/bin/sh
# Builds t0_pre_lf against the patched libavcodec. usage: build_t0.sh OUTPUT_BINARY
# PKG_CONFIG_PATH defaults to the patched install (third_party/ffmpeg README, build instructions).
set -e
OUT=${1:-"${TMPDIR:-/tmp}/t0_pre_lf"}
HERE=$(cd "$(dirname "$0")" && pwd)
PKG_CONFIG_PATH=${PKG_CONFIG_PATH:-/private/tmp/claude-501/work/ffmpeg/install/lib/pkgconfig}
export PKG_CONFIG_PATH
c++ -std=c++17 -O2 -Wall -Wextra -o "$OUT" "$HERE/t0_pre_lf.cpp" $(pkg-config --cflags --libs libavcodec libavformat libavutil)
echo "built $OUT"
