"""Write a copy of an x265 csv log with the QP of every frame row changed by DELTA, and nothing else.

usage: make_shifted_log.py IN_CSV DELTA OUT_CSV

Only the QP digits of frame rows change; every other byte, including line endings and spacing, is kept. Used for the
negative control of verify_block_qp.py.
"""
import re
import sys

src, delta, dst = sys.argv[1], float(sys.argv[2]), sys.argv[3]
data = open(src, "rb").read().decode()
out, changed = [], 0
for line in data.split("\n"):
    parts = line.split(",")
    if len(parts) > 4 and parts[0].strip() not in ("Layer", "") and re.fullmatch(r"\s*[0-9.]+\s*", parts[4]):
        q = float(parts[4]) + delta
        parts[4] = ("%.2f" % q).rjust(len(parts[4])) if parts[4].startswith(" ") else "%.2f" % q
        line = ",".join(parts)
        changed += 1
    out.append(line)
open(dst, "wb").write("\n".join(out).encode())
print("rows changed: %d" % changed)
