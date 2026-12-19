# Decoder metadata patch for libavcodec (HEVC)

Purpose: export, per decoded HEVC frame, the coding metadata the pure-math roadmaps need (../../quality-enhancement/ROADMAPS.md section 2):
QP per block, skip flags, deblocking boundary strengths, transform sizes and motion. libavcodec keeps these internally
and does not export them for HEVC (H.264 exports QP and motion vectors).

Repository state for the saved outputs: scratch commit 1b30896 (patches 0012 to 0014 on top of 2cf0c40), in the patched FFmpeg tree outside this repository. The
`patches/` directory (0001 to 0014) is generated from that commit; patch 0011 is committed to this repository (38cbfe3, step 2 ALIGNED at round 36).

Status: step 2 was ALIGNED at round 11 (patches 0001 to 0009). Patch 0010 (reference POC per motion record) is ALIGNED at round 21 (historical repository commit 1c456ad). Patch 0011 (the luma coded-block
flag plane, a payload change) is ALIGNED at round 36 and committed (38cbfe3). Step 3 checks the payload on six 4 s 720p x265 streams (A to F; G is a 0.2 s geometry probe; F has deeper transform trees) and the first 240
frames of the 1080p test file for the coded-block rule (see
`verification/step3-results.md`): motion against the decoded pixels matches exactly; the prediction-unit boundary-strength
rule holds on stream A (deblocking on); per-block QP values match the frame QPs of stream D's encoder log (not the spatial layout of the table). Not verified: category (e) of the inter zero-strength rule (no cases in the streams tested). The step 3 review (`reviews/step3-rounds.md`) was ALIGNED at round 15
for the motion version; version 3 (the layout check at the skipped origin CUs, and the coded-block rule) is ALIGNED at round 25 (after rounds 1 to 24 NOT ALIGNED). Step 4 is open.

## Patch series (`patches/`, against FFmpeg 9.0.2)

Each patch contains source files only (no build outputs). Apply with `git am` to a clean FFmpeg 9.0.2 tree. Checked: all fourteen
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
   threads as well as frame threads. The build has no compiler warnings in HEVC code (`probe/build-warnings.txt`, from `probe/build23.log`; re-checked with patch 0012 in `probe/build24.log`, 12 HEVC objects, no warnings or errors).
11. `0011` appends the luma coded-block flag plane (`cbf_luma`, one byte per 4x4 luma block, after the TU plane) to the
   payload, for the inter boundary-strength rule (spec 8.7.2.4). Expanded from the minimum transform grid in the export only;
   the decode path is unchanged. Accessor `av_hevc_coding_info_cbf_luma()`.
12. `0012` adds a new side-data type, `AV_FRAME_DATA_HEVC_PRE_LF` (`libavutil/hevc_pre_lf.h`), exported with the
   private decoder option `export_pre_lf`. Per picture: the luma before deblocking and SAO (copied per CTB at decode time,
   before the loop filters run on it), the signed luma coefficient levels stored TU-aligned, and a per-4x4 flag plane (bit 0
   sign hiding, bit 1 coded residual in the coding unit). The header also carries the SPS scaling-list flag and the
   PPS transform-skip and transquant-bypass flags.
   Payload layout 0012: AVHEVCPreLFHeader is 12 x uint32 (48 bytes): version, width, height, bit_depth,
   slice_intra, sign_hiding, bs_w, bs_h, scaling_list, transform_skip, transquant_bypass, reserved (0). Then y_pre
   (2 w h bytes), level (2 w h bytes), flags (bs_w bs_h bytes). Off by default; single-threaded only. The output queueing is
   deferred to the frame end when the export is on, as for the coding-info export (`refs.c`).
13. `0013` adds the debug option `export_resid` (needs `export_pre_lf`): the luma residual r' of each transform block,
   after the inverse transform and before the prediction is added, as a fourth plane after the flags (2 w h bytes, int16).
   The header field `resid_present` (formerly reserved) says whether the plane is present.
14. `0014` writes the scan order of each coded luma transform block into bits 2-3 of the per-4x4 flag plane (0 diagonal,
   1 horizontal, 2 vertical; `AV_HEVC_PRE_LF_SCAN_SHIFT`). Bits 0 and 1 and the payload layout are unchanged.

Payload layout (the header is `libavutil/hevc_coding_info.h`, added by `0001`). Accessors are provided. Per frame, in this order:
- header: log2 min CB, min CB grid, 4x4 grid, minimum PU grid (7 `int32`, 28 bytes);
- `mv[min_pu]`, one `AVHEVCPUMotion` per 4x4 prediction block: mv[4] int16 at bytes 0-7, ref_idx[2] int8 at 8-9,
  pred_flag int8 at 10, one padding byte at 11, ref_poc[2] int32 at 12-19; 20 bytes per record. Consumers use the struct;
