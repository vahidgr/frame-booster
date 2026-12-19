# Decoder metadata patch for libavcodec (HEVC)

Purpose: export, per decoded HEVC frame, the coding metadata the pure-math roadmaps need (../../quality-enhancement/ROADMAPS.md section 2):
QP per block, skip flags, deblocking boundary strengths, transform sizes and motion. libavcodec keeps these internally
and does not export them for HEVC (H.264 exports QP and motion vectors).

Repository state for the saved outputs: scratch commit 76681a7, in the patched FFmpeg tree outside this repository (`patches/`
is generated from it; the commit in this repository that holds the patches is the latest decoder commit on this branch).

Status: step 2 was ALIGNED at round 11 (patches 0001 to 0009). Patch 0010 (reference POC per motion record, a payload
change) was reopened and is ALIGNED at round 21 (commit 1c456ad). Step 3 checks the payload on four 4 s 720p x265 streams (A, B, C, D; see
`verification/step3-results.md`): motion against the decoded pixels matches exactly; the prediction-unit boundary-strength
rule holds on stream A (deblocking on); per-block QP values match the frame QPs of stream D's encoder log (not the spatial layout of the table). Not verified: the inter zero-strength rule (the payload has no coefficients). The step 3 review (`reviews/step3-rounds.md`) was ALIGNED at round 15
for the motion version; the per-block QP addition is in review (rounds 1 to 7 NOT ALIGNED, round 8 pending). Step 4 is open.

## Patch series (`patches/`, against FFmpeg 9.0.2)

Each patch contains source files only (no build outputs). Apply with `git am` to a clean FFmpeg 9.0.2 tree. Checked: all ten
apply cleanly to the 9.0.2 tarball.

1. `0001` export QP, skip flags and boundary strengths as `AV_FRAME_DATA_HEVC_CODING_INFO`, gated by
   `AV_CODEC_EXPORT_DATA_VIDEO_ENC_PARAMS`.
2. `0002` install the public header `libavutil/hevc_coding_info.h` (the header itself is added by `0001`).
3. `0003` do not queue the frame still being decoded for output. Without this, the output queue copies a frame before
   its frame-end has attached the data. (Its frame-thread condition is corrected by `0004`.)
4. `0004` round 1 fixes: motion field and transform-size plane, robust flag clear on every exit path, a formatting
   repair, and the frame-thread condition for the deferral.
5. `0005` round 2 fixes: payload order (motion first, so it is aligned), the TU plane written regardless of
   deblocking (`hevc_mark_tu_log2`), a const-correct call chain, and the allocation size.
6. `0006` round 3 fix: the PCM path passes a writable layer context to the TU marker.
7. `0007` round 4 blocker: the export under frame threads is refused at decoder setup with an error, instead of
   returning frames without the payload.
8. `0008` round 5 fix: the TU marker, its per-frame reset and the output deferral run only when the export is requested.
9. `0009` round 10 fix: the TU array is allocated lazily, in `hevc_frame_start`, only when the export is requested. Export-off
   decoding has no new allocation.
10. `0010` reference POCs in the motion record (`ref_poc[2]`, from the slice's reference picture list at the block
   position; `AV_HEVC_CODING_INFO_NO_REF` for an unused list). The record grew from 12 to 20 bytes. Also: the WPP entry point keeps
   a const layer context, with a cast on the one call the export never reaches; the export is refused under slice
   threads as well as frame threads. The build has no compiler warnings in HEVC code (`probe/build-warnings.txt`).

Payload layout (the header is `libavutil/hevc_coding_info.h`, added by `0001`). Accessors are provided. Per frame, in this order:
- header: log2 min CB, min CB grid, 4x4 grid, minimum PU grid (7 `int32`, 28 bytes);
- `mv[min_pu]`, one `AVHEVCPUMotion` per 4x4 prediction block: mv[4] int16 at bytes 0-7, ref_idx[2] int8 at 8-9,
  pred_flag int8 at 10, one padding byte at 11, ref_poc[2] int32 at 12-19; 20 bytes per record. Consumers use the struct;
- `qp[min_cb]` (int8), `skip[min_cb]`;
- `bs_ver[4x4]`, `bs_hor[4x4]` (boundary strengths as libavcodec computes them; zero when the slice has deblocking
  disabled);
- `tu_log2[4x4]` (log2 transform size under each 4x4 block; for CUs without a transform tree, the CU size). Always
  written, independent of the deblocking flag.

## Verified

Each item names the saved output that backs it.

