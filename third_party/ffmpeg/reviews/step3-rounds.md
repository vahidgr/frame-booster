# Step 3 review history

## Earlier version (before the motion check)

Rounds 1 to 22 reviewed the structural checks and the wording of the first version. The first version did not check
motion against the pixels, and its motion statement was "not verified" in every round. The review was restarted when
that gap was found (the user asked for the restart). The earlier round records are in git history (commits 4661b2a to
a6d003e) and are not repeated here.

## Current version (motion verified against the pixels)

Restarted at round 1. Each round is a Haiku review against ROADMAPS.md section 2 and the step 3 text in README.md.

- Round 1: NOT ALIGNED. (a) The not-applicable case was keyed on all strengths being zero, so a deblocking-on stream with
  only zeros would pass; now only `--deblocking-off` makes the check not applicable, and without it the same stream
  fails. (b) The prediction-unit rule compared pictures by list slot; it now follows the spec's test, with pictures
  compared by POC. (c) The README credited the QP check to `verify_payload.py`; it is `qp_vs_x265.py`. (d) The payload
  size was not checked; it is now, and the check caught a missing plane in the first version of the fix (a
  miscount of the transform-size plane, corrected).
- Round 2: NOT ALIGNED. The 117,934-edge result for stream B without the flag had no saved output when reviewed (now
  `verification/verify_motion_output_no_flag_stream_B.txt`); the scene-cut claim now cites the encoder log; an unbacked
  claim that the structural output is unchanged by the 20-byte record was removed; the single-slice and no-weighted-
  prediction assumptions are now stated as limits.
- Round 3: NOT ALIGNED. Two claims had no saved backing (a zero-strength statement for stream B, now printed by the script
  and saved; the fingerprint, now in `verification/payload_fingerprint_stream_C.txt`); the README said "two clips" and
  did not name the stream of the prediction-unit result (corrected); the reproduction section omitted the Y-plane
  extraction and the probe CSV redirection (now every command is listed, with `extract_y.py`); the round range was
  wrong (corrected).
- Round 4: NOT ALIGNED. The reproduction commands did not run as written (an undefined master variable; the data copies
  were not tied to the commands that create them; the stream A and B logs came from no command); the fingerprint value was
  not in the results text (now there, and the stale prefix I had typed is fixed); the output-index assumption had no
  stated basis (now stated, with the motion check as the evidence); the stream C description said "defaults" while the
  command set B-frames (now exact); the README attributed the no-flag failure to stream A (now stream B) and did not say
  that the structural checks cover stream C only (now said).
- Round 5: NOT ALIGNED. The reproduction section did not create the dump directories, and the probe silently ignored a
  failed write while still exiting 0 (now the probe exits 2 and names the file; this changed only the error path, after
  the dumps were made); the data copies had no command (now given); the stream C row still said "defaults" (now exact);
  the structural verifier passed vacuously on zero frames (now an error); the Plan did not name the streams (now named).
- Round 6: NOT ALIGNED. The probe build line had a placeholder the shell would read as a redirection (now INSTALL and a
  PKG_CONFIG_PATH built from it); the probe ignored fwrite and fclose failures (now checked, exit 2); the stream C scope
  was missing from the README (now in Verified); the verifier counted frames without an encoder type without failing (now
  a check); the comment placement in the probe (fixed). The stream C probe CSV was regenerated and is unchanged.
- Round 7: NOT ALIGNED. P was not defined in the reproduction block (now defined once); the round record was out of date
  (this entry); the README Plan did not state the stream C scope or the limits (now stated).
- Round 8: NOT ALIGNED. P was used before W was set in the reproduction block (now after it); the results had no verdict
  section (added); the limits section covered two of the limits (now stream scope, the transform-tree check, the I-frame
  check, the single slice and weighted prediction); the README listed two further untested items that the other lists
  did not (the statistics and timestamp checks are now described as removed, not as untested).
- Round 9: NOT ALIGNED. The commit named for the saved outputs (76681a7) exists only in the scratch tree, not in this
  repository (now stated as such); the untested sentence differed between the lists (now identical in the README and the
  results); the limits in the Plan did not match the results (now the same, including the single-tile and intra-block
  limits); an untested throughput claim in the README's Decisions (removed).
- Round 10: NOT ALIGNED. The README Plan omitted the single-tile limit and did not say QP covers stream C only (both now
  stated); a clause in the Plan referred to a section that does not exist and repeated another (rewritten); the stream
  table rows for A and B omitted bframes=3 (added); and the README gave step 2 round 21 as pending when it is ALIGNED
  (corrected in the step 2 record).