- `qp[min_cb]` (int8), `skip[min_cb]`;
- `bs_ver[4x4]`, `bs_hor[4x4]` (boundary strengths as libavcodec computes them; zero when the slice has deblocking
  disabled);
- `tu_log2[4x4]` (log2 transform size under each 4x4 block; for CUs without a transform tree, the CU size). Always
  written, independent of the deblocking flag.
- `cbf_luma[4x4]` (1 where the transform block has nonzero luma coefficients, else 0; zero for skipped CUs and CUs without a
  transform tree). Always written when the export is on.

## Verified

Each item names the saved output that backs it.

- Structure and the boundary-strength and intra rules on stream C (`verification/verify_output.txt`; the structural
  checks cover streams C and D). Frame QP against the encoder's log (`verification/verify_qp_output.txt`: mean difference
  0.06, correlation 1.0000; this output has no pass or fail line).
- Inter zero-strength rule with the coded-block flag (patch 0011), `verification/verify_cbf_rule.py`: categories (a) to (d)
  hold with 0 violations on stream A, on a tu-depth stream and on the first 240 frames of the 1080p test file (`verify_cbf_rule_output*.txt`);
  category (e) has no cases in these streams. A pixel anchor on stream B: 103,756 inter units with a zero flag decode exactly
  to their prediction (`verify_cbf_anchor_output.txt`). The one-flags are checked only in aggregate: in the negative control, 79,640 of
  85,720 list-0 cbf-1 units (93%) do not decode to their prediction.
- Export cost, single-threaded, the first 2400 frames of the 1080p test file, 2400 frames per run (`probe/bench_export.c`, output `probe/bench_output.txt`,
  summary `probe/bench_summary.txt`, computed by `probe/bench_summary.py`; machine Apple M5, 10 logical CPUs, 16 GiB): median
  356.2 frames per second with the export off (min 355.2, max 357.8), 313.0 with it on (min 311.9, max 313.7)
  (ratio 0.879: throughput 12.1% lower, time 13.8% higher), 0.387 ms per frame. The payload is 3,178,232 bytes per frame at 1920x1080 (measured: `probe/payload_size_1080p.txt`). The same figure follows
  from the layout with 8-sample minimum coding blocks: 28 + 20 x 129,600 (motion) + 2 x 32,400 (qp, skip) + 4 x 130,351 (the
  four byte planes, tu_log2 and cbf_luma among them, each on the 481 x 271 grid) = 3,178,232. The grid has one edge row and
  column beyond the 480 x 270 motion grid: libavcodec allocates bs_w = (W >> 2) + 1 and bs_h = (H >> 2) + 1. Five interleaved repeats after one warm-up per setting (each run is a separate process, so every line reads run=0),
  run by `probe/bench_run.sh` on the first 2400 frames of the 1080p test file. The frame-threaded and unpatched baselines were
  not measured (the benchmark is single-threaded by design).
- Spatial layout of the QP table at the skipped origin CUs, `verification/verify_qg_rule.py` on stream E (variance AQ, QP varies spatially):
  the QP predictor rule (spec 8.6.1) holds on 7,636 skipped quantization-group origin CUs (`verification/verify_qg_rule_output.txt`), 2,533 of them informative, with 0 mismatches; a
  table read one entry off, or transposed, fails. The region-of-interest geometry did not land where requested in this
  build, so it is not used.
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
- Compiler warnings: `probe/build-warnings.txt` lists the warning lines of `probe/build23.log`, a rebuild of the 12 HEVC
  objects (`touch libavcodec/hevc/*.c` then `make`). None in HEVC code; the four lines are linker notices.
- The series applies to a fresh FFmpeg 9.0.2 tree with `git am`: `patches/apply-check.txt`.

Removed from this README: the test-file statistics and output-timestamp checks that earlier versions stated, which had
no saved output. Not verified: category (e) of the inter zero-strength rule (no cases in the streams tested).

- Pre-loop-filter export, patch 0012, `quality-enhancement/tgv/tests/t0_pre_lf.cpp`, output `probe/t0_pre_lf_output.txt`:
  T0a: 0 mismatches on the 3 I pictures of stream C (filtered: deblocking and SAO on), 2,764,800 luma samples compared in
  total; a control shows 683,810 samples where the filtered output differs from the pre-filter picture, so the comparison
  can fail. T0b: a stream encoded with no deblocking and no SAO: 0 mismatches over all 96 pictures, 88,473,600 luma samples
  compared in total. The streams are work-directory files, not in the repository.
  T0c (patch 0013, `quality-enhancement/tgv/tests/t0c_residual.cpp`): the C++ inverse transform of the exported levels
  equals the exported residual on every coded luma transform block of stream C: 57,893 blocks, 9,731,360 samples, 0
  mismatches, including 19,478 intra 4x4 DST blocks; no uncoded block has a level or residual. Output in
  `probe/t0c_output.txt`, with the transform unit checks in `quality-enhancement/tgv/tests/transform_test.cpp`.
  T0d (level-to-flag check) is not yet run.
