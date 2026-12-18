# Step 3 verification: is the HEVC payload what it claims to be?

Clip: 4 s of the 720p master, encoded with x265 (preset medium, CRF 28, with the `csv` log option; the command is
`ffmpeg -i <master> -t 4 -c:v libx265 -preset medium -crf 28 -x265-params csv=x265.csv:csv-log-level=2`). 96 frames. Intra-typed frames (the script prints their POCs): POC 0 (I-SLICE), POC 23 and POC 84 (i-SLICE; the x265 log marks
these two as scene cuts, scenecut=1). The payload was dumped with `../probe/hevc_coding_probe.c` (`DUMP_DIR`, output order,
index = POC for this clip).

Scope: the H.264 reference check in the plan cannot run as written. The patch exports HEVC only. The checks below test
HEVC data against the encoder's own log (QP) and against the codec's rules (structure, boundary strength, intra rule), as
written in the script. These rules are the spec's, not an independent measurement of the codec.

## Results

QP, against the encoder's per-frame QP log (`qp_vs_x265.py`, inputs in `data/`, output in `verify_qp_output.txt`):
96 frames, mean difference 0.06, stdev 0.05, correlation 1.0000.

Structure and rules (`verify_payload.py`; the output is `verify_output.txt`; each check prints PASS or FAIL):
- Transform and CU sizes are log2 2..6: 0 violations. The script does not identify the CU type beyond the skip flag. Of
  2,802,688 units with size 6, 2,736,384 are on skipped minimum CBs. The rest are on min CBs that are not skipped, which the payload
  does not describe further.
- Each of the 5,529,600 units lies in the aligned square of its size that contains it. That square is inside the picture
  and has one size across it: 0 violations.
- Skipped minimum CBs: 1,143,545 are checked, and each has a size of at least 8 across the whole CB. Zero skipped CBs on
  the picture edge were left unchecked.
- Boundary strength > 0 lies only on transform edges, on the 8-sample grid: vertical 301,750 of 301,750; horizontal
  299,038 of 299,038.
- On the 8-sample grid, transform edges touching an intra block have strength 2 (the spec rule): vertical 77,166 of
  77,166; horizontal 76,226 of 76,226.
- The three I-frames are fully intra: 0 violations.
- Information: on the 8-sample grid, 45.9% (vertical) and 46.4% (horizontal) of transform edges carry strength > 0. The spec gives strength 0 to
  inter edges without coefficients and with the same motion. Coefficients are not in the payload, so that rule is not
  tested here.
- Prediction-unit edges: on the 8-sample grid, the motion-based strength rule is not exercised by this clip. The check
  counted 0 inter edges off a transform edge where the motion vector or reference index changes. A zero count is not
  evidence that the rule holds.

## Reproducing the results

The QP check is reproducible from committed files: `qp_vs_x265.py data/x265_720_4s.csv data/probe_720_4s.csv` prints
`verify_qp_output.txt`. The probe CSV is the probe's own output, written with `hevc_coding_probe x265_720.mkv 96 single > probe_720_4s.csv`.
The QP script exits with an error if any probe frame has no x265 line.

The structural check reads the payload dumps, which are not committed (82 MB). They are regenerated with the patched
library (`/private/tmp/claude-501/work/ffmpeg/install`, not in the repository):

    x265 clip: ffmpeg -i <720p master> -t 4 -c:v libx265 -preset medium -crf 28 -x265-params csv=x265.csv:csv-log-level=2 x265_720.mkv
    dumps:     hevc_coding_probe x265_720.mkv 96 single DUMP_DIR    (writes frame_00000.bin ... frame_00095.bin;
                                                          `single` is required: frame threads are refused by the patch)
    check:     verify_payload.py DUMP_DIR x265.csv                   (output: verify_output.txt)

The dump set's fingerprint is computed in the dump directory with `shasum -a 256 frame_*.bin | shasum -a 256`
(the 96 files in name order; the dumps total 82 MB, `du -sh`). Its value is `ad9eafa58623a825ef0be00ffd8ea14016e4009269a9690152a4d29b74080925`.

## Not verified

Not verified: motion vectors against the pixels; per-block QP; the inter zero-strength rule; prediction-unit boundary strength.

- Motion vectors: the payload has no reference POC (`ref_idx` indexes the reference list, not a frame); checking motion
  needs the reference POC in the payload.
- Per-block QP: the QP check uses frame means, and the x265 log has no per-block values.
- The inter zero-strength rule: coefficients are not in the payload.
- Prediction-unit boundary strength: see above.

## How the verification was corrected (from review)

The review rounds are recorded in `../reviews/step3-rounds.md`, with each round's outcome; rounds 4 to 22 concern the
probe, the documents, the script comments and the wording, and are not summarised here. In short: round 1 found that
misaligned blocks were skipped silently, vertical edges only were checked, and claims went beyond the code. Rounds 2 and
3 found that the size-6 explanation was wrong, the minimum CB size was assumed rather than asserted, the I-frame count
was wrong, the prediction-unit edges were not checked, the pixel-step claim had no script behind it, and the README
status contradicted itself. The script now counts every violation in both directions, asserts the minimum CB size, and
counts any value it cannot classify as a violation.

Review history for step 3 is in `../reviews/step3-rounds.md`.

Verdict for step 3 on this clip: QP agrees with the encoder's log. The structure, the skip flags, the boundary-strength
rules and the intra rule agree with the script's rules, where the script tests them: boundary strength and the intra rule
are tested on the 8-sample grid only, and the intra rule only on transform edges. The three I-frames are fully intra; the script
checks I-frames only, not that intra blocks occur exactly in intra frames.

The encoder's log is per frame (type, POC, frame QP, bits, scene-cut flag, CU-size shares). It has no per-block values.
Frame types enter the check only through the I-frame test.

Not verified: motion vectors against the pixels; per-block QP; the inter zero-strength rule; prediction-unit boundary strength.
