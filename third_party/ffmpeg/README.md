# Decoder metadata patch for libavcodec (HEVC)

Purpose: export, per decoded HEVC frame, the coding metadata the pure-math roadmaps need (ROADMAPS.md section 2):
QP per block, skip flags, deblocking boundary strengths, transform sizes and motion. libavcodec keeps these internally
and does not export them for HEVC (H.264 exports QP and motion vectors).

Status: step 2 implemented and verified on the test file (single-threaded). Review history below: rounds 1 to 8 were
each NOT ALIGNED and their findings were fixed; round 9 found the code aligned and the status line out of date (now
corrected); round 10 pending. Probe fixes live in the probe, which is not a patch. Steps 3 and 4 are open.

## Patch series (`patches/`, against FFmpeg 9.0.2)

Each patch contains source files only (no build outputs). Apply with `git am` to a clean FFmpeg 9.0.2 tree. Checked: all eight apply cleanly to the 9.0.2 tarball and the
result matches the built tree.

1. `0001` export QP, skip flags and boundary strengths as `AV_FRAME_DATA_HEVC_CODING_INFO`, gated by
   `AV_CODEC_EXPORT_DATA_VIDEO_ENC_PARAMS`.
2. `0002` install the public header `libavutil/hevc_coding_info.h`.
3. `0003` do not queue the frame still being decoded for output. Without this, the output queue copies a frame before
   its frame-end has attached the data. (Its frame-thread condition is corrected by `0004`.)
4. `0004` round 1 fixes: motion field and transform-size plane, robust flag clear on every exit path, a formatting
   repair, and the frame-thread condition for the deferral.
5. `0005` round 2 fixes: payload order (motion first, so it is aligned), the TU plane written regardless of
   deblocking (`hevc_mark_tu_log2`), a const-correct call chain, and the allocation size.
6. `0006` round 3 fix: the PCM path passes a writable layer context to the TU marker.
7. `0007` round 4 blocker: the export under frame threads is refused at decoder setup with an error, instead of
   returning frames without the payload.
8. `0008` round 5 fix: the TU marker, its per-frame reset and the output deferral run only when the export is requested,
   so an export-off decode is the unpatched decode.

Payload layout: `libavutil/hevc_coding_info.h`. Accessors are provided. Per frame, in this order:
- header: log2 min CB, min CB grid, 4x4 grid, minimum PU grid (7 `int32`, 28 bytes);
- `mv[min_pu]`, one `AVHEVCPUMotion` per 4x4 prediction block (mv[4] int16, ref_idx[2] int8, pred_flag int8;
  12 bytes with padding). Stride 12 bytes: consumers must use the struct, not 11;
- `qp[min_cb]` (int8), `skip[min_cb]`;
- `bs_ver[4x4]`, `bs_hor[4x4]` (boundary strengths as libavcodec computes them; zero when the slice has deblocking
  disabled);
- `tu_log2[4x4]` (log2 transform size under each 4x4 block; for CUs without a transform tree, the CU size). Always
  written, independent of the deblocking flag.

## Verified

- Source checks (FFmpeg 9.0.2): the fields and export points exist as described in the step 1 review (two Haiku
  reviews, ALIGNED).
- HEVC test file, 1080p, single-threaded: 28,480 of 28,480 frames carry the payload (`ffprobe` count 28,480). Mean QP
  32.3, skip fraction 0.63, mean transform log2 size 5.43, intra prediction units 3%. Output timestamp order identical
  to the unpatched decoder (first 60 frames).
- Deblocking disabled (x265 `no-deblock=1`, 48 frames): boundary strengths all zero; transform-size plane written
  (mean log2 5.3).
- Frame threads and export-off decoding: unpatched and patched both give 240 of 240 frames (single-threaded and frame-threaded). With the export: the
  decoder setup fails with an error (`patch 0007`), the probe exits 1, and nothing is returned silently.
- The series applies cleanly to a fresh FFmpeg 9.0.2 tarball, and the sources match the built tree.

## Decisions