- Structure and the boundary-strength and intra rules on stream C (`verification/verify_output.txt`; the structural
  checks cover streams C and D). Frame QP against the encoder's log (`verification/verify_qp_output.txt`: mean difference
  0.06, correlation 1.0000; this output has no pass or fail line).
- Per-block QP, `verification/verify_block_qp.py` on stream D (constant-QP mode): all 1,382,400 minimum coding blocks of
  96 frames carry their frame's QP from the encoder log (`verification/verify_block_qp_output.txt`); a shifted log fails
  on every frame (`verification/verify_block_qp_negative_control.txt`). Limit: the values are checked, not the spatial
  layout of the table (a constant-QP stream cannot show that).
- Motion against the decoded pixels, `verification/verify_motion.py`, outputs `verification/verify_motion_output.txt`
  and `verify_motion_output_deblock_off.txt`. The check uses an interpolation written from the spec, not libavcodec's.
  On a 4 s 720p x265 clip with deblocking on (stream A): of 4,932,312 inter units in skipped CUs, 4,749,211 are
  deblocking-safe and compared; 0 mismatches, including
  2,789,267 bi-predicted and 144,102 fractional-vector units. The same clip with deblocking off (stream B): 4,927,052
  units, 0 mismatches.
- Prediction-unit boundary strength. On stream A (deblocking on, `verification/verify_motion_output.txt`): 122,132 edges
  where the motion differs under the spec's test, all with strength at least 1. On stream B (deblocking off), the same
  check fails without `--deblocking-off` (117,934 edges, all with strength 0; `verify_motion_output_no_flag_stream_B.txt`)
  and is not applicable with it (`verify_motion_output_deblock_off.txt`).
- Threading: `probe/frame_threads_check.txt` (raw output, with the commands). Single-threaded and export-off decoding
  give 240 of 240 frames in every mode; export on under frame or slice threads is refused at setup with EINVAL.
- Compiler warnings: `probe/build-warnings.txt` lists every warning line of a full rebuild of the 12 HEVC objects. None
  in HEVC code; the four lines are linker notices.
- The series applies to a fresh FFmpeg 9.0.2 tree with `git am`: `patches/apply-check.txt`.

Removed from this README: the test-file statistics and output-timestamp checks that earlier versions stated, which had
no saved output. Not verified: the inter zero-strength rule (the payload has no coefficients).

## Decisions

- **Public type, not AVVideoEncParams.** The roadmap names `AV_FRAME_DATA_VIDEO_ENC_PARAMS`. That type holds one QP
  delta per block and has no field for skip flags, boundary strengths, transform sizes or motion. A new type is
  needed. Recorded here and in ../../quality-enhancement/ROADMAPS.md section 2.
- **Motion in the payload, not `AV_FRAME_DATA_MOTION_VECTORS`.** That public type needs a reference sign (past or
  future), which the HEVC decoder does not give per vector. The payload stores the list references and reference
  indices as decoded.
- **Single-threaded only.** The output deferral that makes the payload complete is incompatible with frame threads:
  with frame threads, a frame can be queued before its frame-end, and the payload would be missing. Decoder setup
  refuses the export under frame threads (`patch 0007`) and under slice threads (`patch 0010`). The enhancement path
  decodes single-threaded.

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
  (marker, reset, deferral) do not run; one allocation of the TU array still happens (superseded in round 10: it is now lazy).
- Round 6: NOT ALIGNED. Patch 0008 had captured 237 build outputs (objects, the library, generated headers); its source
  change is three files. Regenerated: every patch now holds source files only, and the series applies to a fresh tarball.
  The probe counted a stuck decoder's error twice; fixed.
- Round 7: NOT ALIGNED. The probe still counted a receive error twice when a stuck send followed it (fixed: a stuck
  decoder is counted only if the drain did not count it). The README wrongly attributed the probe fix to 0008; corrected.
- Round 8: NOT ALIGNED. The README status line still attributed the probe fix to 0008 (corrected). The probe also ran
  its final flush after a stuck decoder (fixed: no flush after an abort).
- Round 9: NOT ALIGNED on the status line only: the code was found aligned. Status corrected; the export-off
  statement is now precise (one unconditional allocation).
- Round 10: NOT ALIGNED. The README described an ungated allocation of the TU array inaccurately, and the frame-thread
  export-off claim had no saved log. Fixed: the allocation is now lazy (`0009`), the README is exact, and the frame-thread
  check is saved in `probe/` with its output.
