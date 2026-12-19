#!/bin/sh
# Builds the TGV milestone tests against the patched libavcodec (third_party/ffmpeg).
# usage: build_tests.sh OUTPUT_DIR
# PKG_CONFIG_PATH defaults to the patched install (see third_party/ffmpeg/README.md).
set -e
OUT=${1:-"${TMPDIR:-/tmp}"}
HERE=$(cd "$(dirname "$0")" && pwd)
SRC="$HERE/../src"
PKG_CONFIG_PATH=${PKG_CONFIG_PATH:-/private/tmp/claude-501/work/ffmpeg/install/lib/pkgconfig}
export PKG_CONFIG_PATH
LIBS=$(pkg-config --cflags --libs libavcodec libavformat libavutil)
c++ -std=c++17 -O2 -Wall -Wextra -o "$OUT/t0_pre_lf" "$HERE/t0_pre_lf.cpp" $LIBS
c++ -std=c++17 -O2 -Wall -Wextra -o "$OUT/t0c_residual" "$HERE/t0c_residual.cpp" "$SRC/hevc_transform.cpp" $LIBS
c++ -std=c++17 -O2 -Wall -Wextra -o "$OUT/transform_test" "$HERE/transform_test.cpp" "$SRC/hevc_transform.cpp"
c++ -std=c++17 -O2 -Wall -Wextra -o "$OUT/tgv_test" "$HERE/tgv_test.cpp" "$SRC/tgv_solver.cpp"
c++ -std=c++17 -O2 -Wall -Wextra -o "$OUT/t1_model" "$HERE/t1_model.cpp" "$SRC/constraint.cpp" "$SRC/frame_packet.cpp" "$SRC/hevc_transform.cpp" $LIBS
c++ -std=c++17 -O2 -ffp-contract=off -Wall -Wextra -o "$OUT/qe_score_check" "$HERE/qe_score_check.cpp" "$SRC/qe_score.cpp"
c++ -std=c++17 -O2 -Wall -Wextra -o "$OUT/residual_test" "$HERE/residual_test.cpp" "$SRC/decoder_source.cpp" "$SRC/residual.cpp" "$SRC/constraint.cpp" "$SRC/frame_packet.cpp" "$SRC/hevc_transform.cpp" $LIBS
c++ -std=c++17 -O2 -Wall -Wextra -o "$OUT/projection_test" "$HERE/projection_test.cpp" "$SRC/decoder_source.cpp" "$SRC/residual.cpp" "$SRC/constraint.cpp" "$SRC/frame_packet.cpp" "$SRC/hevc_transform.cpp" $LIBS
c++ -std=c++17 -O2 -Wall -Wextra -o "$OUT/dither_test" "$HERE/dither_test.cpp" "$SRC/dither.cpp"
c++ -std=c++17 -O2 -Wall -Wextra -o "$OUT/tgv-restore" "$SRC/tgv_cli.cpp" "$SRC/decoder_source.cpp" "$SRC/residual.cpp" "$SRC/restore.cpp" "$SRC/dither.cpp" "$SRC/constraint.cpp" "$SRC/frame_packet.cpp" "$SRC/hevc_transform.cpp" "$SRC/tgv_solver.cpp" $LIBS
echo "built t0_pre_lf, t0c_residual, transform_test, tgv_test, t1_model, qe_score_check, residual_test, projection_test, dither_test, tgv-restore in $OUT"
