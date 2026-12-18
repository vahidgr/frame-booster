# Step 3 verification: is the HEVC payload what it claims to be?

Clip: 4 s of the 720p master, encoded with x265 (medium, CRF 28, `csv` log). 96 frames, 3 I-frames (POC 0, 23, 84).
Payload dumped with `probe/hevc_coding_probe.c` (`DUMP_DIR`), decoded luma from ffmpeg (post-deblocking).
Note: the H.264 reference check in the plan cannot run as written. The patch exports HEVC only, and the unpatched H.264
decoder would be the reference only for H.264 data, which the payload does not contain. The checks below use HEVC data
against independent references: the encoder's log, the decoded pixels, and the codec's own rules.

| check | result | script |
|---|---|---|
| QP: frame QP from payload vs x265 per-frame QP log | mean difference 0.06, stdev 0.05, correlation 1.0000 (96 frames) | `qp_vs_x265.py` |
| Transform blocks are aligned and uniform inside the picture | 154,752 squares, 0 violations | `pixels_tu_skip_intra.py` |
| Skipped coding blocks have whole-block transform size (>= 8x8) | 1,143,545 of 1,143,545 skipped min CBs | `pixels_tu_skip_intra.py` |
| I-frames are intra (every prediction block pred_flag 0) | I-frames POC 0, 23, 84: 100% intra | `pixels_tu_skip_intra.py` |
| Boundary strength > 0 only on transform edges | 301,750 of 301,750 (100%) | `bs_on_transform_edges.py` |
| Transform edges carrying strength > 0 | 46% (expected: inter edges without residual or motion change are 0) | `bs_on_transform_edges.py` |
| Every transform edge touching an intra block has strength 2 (spec rule) | 77,166 of 77,166 | `intra_edges_bs2.py` |
| Pixel step across edges with strength > 0 vs 0 (post-deblocking luma) | mean 3.86 vs 2.58; fraction >= 2: 0.42 vs 0.32 | `pixels_tu_skip_intra.py` |

Not validated yet:
- Motion vectors. The payload has no reference POC: `ref_idx` indexes the reference list, not a frame. Checking motion
  against the pixels needs the reference POC in the payload. That is a payload change (a round-12 patch or step 4).
- Per-block QP. The QP check above is on frame means; per-block QP needs a block-level reference (the x265 log has none).
- The pixel-step test is weak as a boundary-strength check: the decoded picture is post-deblocking, which reduces the
  steps the strength is meant to predict. The structural checks above are the stronger evidence.

Verdict for step 3 (as far as this clip allows): the QP, the transform layout, the skip flags, the intra flags and the
boundary-strength rules agree with the codec's own rules and with independent references. Motion is not yet verified.
