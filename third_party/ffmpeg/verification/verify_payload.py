"""Step 3 verification of the HEVC coding-info payload, both edge directions, every violation counted.

usage: verify_payload.py DUMP_DIR X265_CSV [W H]
  DUMP_DIR: frame_NNNNN.bin files from ../probe/hevc_coding_probe.c (output order, index = POC for this clip)
  X265_CSV: x265 --csv log (frame types and QP, by POC)
Payload layout (public type declared by patch 0001, motion record extended by patch 0010): a header of seven int32 values;
motion 20 B per 4x4 PU (mv at bytes 0-7, ref_idx at 8-9, pred_flag at byte 10, ref POCs at 12-19); qp int8
per min CB; skip uint8 per min CB; bs_ver, bs_hor, tu_log2 uint8 per 4x4 luma unit on a (w>>2)+1 grid.
Exits non-zero if any check fails."""
import csv, glob, struct, sys
import numpy as np

HDR = struct.Struct("<7i")
dump_dir, x265_csv = sys.argv[1], sys.argv[2]
W = int(sys.argv[3]) if len(sys.argv) > 3 else 1280
H = int(sys.argv[4]) if len(sys.argv) > 4 else 720
nx, ny = W // 4, H // 4

types = {}
for r in csv.reader(open(x265_csv)):
    if r and r[0].strip() not in ("Layer", ""):
        try:
            types[int(r[3])] = r[2].strip()
        except (ValueError, IndexError):
            pass

fails = []
def check(name, ok, detail=""):
    print(("PASS " if ok else "FAIL ") + name + (" " + detail if detail else ""))
    if not ok:
        fails.append(name)

tot = dict(size6=0, size6_skip=0, skip_edge_unchecked=0, units=0, bad_k=0, outside=0, nonuniform=0, skip_cb=0, skip_bad=0,
           v_edges=0, v_bs=0, v_bs_tu=0, v_tu=0, v_tu_bs=0, v_intra=0, v_intra_bad=0,
           h_edges=0, h_bs=0, h_bs_tu=0, h_tu=0, h_tu_bs=0, h_intra=0, h_intra_bad=0, frames=0, i_frames=0, i_bad=0)

paths = sorted(glob.glob(dump_dir + "/frame_*.bin"))
if not paths:
    sys.exit("error: no frame_*.bin files in %s" % dump_dir)
