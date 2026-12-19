# Step 3: verification of the HEVC coding-info payload

Payload version: patches 0001 to 0010 (motion record with reference POCs, 20 bytes per 4x4 unit).

## Test streams

All encodes are x265 (preset medium, 4 s of `quality-enhancement/test-subjects/720p.mkv`, 96 frames, 8-bit
4:2:0, B-frames 3). Payloads come from `../probe/hevc_coding_probe.c` in single-threaded mode, one file per output frame.
The output index is taken as the POC. The motion check would show mismatches if it did not hold for the
references used (its 0 mismatches are the evidence).

| Stream | x265 options | Use |
|---|---|---|
| A | `no-sao=1:bframes=3` (deblocking on) | motion check, prediction-unit boundary strength |
| B | `no-sao=1:no-deblock=1:bframes=3` | motion check with deblocking off |
| C | `bframes=3` only (SAO and deblocking on, the x265 defaults) | structural checks, QP |
| D | `qp=30:aq-mode=0:no-cutree=1:no-sao=1:bframes=3` (constant QP, deblocking on) | per-block QP; structural checks |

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
  with the default of one slice per picture (the encode commands do not set slices); a multi-slice stream would need this handled before the check applies to it.
- No weighted prediction. The exact match on streams A and B indicates that none was applied; the check does not
  implement weighted prediction.

### Per-block QP (`verify_block_qp.py`, output in `verify_block_qp_output.txt`, stream D)

