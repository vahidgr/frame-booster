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
