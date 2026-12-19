"""Inter boundary-strength rule for the coded-block flag, from the payload, with a pixel anchor.

usage:
  verify_cbf_rule.py rule   DUMP_DIR_A
  verify_cbf_rule.py anchor DUMP_DIR_B LUMA_B_RAW WIDTH HEIGHT FRAMES

rule (stream A, deblocking on). Spec 8.7.2.4 for two inter units on the 8-sample grid, no intra on either side:
  (a) transform edge (the two units lie in different aligned transform squares), cbf_luma on either side: bS must be 1.
  (b) transform edge, no cbf on either side, the same motion (no motion test fires): bS must be 0.
  (c) transform edge, no cbf on either side, and a motion difference (the spec test: different reference pictures, a
      different number of motion vectors, or a vector difference of at least 4 quarter samples): bS must be at least 1.
  (d) prediction-unit edge (not a transform edge), the same motion: bS must be 0, whatever the cbf (cbf does not count on a
      non-transform edge).
  (e) prediction-unit edge (not a transform edge), motion differs: bS must be at least 1.
Categories (a) to (e) together cover every inter edge: transform edges with cbf (a), transform edges without cbf and with
or without motion difference (b, c), and non-transform edges with or without motion difference (d, e).
Each category with cases must agree with the rule on every case and reach MIN_CASES. A category with no cases in the
stream is reported as NOT COVERED: that is a coverage gap, not a pass.

anchor (stream B, deblocking off, SAO off). An inter unit with skip 0 and cbf 0 has no luma residual, so its decoded
luma must equal the motion-compensated prediction (verify_motion.mc). This ties the cbf plane to the bitstream
independently of the decoder's boundary-strength code. Must have MIN_CASES units and zero mismatches.

Prints PASS or FAIL per check; exits non-zero on FAIL or on an empty dump directory.
"""
import glob
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import verify_motion as vm  # noqa: E402

MIN_CASES = 1000


def load_cbf(path, mpw, mph):
    """Return (payload dict from verify_motion.load, cbf (bsh, bsw) array, tu (bsh, bsw) array)."""
    p = vm.load(path, mpw, mph)
    buf = open(path, "rb").read()
    log2cb, mcw, mch, bsw, bsh, _, _ = vm.HDR.unpack_from(buf, 0)
    n_pu, n_cb, n_bs = mpw * mph, mcw * mch, bsw * bsh
    o = vm.HDR.size + n_pu * 20 + 2 * n_cb + 2 * n_bs
    tu = np.frombuffer(buf, np.uint8, n_bs, o).reshape(bsh, bsw)
    o += n_bs
    cbf = np.frombuffer(buf, np.uint8, n_bs, o).reshape(bsh, bsw)
    o += n_bs
    assert o == len(buf), ("payload size", path)
    return p, cbf, tu


def origins(tu, rows, cols):
    """Aligned-square origin (in 4x4 units) of the transform block that contains each unit (rows, cols)."""
    k = tu[rows, cols].astype(np.int64)
    n = np.left_shift(1, np.maximum(k - 2, 0))
    return rows - rows % n, cols - cols % n


def classify(p, cbf, tu, ra, ca, rb, cb, bs, cats):
    """Add the cases of one set of edges (both orientations use this) to cats."""
    pf = p["pf"]
    inter = (pf[ra, ca] != 0) & (pf[rb, cb] != 0)
    if not inter.any():
        return
    cbf_any = (cbf[ra, ca] != 0) | (cbf[rb, cb] != 0)
    oa_r, oa_c = origins(tu, ra, ca)
    ob_r, ob_c = origins(tu, rb, cb)
    is_tu = (oa_r != ob_r) | (oa_c != ob_c)
    need = vm.motion_needs_bs1(p, ra, ca, rb, cb)
    m = inter & is_tu & cbf_any                                   # (a)
    cats["a"][0] += int(m.sum()); cats["a"][1] += int((m & (bs != 1)).sum())
    m = inter & is_tu & ~cbf_any & ~need                          # (b)
    cats["b"][0] += int(m.sum()); cats["b"][1] += int((m & (bs != 0)).sum())
    m = inter & is_tu & ~cbf_any & need                           # (c)
    cats["c"][0] += int(m.sum()); cats["c"][1] += int((m & (bs < 1)).sum())
    m = inter & ~is_tu & ~need                                    # (d)
    cats["d"][0] += int(m.sum()); cats["d"][1] += int((m & (bs != 0)).sum())
    m = inter & ~is_tu & need                                     # (e)
    cats["e"][0] += int(m.sum()); cats["e"][1] += int((m & (bs < 1)).sum())