- Round 11: NOT ALIGNED. The step 2 round 21 record named only the scratch commit, which is not in this repository (now
  also names 1c456ad, the repository commit).
- Round 12: NOT ALIGNED. A garbled clause in the step 2 round 16 record (fixed); the range phrasing for the motion record
  (rewritten); the probe CSV "identical" claim had no saved comparison (the cmp output is now saved as
  `verification/data/probe_720_4s_rerun_check.txt` and cited).
- Round 13: NOT ALIGNED. The "identical" probe check cited a file that was not in the repository (the fresh CSV is now
  saved as data/probe_720_4s_rerun.csv, to be committed with step 3, and the cmp is reproducible); the boundary-strength counts had no denominator
  for the transform edges (now stated: 657,388 and 643,948 transform edges, of which the nonzero counts are given).
- Round 14: NOT ALIGNED. The round 13 record said the fresh probe CSV was committed when it was untracked (now stated as
  saved, to be committed with step 3); the results repeated the 45.9% and 46.4% figures in two places (one removed).
- Round 15: ALIGNED. The record and the saved outputs agree; the round 13 and 14 corrections are in place.

## Version 2: per-block QP (stream D)

Restarted at round 1 for the per-block QP addition. Stream D is the constant-QP encode; the per-block check and its
negative control are in `verification/verify_block_qp.py` and its output file.

- Round 1: NOT ALIGNED. The verifier had no payload size check (added); the negative control had no saved output (saved,
  with its shifted log in data/); the reproduction block did not create the stream D directory (added), and the text said
  "CRF 28" for every encode (stream D is constant-QP; corrected); "constant QP" was used where the log has per-slice-type
  QPs (now stated); the README still listed per-block QP as not verified in two places (removed; the not-verified sentence
  is now identical everywhere).
- Round 2: NOT ALIGNED. Round 1's record claimed that the not-verified sentence was identical everywhere (it was not, one
  line was wrapped) and that the shifted log differed only in QP (it did not: its line endings and spacing had changed).
  Both are corrected: the shifted log is rebuilt so only the 96 QP digits change (checked with cmp); the sentence is on one
  line everywhere. Also: the reproduction block had labels inside the code block and "->" for ">" (now a runnable block,
  with the negative control in it); the structural scope now reads streams C and D (stream D's output was already
  saved); the directory of the stream D dumps is dumpD in the saved commands (it had been named dumpQ during the run); the
  size check uses an explicit exit rather than assert (so it survives python -O).
- Round 3: NOT ALIGNED. The README verified and plan sections had no per-block QP entry (added); the reproduction block
  did not generate the shifted log or redirect the negative-control output (now both: make_shifted_log.py, which reproduces
  the saved log byte for byte, and the redirect); the README's stream-C-only scope was stale (corrected: streams C and D).
