import glob, struct, numpy as np
HDR = struct.Struct("<7i")
W, H = 1280, 720
nx, ny = W // 4, H // 4
tot = dict(bs_on=0, bs_on_tu=0, tu_edge=0, tu_edge_bs=0, pu_on=0, pu_on_any=0)
for path in sorted(glob.glob("dump/frame_*.bin")):
    buf = open(path, "rb").read()
    log2cb, mcw, mch, bsw, bsh, mpw, mph = HDR.unpack_from(buf, 0)
    off = HDR.size
    mv = np.frombuffer(buf, dtype=np.uint8, count=mpw*mph*12, offset=off).reshape(mph, mpw, 12); off += mpw*mph*12
    off += 2*mcw*mch
    bsv = np.frombuffer(buf, dtype=np.uint8, count=bsw*bsh, offset=off).reshape(bsh, bsw); off += bsw*bsh
    bsho = np.frombuffer(buf, dtype=np.uint8, count=bsw*bsh, offset=off).reshape(bsh, bsw); off += bsw*bsh
    tu = np.frombuffer(buf, dtype=np.uint8, count=bsw*bsh, offset=off).reshape(bsh, bsw)
    # TU id per 4x4 unit: the aligned origin of the transform block covering it
    origin_x = np.zeros((ny, nx), np.int32); origin_y = np.zeros((ny, nx), np.int32)
    for y4 in range(ny):
        for x4 in range(nx):
            k = int(tu[y4, x4]); n = max((1 << k) // 4, 1)
            origin_x[y4, x4] = x4 - x4 % n; origin_y[y4, x4] = y4 - y4 % n
    # PU id per 4x4 unit from the minimum prediction grid (mpw x mph, 4x4 units, same grid as the picture)
    pf = mv[:ny, :nx, 10]
    for y4 in range(ny):
        for x4 in range(2, nx, 2):          # vertical edge at x = 4*x4, x multiple of 8
            is_tu = (origin_x[y4, x4-1] != origin_x[y4, x4]) or (origin_y[y4, x4-1] != origin_y[y4, x4])
            bs = bsv[y4, x4]
            if bs > 0:
                tot["bs_on"] += 1
                if is_tu: tot["bs_on_tu"] += 1
            if is_tu:
                tot["tu_edge"] += 1
                if bs > 0: tot["tu_edge_bs"] += 1
print("boundary strength > 0 edges: %d ; of these, on a transform edge: %d (%.1f%%)" % (tot["bs_on"], tot["bs_on_tu"], 100.0*tot["bs_on_tu"]/max(tot["bs_on"],1)))
print("transform edges: %d ; of these, with boundary strength > 0: %d (%.1f%%)" % (tot["tu_edge"], tot["tu_edge_bs"], 100.0*tot["tu_edge_bs"]/max(tot["tu_edge"],1)))