- **Public type, not AVVideoEncParams.** The roadmap names `AV_FRAME_DATA_VIDEO_ENC_PARAMS`. That type holds one QP
  delta per block and has no field for skip flags, boundary strengths, transform sizes or motion. A new type is
  needed. Recorded here and in ROADMAPS.md section 2.
- **Motion in the payload, not `AV_FRAME_DATA_MOTION_VECTORS`.** That public type needs a reference sign (past or
  future), which the HEVC decoder does not give per vector. The payload stores the list references and reference
  indices as decoded.
- **Single-threaded only.** The output deferral that makes the payload complete is incompatible with frame threads:
  with frame threads, a frame can be queued before its frame-end, and the payload would be missing. Decoder setup
  refuses the export under frame threads (`patch 0007`). The enhancement path decodes single-threaded. The consultant's
  throughput estimate (over 150 fps for 1080p HEVC at 1 Mb/s) assumes this is acceptable; to be measured.

## Review history (step 2)

Each round is a Haiku review against ROADMAPS.md section 2 and this README.
- Round 1: NOT ALIGNED. Motion and the TU plane were missing; the export type differed from the roadmap (decision
  above); the flag clear had gaps; the probe lacked guards; a formatting break in `side_data.c`. Fixed in `0004`.
- Round 2: NOT ALIGNED. Payload over-allocated; a const-correctness warning; TU plane missing with deblocking off; the
  motion array unaligned; the probe ignored packet errors. Fixed in `0005`.
- Round 3: NOT ALIGNED. The PCM path passed a const layer context; the probe's frame-limit loop; this README out of
  date. Fixed in `0006` and the probe, and this README rewritten.
- Round 4: NOT ALIGNED. Blocker: under frame threads the decoder returned frames with no payload and no error (65 to 73
  of 240 frames, varying between runs). Fixed in `0007`: the export under frame threads is refused at setup. The probe's
  retry loop got a progress guard and no longer counts a clean frame limit as an error.
- Round 5: NOT ALIGNED. The probe's no-progress guard was disabled once an error had occurred, and one error could be
  counted twice (fixed in the probe). New work ran with the export off (TU marker, reset, output deferral); fixed in
  `0008`. Export-off decoding: 240 of 240 frames, single-threaded and frame-threaded, as the unpatched decoder. The new code paths
  (marker, reset, deferral) do not run; one allocation of the TU array still happens (for the export path, unconditionally).
- Round 6: NOT ALIGNED. Patch 0008 had captured 237 build outputs (objects, the library, generated headers); its source
  change is three files. Regenerated: every patch now holds source files only, and the series applies to a fresh tarball.
  The probe counted a stuck decoder's error twice; fixed.
- Round 7: NOT ALIGNED. The probe still counted a receive error twice when a stuck send followed it (fixed: a stuck
  decoder is counted only if the drain did not count it). The README wrongly attributed the probe fix to 0008; corrected.
- Round 8: NOT ALIGNED. The README status line still attributed the probe fix to 0008 (corrected). The probe also ran
  its final flush after a stuck decoder (fixed: no flush after an abort).
- Round 9: NOT ALIGNED on the status line only: the code was found aligned. Status corrected; the export-off
  statement is now precise (one unconditional allocation).
- Round 10: pending.

## Licence

FFmpeg is LGPL 2.1 or later. The patched library is built with `--enable-shared`; the modified source is these patches.
A distributed build must publish the modified source and keep the notices, and users must be able to relink. Approval
for distribution is needed before the app ships a patched library.

## Plan (remaining)

3. Verify on the H.264 reference: compare the patched payload with the QP and motion the unpatched decoder exports
   (H.264 exports both), and check the boundary strengths against the decoded edges.
4. Integrate with the probe tool and hand the data to Roadmap 1 (de-terracing) and Roadmap 2 (shrinkage). The SDK in
   `sdk/` and the app stay unchanged.

## Not in scope here

- Changing the SDK in `sdk/` or the app.
- CABAC-level changes beyond the QP table already in the payload.