Stream D (log `data/x265_720_4s_cqp30.csv`) is encoded in x265's constant-QP mode with no per-block adjustment (`aq-mode=0`, `no-cutree=1`). The encoder
logs one QP per frame: 27 on I-slices, 30 on P-slices and 31 to 32 on B-slices (the slice-type offsets are the
encoder's). Every minimum coding block of a frame must carry that frame's QP from the encoder log. 96 frames, 1,382,400 minimum coding blocks: 0 mismatches. A negative control
(the same log with every QP shifted by one, `data/x265_720_4s_cqp30_shifted.csv`) fails on all 96 frames, so the check
discriminates; its output is `verify_block_qp_negative_control.txt`. The structural checks
also pass on stream D (`verify_output_stream_D_cqp.txt`; 10 PASS lines, no FAIL).

The stream D payloads are dumped by the command in the reproduction block (`$P $W/D.mkv 96 single $W/dumpD`); the
stream D encode and dump commands are listed there.

Limit: a constant-QP stream has one value per frame, so it cannot detect a transposed or mis-strided QP table on its
own. The per-block QP claim therefore covers the values in the table, not its spatial layout. The table uses the same minimum-coding-block indexing as the skip flags, which the structural checks test
spatially on stream C.

## Verdict

On the streams above: motion against the decoded pixels matches exactly (streams A and B); the prediction-unit boundary-strength rule holds on stream A; the structural and intra checks hold on streams C and D; frame QP matches the encoder's log on stream C; per-block QP matches the frame QPs of stream D's encoder log. Not verified: the inter zero-strength rule (the payload has no coefficients).

## Not verified

Not verified: the inter zero-strength rule (the payload has no coefficients).

- The inter zero-strength rule (no coefficients and the same motion gives strength 0). Coefficients are not in the
  payload, so this rule cannot be checked.

## Reproducing the results

Streams, payload dumps and Y-plane files are not committed (the dumps are large). The commands below produce every saved
output, in order. Set the variables first:

    MASTER=quality-enhancement/test-subjects/720p.mkv     # 720p source, from the repository root
    INSTALL=/path/to/patched/install                      # the patched library's install prefix (built from patches/)
    V=third_party/ffmpeg/verification
    W=$(mktemp -d)                                        # work directory
    P=$W/hevc_coding_probe                                # the probe binary, built below

Streams A, B and C (x265, preset medium, CRF 28, 4 s, 96 frames, B-frames 3, 8-bit 4:2:0); stream D is constant-QP
(qp=30), see below:

    ffmpeg -i $MASTER -t 4 -an -c:v libx265 -preset medium -crf 28 -pix_fmt yuv420p \
      -x265-params "no-sao=1:bframes=3:csv=$W/A.csv:csv-log-level=2" $W/A.mkv        # stream A
    ffmpeg -i $MASTER -t 4 -an -c:v libx265 -preset medium -crf 28 -pix_fmt yuv420p \
      -x265-params "no-sao=1:no-deblock=1:bframes=3:csv=$W/B.csv:csv-log-level=2" $W/B.mkv   # stream B
    ffmpeg -i $MASTER -t 4 -an -c:v libx265 -preset medium -crf 28 -pix_fmt yuv420p \
      -x265-params "bframes=3:csv=$W/C.csv:csv-log-level=2" $W/C.mkv                # stream C (SAO and deblocking on)

Probe build (against the installed patched library):

    cc -O2 -Wall -o $P third_party/ffmpeg/probe/hevc_coding_probe.c \
       $(PKG_CONFIG_PATH=$INSTALL/lib/pkgconfig pkg-config --cflags --libs libavcodec libavformat libavutil)

Payloads (single-threaded: the patch refuses frame and slice threads; the probe writes its CSV to stdout and exits
with an error if a dump file cannot be written):

    mkdir -p $W/dumpA $W/dumpB $W/dumpC
    $P $W/A.mkv 96 single $W/dumpA > $W/probe_A.csv
    $P $W/B.mkv 96 single $W/dumpB > $W/probe_B.csv
    $P $W/C.mkv 96 single $W/dumpC > $W/probe_C.csv

Luma (the Y plane of a yuv420p decode, not a gray conversion):

    ffmpeg -i $W/A.mkv -f rawvideo -pix_fmt yuv420p $W/A.yuv && python3 $V/extract_y.py $W/A.yuv 1280 720 $W/A_Y.raw
    ffmpeg -i $W/B.mkv -f rawvideo -pix_fmt yuv420p $W/B.yuv && python3 $V/extract_y.py $W/B.yuv 1280 720 $W/B_Y.raw

Checks, with the saved output they produce:

    python3 $V/verify_motion.py $W/dumpA $W/A_Y.raw 1280 720 96                  > $V/verify_motion_output.txt
    python3 $V/verify_motion.py $W/dumpB $W/B_Y.raw 1280 720 96 --deblocking-off > $V/verify_motion_output_deblock_off.txt
    python3 $V/verify_motion.py $W/dumpB $W/B_Y.raw 1280 720 96                  > $V/verify_motion_output_no_flag_stream_B.txt
    python3 $V/verify_payload.py $W/dumpC $W/C.csv                               > $V/verify_output.txt
    (cd $W/dumpC && shasum -a 256 frame_*.bin | shasum -a 256)                  > $V/payload_fingerprint_stream_C.txt

The QP checks use the logs in `data/`, copied from the work directory (a fresh run of the stream C probe with the current build is `data/probe_720_4s_rerun.csv`; `cmp` shows it is
identical to `data/probe_720_4s.csv`, see `data/probe_720_4s_rerun_check.txt`).

    cp $W/C.csv $V/data/x265_720_4s.csv
    cp $W/probe_C.csv $V/data/probe_720_4s.csv
    cp $W/A.csv $V/data/x265_720_4s_nosao.csv
    cp $W/probe_A.csv $V/data/probe_720_4s_nosao.csv

    python3 $V/qp_vs_x265.py $V/data/x265_720_4s.csv $V/data/probe_720_4s.csv   > $V/verify_qp_output.txt

Stream D (constant-QP mode) for the per-block QP check and its negative control:

    mkdir -p $W/dumpD
    ffmpeg -i $MASTER -t 4 -an -c:v libx265 -preset medium -pix_fmt yuv420p \
      -x265-params "qp=30:aq-mode=0:no-cutree=1:no-sao=1:bframes=3:csv=$W/D.csv:csv-log-level=2" $W/D.mkv
    $P $W/D.mkv 96 single $W/dumpD > $W/probe_D.csv
    cp $W/D.csv $V/data/x265_720_4s_cqp30.csv
    python3 $V/verify_block_qp.py $W/dumpD $V/data/x265_720_4s_cqp30.csv > $V/verify_block_qp_output.txt
    python3 $V/verify_payload.py $W/dumpD $V/data/x265_720_4s_cqp30.csv > $V/verify_output_stream_D_cqp.txt
    python3 $V/make_shifted_log.py $V/data/x265_720_4s_cqp30.csv 1 $V/data/x265_720_4s_cqp30_shifted.csv
    python3 $V/verify_block_qp.py $W/dumpD $V/data/x265_720_4s_cqp30_shifted.csv > $V/verify_block_qp_negative_control.txt   # expected FAIL, exit 1
    (cd $W/dumpD && shasum -a 256 frame_*.bin | shasum -a 256) > $V/payload_fingerprint_stream_D_cqp.txt

The stream C payload set's fingerprint is `fb1431a683ccf61ae34a0d083d38ab374a4289402aee217374ad5bb29e3643df`
(`payload_fingerprint_stream_C.txt`).
