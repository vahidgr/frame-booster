"""Motion check for the HEVC coding-info payload (decoder step 3, motion part).

usage: verify_motion.py DUMP_DIR LUMA_RAW WIDTH HEIGHT FRAMES [--deblocking-off]

--deblocking-off  the stream was encoded with deblocking disabled: the boundary-strength check is then reported as
                  not applicable. Without the flag, zero strengths on a motion change are a FAIL.

DUMP_DIR  frame_NNNNN.bin payloads from ../probe/hevc_coding_probe.c (format: 20-byte motion records, see
          libavutil/hevc_coding_info.h as added by patch 0010)
LUMA_RAW  the Y plane of a yuv420p decode, 8-bit, frames in output order (index = POC for the test clip). Use the
          Y plane itself: a gray conversion rescales levels (16..235 to 0..255), which changes the interpolation
          rounding and produces false mismatches. The clip must be 8-bit with SAO off, so that decoded pixels equal
          the deblocked reconstruction.

Two checks, each reported as PASS or FAIL with counts:
  1. Motion against pixels. For each 4x4 inter unit in a skipped CU (no residual) whose samples no deblocking
     filter can touch (every 8-sample-grid edge within its filter support has boundary strength 0), the decoded
     luma must equal the HEVC luma interpolation of the reference picture at the unit's motion vector, using
     the reference POC from the payload. Uni-prediction: (p + 32) >> 6. Bi-prediction: (p0 + p1 + 64) >> 7.
  2. Prediction-unit boundary strength. Where two inter units on the 8-sample grid differ in motion by the spec's
     test (8.7.2.4: different reference pictures or a different number of motion vectors, or a motion vector
     difference of at least 4 quarter samples, matched by reference picture), the boundary strength on that edge
     must be at least 1. Coefficients are not in the payload, so the converse is not tested. Pictures are compared
     by POC, not by list slot. The exporter writes zero strengths when a slice has deblocking disabled; that case
     is reported as not applicable only when --deblocking-off is given.
"""
import struct
import sys

import numpy as np

HDR = struct.Struct("<7i")
NOREF = -2147483648
# HEVC luma interpolation filters, indexed by quarter-sample fraction. Index 0 is a unit impulse at tap 3.
FILT = np.array([[0, 0, 0, 1, 0, 0, 0, 0],
                 [-1, 4, -10, 58, 17, -5, 1, 0],
                 [-1, 4, -11, 40, 40, -11, 4, -1],
                 [0, 1, -5, 17, 58, -10, 4, -1]], dtype=np.int32)


def load(path, mpw_expect, mph_expect):
    buf = open(path, "rb").read()
    log2cb, mcw, mch, bsw, bsh, mpw, mph = HDR.unpack_from(buf, 0)
    assert (mpw, mph) == (mpw_expect, mph_expect), ("PU grid", mpw, mph)
    n_pu, n_cb, n_bs = mpw * mph, mcw * mch, bsw * bsh
    o = HDR.size
    rec = np.frombuffer(buf, np.uint8, n_pu * 20, o).reshape(mph, mpw, 20)
    o += n_pu * 20 + n_cb                      # skip qp
    skip = np.frombuffer(buf, np.uint8, n_cb, o).reshape(mch, mcw)
    o += n_cb
    bsv = np.frombuffer(buf, np.uint8, n_bs, o).reshape(bsh, bsw)
    o += n_bs
    bsho = np.frombuffer(buf, np.uint8, n_bs, o).reshape(bsh, bsw)
    o += n_bs
    o += n_bs                                  # tu_log2 plane, not used here
    o += n_bs                                  # cbf_luma plane, not used here
    assert o == len(buf), ("payload size", o, len(buf))
    mv = rec[:, :, 0:8].copy().view("<i2").reshape(mph, mpw, 4).astype(np.int32)
    pf = rec[:, :, 10].copy().view(np.int8).reshape(mph, mpw).astype(np.int32)
    rp = rec[:, :, 12:20].copy().view("<i4").reshape(mph, mpw, 2)
    return dict(log2cb=log2cb, mcw=mcw, bsv=bsv, bsh=bsho, skip=skip, mv=mv, pf=pf, rp=rp)


