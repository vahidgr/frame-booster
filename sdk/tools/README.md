# Tools

Scripts that reproduce the measurements. Run them from this directory.

- `eval_rgb.py RESTORED.mkv TRUTH.mkv` scores interpolated frames as RGB PSNR against the
  original clip. This is the metric used for every number in `../../README.md`.
- `measure_accuracy.sh INPUT_VIDEO [SECONDS] [CLI]` cuts a clip, drops every other frame, runs the CLI
  to restore the full rate, and reports the PSNR of the restored odd frames against the originals.
- `test_formats.sh [SOURCE_VIDEO]` is a container regression test: it runs the CLI on one clip in each
  supported container and checks the output container and frame count.

`measure_accuracy.sh` writes its test clips to a temporary directory, so no clips need to be prepared.
