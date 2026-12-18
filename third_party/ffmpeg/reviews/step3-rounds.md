# Step 3 review history (verification of the HEVC payload)

Each round is a Haiku review, read-only, against the README step 3 plan and the verification files.

- Round 1: NOT ALIGNED. The script silently skipped misaligned blocks and tested vertical edges only; claims were stronger
  than the code (whole-block, independent references, pixel steps). Fixed by rewriting `verify_payload.py` to count every
  violation in both directions.
- Round 2: NOT ALIGNED. The size-6 claim ("only skipped CUs") was false (inter CUs without a transform tree also store
  the CU size); the minimum CB size was assumed, not asserted; the I-frame count was wrong (two scene cuts). Fixed: claims
  corrected, minimum CB asserted, frames without a type counted.
- Round 3: NOT ALIGNED. Claims went past the code: size-6 placement, prediction-unit edges, a pixel-step measurement whose
  script was no longer in the repository, and a README status that contradicted itself. Fixed: prediction-unit edges
  checked (both sides inter, none off a transform edge in this clip), size-6 units counted by skip state, the pixel-step
  claim removed, and the README status corrected.
- Round 4: NOT ALIGNED (minor). Printed output did not back the I-frame POCs and the clip's encode settings, the README
  cited a step 3 review that was not in the repository, and the motion comparison covered the reference index as well
  as the vector. Fixed in this file's round 5 changes: the script prints the intra-typed POCs, the results file uses
  the printed wording, and this history is the step 3 review record.
- Round 5: pending.