- Round 4: NOT ALIGNED. The saved per-block QP outputs had hand-written header lines (now the scripts' own stdout, with the
  commands in the results); the QP-log list omitted the stream D log (the record said it was added; round 5 found it was not, and it was added there); the transposed-table limit was stated in the
  results but not in the README (added to the README's per-block QP claims).
- Round 5: NOT ALIGNED. The logs list in the results omitted the stream D log (added), and the per-block section did not
  name its log file (now named).
- Round 6: NOT ALIGNED. The per-block section did not name the stream D payload command (now cited); the round 4 record
  said the QP-log list was fixed when round 5 found it was not (corrected).
- Round 7: NOT ALIGNED. "The constant QP of stream D" was wrong: stream D's log has frame QPs of 27 (I), 30 (P) and 31 to 32
  (B), and the check compares each frame with its own QP (now "the frame QPs of stream D's encoder log").
- Round 8: ALIGNED (commit 5c028c8; historical record for Version 2).

## Version 3: spatial layout of the QP table (stream E) and the inter zero-strength rule (patch 0011), per the Opus consultation

Opus (approved A5): the QP predictor rule check, with controls, and the region-of-interest geometry as a second check. In
implementation the geometry check could not be achieved (the band did not follow the requested rectangle) and is reported
as a finding, not as ground truth.

- Round 1: NOT ALIGNED (version 3). The rule was described as fixing the QP of a whole quantization group whose first CU is
  skipped; it fixes the QpY of the skipped origin CU only (corrected in the script and the results). The 49-of-96-frames
  figure and the stream E log and header trace had no saved evidence (saved in verification/data/). The geometry file had
  no command in the reproduction block (added).
- Round 2: NOT ALIGNED. The record count of 7,636 groups was skipped origin CUs; the controls' wording; the categories were not
  exhaustive (now five categories, with (e) reported as not covered); the one-flag control overstated (now 6,080 decode
  exactly, stated); the reproduction block lacked the cbf commands and the stream E encode's csv (added); the README had
  four streams (now five) and no cbf entries (added); the step 2 patch-list order (fixed).
- Round 3: NOT ALIGNED. The not-verified sentence in the Verdict pointed to a section instead of repeating it (now identical);
  the geometry file was hand-written and two reproduction lines were prose inside the code block (the file is now the output
  of verification/geometry_band.py, and the lines are commands); the README still said 7,636 quantization groups (now
  skipped origin CUs) and listed only streams A to E (now with the deeper-transform stream and the 1080p file); the
  1080p frame count was stated as all frames in one place (now the first 240 frames); the stream table lacked F and the
  1080p file (added).
- Round 4: NOT ALIGNED. The geometry header named the work path rather than the directory (the script now prints the directory
  name the command passes); stream E's band had no saved evidence (saved); the Not verified text still said coefficients are
  absent, which the cbf plane has now changed (corrected: category (e) is the only untested case); the payload version said
  0001 to 0010 (now 0011); the layout wording overstated the check (now the 7,636 skipped origin CUs); the Verdict omitted
  the coded-block results (added).
- Round 5: NOT ALIGNED. The 1080p result was not scoped to the first 240 frames in the Verdict and the README (now scoped); the
  layout claim read as a whole-table claim (now limited to the checked CUs); the stream table lacked G (added); the varying-QP
  listing carried the work path in its header (regenerated with the directory name); the geometry label E2 was internal
  (removed).
- Round 6: NOT ALIGNED. The 1080p references in the README and the results did not say first 240 frames (now do); the stream E
  table row claimed the layout without the 7,636-CU limit (added); the all-encodes sentence covered 96 frames for stream G (now
  says G is a 0.2 s probe with its first 2 frames dumped); the 93% figure was stated as a share of all one-flags (now the
  negative-control set, 79,640 of 85,720); the stream list in the README omitted G (added).
- Round 7: NOT ALIGNED. A doubled phrase in the coded-block heading (fixed); the benchmark bullet lacked "first" before the
  1080p frames (added); the layout claim was not scoped in one sentence (now scoped); the stream G dump count was not in the
  all-encodes sentence (added, with the reproduction); the README payload figure now shows its arithmetic (the bitmap planes
  are 481 x 271 = 130,351 entries; a review sum with 129,600 gave 3,175,228, which is wrong); an unsaved count behind the
  "always on a transform boundary" statement was removed, leaving the NOT COVERED result and the cause as unestablished.
- Round 8: NOT ALIGNED. The layout labels were not scoped: the heading and the stream E run label now say "at the skipped
  origin CUs"; the sentence on the shared indexing now says which check tests what.
- Round 9: NOT ALIGNED. The README heading for the layout check and the version-3 line did not carry the scope (now they do);
  the coded-block table's row label "tu-depth" was not the stream F label (now F); the layout-check sentence "no such edge
  exists" stated more than the zero-case output (now "has no cases").
- Round 10: NOT ALIGNED. The round 9 record said the "no such edge" wording was changed; the results still said it (now
  changed); a transform-layout sentence in the README named no stream (now names streams C and D); the stream table listed
  G before F (reordered).
- Round 11: NOT ALIGNED. The "no such edge exists" wording remained in the "not verified" list of the results, on a line
  break that the earlier search missed (now "no case of it"). The round 10 record had said it was changed; it is now.
- Round 12: NOT ALIGNED. verify_qp_output.txt predated its script (regenerated); the stream E reproduction named dumpE while the
  saved outputs named dumpE2 (the directory is renamed and its outputs regenerated); the shifted log predated its generator
  (regenerated with make_shifted_log.py); an info line in the stream E check said "requested offset -10", which the ROI
  mapping does not establish (now the line only reports the measured difference).
- Round 13: NOT ALIGNED. The region-of-interest geometry was not achieved, which the Verdict, the Not verified list and the README
  plan did not say (now stated); the README plan omitted the stream E layout result and its limit (added); the QG script still
  carried an unused requested ROI offset and cited the stream G geometry file for stream E (both removed, output regenerated);
  the lowest QP of 0 needed an explanation (legal 8-bit value, scene-cut I-frame 48; the uniform frames 1 to 47 are not
  explained); the 1080p benchmark figures in the README were stale (regenerated, now 356.2, 313.0, 0.879, 0.387 ms).
- Round 14: NOT ALIGNED. The layout section said the lowest QP 0 was in frames 48 onward; only frame 48 has a table minimum of 0
  (now stated). The round 13 record said the hard-coded ROI rectangle was removed; it is kept, labelled as the requested
  rectangle (the placement was not verified). The script's docstring said it prints the band; it prints the median difference
  (now stated, with the band printed by geometry_band.py). The explanation of why a slice QP of 14.43 reaches 0 is stated as not
  established. The 8-bit statement now cites the yuv420p pixel format (the stream headers carry no bit-depth field), and the
  geometry statement was added to the Not verified list.
- Round 15: NOT ALIGNED. The Not verified list did not carry the geometry statement; the round 14 record omitted the yuv420p change
  (both now made).
- Round 16: NOT ALIGNED. Four items: the round 15 record carried a step 2 sentence (removed); the rerun record was older than the
  probe source (regenerated: the fresh stream C probe output is byte-identical to probe_720_4s.csv; the check file now records
  the command and the cmp result); the stream C description said bframes=3, but the file's SEI records x265 4.3 defaults at
  CRF 28 (B-frames 4, SAO and deblocking on) (corrected in the table and the reproduction); and a fresh encode with the
  recorded options is not byte-identical to the saved file (two encodes with identical options differed: x265 with
  frame-threads=3 is not deterministic here), so the saved file x265_720.mkv (md5 30dbbf1a17e929d10de341f4d6fa2d6e) is the
  verified input and the reproduction now says so.
- Round 17: NOT ALIGNED. The setup paragraph still said streams A to F had B-frames 3 (now stream C is the x265 default of 4);
  the saved stream C file is named as living in the work directory, outside the repository (*.mkv is ignored); the probe CSVs
  for streams C and A were refreshed from probe runs on the saved files (byte-identical to the saved copies, cmp checked); the
  README still said patch 0011 was uncommitted and in review (now committed as 38cbfe3, ALIGNED at round 36); the README said
  five streams A to E (now six, A to F); Version 2's round 8 record said pending (now ALIGNED, commit 5c028c8). The encoder log
  x265_720_4s_roi.csv is an input from the ROI encode, not an output of verify_qg_rule.py, so its timestamp is not restamped.
- Round 18: NOT ALIGNED. The reproduction block's stream C line ended in a continuation backslash that joined it to a comment
  (removed). The round 17 record's stream A comparison had no saved record (now data/probe_720_4s_nosao_rerun.csv and
  data/probe_720_4s_nosao_rerun_check.txt, with the cmp result). The uncited v11 files were moved out of the tree to the work
  directory (not deleted).
