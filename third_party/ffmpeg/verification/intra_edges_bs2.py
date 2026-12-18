import glob, struct, numpy as np
HDR = struct.Struct("<7i")
W, H = 1280, 720
nx, ny = W // 4, H // 4
intra_edges = intra_bs2 = intra_wrong = 0
for path in sorted(glob.glob("dump/frame_*.bin")):
    buf = open(path, "rb").read()
    log2cb, mcw, mch, bsw, bsh, mpw, mph = HDR.unpack_from(buf, 0)
    off = HDR.size
    mv = np.frombuffer(buf, dtype=np.uint8, count=mpw*mph*12, offset=off).reshape(mph, mpw, 12); off += mpw*mph*12
    off += 2*mcw*mch
    bsv = np.frombuffer(buf, dtype=np.uint8, count=bsw*bsh, offset=off).reshape(bsh, bsw)
    pf = mv[:ny, :nx, 10].astype(np.int8)          # pred_flag; 0 = intra
    tu = np.frombuffer(buf, dtype=np.uint8, count=bsw*bsh, offset=off + 2*bsw*bsh).reshape(bsh, bsw)
    ox = np.zeros((ny, nx), np.int32); oy = np.zeros((ny, nx), np.int32)
    for yy in range(ny):
        for xx in range(nx):
            n = max((1 << int(tu[yy, xx])) // 4, 1)
            ox[yy, xx] = xx - xx % n; oy[yy, xx] = yy - yy % n
    for y4 in range(ny):
        for x4 in range(2, nx, 2):
            left_intra = pf[y4, x4-1] == 0
            right_intra = pf[y4, x4] == 0
            is_tu = (ox[y4, x4-1] != ox[y4, x4]) or (oy[y4, x4-1] != oy[y4, x4])
            if (left_intra or right_intra) and is_tu:
                intra_edges += 1
                if bsv[y4, x4] == 2: intra_bs2 += 1
                else: intra_wrong += 1
print("vertical edges touching an intra block: %d ; with strength 2: %d ; other strength: %d" % (intra_edges, intra_bs2, intra_wrong))