def mc(frames, poc, x0, y0, mvx, mvy, H, W):
    """Interpolated 14-bit prediction for 4x4 units (N,4,4). frames: (T,H,W) uint8."""
    xi = x0 + (mvx >> 2)
    yi = y0 + (mvy >> 2)
    xf = mvx & 3
    yf = mvy & 3
    d = np.arange(-3, 8)                      # 11 samples: 4 outputs and 8 taps need offsets -3..+7
    rows = np.clip(yi[:, None] + d[None, :], 0, H - 1)
    cols = np.clip(xi[:, None] + d[None, :], 0, W - 1)
    R = frames[poc[:, None, None], rows[:, :, None], cols[:, None, :]].astype(np.int32)  # (N,11,11)
    fx = FILT[xf]
    fy = FILT[yf]
    Hh = np.zeros((R.shape[0], 11, 4), np.int32)
    for k in range(8):
        Hh += fx[:, k, None, None] * R[:, :, k:k + 4]
    V = np.zeros((R.shape[0], 4, 4), np.int32)
    for k in range(8):
        V += fy[:, k, None, None] * Hh[:, k:k + 4, :]
    both = (xf != 0) & (yf != 0)
    full = (xf == 0) & (yf == 0)
    pred = np.where(both[:, None, None], V >> 6, V)
    pred = np.where(full[:, None, None], R[:, 3:7, 3:7] << 6, pred)   # R[:, 3 + i, 3 + j] is the sample at (i, j)
    return pred