- Round 19: NOT ALIGNED. The reproduction block said it produces every saved output but did not produce the rerun CSVs and
  checks (now it runs both probe reruns and their cmp); its stream A check named x265_nosao.mkv, which the block did not use
  (now the block copies it, with its md5); verify_qp_output.txt predated the probe CSV copied earlier (regenerated; the
  output is unchanged).
- Round 20: NOT ALIGNED. The reproduction block claimed to produce every saved output; it does not (the streams are not in the
  repository, and x265 output is not byte-deterministic here). The header now says what the block shows, names the saved
  streams A and C with their md5, and lists the outputs that depend on work-directory streams (B and others). The stream A
  copy step is a comment, not a command, and is stated as such.
- Round 21: NOT ALIGNED. The reproduction section still mixed fresh encodes with the saved inputs, copied fresh logs over saved
  data files, used variables before defining them, and claimed to regenerate the streams. The section is rewritten: it states
  what the repository holds, the only rerunnable output (verify_qp_output.txt), the work-directory inputs with their md5 where
  saved, the byte-determinism limit (two identical encodes differed), the probe rerun on the saved streams A and C, and the
  script and input for each saved output. The stream C table row was truncated (closed).
- Round 22: NOT ALIGNED. The output-to-script list omitted the producing script for several outputs (now each has one, and the
  stream D fingerprint is listed); the stream C rerun check predated the CSV it compares (regenerated with the same cmp
  result); the stream D sentence pointed to a command that does not exist (now says the work-directory stream); the QP command
  is stated as run from the repository root. Round 21's claim that the script and input were stated for each saved output was
  overstated and is corrected here.
- Round 23: NOT ALIGNED. The fingerprint entries named a command that does not produce the saved one-line digest (now the
  pipeline that does: shasum over each frame file, then shasum over the list, for stream C and stream D); the stream C sentence
  referred to encode commands the document does not give (now "the stream options"); the QP command runs from
  third_party/ffmpeg, which holds verification/, not from the git root (corrected). Round 22's record claimed these were right
  and was wrong on them.
- Round 24: NOT ALIGNED. The fingerprint command used DUMP, which the document did not define (now DUMP_DIR, the directory holding
  the stream's frame_*.bin payload files).
- Round 25: ALIGNED. Non-blocking: the cited scripts and inputs were uncommitted; they are committed with this record.