- Constraint model, milestone 3 (`quality-enhancement/tgv/tests/t1_model.cpp`, output `quality-enhancement/tgv/tests/t1_output.txt`):
  T1 passes on two streams encoded from the same known source (crf 28: 0 mismatches outside the groups the encoder may
  have changed; 0 failing flagged groups of 17,854; 0 failing modifiable unflagged groups of 18,169; crf 22: the same with
  39,652, 31,580 groups). T2: 0 category-H coefficients outside their boxes. The cost of the candidate-zero rule is 3.27%
  (crf 28) and 5.11% (crf 22) of the zero-level coefficients in category H. The earlier 43 unexplained coefficients were
  x265's sign-bit hiding zeroing the last nonzero coefficient, where the decoder no longer flags the group (attribution by
  the instrumented encoder trace, not in the repository).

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

Each round is a Haiku review against ROADMAPS.md section 2 and this README. Commit and scratch-tree names in this
section are historical: they name the commit that existed when the round ran.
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
  `probe/build-warnings.txt`, with the build log `probe/build23.log`); a stream A bullet named no saved output (now
  named); the round 14 record said the header fixes were done when the warnings record was still wrong (corrected:
  the round 14 fixes were incomplete until round 15).
- Round 16: NOT ALIGNED. A stream attribution in the README was wrong (the no-flag failure is stream B; now stated);
  the comment for `hevc_export_coding_info` sat above the new helper (moved back; the commit was amended, now ce0998e);
  the QP line said "passes" for an output with no pass or fail line (now "matches"). All saved outputs that name the
  commit were regenerated (the commit was later amended; the commit named in Status is the current one): the patches, `patches/apply-check.txt`, `probe/frame_threads_check.txt`,
  `probe/build-warnings.txt`, `probe/build23.log`.
- Round 17: NOT ALIGNED. `export_ref_poc` had no doc comment (added); the stream B figure was placed next to stream A's
  count (split); the apply check and the README named no commit (both now name b8eeba1, the patched tree commit the
  series was generated from); the saved outputs were regenerated for that commit.
- Round 18: NOT ALIGNED. The README did not name the commit as the repository state (now named, line 6); a comment in the
  decoder source still described only frame threads (now frame or slice threads); the threading output did not define
  its mode letters (now defined in the header). The saved outputs were regenerated for the commit 46294ba. Earlier round
  records name the commits that existed when they ran.
- Round 19: NOT ALIGNED. The warnings claim covered one object (now a full rebuild of the 12 HEVC objects, saved as
  `probe/build23.log`); a decoder comment said "Unconditional" where the code gates on the export (corrected). The
  Verified section had lost its structural and QP items (restored, with the stream C scope).
- Round 20: NOT ALIGNED. The apply-check label gave a relative path that does not resolve (now absolute); the threading
  file's printed commands did not show the 2>&1 its header describes (now shown).
- Round 21: ALIGNED (patch 0010; reviewed at commit 76681a7 in the scratch tree, which the series in `patches/` was generated
  from; the repository commit that carries the series and this record is 1c456ad).
- Round 22 (patch 0011, the luma coded-block flag plane): NOT ALIGNED. The cbf paragraph was inserted inside the tu_log2
  description in the public header (moved below it); the patch list had 11 before 10 (reordered); the cbf zero-case wording
  in the README omitted CUs without a transform tree (corrected). The commit is amended to 2cf0c40.
- Round 23: NOT ALIGNED. The patch-count sentence still said ten patches (now eleven); a blank line split list items 10 and 11.
- Round 24: NOT ALIGNED. A blank line split list items 10 and 11 (removed); the build record claimed 12 HEVC objects from a log
  that recompiled one (now a full rebuild, probe/build23.log, 12 objects); README lines named a deleted log (now build23.log);
  the export-cost claim had no saved output (now probe/bench_output.txt and bench_summary.txt).
- Round 25: NOT ALIGNED. The benchmark could not be reproduced from the record (its run loop and input path were not saved;
  now probe/bench_run.sh, rerun with the input recorded); the payload size was computed, not measured (now also measured
  from a dumped frame: 3,178,232 bytes, equal to the layout); the roadmap's payload-version wording overstated a header field
  (corrected).