def rule_check(dump_dir):
    paths = sorted(glob.glob(dump_dir + "/frame_*.bin"))
    if not paths:
        sys.exit("error: no frame_*.bin files in %s" % dump_dir)
    _, _, _, _, _, mpw, mph = vm.HDR.unpack_from(open(paths[0], "rb").read(vm.HDR.size), 0)
    cats = {"a": [0, 0], "b": [0, 0], "c": [0, 0], "d": [0, 0], "e": [0, 0]}   # [cases, violations]
    for path in paths:
        p, cbf, tu = load_cbf(path, mpw, mph)
        # vertical 8-grid edges: unit (r, c-1) | (r, c), c even, c >= 2; bS at row r, column c
        cv = np.arange(2, mpw, 2)
        rv, ccv = np.mgrid[0:mph, 0:cv.size]
        classify(p, cbf, tu, rv, cv[ccv] - 1, rv, cv[ccv], p["bsv"][rv, cv[ccv]], cats)
        # horizontal 8-grid edges: unit (r-1, c) | (r, c), r even, r >= 2; bS at row r / 4-column c
        kh = np.arange(2, mph, 2)
        rh_, chh = np.mgrid[0:kh.size, 0:mpw]
        classify(p, cbf, tu, kh[rh_] - 1, chh, kh[rh_], chh, p["bsh"][kh[rh_], chh], cats)
    names = {"a": "transform edge with cbf on either side: bS 1",
             "b": "transform edge, no cbf, same motion: bS 0",
             "c": "transform edge, no cbf, motion differs: bS at least 1",
             "d": "prediction-unit edge (not a transform edge), same motion: bS 0 (cbf ignored)",
             "e": "prediction-unit edge (not a transform edge), motion differs: bS at least 1"}
    ok = True
    for k in ("a", "b", "c", "d", "e"):
        n, bad = cats[k]
        if n == 0 and bad == 0:
            # no such edge in the stream: reported, not counted as a pass
            print("NOT COVERED category %s: no cases in this stream. %s" % (k, names[k]))
            continue
        good = n >= MIN_CASES and bad == 0
        ok = ok and good
        print("%s category %s: cases %d, violations %d (minimum cases %d). %s"
              % ("PASS" if good else "FAIL", k, n, bad, MIN_CASES, names[k]))
    sys.exit(0 if ok else 1)


def anchor_check(dump_dir, luma_path, W, H, T):
    frames = np.memmap(luma_path, dtype=np.uint8, mode="r", shape=(T, H, W))
    mpw, mph = W // 4, H // 4
    cases = mism = 0
    for f in range(T):
        p, cbf, tu = load_cbf("%s/frame_%05d.bin" % (dump_dir, f), mpw, mph)
        r_idx, c_idx = np.mgrid[0:mph, 0:mpw]
        skip = p["skip"][(r_idx * 4) >> p["log2cb"], (c_idx * 4) >> p["log2cb"]]
        sel = (p["pf"] != 0) & (skip == 0) & (cbf[:mph, :mpw] == 0)
        rr, cc = np.nonzero(sel)
        if rr.size == 0:
            continue
        X, Y = cc * 4, rr * 4
        pf = p["pf"][rr, cc]
        pred = np.zeros((rr.size, 4, 4), np.int32)
        p0 = p1 = None
        if (pf & 1).any():
            p0 = vm.mc(frames, np.where((pf & 1) != 0, p["rp"][rr, cc, 0], 0), X, Y,
                       p["mv"][rr, cc, 0], p["mv"][rr, cc, 1], H, W)
        if (pf & 2).any():
            p1 = vm.mc(frames, np.where((pf & 2) != 0, p["rp"][rr, cc, 1], 0), X, Y,
                       p["mv"][rr, cc, 2], p["mv"][rr, cc, 3], H, W)
        if p0 is not None:
            pred = np.where((pf == 1)[:, None, None], np.clip((p0 + 32) >> 6, 0, 255), pred)
        if p1 is not None:
            pred = np.where((pf == 2)[:, None, None], np.clip((p1 + 32) >> 6, 0, 255), pred)
        if p0 is not None and p1 is not None:
            pred = np.where((pf == 3)[:, None, None], np.clip((p0 + p1 + 64) >> 7, 0, 255), pred)
        dec = np.asarray(frames[f])[(Y[:, None, None] + np.arange(4)[None, :, None]),
                                    (X[:, None, None] + np.arange(4)[None, None, :])].astype(np.int32)
        cases += rr.size
        mism += int((pred != dec).any(axis=(1, 2)).sum())
    good = cases >= MIN_CASES and mism == 0
    print("%s pixel anchor: inter units with skip 0 and cbf 0 decode to their prediction: cases %d, mismatching units %d "
          "(minimum cases %d)" % ("PASS" if good else "FAIL", cases, mism, MIN_CASES))
    # negative control: units with cbf 1 (residual present) must not all match their prediction
    ccases = cmism = 0
    for f in range(T):
        p, cbf, tu = load_cbf("%s/frame_%05d.bin" % (dump_dir, f), mpw, mph)
        r_idx, c_idx = np.mgrid[0:mph, 0:mpw]
        skip = p["skip"][(r_idx * 4) >> p["log2cb"], (c_idx * 4) >> p["log2cb"]]
        sel = (p["pf"] != 0) & (skip == 0) & (cbf[:mph, :mpw] != 0)
        rr, cc = np.nonzero(sel)
        if rr.size == 0:
            continue
        X, Y = cc * 4, rr * 4
        pf = p["pf"][rr, cc]
        p0 = vm.mc(frames, np.where((pf & 1) != 0, p["rp"][rr, cc, 0], 0), X, Y, p["mv"][rr, cc, 0], p["mv"][rr, cc, 1], H, W)
        pred = np.clip((p0 + 32) >> 6, 0, 255)
        dec = np.asarray(frames[f])[(Y[:, None, None] + np.arange(4)[None, :, None]),
                                    (X[:, None, None] + np.arange(4)[None, None, :])].astype(np.int32)
        single = (pf == 1)
        ccases += int(single.sum())
        cmism += int(((pred != dec).any(axis=(1, 2)) & single).sum())
    ctrl = cmism > 0
    print("%s negative control: list-0 units with cbf 1 that do not decode to their prediction: %d of %d (must be > 0)"
          % ("PASS" if ctrl else "FAIL", cmism, ccases))
    sys.exit(0 if (good and ctrl) else 1)


if __name__ == "__main__":
    if len(sys.argv) >= 3 and sys.argv[1] == "rule":
        rule_check(sys.argv[2])
    elif len(sys.argv) >= 7 and sys.argv[1] == "anchor":
        anchor_check(sys.argv[2], sys.argv[3], int(sys.argv[4]), int(sys.argv[5]), int(sys.argv[6]))
    else:
        sys.exit(__doc__)
