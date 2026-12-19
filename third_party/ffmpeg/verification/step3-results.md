# Step 3: verification of the HEVC coding-info payload

Payload version: patches 0001 to 0011 (motion record with reference POCs, 20 bytes per 4x4 unit; the cbf plane, patch 0011).

## Test streams

Streams A to F are x265 encodes (preset medium, 4 s of `quality-enhancement/test-subjects/720p.mkv`, 96 frames, 8-bit
4:2:0; B-frames 3, except stream C, which uses the x265 default of 4); stream G is a 0.2 s geometry probe of which the first 2 frames are dumped, and the 1080p file is the first 240 frames of
the test file. Payloads come from `../probe/hevc_coding_probe.c` in single-threaded mode, one file per output frame.
The output index is taken as the POC. The motion check would show mismatches if it did not hold for the
references used (its 0 mismatches are the evidence).

| Stream | x265 options | Use |
|---|---|---|
| A | `no-sao=1:bframes=3` (deblocking on) | motion check, prediction-unit boundary strength |
| B | `no-sao=1:no-deblock=1:bframes=3` | motion check with deblocking off |
| C | x265 defaults at preset medium and CRF 28 (B-frames 4; SAO and deblocking on): the saved file `x265_720.mkv`, md5 30dbbf1a17e929d10de341f4d6fa2d6e, its options are in its SEI | structural checks, QP |
| D | `qp=30:aq-mode=0:no-cutree=1:no-sao=1:bframes=3` (constant QP, deblocking on) | per-block QP; structural checks |
| E | `crf=28:aq-mode=1:qg-size=16:no-cutree=1:no-sao=1:bframes=3` with `addroi` (variance AQ, QP varies spatially) | spatial layout of the QP table, at the 7,636 skipped origin CUs (predictor rule) |
| F | `crf=28:no-sao=1:bframes=3:tu-inter-depth=3:tu-intra-depth=2` (deeper transform splits) | coded-block rule (categories a to e) |
| G | `addroi=x=iw/4:y=ih/2:w=iw/4:h=ih/4`, 0.2 s encode, first 2 frames dumped (geometry evidence only) | band of the lowest QP (not a pass/fail check) |
| 1080p | `quality-enhancement/test-subjects/1080p_x265_bad_quality.mkv`, first 240 frames (the test file as given) | coded-block rule (categories a to e) |