- Round 26: NOT ALIGNED (its warnings-bullet fix was claimed here and was made only in round 27). The measured payload size had no saved output (now probe/payload_size_1080p.txt); the warnings bullet
  did not name its build log (now build23.log); the benchmark summary did not check that each run decoded the full frame
  count (now it does, and fails otherwise).
- Round 27: NOT ALIGNED. The warnings bullet did not name build23.log (now it does); the round 26 record said that fix was made
  when it was not (corrected); the Status named a repository commit as current (now marked historical); the warnings header
  did not state the rebuild command (added).
- Round 28: NOT ALIGNED. The round 26 record still stated a fix without noting that it was made in round 27 (now noted); the
  repository-state sentence claimed the repository held the patch series (it does not yet hold patch 0011; now stated); the
  byte-plane description called the planes bitmap planes (now byte planes, and the 481 x 271 grid is explained).
- Round 29: NOT ALIGNED. The round 28 fixes were claimed but not applied: the bitmap wording and the bs_w explanation (now
  applied, with the byte planes and the edge row and column); the review-history section named commits without saying they were
  historical (labelled); the layout heading and the version-3 line did not scope the layout check (scoped).
- Round 30: NOT ALIGNED. The quantization-group result in the Verified section cited no saved output (now cites
  verification/verify_qg_rule_output.txt, which holds the same figures).
- Round 31: NOT ALIGNED. Several saved outputs predated the scripts that cite them (the motion, structural, block-QP and
  quantization-group outputs were made before the four-plane layout and the current scripts). All are regenerated with the
  current scripts and the four-plane payloads (dumps from the current probe), and the stream C and D fingerprints are
  updated (payload_fingerprint_stream_C.txt, payload_fingerprint_stream_D_cqp.txt).
- Round 32: NOT ALIGNED. The README claimed the regeneration covered every stale output, and the QP output was not included when
  round 31 was recorded (now regenerated, with the stream E and shifted-log fixes of the v3 record); the benchmark's run=0
  labels were unexplained (now stated).
- Round 33: NOT ALIGNED. The benchmark output predated its script (a comment edit after the run); the benchmark was rerun with
  bench_run.sh and the summary regenerated, and the README figures now match the new summary (356.2, 313.0, 0.879, 13.8%,
  0.387 ms).
- Round 34: NOT ALIGNED. The benchmark bullet omitted the minimum and maximum of each setting (now stated, as bench_summary.txt
  reports them). The QG script's docstring called the controls "must FAIL" where its output prints PASS when they show mismatches
  (reworded).
- Round 35: NOT ALIGNED. The QG script's docstring said it prints the measured band; it prints the median QP difference inside
  and outside the requested rectangle (now stated; the band is printed by geometry_band.py). Output regenerated.
- Round 36: ALIGNED (committed as 38cbfe3 on decoder-metadata, with patch 0011 and the benchmark).

## Licence

FFmpeg is LGPL 2.1 or later. The patched library is built with `--enable-shared`; the modified source is these patches.
A distributed build must publish the modified source and keep the notices, and users must be able to relink. Approval
for distribution is needed before the app ships a patched library.

## Plan

3. Verify the HEVC payload (see `verification/step3-results.md`). Motion against the decoded pixels matches on streams
   A and B (`verify_motion.py`); the prediction-unit boundary-strength rule holds on stream A only. On streams C and D: transform layout, skip flags, and the
   boundary-strength and intra rules on the 8-sample grid pass (`verify_payload.py`). QP against the encoder's per-frame
   log matches on stream C (`qp_vs_x265.py`, mean difference 0.06); per-block QP values match the frame QPs of stream D's encoder log
   (`verify_block_qp.py`; the spatial layout is not shown by a constant-QP stream). Spatial layout of the QP table: the predictor rule holds on the 7,636 skipped origin CUs of stream E
   (`verify_qg_rule.py`); the region-of-interest geometry was not achieved and is not a result. Limits: the structural checks cover streams C and D; the
   transform-size check does not identify which CUs have no transform tree; the I-frame check covers I-frames only and
   does not check that intra blocks occur exactly in intra frames; the motion check assumes a single slice and a single
   tile per picture, and no weighted prediction.
   Not verified: category (e) of the inter zero-strength rule (no cases in the streams tested).
4. Integrate with the probe tool and hand the data to Roadmap 1 (de-terracing) and Roadmap 2 (shrinkage). The SDK (the `sdk/` directory at the
   repository root) and the app stay unchanged.

## Not in scope here

- Changing the SDK (`sdk/` at the repository root) or the app.
- CABAC-level changes beyond the QP table already in the payload.
