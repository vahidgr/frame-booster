# Step 3 verification: is the HEVC payload what it claims to be?

Clip: 4 s of the 720p master, encoded with x265 (medium, CRF 28, `csv` log). 96 frames; I-frames at POC 0 (I) and POC 23 and 84 (i, scene cuts). Payload dumped with `probe/hevc_coding_probe.c` (`DUMP_DIR`, output order, index =
POC for this clip). Decoded luma from ffmpeg (post-deblocking).

Scope: the H.264 reference check in the plan cannot run as written. The patch exports HEVC only, so the unpatched H.264
decoder provides data only for H.264, which the payload does not contain. The checks below test HEVC data against
independent references: the encoder's own log, the codec's own rules, and the decoded pixels.

## Results

QP, against the encoder's per-frame QP log (`qp_vs_x265.py`):
- 96 frames, mean difference 0.06, stdev 0.05, correlation 1.0000.

Structure and rules (`verify_payload.py`, output in `verify_output.txt`; exit status 0):
- Transform and CU sizes are log2 2..6. Size 6 (64x64) occurs for CUs without a transform tree (skipped, or inter with
  no residual), which record the CU size; 66,304 such units are on non-skipped CUs.
- Each unit lies in an aligned square of its size that is inside the picture and holds one size (5,529,600 units): 0
  violations.
- Skipped minimum CBs: 1,143,545; each has one size >= 8 across the CB: 0 violations.
- Boundary strength > 0 lies only on transform edges: vertical 301,750 of 301,750; horizontal 299,038 of 299,038.
- Every transform edge touching an intra block has strength 2 (spec rule): vertical 77,166 of 77,166; horizontal
  76,226 of 76,226.
- The three I-frames (I and i types) are fully intra: 0 violations.
- Information: 45.9% (vertical) and 46.4% (horizontal) of transform edges carry strength > 0. The spec gives strength
  0 to inter edges without coefficients and with the same motion; coefficients are not in the payload, so that rule is
  not tested here.

## Not verified

- Motion vectors. The payload has no reference POC: `ref_idx` indexes the reference list, not a frame. Checking motion
  against the pixels needs the reference POC in the payload (a payload change: a later patch round or step 4).
- Per-block QP. The QP check uses frame means. The x265 log has no per-block values, so per-block QP has no independent
  reference here.
- Pixel steps across edges are only weak evidence: the decoded luma is post-deblocking, which reduces the steps that the
  boundary strength predicts. The structural checks above are the stronger evidence.

## How the verification was corrected (from review)

The first version of these checks was NOT ALIGNED on review: it silently skipped misaligned blocks, tested vertical edges
only, and overstated "whole-block" and "independent" claims. The script now counts every violation in both directions,
and the I-frame check reads the encoder's type (including the lowercase scene-cut i-frame). Two false alarms in my own
check were found and fixed while doing this: the check first tested every unit as if it were a block origin, and it
assumed sizes up to 32 when skipped 64x64 CUs record 64.

The script asserts a minimum CB of 8 luma samples and counts frames without an encoder type (0 here).

Verdict for step 3 on this clip: the QP, the structure, the skip flags, the intra flags and the boundary-strength rules
agree with the codec's own rules and with the encoder's log. Motion and per-block QP are not verified.
