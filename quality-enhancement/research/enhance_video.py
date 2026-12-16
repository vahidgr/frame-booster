"""Streaming luma enhancement of a yuv420p10le video (chroma is copied unchanged).

usage: enhance_video.py IN.mkv OUT.mkv MODE   with MODE = tv | temporal_tv | none
  tv          : total-variation denoise (Chambolle), strength 6, per frame
  temporal_tv : motion-compensated temporal average (r=1, h=12) then TV strength 6
Memory: a sliding window of three luma frames.
"""
import sys, json, subprocess
import numpy as np
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/research")
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/tools")
from proto import temporal_mc
from sweep2_helpers import chambolle_tv
from qmetrics import probe

def main(src, dst, mode):
    w, h, _ = probe(src)
    fb = w * h * 3 // 2 * 2
    dec = subprocess.Popen(["ffmpeg", "-v", "error", "-i", src, "-f", "rawvideo", "-pix_fmt", "yuv420p10le", "-"],
                           stdout=subprocess.PIPE)
    enc = subprocess.Popen(["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "yuv420p10le",
                            "-s", f"{w}x{h}", "-r", "24000/1001", "-i", "-", "-c:v", "ffv1", "-pix_fmt", "yuv420p10le", dst],
                           stdin=subprocess.PIPE)
    def read():
        buf = dec.stdout.read(fb)
        if len(buf) < fb:
            return None
        return buf
    def luma(buf):
        return np.frombuffer(buf, np.uint16, count=w * h).reshape(h, w).astype(np.float32)
    def emit(buf, y):
        out = np.frombuffer(buf, np.uint16).copy()
        out[: w * h] = np.clip(np.round(y), 0, 1023).astype(np.uint16).ravel()
        enc.stdin.write(out.tobytes())
    if mode == "none":
        while True:
            buf = read()
            if buf is None:
                break
            enc.stdin.write(buf)
    elif mode == "tv":
        while True:
            buf = read()
            if buf is None:
                break
            emit(buf, chambolle_tv(luma(buf), 6.0))
    elif mode == "temporal_tv":
        prev, cur = None, read()
        while cur is not None:
            nxt = read()
            p_buf = prev if prev is not None else cur
            n_buf = nxt if nxt is not None else cur
            frames = [luma(p_buf), luma(cur), luma(n_buf)]
            emit(cur, chambolle_tv(temporal_mc(frames, 1, radius=1, h=12.0), 6.0))
            prev, cur = cur, nxt
    enc.stdin.close()
    enc.wait()
    dec.stdout.close()
    dec.wait()

if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2], sys.argv[3])
