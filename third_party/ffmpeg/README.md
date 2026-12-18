# Decoder metadata patch for libavcodec (HEVC)

Purpose: export, per decoded HEVC frame, the coding metadata the pure-math roadmaps need (ROADMAPS.md section 2):
QP per block, skip flags, deblocking boundary strengths, transform sizes and motion. libavcodec keeps these internally
and does not export them for HEVC (H.264 exports QP and motion vectors).

Status: step 2 implemented and verified on the test file; review round 2 pending. Step 3 (verification) and step 4
(integration) are open.

## Patch series (`patches/`, against FFmpeg 9.0.2)

Apply with `git am` (or `patch -p1`) to a clean FFmpeg 9.0.2 tree:

1. `0001` export QP, skip flags and boundary strengths as `AV_FRAME_DATA_HEVC_CODING_INFO`, gated by
   `AV_CODEC_EXPORT_DATA_VIDEO_ENC_PARAMS`.
2. `0002` install the public header `libavutil/hevc_coding_info.h`.
3. `0003` do not queue the frame still being decoded for output (single-threaded decoding only). Without this, the
   output queue copies a frame before its frame-end has attached the data.
4. `0004` review round 1 and 2 fixes: motion field and transform-size plane in the payload, a robust flag clear on
   every exit path, a formatting repair, frame-thread safety, payload order (motion first, aligned), the TU plane
   written independently of deblocking, a const-correct call chain, and the allocation size.

Payload layout: `libavutil/hevc_coding_info.h`. Accessors are provided. Per frame, in this order:
- header: log2 min CB, min CB grid, 4x4 grid, minimum PU grid (`int32` each);
- `mv[min_pu]` (per 4x4 prediction block: mv[4], ref_idx[2], pred_flag), first so that it is aligned;
- `qp[min_cb]` (int8), `skip[min_cb]`;
- `bs_ver[4x4]`, `bs_hor[4x4]` (boundary strengths as libavcodec computes them; zero when the slice has deblocking
  disabled);
- `tu_log2[4x4]` (log2 transform size under each 4x4 block; for CUs without a transform tree, the CU size). Always
  written, independent of the deblocking flag (`hevc_mark_tu_log2` in patch 0004).

## Verified

Source checks (FFmpeg 9.0.2): the fields exist at the lines given in the earlier version of this file, and the
export points are `hevc_frame_start`, `hevc_frame_end` and `ff_hevc_set_new_ref`. Two Haiku reviews of step 1 returned
ALIGNED.

Step 2 measurements (`probe/hevc_coding_probe.c`, single-threaded):
- HEVC test file, 1080p, 28,480 frames: 28,480 of 28,480 frames carry the payload (`ffprobe` count 28,480).
- Mean QP 32.3, skip fraction 0.63, mean transform log2 size 5.43, intra prediction units 3%.
- Output timestamp order identical to the unpatched decoder (first 60 frames).

Deblocking disabled (48 frames, x265 `no-deblock=1`): boundary strengths all zero, as documented; transform-size
plane written (mean log2 5.3).

Probe exit status: 0 only if every frame has a well-formed payload and no decode error occurred. Frame-threaded runs
exit 1, as the limit below requires.

Frame threading (`ft` test, 4 threads):
- Unpatched library: 240 of 240 frames.
- Patched, with the flag only in single-threaded mode: 240 of 240 frames, with and without the export.
- Patched, frame threads, export on: 65 of 240 frames carry the payload. Frames queued before their frame-end have no
  payload. This is a known limit, not a decode failure.

## Decisions

- **Public type, not AVVideoEncParams.** The roadmap names `AV_FRAME_DATA_VIDEO_ENC_PARAMS`. That type holds one QP
  delta per block and has no field for skip flags, boundary strengths, transform sizes or motion. A new type is needed.
  Recorded here so the deviation is explicit.
- **Motion in the payload, not `AV_FRAME_DATA_MOTION_VECTORS`.** That public type needs a reference sign (past or
  future), which the HEVC decoder does not give per vector. The payload stores the list references and the reference
  indices as decoded.
- **Single-threaded output deferral.** The deferral that makes the payload complete is applied only without frame
  threads. With frame threads, setting the decoding flag stalls the DPB (0 frames decoded in the first attempt; 240
  after the fix). The enhancement path therefore decodes single-threaded. The consultant's throughput estimate (over
  150 fps for 1080p HEVC at 1 Mb/s) assumes this is acceptable; to be measured.

## Review history (step 2)

- Round 1: NOT ALIGNED. Fixed in `0004`: motion vectors and the TU-size plane were missing; the export type differed
  from the roadmap (decision above); the flag clear had gaps; the probe lacked guards; a formatting break in
  `side_data.c`.
- Round 2: NOT ALIGNED. Fixed in round 3: payload size over-allocated; a const-correctness warning; the TU plane was
  missing when deblocking is off; the motion array was unaligned; the probe ignored packet errors and could exit 0
  with no frames.
- Round 3: pending review. Not fixed: frame-thread payload completeness (limit above).

## Licence

FFmpeg is LGPL 2.1 or later. The patched library is built with `--enable-shared`, and the modified source is these
patches. A distributed build must publish the modified source and keep the notices, and users must be able to relink.
Approval for distribution is needed before the app ships a patched library.

## Plan (remaining)

3. Verify on the H.264 reference too (QP and motion are exported there by the unpatched library; compare the patched
   payload with it), and check the boundary strengths against the decoded edges.
4. Integrate with the probe tool and hand the data to Roadmap 1 (de-terracing) and Roadmap 2 (shrinkage). Keep the
   SDK in `sdk/` unchanged.

## Not in scope here

- Changing the SDK in `sdk/` or the app.
- CABAC-level changes (per-CU adaptive-quantisation deltas beyond the QP table already in the payload).
