"""Per-block QP check for the HEVC coding-info payload, on a constant-QP stream.

usage: verify_block_qp.py DUMP_DIR X265_CSV

A stream encoded with constant QP (x265 qp=..., aq-mode=0, no-cutree=1) has one slice QP per frame, and no
per-block QP adjustment, so every minimum coding block of a frame must carry that frame's QP from the encoder log.
Each frame's qp table (int8, one entry per minimum coding block) is compared with the encoder's QP for that POC.

Scope: this checks the values of the per-block QP table against an independent source. A constant-QP stream cannot
detect a transposed or mis-strided table on its own, because every entry is the same; the table uses the same
minimum-coding-block indexing as the skip flags, which verify_payload.py checks spatially.

Prints PASS or FAIL with counts; exits non-zero on FAIL or on an empty dump directory.
"""
import csv
import glob
import struct
import sys

HDR = struct.Struct("<7i")

dump_dir, x265_csv = sys.argv[1], sys.argv[2]
paths = sorted(glob.glob(dump_dir + "/frame_*.bin"))
if not paths:
    sys.exit("error: no frame_*.bin files in %s" % dump_dir)

qp_by_poc = {}
for r in csv.reader(open(x265_csv)):
    if not r or r[0].strip() in ("Layer", ""):
        continue
    try:
        qp_by_poc[int(r[3])] = float(r[4])
    except (ValueError, IndexError):
        continue

frames = min_cbs = mismatched_frames = mismatched_cbs = missing = 0
distinct_bad = []
for path in paths:
    poc = int(path[-9:-4])
    buf = open(path, "rb").read()
    log2cb, mcw, mch, bsw, bsh, mpw, mph = HDR.unpack_from(buf, 0)
    n_pu, n_cb, n_bs = mpw * mph, mcw * mch, bsw * bsh
    if len(buf) != HDR.size + n_pu * 20 + 2 * n_cb + 3 * n_bs:   # header, motion, qp, skip, three planes
        sys.exit("error: payload size %d in %s" % (len(buf), path))
    off = HDR.size + n_pu * 20
    qp = bytearray(buf[off:off + n_cb])
    qp = [b - 256 if b > 127 else b for b in qp]        # int8
    frames += 1
    min_cbs += n_cb
    if poc not in qp_by_poc:
        missing += 1
        continue
    expect = int(round(qp_by_poc[poc]))
    bad = sum(1 for v in qp if v != expect)
    if bad:
        mismatched_frames += 1
        mismatched_cbs += bad
        if len(distinct_bad) < 3:
            distinct_bad.append((poc, expect, sorted(set(qp))[:6]))

print("frames %d, minimum coding blocks %d, frames without an encoder QP %d" % (frames, min_cbs, missing))
print("%s per-block QP equals the frame QP of the encoder log (frames with a mismatch: %d, blocks with a mismatch: %d)"
      % ("PASS" if mismatched_frames == 0 and missing == 0 and frames > 0 else "FAIL", mismatched_frames, mismatched_cbs))
for poc, expect, vals in distinct_bad:
    print("  example POC %d: expected %d, table values %s" % (poc, expect, vals))
sys.exit(0 if mismatched_frames == 0 and missing == 0 and frames > 0 else 1)
