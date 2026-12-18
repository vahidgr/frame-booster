import glob, struct, numpy as np
HDR = struct.Struct("<7i")
W, H = 1280, 720
Y = np.fromfile("luma.raw", np.uint8).reshape(-1, H, W).astype(np.float64)
bs_on, bs_off = [], []
tu_bad = tu_sq = 0
skip_ok = skip_tot = 0
intra_frames = []
hist_pos = []
for path in sorted(glob.glob("dump/frame_*.bin")):
    idx = int(path[-9:-4])
    buf = open(path, "rb").read()
    log2cb, mcw, mch, bsw, bsh, mpw, mph = HDR.unpack_from(buf, 0)
    off = HDR.size
    mv = np.frombuffer(buf, dtype=np.uint8, count=mpw*mph*12, offset=off).reshape(mph, mpw, 12); off += mpw*mph*12
    qp = np.frombuffer(buf, dtype=np.int8, count=mcw*mch, offset=off).reshape(mch, mcw); off += mcw*mch
    skip = np.frombuffer(buf, dtype=np.uint8, count=mcw*mch, offset=off).reshape(mch, mcw); off += mcw*mch
    bsv = np.frombuffer(buf, dtype=np.uint8, count=bsw*bsh, offset=off).reshape(bsh, bsw); off += bsw*bsh
    bsh_ = np.frombuffer(buf, dtype=np.uint8, count=bsw*bsh, offset=off).reshape(bsh, bsw); off += bsw*bsh
    tu = np.frombuffer(buf, dtype=np.uint8, count=bsw*bsh, offset=off).reshape(bsh, bsw); off += bsw*bsh
    assert off == len(buf)
    # intra frame check: every prediction block has pred_flag 0
    pf = mv[:, :, 10].astype(np.int8)  # pred_flag lives at byte 10 of each 12-byte record
    intra_frac = float((pf == 0).mean())
    intra_frames.append((idx, intra_frac))
    L = Y[idx]
    # boundary strengths on 8-px grid edges inside the picture
    for y4 in range(H // 4):
        for x4 in range(2, W // 4, 2):
            s_ = bsv[y4, x4]
            x = 4 * x4; y = 4 * y4
            step = np.abs(L[y:y+4, x] - L[y:y+4, x-1]).mean()
            (bs_on if s_ > 0 else bs_off).append(step)
    # transform squares inside the picture
    for y4 in range(H // 4):
        for x4 in range(W // 4):
            k = int(tu[y4, x4])
            if k < 2 or k > 6:
                tu_bad += 1; continue
            n = (1 << k) // 4
            if y4 % n or x4 % n: continue
            if y4 + n > H // 4 or x4 + n > W // 4: continue
            tu_sq += 1
            if (tu[y4:y4+n, x4:x4+n] != k).any():
                tu_bad += 1
    # skip coding blocks: all four 4x4 units of a skipped min CB carry a transform size >= 3
    for cy in range(mch):
        for cx in range(mcw):
            if skip[cy, cx]:
                y4, x4 = cy * 2, cx * 2
                if y4 + 2 > H // 4 or x4 + 2 > W // 4: continue
                skip_tot += 1
                if (tu[y4:y4+2, x4:x4+2] >= 3).all():
                    skip_ok += 1
print("frames", len(intra_frames))
print("intra fraction per frame: I-frame(s):", [(i, round(f,3)) for i, f in intra_frames if f > 0.99][:5], "min over all frames %.3f" % min(f for _, f in intra_frames))
b1, b0 = np.array(bs_on), np.array(bs_off)
print("edge step, boundary strength > 0: mean %.2f median %.2f (n=%d)" % (b1.mean(), np.median(b1), len(b1)))
print("edge step, boundary strength 0 : mean %.2f median %.2f (n=%d)" % (b0.mean(), np.median(b0), len(b0)))
print("fraction of strength>0 edges with step >= 2: %.3f ; of strength 0 edges: %.3f" % ((b1 >= 2).mean(), (b0 >= 2).mean()))
print("transform squares inside picture: %d, violations %d" % (tu_sq, tu_bad))
print("skipped min-CBs: %d, with transform size >= 3 on all four units: %d" % (skip_tot, skip_ok))