Logs: `data/x265_720_4s_nosao.csv` and `data/probe_720_4s_nosao.csv` (stream A); `data/x265_720_4s.csv` and
`data/probe_720_4s.csv` (stream C); `data/x265_720_4s_cqp30.csv` (stream D, the encoder's per-frame QP for the per-block check).

## Results

### Motion against the decoded pixels (`verify_motion.py`, output in `verify_motion_output.txt`)

Each check takes an inter 4x4 unit in a skipped CU (no residual) whose samples no deblocking filter can touch (every
8-sample-grid edge within its filter support has boundary strength 0). The decoded luma must equal the HEVC luma
interpolation of the reference picture at the unit's motion vector, with the reference picture given by the exported
reference POC. The interpolation is implemented in the script from the spec, not taken from libavcodec.

- Stream A: 4,932,312 inter units in skipped CUs, of which 4,749,211 are deblocking-safe and compared; 0 mismatches. Of these, 2,789,267 are bi-predicted and 144,102 have a fractional
  vector in a used list.
- Stream B (deblocking off): 4,927,052 units compared, 0 mismatches (`verify_motion_output_deblock_off.txt`). Of these,
  2,801,660 are bi-predicted and 231,732 have a fractional vector.

### Prediction-unit boundary strength (`verify_motion.py`)

On stream A, 122,132 edges on the 8-sample grid join two inter units whose motion differs under the spec's test
(8.7.2.4: different reference pictures or a different number of motion vectors, a motion vector difference of at least
4 quarter samples, with vectors matched by reference picture; pictures are compared by POC). All have boundary strength
at least 1: 0 violations. On stream B the exporter writes zero strengths everywhere (deblocking disabled); the check is
reported as not applicable only when `--deblocking-off` is given. Without the flag, the same stream fails (117,934
edges, all with strength 0; `verify_motion_output_no_flag_stream_B.txt`), which confirms that the flag is what makes the check inapplicable.

### Structure and rules (`verify_payload.py`, output in `verify_output.txt`, stream C)

- Transform and CU sizes are log2 2 to 6. A value of 6 is a 64x64 CU record. The script does not check which CUs have
  no transform tree. Of 2,802,688 units with value 6, 2,736,384 are on skipped minimum CBs.
- Each of the 5,529,600 units lies in the aligned square of its size that contains it, which is inside the picture and
  has one size across it: 0 violations.
- Skipped minimum CBs: 1,143,545 are checked, and each has a size of at least 8 across the whole CB. Zero skipped CBs on
  the picture edge were left unchecked.
- On the 8-sample grid, boundary strength is greater than 0 only on transform edges. The count of nonzero entries on the
  vertical grid is 301,750, and all 301,750 lie on transform edges; horizontally, 299,038 nonzero entries, all on
  transform edges. (The transform edges themselves number 657,388 vertical and 643,948 horizontal.)
- On the 8-sample grid, transform edges touching an intra block have strength 2 (spec rule): vertical 77,166 of 77,166,
  horizontal 76,226 of 76,226.
- The three intra-typed frames (POC 0 I-SLICE; POC 23 and POC 84 i-SLICE, scene cuts; from `data/x265_720_4s.csv`) are fully intra. The script
  checks I-frames only.
- On the 8-sample grid, 45.9% (vertical) and 46.4% (horizontal) of transform edges carry strength greater than 0.
- The structural checks cover streams C and D (stream D's output is `verify_output_stream_D_cqp.txt`).

### QP against the encoder log (`qp_vs_x265.py`, output in `verify_qp_output.txt`, stream C)

96 frames, mean difference 0.06, stdev 0.05, correlation 1.0000. The encoder log holds per-frame values (frame type, POC,
frame QP, bits, scene-cut flag, CU-size shares), so this checks frame QP only. The script exits with an error if any
probe frame has no matching x265 line.

## Assumptions and limits

- Stream scope: the structural checks (`verify_payload.py`) cover streams C and D. The motion and prediction-unit checks
  cover streams A and B (prediction-unit strength on A only). QP covers the stream C logs (frame QP) and the stream D log (per-block QP).
- Transform-size check: a size of 6 is accepted as a CU record; the script does not identify which CUs have no
  transform tree.
- I-frame check: it covers the frames the encoder types as intra (I or i); it does not check that intra blocks occur
  exactly in intra frames.
- Single slice and single tile per picture. The motion check takes the deblocking filter's edges as the 8-sample grid
  and does not model slice or tile boundaries with the across-boundary filter flag. The streams are x265 encodes
  with the default of one slice per picture (the stream options do not set slices); a multi-slice stream would need this handled before the check applies to it.
- No weighted prediction. The exact match on streams A and B indicates that none was applied; the check does not
  implement weighted prediction.

### Per-block QP (`verify_block_qp.py`, output in `verify_block_qp_output.txt`, stream D)

Stream D (log `data/x265_720_4s_cqp30.csv`) is encoded in x265's constant-QP mode with no per-block adjustment (`aq-mode=0`, `no-cutree=1`). The encoder
logs one QP per frame: 27 on I-slices, 30 on P-slices and 31 to 32 on B-slices (the slice-type offsets are the
encoder's). Every minimum coding block of a frame must carry that frame's QP from the encoder log. 96 frames, 1,382,400 minimum coding blocks: 0 mismatches. A negative control
(the same log with every QP shifted by one, `data/x265_720_4s_cqp30_shifted.csv`) fails on all 96 frames, so the check
discriminates; its output is `verify_block_qp_negative_control.txt`. The structural checks
also pass on stream D (`verify_output_stream_D_cqp.txt`; 10 PASS lines, no FAIL).

The stream D payloads were dumped from the work-directory stream D (constant QP 30; its checksum is not recorded, see Reproducing).

Limit: a constant-QP stream has one value per frame, so it cannot detect a transposed or mis-strided QP table on its
own. The per-block QP claim therefore covers the values in the table, not its spatial layout. The table uses the same minimum-coding-block indexing as the skip flags; the structural checks test that indexing
spatially on stream C, and the layout check tests the QP table itself only at the skipped origin CUs of stream E.

### Spatial layout of the QP table at the skipped origin CUs (`verify_qg_rule.py`, output in `verify_qg_rule_output.txt`, stream E)

The QP predictor rule (spec 8.6.1) fixes the QpY of a skipped CU that starts a quantization group (only the origin CU is
tested; a later CU in the group can code its own cu_qp_delta): it equals
(qp[left] + qp[above] + 1) >> 1 when left and above lie in the same CTB. The check reads the QP table at those positions
of stream E (CTB 64 and quantization group 16, read from the stream's headers: log2_diff_max_min_luma_coding_block_size = 3
and diff_cu_qp_delta_depth = 2). Stream E uses variance AQ, so QP varies spatially in 49 of the 96 frames (`data/stream_E_varying_qp_frames.txt`). The stream E
log is `data/x265_720_4s_roi.csv` and its header trace is `data/stream_E_qp_headers.txt`.

The lowest block QP in the table is 0, in frame 48 (the only frame whose table minimum is 0; frames 49 to 95 have minima of 2 to 14).
QP 0 is inside the legal range of this 8-bit stream (yuv420p; 0 to 51),
and frame 48 is a scene-cut I-frame whose slice QP is 14.43 in the encoder log. Frames 1 to 47 show no spatial variation in the
table; the cause was not established, and why a slice QP of 14.43 yields a block QP of 0 in that frame was not established either. The rule is exact for any QP value in the legal range, so the QP values do not affect
the check, only the count of informative cases (left != above) depends on them.

- Identity reading: 7,636 skipped quantization-group origin CUs checked, 2,533 informative (left != above), 0 mismatches.
- Negative control, table read one entry off (stride +1): 1,451 mismatches (must be > 0).
- Negative control, table transposed: 6,218 mismatches (must be > 0).

Geometry (not a pass/fail result). The stream was meant to carry an addroi region (qoffset -0.2). In this build the
lowest-QP band does not follow the requested rectangle: stream E and stream G request different rectangles and show the same band (rows 0 to 7, the
first CTB row, all columns: `verify_qg_rule_geometry.txt` for stream G and `verify_qg_rule_geometry_stream_E.txt` for
stream E). The region-of-interest geometry therefore cannot serve as
ground truth here, and the geometry check was not achieved. The layout claim, limited to the 7,636 skipped origin CUs, rests on the predictor
rule and its two controls.

Limit: the rule tests only the origin CU of a quantization group, and only when it is skipped. CUs with a coded cu_qp_delta
are not tested. Groups on a CTB left or top edge are excluded, since their neighbour lies in another CTB.

### Inter zero-strength rule with the coded-block flag (`verify_cbf_rule.py`, patch 0011)

Patch 0011 exports the luma coded-block flag per 4x4 block (`cbf_luma`, the decoder's array expanded from the minimum
transform grid). With it the inter boundary-strength rule of spec 8.7.2.4 can be checked from the payload. Five
categories of inter edge on the 8-sample grid, with no intra on either side:
- (a) transform edge, cbf on either side: bS must be 1.
- (b) transform edge, no cbf, same motion: bS must be 0.
- (c) transform edge, no cbf, motion differs (the spec's motion test): bS must be at least 1.
- (d) prediction-unit edge (not a transform edge), same motion: bS must be 0, whatever the cbf.
- (e) prediction-unit edge (not a transform edge), motion differs: bS must be at least 1.

Results (`verify_cbf_rule_output.txt` stream A; `verify_cbf_rule_output_tu_depth.txt` a stream with `tu-inter-depth=3`;
`verify_cbf_rule_output_1080p.txt` the first 240 frames of the 1080p test file):

| stream | (a) | (b) | (c) | (d) | (e) |
|---|---|---|---|---|---|
| A (720p, deblocking on) | 69,124, 0 violations | 1,028,632, 0 | 87,334, 0 | 3,921,184, 0 | not covered |
| F (tu-depth, 720p) | 70,552, 0 | 1,031,031, 0 | 99,469, 0 | 3,911,024, 0 | not covered |
| 1080p, first 240 frames | 1,129,786, 0 | 3,901,154, 0 | 1,165,342, 0 | 23,583,776, 0 | not covered |

Category (e) has no cases on any of the three streams (NOT COVERED in the saved outputs). The rule for (e) is therefore
not tested here. The cause is not established by a saved check; the encodes may place prediction boundaries on transform
boundaries, which would leave no case of this kind. It is a coverage gap, not a pass.

This rule check reads the cbf plane from the decoder, so it is not independent of the decoder. The pixel anchor is the
independent part.

Pixel anchor (stream B, deblocking and SAO off; `verify_cbf_anchor_output.txt`): an inter unit with skip 0 and cbf 0 has no
luma residual, so its decoded luma must equal the motion-compensated prediction (the interpolation of `verify_motion.py`).
103,756 such units, 0 mismatches. Negative control: list-0 units with cbf 1 that do not decode to their prediction: 79,640
of 85,720 (93%; must be > 0). The remaining 6,080 cbf-1 units decode exactly to their prediction, so the control does not
show every one-flag is correct, only that the flag separates units with and without residual. The one-flags are therefore
checked only in aggregate.

Limit: intra edges (bS 2) are covered by the earlier structural checks, not by this section.

## Verdict

On the streams above: motion against the decoded pixels matches exactly (streams A and B); the prediction-unit
boundary-strength rule holds on stream A; the coded-block rule holds on categories (a) to (d) on streams A, F and the first 240 frames of the 1080p
file, with the zero-flags tied to the pixels by the anchor on stream B; the structural and intra checks hold on streams C and
D; frame QP matches the encoder's log on stream C; per-block QP matches the frame QPs of stream D's encoder log; the QP
predictor rule holds on the 7,636 skipped quantization-group origin CUs of stream E, which tests the layout of the QP table at
those CUs; both negative controls (the table read one entry off, and transposed) produce mismatches. The region-of-interest geometry was not achieved and is not a result. Not verified: category (e) of the inter zero-strength rule (no cases in the streams tested).

## Not verified

Not verified: category (e) of the inter zero-strength rule (no cases in the streams tested).

- Category (e) of the inter zero-strength rule (a prediction edge inside a transform block with differing motion): no case
  of it in the streams tested (see the coded-block section). The one-flags of cbf are checked only in aggregate.
- The region-of-interest geometry of the addroi encodes (streams E and G): not achieved, and not a result (see the layout section).

## Reproducing the results

What the repository holds: the scripts, the saved outputs, and `data/` (encoder logs, probe CSVs, the stream E header trace and
varying-QP list, the QP logs). It does not hold the encoded streams (`*.mkv` is ignored) or the payload dumps (large).

What can be rerun from the repository alone: `qp_vs_x265.py` on the logs in `data/` gives `verify_qp_output.txt`:

    python3 verification/qp_vs_x265.py verification/data/x265_720_4s.csv verification/data/probe_720_4s.csv > verification/verify_qp_output.txt

(run from `third_party/ffmpeg`, the directory that holds `verification/`).

Work-directory inputs (not in the repository, kept in `/private/tmp/claude-501/work/step3`):

- Stream A: `x265_nosao.mkv`, md5 8ffe6a2222a4d7382de7c8a0e060de85.
- Stream C: `x265_720.mkv`, md5 30dbbf1a17e929d10de341f4d6fa2d6e (x265 4.3 defaults at CRF 28, B-frames 4, SAO and deblocking on;
  the full option string is in the stream's SEI).
- Streams B, D, E, F, G and the 1080p test file are work-directory files with no saved checksum. Their options are in the stream
  table above and in the encoder logs.

x265 output is not byte-deterministic here: two encodes with identical options differed, so a re-encode does not reproduce a saved
stream. The probe is deterministic on a saved stream: the probe build run on the saved streams A and C gives CSVs byte-identical
to `data/probe_720_4s_nosao.csv` and `data/probe_720_4s.csv` (`data/probe_720_4s_nosao_rerun_check.txt`,
`data/probe_720_4s_rerun_check.txt`).

Saved outputs and the inputs they were produced from (the producing script is named; the inputs are the work-directory streams
above, their dumps, or the logs in `data/`):

- `verify_motion_output.txt`: `verify_motion.py` on stream A (deblocking on), with the Y plane of A.
- `verify_motion_output_deblock_off.txt`, `verify_motion_output_no_flag_stream_B.txt`: `verify_motion.py` on stream B.
- `verify_cbf_anchor_output.txt`: `verify_cbf_rule.py` (the pixel anchor mode) on stream B.
- `verify_output.txt`: `verify_payload.py` on the stream C dumps and `data/x265_720_4s.csv`. `payload_fingerprint_stream_C.txt`: the
  digest of the stream C payload files (DUMP_DIR is the directory holding its `frame_*.bin` files): `(cd DUMP_DIR && shasum -a 256 frame_*.bin | shasum -a 256)`.
- `verify_output_stream_D_cqp.txt`: `verify_payload.py` on the stream D dumps and `data/x265_720_4s_cqp30.csv`.
  `verify_block_qp_output.txt`: `verify_block_qp.py` on the same. `verify_block_qp_negative_control.txt`: `verify_block_qp.py` on the
  shifted log (`make_shifted_log.py` writes it from `data/x265_720_4s_cqp30.csv`). `payload_fingerprint_stream_D_cqp.txt`: the digest of the
  stream D payload files (DUMP_DIR as above), `(cd DUMP_DIR && shasum -a 256 frame_*.bin | shasum -a 256)`.
- `verify_qg_rule_output.txt`: `verify_qg_rule.py` on the stream E dumps. `verify_qg_rule_geometry_stream_E.txt`: `geometry_band.py`
  on the stream E dumps. `data/stream_E_varying_qp_frames.txt`: `list_varying_qp.py` on the stream E dumps.
- `verify_cbf_rule_output.txt` (stream A), `verify_cbf_rule_output_tu_depth.txt` (stream F), `verify_cbf_rule_output_1080p.txt`
  (the first 240 frames of the 1080p file): each from `verify_cbf_rule.py` on the corresponding dumps.
- `verify_qg_rule_geometry.txt`: `geometry_band.py` on the stream G dumps.

Each script's usage line states its arguments. The payload dumps are produced by `probe/hevc_coding_probe.c` (single-threaded;
built against the installed patched library) from the streams above.
