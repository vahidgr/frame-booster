# Step 3 review history (verification of the HEVC payload)

Each round is a Haiku review, read-only, against the README step 3 plan and the verification files.

- Round 1: NOT ALIGNED. The script silently skipped misaligned blocks and tested vertical edges only; claims were stronger
  than the code (whole-block, independent references, pixel steps). Fixed by rewriting `../verification/verify_payload.py` to count every
  violation in both directions.
- Round 2: NOT ALIGNED. The size-6 claim ("only skipped CUs") was false (inter CUs without a transform tree also store
  the CU size); the minimum CB size was assumed, not asserted; the I-frame count was wrong (two scene cuts). Fixed: claims
  corrected, minimum CB asserted, frames without a type counted.
- Round 3: NOT ALIGNED. Claims went past the code: size-6 placement, prediction-unit edges, a pixel-step measurement whose
  script was no longer in the repository, and a README status that contradicted itself. Fixed: prediction-unit edges
  checked (both sides inter, none off a transform edge in this clip), size-6 units counted by skip state, the pixel-step
  claim removed, and the README status corrected.
- Round 4: NOT ALIGNED (minor). The printed output did not back the I-frame POCs and the encode settings; the README
  cited a step 3 review that was not in the repository; the motion comparison covered the reference index as well as the
  vector. Fixed in commit ac65f07: the script prints the intra-typed POCs, the results file states the encode command, the
  motion check wording covers the vector and the reference index, and this history file was written. The round 4 motion
  wording was not separately tested.
- Round 5: NOT ALIGNED. The README claimed the boundary-strength rules were verified, but the inter zero-strength rule is
  untested and prediction-unit boundary strength is open; the results file pointed to encode notes that did not exist;
  the round 4 entry named the wrong commit for its fixes; and two reviewer scratch files had been written outside the
  repository (removed).
- Round 6: NOT ALIGNED. The README round count was out of date; the QP inputs were not in the repository (now saved in
  `../verification/data/`, output in `../verification/verify_qp_output.txt`); the second reference was described as independent
  when it is the spec rule as implemented in the script (corrected).
- Round 7: NOT ALIGNED. The README still said "independent references" (corrected); the verdict lost the "as implemented in
  the script" qualifier (restored); the payload dumps the structural check reads were not in the repository (the
  regeneration commands and the dump-set fingerprint are now in the results file; the dumps themselves are 82 MB and not
  committed).
- Round 8: NOT ALIGNED. The documented probe command used `frame` (refused by the patch; now `single`); the results claimed
  the skip and intra flags agree with the encoder log, which holds only frame type, POC and QP (wording corrected); the
  review path was wrong; a zero count was presented as the rule not holding (now stated as not exercised); the README's
  untested list omitted the inter zero-strength rule (added).
- Round 9: NOT ALIGNED. The probe path was wrong from verification/ (now ../probe/); the encoder-log description said it
  holds only frame type, POC and QP (it is per frame, with bits, scene cut and CU-size shares; corrected); the untested list
  differed between documents (now identical in all four); a path in this file was repo-relative (now ../).
- Round 10: NOT ALIGNED. The fingerprint had no command in the results file (now given: `shasum -a 256 frame_*.bin | shasum
  -a 256` in the dump directory); the README said "prediction-unit strength" where the other documents say "prediction-unit
  boundary strength" (corrected); a bare script name here was not a resolvable path (now `../verification/verify_payload.py`).
- Round 11: NOT ALIGNED. The untested list was worded differently in each document, and the round 9 entry claimed it was
  identical. Fixed: one sentence, used verbatim in the README status, the README step 3 text, the results "Not verified"
  section and the verdict. The round 9 claim was false when made and is corrected here.
- Round 12: NOT ALIGNED. The README status line differed in case and punctuation from the canonical untested sentence
  (fixed); the verdict said the intra flags agree with the encoder's frame types, which the script does not check (now
  states what is checked: I-frames fully intra); a README path was repo-relative (now the repository's sdk/).
- Round 13: NOT ALIGNED. A doubled word, a missing sentence break and a missing word in the README; the verdict tied QP
  to the script's rules (QP is checked against the encoder log; corrected to say so).
- Round 14: NOT ALIGNED. The verdict listed boundary strength as tested without saying it is tested on the 8-sample grid
  only (now stated); frame types were described as checked in general, but enter only the I-frame check (now stated);
  three sentences were awkward (rewritten); the README's sdk/ path is now marked as the repository root.
- Round 15: NOT ALIGNED. The intra rule and the edge percentages were described without saying they are measured on the
  8-sample grid (now stated); the POC list was ambiguous (now explicit); the prediction-unit paragraph repeated itself
  (rewritten); a README path to ROADMAPS.md was not resolvable from this directory (as written at round 15; corrected in round 18).
- Round 16: NOT ALIGNED. Two script comments cited probe/ from verification/ (now ../probe/); the README's ROADMAPS path
  and this file's copy were not resolvable (as written at round 16; corrected in round 18); a stray "and" in the results (fixed);
  "Step 3 verified" overstated a step with open items (now "checked"); the README's SDK line is now marked as the repository root.
- Round 17: NOT ALIGNED. The README's step 3 text said boundary-strength rules were tested without the 8-sample-grid
  limit (now stated); a bare ROADMAPS.md path (now ../../); the header path was an FFmpeg source-tree path (now "added by
  patch 0001"); "the second" had no clear referent (reworded); "reports the cases it cannot classify" was wrong (the script
  counts them as violations; corrected).
- Round 18: NOT ALIGNED. Round 17's fixes were claimed but not all made: the header path remained in verify_payload.py (now
  "the public type declared by patch 0001"); "The second" remained in the results (reworded); this file's ROADMAPS path was one
  level short (reviews/ needs ../../../, now corrected); the README's step 3 sentence was a comma splice (rewritten); the
  untested sentence in the verdict paragraph now stands alone; a round 16 comment in the script used x4 for x (fixed).
- Round 19: NOT ALIGNED. My round 18 search-and-replace changed the wording of the earlier round 15, 16 and 17 records, which
  must say what was true when each round ran; they are restored. Round 18 claimed the script comment was fixed, but the edit
  was a no-op; the comments now match the code (8-sample grid; the skipped-CB comment states what is tested).
- Round 20: NOT ALIGNED. The README's step 3 sat under "Plan (remaining)" while marked done (heading now "Plan", step
  checked); the results said "exit status 0", which the output file does not record (removed); "non-skipped CUs" was
  a per-CU claim for a per-min-CB flag (now min CBs that are not skipped); the probe CSV had no generating command (added);
  the QP script dropped unmatched frames silently (now an error).
- Round 21: NOT ALIGNED. The prediction-unit zero count was not limited to the 8-sample grid (now stated); the results'
  correction history cited findings that the round record does not contain (rewritten to match this file); the README's
  "review history" now says step 3's.
- Round 22: NOT ALIGNED. The results stated the intra rule without its grid limit and the README without its transform-edge
  limit (both now stated); the correction paragraph covered rounds 1 to 3 only (now says rounds 4 to 22 are in this file);
  two quotations of old paths are now marked as historical; a comment claimed a check the code does not make (reworded);
  two sentences were awkward (rewritten).
- Round 23: pending.
