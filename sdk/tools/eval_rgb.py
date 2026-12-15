"""PSNR (RGB, 8-bit) of the interpolated frames of RESTORED against TRUTH.
Interpolated frames are the odd indices of TRUTH's frame sequence.
usage: eval_rgb.py RESTORED.mkv TRUTH.mkv"""
import subprocess, sys, json
import numpy as np

def frames(path):
    out = subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                                   "stream=width,height", "-of", "json", path])
    s = json.loads(out)["streams"][0]
    w, h = s["width"], s["height"]
    raw = subprocess.check_output(["ffmpeg", "-v", "error", "-i", path, "-f", "rawvideo", "-pix_fmt", "rgb24", "-"])
    n = len(raw) // (w * h * 3)
    return np.frombuffer(raw, np.uint8).reshape(n, h, w, 3)

restored, truth = frames(sys.argv[1]), frames(sys.argv[2])
n = min(len(restored), len(truth))
inter = [i for i in range(1, n, 2)]
psnr = []
for i in inter:
    mse = np.mean((restored[i].astype(np.float64) - truth[i].astype(np.float64)) ** 2)
    psnr.append(99.0 if mse == 0 else 10 * np.log10(255.0 ** 2 / mse))
print(f"interpolated frames: {len(psnr)}  mean PSNR-RGB {np.mean(psnr):6.2f} dB  min {np.min(psnr):6.2f} dB")