def main():
    args = [a for a in sys.argv[1:] if a != "--deblocking-off"]
    deblock_off = len(args) != len(sys.argv) - 1
    dump_dir, luma_path, W, H, T = args[0], args[1], int(args[2]), int(args[3]), int(args[4])
    frames = np.memmap(luma_path, dtype=np.uint8, mode="r", shape=(T, H, W))
    mpw, mph = W // 4, H // 4

    n_inter_skip = n_safe = n_units_ok = n_pixels_bad = 0
    n_units_bad = 0
    n_bi = n_frac = 0
    bs_nonzero_units = 0
    bad_examples = []
    pu_edges = pu_edges_bs0 = 0
    for f in range(T):
        p = load("%s/frame_%05d.bin" % (dump_dir, f), mpw, mph)
        r_idx, c_idx = np.mgrid[0:mph, 0:mpw]
        x0 = c_idx * 4
        y0 = r_idx * 4
        log2cb = p["log2cb"]
        skip_unit = p["skip"][(y0 >> log2cb), (x0 >> log2cb)] != 0

        # deblocking safety: the one 8-grid vertical/horizontal edge whose filter support (e-3..e+2) reaches
        # this 4x4 unit, must have boundary strength 0 (or lie on the picture edge)
        ev = 8 * ((x0 + 4) // 8)
        eh = 8 * ((y0 + 4) // 8)
        bsv_at = p["bsv"][r_idx, np.minimum(ev // 4, p["bsv"].shape[1] - 1)]
        bsh_at = p["bsh"][np.minimum(eh // 4, p["bsh"].shape[0] - 1), c_idx]
        safe_v = (ev <= 0) | (ev >= W) | (bsv_at == 0)
        safe_h = (eh <= 0) | (eh >= H) | (bsh_at == 0)

        inter = p["pf"] != 0
        cand = inter & skip_unit
        n_inter_skip += int(cand.sum())
        sel = cand & safe_v & safe_h
        n_safe += int(sel.sum())

        # 1. motion against pixels
        rr, cc = np.nonzero(sel)
        if rr.size:
            X = cc * 4
            Y = rr * 4
            pred_sum = np.zeros((rr.size, 4, 4), np.int32)
            weights = np.zeros(rr.size, np.int32)
            uni = np.zeros((rr.size, 4, 4), np.int32)
            pf = p["pf"][rr, cc]
            n_bi += int((pf == 3).sum())
            mvs = p["mv"][rr, cc]
            n_frac += int((((pf & 1) != 0) & (((mvs[:, 0] | mvs[:, 1]) & 3) != 0)).sum()
                          + (((pf & 2) != 0) & (((mvs[:, 2] | mvs[:, 3]) & 3) != 0)).sum())
            ref = {}
            for lst in (0, 1):
                use = (pf & (1 << lst)) != 0
                if not use.any():
                    continue
                poc = p["rp"][rr, cc, lst]
                assert (poc[use] >= 0).all() and (poc[use] < T).all(), "POC outside the clip"
                mvx = p["mv"][rr, cc, 2 * lst]
                mvy = p["mv"][rr, cc, 2 * lst + 1]
                ref[lst] = (use, mc(frames, np.where(use, poc, 0), X, Y, mvx, mvy, H, W))
            # combine: bi where both lists used, else the single list
            both = ((pf & 3) == 3)
            pred = np.zeros((rr.size, 4, 4), np.int32)
            if 0 in ref:
                u0, p0 = ref[0]
            if 1 in ref:
                u1, p1 = ref[1]
            single0 = (pf == 1)
            single1 = (pf == 2)
            pred = np.where(single0[:, None, None], (p0 + 32) >> 6, pred) if 0 in ref else pred
            pred = np.where(single1[:, None, None], (p1 + 32) >> 6, pred) if 1 in ref else pred
            if 0 in ref and 1 in ref:
                pred = np.where(both[:, None, None], (p0 + p1 + 64) >> 7, pred)
            pred = np.clip(pred, 0, 255)
            dec = np.asarray(frames[f])[(Y[:, None, None] + np.arange(4)[None, :, None]),
                                        (X[:, None, None] + np.arange(4)[None, None, :])].astype(np.int32)
            mism = (pred != dec).any(axis=(1, 2))
            n_units_bad += int(mism.sum())
            n_pixels_bad += int((pred != dec).sum())
            n_units_ok += int((~mism).sum())
            for k in np.nonzero(mism)[0][:2]:
                if len(bad_examples) < 4:
                    bad_examples.append((f, int(X[k]), int(Y[k]), int(pf[k]), pred[k].tolist()[0], dec[k].tolist()[0]))

        # 2. prediction-unit boundary strength on the 8-sample grid
        # vertical edges between (r, c-1) and (r, c), c*4 multiple of 8
        bs_nonzero_units += int((p["bsv"] != 0).sum() + (p["bsh"] != 0).sum())
        kv = np.arange(2, mpw, 2)                     # unit columns whose left edge is on the 8 grid
        if kv.size:
            rv, cv_ = np.mgrid[0:mph, 0:kv.size]
            ca, cb = kv[cv_] - 1, kv[cv_]
            need = motion_needs_bs1(p, rv, ca, rv, cb)
            bs = p["bsv"][rv, cb]
            pu_edges += int(need.sum())
            pu_edges_bs0 += int((need & (bs == 0)).sum())
        kh = np.arange(2, mph, 2)
        if kh.size:
            rh_, ch_ = np.mgrid[0:kh.size, 0:mpw]
            ra, rb = kh[rh_] - 1, kh[rh_]
            need = motion_needs_bs1(p, ra, ch_, rb, ch_)
            bs = p["bsh"][kh[rh_], ch_]
            pu_edges += int(need.sum())
            pu_edges_bs0 += int((need & (bs == 0)).sum())

    total = n_units_ok + n_units_bad
    print("frames %d, inter units in skipped CUs %d, deblocking-safe %d, compared %d" %
          (T, n_inter_skip, n_safe, total))
    print("%s motion matches pixels exactly (units with a mismatch: %d of %d, mismatching samples: %d)" %
          ("PASS" if n_units_bad == 0 and total > 0 else "FAIL", n_units_bad, total, n_pixels_bad))
    print("info: compared units that are bi-predicted: %d; with a fractional motion vector in a used list: %d" % (n_bi, n_frac))
    for ex in bad_examples:
        print("  example frame %d x %d y %d pred_flag %d pred %s decoded %s" % ex)
    print("info: boundary-strength entries greater than zero over all frames: %d" % bs_nonzero_units)
    if deblock_off:
        print("NOT APPLICABLE prediction-unit boundary strength: the stream was encoded with deblocking disabled")
        pu_ok = True
    else:
        print("%s prediction-unit edges with differing motion have boundary strength >= 1 (edges: %d, with strength 0: %d)" %
              ("PASS" if pu_edges_bs0 == 0 else "FAIL", pu_edges, pu_edges_bs0))
        pu_ok = pu_edges_bs0 == 0
    ok = n_units_bad == 0 and total > 0 and pu_ok
    sys.exit(0 if ok else 1)


def _far(m, n):
    return max(abs(m[0] - n[0]), abs(m[1] - n[1])) >= 4


def _needs_bs1(pa, pb):
    """pa, pb: lists of (poc, mvx, mvy) for the used lists of each unit, in list order (spec 8.7.2.4)."""
    if len(pa) != len(pb):
        return True
    if sorted(x[0] for x in pa) != sorted(x[0] for x in pb):
        return True                                   # different reference pictures
    if len(pa) == 1:
        return _far(pa[0][1:], pb[0][1:])
    if len(pa) == 2:
        if pa[0][0] != pa[1][0]:                      # two different pictures: compare the vectors per picture
            qa = {x[0]: x[1:] for x in pa}
            qb = {x[0]: x[1:] for x in pb}
            return any(_far(qa[k], qb[k]) for k in qa)
        # both vectors refer to the same picture: both pairings must fail for bs 1
        straight = _far(pa[0][1:], pb[0][1:]) or _far(pa[1][1:], pb[1][1:])
        crossed = _far(pa[0][1:], pb[1][1:]) or _far(pa[1][1:], pb[0][1:])
        return straight and crossed
    return False


def _units_motion(p, r, c):
    out = []
    pf = int(p["pf"][r, c])
    for lst in (0, 1):
        if pf & (1 << lst):
            out.append((int(p["rp"][r, c, lst]), int(p["mv"][r, c, 2 * lst]), int(p["mv"][r, c, 2 * lst + 1])))
    return out


def motion_needs_bs1(p, ra, ca, rb, cb):
    """Boolean array over the edge positions: both units inter and the motion test of 8.7.2.4 says bs >= 1.
    (ra, ca) and (rb, cb) are the unit coordinates on the two sides of each edge (4x4 units, same shape).
    Candidates are first filtered by a raw difference: identical motion never needs bs 1."""
    pfa, pfb = p["pf"][ra, ca], p["pf"][rb, cb]
    rpa, rpb = p["rp"][ra, ca], p["rp"][rb, cb]
    mva, mvb = p["mv"][ra, ca], p["mv"][rb, cb]
    raw_diff = (pfa != pfb) | (((pfa & 1) != 0) & ((rpa[..., 0] != rpb[..., 0]) | (mva[..., 0] != mvb[..., 0]) | (mva[..., 1] != mvb[..., 1]))) \
        | (((pfa & 2) != 0) & ((rpa[..., 1] != rpb[..., 1]) | (mva[..., 2] != mvb[..., 2]) | (mva[..., 3] != mvb[..., 3])))
    cand = (pfa != 0) & (pfb != 0) & raw_diff
    out = np.zeros(cand.shape, bool)
    for idx in zip(*np.nonzero(cand)):
        out[idx] = _needs_bs1(_units_motion(p, ra[idx], ca[idx]), _units_motion(p, rb[idx], cb[idx]))
    return out


if __name__ == "__main__":
    main()