for path in paths:
    poc = int(path[-9:-4])
    buf = open(path, "rb").read()
    log2cb, mcw, mch, bsw, bsh, mpw, mph = HDR.unpack_from(buf, 0)
    assert (mpw, mph) == (nx, ny), ("PU grid", mpw, mph, nx, ny)
    assert log2cb == 3, ("min CB is not 8 luma samples", log2cb)   # the skip check below assumes 2x2 units
    off = HDR.size
    mv = np.frombuffer(buf, np.uint8, mpw * mph * 20, off).reshape(mph, mpw, 20); off += mpw * mph * 20
    off += mcw * mch                                         # qp (not checked here)
    skip = np.frombuffer(buf, np.uint8, mcw * mch, off).reshape(mch, mcw); off += mcw * mch
    bsv = np.frombuffer(buf, np.uint8, bsw * bsh, off).reshape(bsh, bsw)[:ny, :nx]; off += bsw * bsh
    bsho = np.frombuffer(buf, np.uint8, bsw * bsh, off).reshape(bsh, bsw)[:ny, :nx]; off += bsw * bsh
    tu = np.frombuffer(buf, np.uint8, bsw * bsh, off).reshape(bsh, bsw)[:ny, :nx]; off += bsw * bsh
    off += bsw * bsh                                         # cbf_luma (checked by verify_cbf_rule.py)
    assert off == len(buf), ("payload size", off, len(buf))
    pf = mv[:, :, 10].astype(np.int8)
    tot["frames"] += 1

    # transform blocks: each unit belongs to the aligned square of its size that contains it. That square must lie
    # inside the picture, hold one size, and that size must be 2..6.
    ox = np.full((ny, nx), -1, np.int32); oy = np.full((ny, nx), -1, np.int32)
    for y in range(ny):
        for x in range(nx):
            tot["units"] += 1
            k = int(tu[y, x])
            if k < 2 or k > 6:                      # 2..5: transform blocks; 6: a 64x64 CU size record (the script does not check which CUs have no transform tree)
                tot["bad_k"] += 1
                continue
            if k == 6:
                tot["size6"] += 1
                if skip[y // 2, x // 2]:
                    tot["size6_skip"] += 1
            n = 1 << (k - 2)
            x0, y0 = x - x % n, y - y % n
            if x0 + n > nx or y0 + n > ny:
                tot["outside"] += 1
                continue
            if (tu[y0:y0 + n, x0:x0 + n] != k).any():
                tot["nonuniform"] += 1
                continue
            ox[y, x] = x0; oy[y, x] = y0
    # skipped min CBs (2x2 units): the four units share one transform size of log2 >= 3 (8 samples)
    for cy in range(mch):
        for cx in range(mcw):
            if not skip[cy, cx]:
                continue
            tot["skip_cb"] += 1
            y4, x4 = 2 * cy, 2 * cx
            if y4 + 2 > ny or x4 + 2 > nx:
                tot["skip_edge_unchecked"] += 1
                continue
            ks = tu[y4:y4 + 2, x4:x4 + 2]
            if not ((ks == ks[0, 0]).all() and ks[0, 0] >= 3):
                tot["skip_bad"] += 1
    # transform edges: origin of the square on either side differs
    # 8-sample grid: vertical edges at x a multiple of 8 (x steps by 2 units), horizontal edges at y a multiple of 8
    for y in range(ny):
        for x in range(2, nx, 2):
            tot["v_edges"] += 1
            is_tu = ox[y, x - 1] != ox[y, x] or oy[y, x - 1] != oy[y, x]
            bs = bsv[y, x]
            if not is_tu and pf[y, x - 1] != 0 and pf[y, x] != 0 and ((mv[y, x - 1, :10] != mv[y, x, :10]).any() or (mv[y, x - 1, 12:20] != mv[y, x, 12:20]).any()):
                tot["pu_off_tu"] = tot.get("pu_off_tu", 0) + 1       # motion changes across a non-transform edge
                if bs == 0:
                    tot["pu_off_tu_bs0"] = tot.get("pu_off_tu_bs0", 0) + 1
            if bs > 0:
                tot["v_bs"] += 1
                if is_tu: tot["v_bs_tu"] += 1
            if is_tu:
                tot["v_tu"] += 1
                if bs > 0: tot["v_tu_bs"] += 1
                if pf[y, x - 1] == 0 or pf[y, x] == 0:
                    tot["v_intra"] += 1
                    if bs != 2: tot["v_intra_bad"] += 1
    for y in range(2, ny, 2):
        for x in range(nx):
            tot["h_edges"] += 1
            is_tu = ox[y - 1, x] != ox[y, x] or oy[y - 1, x] != oy[y, x]
            bs = bsho[y, x]
            if not is_tu and pf[y - 1, x] != 0 and pf[y, x] != 0 and ((mv[y - 1, x, :10] != mv[y, x, :10]).any() or (mv[y - 1, x, 12:20] != mv[y, x, 12:20]).any()):
                tot["pu_off_tu"] = tot.get("pu_off_tu", 0) + 1
                if bs == 0:
                    tot["pu_off_tu_bs0"] = tot.get("pu_off_tu_bs0", 0) + 1
            if bs > 0:
                tot["h_bs"] += 1
                if is_tu: tot["h_bs_tu"] += 1
            if is_tu:
                tot["h_tu"] += 1
                if bs > 0: tot["h_tu_bs"] += 1
                if pf[y - 1, x] == 0 or pf[y, x] == 0:
                    tot["h_intra"] += 1
                    if bs != 2: tot["h_intra_bad"] += 1
    # intra frames: the encoder says I; every prediction unit must be intra
    if poc not in types:
        tot["no_type"] = tot.get("no_type", 0) + 1
    if types.get(poc, "").upper().startswith("I"):   # I-SLICE, or i-SLICE for a scene-cut I-frame
        tot["i_frames"] += 1
        tot.setdefault("i_pocs", []).append(poc)
        if not (pf == 0).all():
            tot["i_bad"] += 1

print("frames %d, units %d, I-frames %d, frames without an encoder type %d" % (tot["frames"], tot["units"], tot["i_frames"], tot.get("no_type", 0)))
check("transform/CU sizes are log2 2..6 (6 = CU without a transform tree)", tot["bad_k"] == 0, "(violations %d)" % tot["bad_k"])
check("each unit's aligned square of its size lies inside the picture", tot["outside"] == 0, "(violations %d)" % tot["outside"])
check("each unit's aligned square holds one transform size", tot["nonuniform"] == 0, "(violations %d)" % tot["nonuniform"])
check("skipped min CBs: one transform size >= 8 across the CB", tot["skip_bad"] == 0,
      "(%d skipped, violations %d)" % (tot["skip_cb"], tot["skip_bad"]))
check("boundary strength > 0 only on transform edges (vertical, 8-sample grid)", tot["v_bs"] == tot["v_bs_tu"],
      "(%d of %d)" % (tot["v_bs_tu"], tot["v_bs"]))
check("boundary strength > 0 only on transform edges (horizontal, 8-sample grid)", tot["h_bs"] == tot["h_bs_tu"],
      "(%d of %d)" % (tot["h_bs_tu"], tot["h_bs"]))
check("transform edge touching intra has strength 2 (vertical)", tot["v_intra_bad"] == 0,
      "(%d cases, violations %d)" % (tot["v_intra"], tot["v_intra_bad"]))
check("transform edge touching intra has strength 2 (horizontal)", tot["h_intra_bad"] == 0,
      "(%d cases, violations %d)" % (tot["h_intra"], tot["h_intra_bad"]))
print("info: intra-typed frames (POC) %s" % tot.get("i_pocs", []))
check("every frame has an encoder type", tot.get("no_type", 0) == 0, "(frames without a type %d)" % tot.get("no_type", 0))
check("I-frames (encoder type I or i) are fully intra", tot["i_bad"] == 0, "(%d I-frames, violations %d)" % (tot["i_frames"], tot["i_bad"]))
print("info: transform/CU size 6 units %d (on skipped min CBs %d)" % (tot["size6"], tot["size6_skip"]))
print("info: skipped min CBs on the picture edge, not checked: %d" % tot["skip_edge_unchecked"])
print("info: inter edges off transform edges where the motion vector or reference index changes: %d (of these with strength 0: %d)" % (tot.get("pu_off_tu", 0), tot.get("pu_off_tu_bs0", 0)))
print("info: transform edges %d vertical, %d horizontal; strength > 0 on %.1f%% of transform edges (v) and %.1f%% (h)" % (
    tot["v_tu"], tot["h_tu"], 100.0 * tot["v_tu_bs"] / max(tot["v_tu"], 1), 100.0 * tot["h_tu_bs"] / max(tot["h_tu"], 1)))
sys.exit(1 if fails else 0)
