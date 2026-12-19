"""Spatial-layout check of the per-block QP table, from the QP predictor rule (spec 8.6.1).

usage: verify_qg_rule.py DUMP_DIR CTB_LOG2 QG_LOG2

CTB_LOG2 and QG_LOG2 are the CTB size and the quantization-group size in luma samples, log2. They must be read from the
stream (SPS log2_diff_max_min_luma_coding_block_size, PPS diff_cu_qp_delta_depth: QG_LOG2 = CTB_LOG2 - depth).

Rule. A skipped coding unit that starts a quantization group (QG) carries no cu_qp_delta, so its QpY equals qPY_PRED.
A later CU in the same QG can code cu_qp_delta, so only the origin CU is tested. When the QG's left and above neighbours lie in the same CTB, qPY_PRED = (qp[left] + qp[above] + 1) >> 1, with
qp[left] and qp[above] the QpY of the minimum coding blocks there. The check applies to QG origins that are the start
of a CU no larger than the QG (so the origin is the first CU of the QG), that are skipped, and that are not on a CTB
left or top edge. A transposed or mis-strided QP table breaks the rule wherever left and above differ.

Controls (each must show mismatches, and prints PASS when it does): the same check with the table read one entry off (stride +1), and with the table transposed
(index col * min_cb_h + row). The check is PASS only when both show mismatches.

Geometry (reported, not a pass/fail check). The stream was meant to carry an addroi region (qoffset -0.2). In this
encoder build the lowest-QP band does not follow the requested rectangle: moving the region moves nothing (see
verify_qg_rule_geometry_stream_E.txt). So the region-of-interest geometry cannot serve as ground truth here, and the layout claim
rests on the predictor rule and its controls. The script prints the median QP inside minus outside the requested rectangle (luma x 160..800, y 240..420) for the
record; the band itself is printed by geometry_band.py.

Prints PASS or FAIL per check; exits non-zero on FAIL or on an empty dump directory.
"""
import glob
import struct
import sys

import numpy as np

HDR = struct.Struct("<7i")
MIN_INFORMATIVE = 1000

args = [a for a in sys.argv[1:] if not a.startswith("--")]
dump_dir, ctb_log2, qg_log2 = args[0], int(args[1]), int(args[2])

paths = sorted(glob.glob(dump_dir + "/frame_*.bin"))
if not paths:
    sys.exit("error: no frame_*.bin files in %s" % dump_dir)


def load(path):
    buf = open(path, "rb").read()
    log2cb, mcw, mch, bsw, bsh, mpw, mph = HDR.unpack_from(buf, 0)
    n_pu, n_cb, n_bs = mpw * mph, mcw * mch, bsw * bsh
    assert len(buf) == HDR.size + n_pu * 20 + 2 * n_cb + 4 * n_bs, ("payload size", path)
    o = HDR.size + n_pu * 20
    qp = np.frombuffer(buf, np.int8, n_cb, o).reshape(mch, mcw).astype(np.int32)
    o += n_cb
    skip = np.frombuffer(buf, np.uint8, n_cb, o).reshape(mch, mcw)
    o += n_cb + 2 * n_bs                                   # bs_ver, bs_hor
    tu = np.frombuffer(buf, np.uint8, n_bs, o).reshape(bsh, bsw)
    return log2cb, mcw, mch, bsw, qp, skip, tu


def rule_counts(qp, skip, tu, log2cb, mcw, mch, bsw, read):
    """Return (checked, informative, mismatches) for the QG origins of one frame; read(r, c) gives the table value."""
    q = (1 << (qg_log2 - log2cb))                 # QG size in minimum coding blocks
    c = (1 << (ctb_log2 - log2cb))                # CTB size in minimum coding blocks
    checked = informative = mism = 0
    for r in range(q, mch, q):
        if r % c == 0:
            continue                              # above neighbour in another CTB
        for col in range(q, mcw, q):
            if col % c == 0:
                continue                          # left neighbour in another CTB
            if skip[r, col] != 1:
                continue
            # the CU at this origin must not exceed the QG: its size is recorded by tu (4x4 units) for skipped CUs
            cu_log2 = int(tu[(r * (1 << log2cb)) >> 2, (col * (1 << log2cb)) >> 2])
            if cu_log2 > qg_log2:
                continue
            left, above = read(r, col - 1), read(r - 1, col)
            pred = (left + above + 1) >> 1
            checked += 1
            if left != above:
                informative += 1
            if read(r, col) != pred:
                mism += 1
    return checked, informative, mism


tot = {"identity": [0, 0, 0], "stride": [0, 0, 0], "transposed": [0, 0, 0]}
roi_inside, roi_outside = [], []
for idx, path in enumerate(paths):
    log2cb, mcw, mch, bsw, qp, skip, tu = load(path)
    flat = qp.reshape(-1)
    n = flat.size
    # identity reading
    ident = lambda r, c: int(qp[r, c])
    # stride reading: one entry off in raster order
    stride = lambda r, c: int(flat[min(r * mcw + c + 1, n - 1)])
    # transposed reading: index col * min_cb_h + row
    trans = lambda r, c: int(flat[c * mch + r])
    for name, fn in (("identity", ident), ("stride", stride), ("transposed", trans)):
        ch, inf, mm = rule_counts(qp, skip, tu, log2cb, mcw, mch, bsw, fn)
        tot[name][0] += ch
        tot[name][1] += inf
        tot[name][2] += mm
    if idx == 0:
        # region of interest: the requested addroi rectangle (not verified as the encoder's placement), luma x 160..800, y 240..420
        ys = np.arange(mch)[:, None] * (1 << log2cb)
        xs = np.arange(mcw)[None, :] * (1 << log2cb)
        inside = (xs >= 160) & (xs < 800) & (ys >= 240) & (ys < 420)
        roi_inside = qp[inside].tolist()
        roi_outside = qp[~inside].tolist()

id_ch, id_inf, id_mm = tot["identity"]
print("QG origins checked %d, informative (left != above) %d, mismatches %d (identity reading)" % (id_ch, id_inf, id_mm))
ok_rule = id_mm == 0 and id_inf >= MIN_INFORMATIVE and id_ch > 0
print("%s predictor rule holds on every checked QG (informative cases %d, minimum %d)"
      % ("PASS" if ok_rule else "FAIL", id_inf, MIN_INFORMATIVE))
for name in ("stride", "transposed"):
    ch, inf, mm = tot[name]
    ok_ctrl = mm > 0
    print("%s control %s reading: checked %d, mismatches %d (must be > 0)" %
          ("PASS" if ok_ctrl else "FAIL", name, ch, mm))
diff = float(np.median(roi_inside) - np.median(roi_outside))
print("info: region-of-interest median QP inside minus outside = %.1f (requested rectangle; not ground truth, see the docstring)" % diff)
ok_ctrl_all = tot["stride"][2] > 0 and tot["transposed"][2] > 0
sys.exit(0 if (ok_rule and ok_ctrl_all) else 1)
