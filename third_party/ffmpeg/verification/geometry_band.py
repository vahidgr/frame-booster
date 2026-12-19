"""Report the band of the lowest per-block QP in the first frame of a payload dump (region-of-interest check evidence).

usage: geometry_band.py DUMP_DIR

Prints the QP value, the minimum coding-block rows and columns that carry it, and the luma extent of that band.
"""
import glob
import os
import struct
import sys

import numpy as np

HDR = struct.Struct("<7i")
path = sorted(glob.glob(sys.argv[1] + "/frame_*.bin"))[0]
buf = open(path, "rb").read()
log2cb, mcw, mch, bsw, bsh, mpw, mph = HDR.unpack_from(buf, 0)
n_pu, n_cb = mpw * mph, mcw * mch
qp = np.frombuffer(buf, np.int8, n_cb, HDR.size + n_pu * 20).reshape(mch, mcw).astype(int)
low = int(qp.min())
rows, cols = np.nonzero(qp == low)
s = 1 << log2cb
print("# lowest per-block QP band in the first frame of %s (geometry_band.py)" % os.path.basename(os.path.normpath(sys.argv[1])))
print("lowest QP %d: min-CB rows %d..%d, cols %d..%d, count %d" % (low, rows.min(), rows.max(), cols.min(), cols.max(), rows.size))
print("luma extent: y %d..%d, x %d..%d" % (rows.min() * s, rows.max() * s + s, cols.min() * s, cols.max() * s + s))
