"""List the frames whose per-block QP table varies spatially (min QP != max QP).

usage: list_varying_qp.py DUMP_DIR
Prints one line per varying frame (POC, min QP, max QP) and a total.
"""
import glob
import struct
import sys

HDR = struct.Struct("<7i")
dump_dir = sys.argv[1]
n = 0
print("# Frames whose per-block QP table varies spatially, from %s (list_varying_qp.py)." % dump_dir)
print("# POC  min_qp  max_qp")
for path in sorted(glob.glob(dump_dir + "/frame_*.bin")):
    buf = open(path, "rb").read()
    log2cb, mcw, mch, bsw, bsh, mpw, mph = HDR.unpack_from(buf, 0)
    n_pu, n_cb = mpw * mph, mcw * mch
    qp = [b - 256 if b > 127 else b for b in buf[HDR.size + n_pu * 20:HDR.size + n_pu * 20 + n_cb]]
    if min(qp) != max(qp):
        n += 1
        print("%5d  %3d  %3d" % (int(path[-9:-4]), min(qp), max(qp)))
print("# frames varying: %d of %d" % (n, len(glob.glob(dump_dir + "/frame_*.bin"))))
