# Decoder metadata patch for libavcodec (HEVC)

Purpose: export, per decoded HEVC frame, the coding metadata that the pure-math enhancement roadmaps need
(ROADMAPS.md section 2): QP per block, skip flags, motion vectors and deblocking boundary strengths. Today libavcodec
keeps these internally and exports them only for H.264 (QP and motion vectors) and MPEG-2/VP9.

Status: step 1 of 4 done (source verified, reviewed ALIGNED by two Haiku agents). No patch code yet.

**Approval gate:** step 2 changes a third-party library (LGPL). It does not start until the user approves it.

## Source

- FFmpeg 9.0.2, the same version as the Homebrew build on this machine (`ffmpeg -version`).
- Downloaded from https://ffmpeg.org/releases/ffmpeg-9.0.2.tar.xz (SHA not yet checked against the
  published .asc; the signature check is part of step 2). The tarball is kept out of git, in a scratch folder.
- Licence: FFmpeg is LGPL 2.1+ (libavcodec). Any distributed build must keep the LGPL obligations (source of the
  modified library, notices, and the ability to relink).

## Verified in the 9.0.2 source (step 1)

| Consultant name | Where it lives | Verified |
|---|---|---|
| `qp_y_tab` | `libavcodec/hevc/hevcdec.h:478`, `int8_t *`, per minimum coding block (`min_cb_width`). Written in `hevcdec.c:2579`. Read in `hevc/filter.c`. Allocated at `hevcdec.c:135` under a misleading name (`pic_size_in_ctb`), sized from `log2_min_cb_size` (`hevcdec.c:108`). | yes |
| `skip_flag` | `libavcodec/hevc/hevcdec.h:465`, `uint8_t *`. Written in `hevcdec.c:2446` and `:2453`. | yes |
| `tab_mvf` (motion vectors) | `libavcodec/hevc/hevcdec.h:369`, per frame, `MvField`. Allocated in `refs.c:172`. | yes |
| `vertical_bs` / `horizontal_bs` | `libavcodec/hevc/hevcdec.h:480-481`, `uint8_t *`, 4x4 luma grid (`bs_width = (w >> 2) + 1`, index `>> 2`, `hevcdec.c:113`). Read in `hevc/filter.c:552-651`. Written in `ff_hevc_deblocking_boundary_strengths` (`filter.c:742`, writes at `:791-862`). Boundary strengths mark TU and PU edges on the 8 px grid. | yes |
| TU size | Not verified yet. The roadmap asks for log2 TU size as an extra plane. | open |

Export pattern already in the codebase: `h264dec.c:832` calls `av_video_enc_params_create_side_data(f,
AV_VIDEO_ENC_PARAMS_H264, nb_mb)` and `h264dec.c:884` checks `avctx->export_side_data &
AV_CODEC_EXPORT_DATA_VIDEO_ENC_PARAMS`. The HEVC patch should follow the same pattern.

## Where the patch attaches

- Frame boundaries: `hevc_frame_start` (`hevcdec.c:3197`) and `ff_hevc_set_new_ref` (`refs.c:211`, sets
  `l->cur_frame`).
- The tables are working state. The next frame overwrites them, so they must be copied out before that. The natural
  point is `hevc_frame_end` (`hevcdec.c:3474`), where `l->cur_frame` (`out`) is still the frame being finished.
- The copy goes into `out->f` as frame side data before the frame is output. Output happens later, through
  `ff_hevc_output_frames`.
- Frame threading: each frame's copy happens at its own `hevc_frame_end`, so it is per frame and should be safe with
  threads. To verify (step 3).

## Plan (four steps, each reviewed by a Haiku agent against ROADMAPS.md)

1. Source verification (done): fields exist, export points found.
2. Patch: add `AV_FRAME_DATA_*` side data (QP per min-CB, skip per min-CB, boundary strengths per 4x4, MVs already
   exported as `AV_FRAME_DATA_MOTION_VECTORS` for H.264 and to be added for HEVC), enabled by
   `AV_CODEC_EXPORT_DATA_VIDEO_ENC_PARAMS` and `AV_CODEC_EXPORT_DATA_MVS`. Build a private libavcodec.
3. Verify on the test file: export on the 1080p HEVC test video and the 720p H.264 reference. Check QP range and
   plausibility, skip ratio, and boundary strengths against the decoded picture.
4. Integrate with the probe tool in `tools/` on this branch (not the SDK): print per-frame summaries, then hand the
   data to Roadmap 1 (de-terracing) and Roadmap 2 (shrinkage).

## Not in scope here

- Changing the SDK in `sdk/` or the app.
- CABAC-level changes (adaptive-quantisation deltas). The roadmap says these need the patch; step 2 will check whether
  the per-block QP table already contains them after decoding.
