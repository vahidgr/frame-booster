"""QP check: payload frame QP (mean over min coding blocks) against the x265 per-frame QP log, matched by picture order.
usage: qp_vs_x265.py X265_CSV PROBE_CSV   (PROBE_CSV from ../probe/hevc_coding_probe.c, columns: index, qp_mean)"""
import csv, statistics as st, sys
x = {}
for r in csv.reader(open(sys.argv[1])):
    if not r or r[0].strip() in ("Layer", ""):
        continue
    try:
        x[int(r[3])] = float(r[4])
    except (ValueError, IndexError):
        continue
rows = list(csv.DictReader(open(sys.argv[2])))
pairs = [(x[int(r["index"])], float(r["qp_mean"])) for r in rows if int(r["index"]) in x]
if len(pairs) != len(rows):
    sys.exit("error: %d probe frames have no x265 log line" % (len(rows) - len(pairs)))
d = [b - a for a, b in pairs]
xs, ys = [a for a, _ in pairs], [b for _, b in pairs]
mx, my = st.mean(xs), st.mean(ys)
r = sum((a - mx) * (b - my) for a, b in pairs) / ((sum((a - mx) ** 2 for a in xs) ** 0.5) * (sum((b - my) ** 2 for b in ys) ** 0.5))
print("frames %d, mean difference %.2f, stdev %.2f, correlation %.4f" % (len(pairs), st.mean(d), st.pstdev(d), r))