- Round 11: ALIGNED (`reviews/step2-round11-ALIGNED.md`), for patches 0001 to 0009.
- Round 12 (patch 0010): NOT ALIGNED. The refusal was described as frame threads only (now frame and slice threads);
  NO_REF did not cover out-of-range indices (now stated); the slice-thread refusal had no saved run (now
  `probe/frame_threads_check.txt`).
- Round 13: NOT ALIGNED. The round 12 record was missing; the threading file was hand-annotated (now raw
  program output with commands); the README's statistics and warnings claims had no saved output (removed or saved
  as `probe/build-warnings.txt` and `patches/apply-check.txt`).
- Round 14: NOT ALIGNED. A population figure was misstated (inter units in skipped CUs is 4,932,312; 4,749,211 is the
  compared subset); the stream B result without the flag had no saved output (now saved); the apply-check record came
  from a directory the reviewer could not match (regenerated with its commands); two headers were misleading (fixed).
- Round 15: NOT ALIGNED. The warnings record still described lines it did not contain (now the build's own grep output,
  `probe/build-warnings.txt`, with the build log `probe/build20.log`); a stream A bullet named no saved output (now
  named); the round 14 record said the header fixes were done when the warnings record was still wrong (corrected:
  the round 14 fixes were incomplete until round 15).
- Round 16: NOT ALIGNED. A stream attribution in the README was wrong (the no-flag failure is stream B; now stated);
  the comment for `hevc_export_coding_info` sat above the new helper (moved back; the commit was amended, now ce0998e);
  the QP line said "passes" for an output with no pass or fail line (now "matches"). All saved outputs that name the
  commit were regenerated (the commit was later amended; the commit named in Status is the current one): the patches, `patches/apply-check.txt`, `probe/frame_threads_check.txt`,
  `probe/build-warnings.txt`, `probe/build20.log`.
- Round 17: NOT ALIGNED. `export_ref_poc` had no doc comment (added); the stream B figure was placed next to stream A's
  count (split); the apply check and the README named no commit (both now name b8eeba1, the patched tree commit the
  series was generated from); the saved outputs were regenerated for that commit.
- Round 18: NOT ALIGNED. The README did not name the commit as the repository state (now named, line 6); a comment in the
  decoder source still described only frame threads (now frame or slice threads); the threading output did not define
  its mode letters (now defined in the header). The saved outputs were regenerated for the commit 46294ba. Earlier round
  records name the commits that existed when they ran.
- Round 19: NOT ALIGNED. The warnings claim covered one object (now a full rebuild of the 12 HEVC objects, saved as
  `probe/build20.log`); a decoder comment said "Unconditional" where the code gates on the export (corrected). The
  Verified section had lost its structural and QP items (restored, with the stream C scope).
- Round 20: NOT ALIGNED. The apply-check label gave a relative path that does not resolve (now absolute); the threading
  file's printed commands did not show the 2>&1 its header describes (now shown).
- Round 21: ALIGNED (patch 0010; reviewed at commit 76681a7 in the scratch tree, which the series in `patches/` was generated
  from; the repository commit that carries the series and this record is 1c456ad).

## Licence

FFmpeg is LGPL 2.1 or later. The patched library is built with `--enable-shared`; the modified source is these patches.
A distributed build must publish the modified source and keep the notices, and users must be able to relink. Approval
for distribution is needed before the app ships a patched library.

## Plan

3. Verify the HEVC payload (see `verification/step3-results.md`). Motion against the decoded pixels matches on streams
   A and B (`verify_motion.py`); the prediction-unit boundary-strength rule holds on stream A only. Transform layout, skip flags, and the
   boundary-strength and intra rules on the 8-sample grid pass (`verify_payload.py`). QP against the encoder's per-frame
   log matches on stream C (`qp_vs_x265.py`, mean difference 0.06); per-block QP values match the frame QPs of stream D's encoder log
   (`verify_block_qp.py`; the spatial layout is not shown by a constant-QP stream). Limits: the structural checks cover streams C and D; the
   transform-size check does not identify which CUs have no transform tree; the I-frame check covers I-frames only and
   does not check that intra blocks occur exactly in intra frames; the motion check assumes a single slice and a single
   tile per picture, and no weighted prediction.
   Not verified: the inter zero-strength rule (the payload has no coefficients).
4. Integrate with the probe tool and hand the data to Roadmap 1 (de-terracing) and Roadmap 2 (shrinkage). The SDK (the `sdk/` directory at the
   repository root) and the app stay unchanged.

## Not in scope here

- Changing the SDK (`sdk/` at the repository root) or the app.
- CABAC-level changes beyond the QP table already in the payload.
