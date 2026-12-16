#!/usr/bin/env python3
"""Quality measurements for enhanced video, luma channel, streamed frame by frame.

Full-reference (needs the clean original): PSNR and SSIM (11x11 Gaussian, sigma 1.5), on 10-bit luma.
No-reference: blockiness on the 8-pixel grid (Wang-style boundary/interior ratio), sharpness (Tenengrad),
temporal flicker (frame-to-frame change of the mean luma).

usage: qmetrics.py TEST.mkv [REFERENCE.mkv] [--width W --height H]
Both videos must be 4:2:0 and have the same size. Prints one line of means.
"""
import argparse, json, subprocess, sys
import numpy as np
import cv2

def probe(path):
    out = subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                                   "stream=width,height,pix_fmt", "-of", "json", path])
    s = json.loads(out)["streams"][0]
    return s["width"], s["height"], s["pix_fmt"]

def luma_frames(path, w, h):
    """Yields the luma plane of each frame as float32 in 10-bit code values (0..1023)."""
    proc = subprocess.Popen(["ffmpeg", "-v", "error", "-i", path, "-map", "0:v:0", "-f", "rawvideo",
                             "-pix_fmt", "yuv420p10le", "-"], stdout=subprocess.PIPE)
    frame_bytes = w * h * 3 // 2 * 2
    while True:
        buf = proc.stdout.read(frame_bytes)
        if len(buf) < frame_bytes:
            break
        y = np.frombuffer(buf, np.uint16, count=w * h).reshape(h, w).astype(np.float32)
        yield y
    proc.stdout.close()
    proc.wait()

def psnr(a, b, peak=1023.0):
    mse = np.mean((a - b) ** 2, dtype=np.float64)
    return 99.0 if mse == 0 else 10 * np.log10(peak * peak / mse)

_K = cv2.getGaussianKernel(11, 1.5)
_WIN = _K @ _K.T

def ssim(a, b, peak=1023.0):
    c1, c2 = (0.01 * peak) ** 2, (0.03 * peak) ** 2
    mu_a = cv2.filter2D(a, -1, _WIN)
    mu_b = cv2.filter2D(b, -1, _WIN)
    aa = cv2.filter2D(a * a, -1, _WIN) - mu_a * mu_a
    bb = cv2.filter2D(b * b, -1, _WIN) - mu_b * mu_b
    ab = cv2.filter2D(a * b, -1, _WIN) - mu_a * mu_b
    m = ((2 * mu_a * mu_b + c1) * (2 * ab + c2)) / ((mu_a ** 2 + mu_b ** 2 + c1) * (aa + bb + c2))
    return float(m[5:-5, 5:-5].mean())

def blockiness(y, period=8):
    """Mean absolute step across vertical and horizontal grid boundaries, relative to the steps inside blocks."""
    dx = np.abs(np.diff(y, axis=1))  # dx[:, i] = |y[:, i+1] - y[:, i]|
    dy = np.abs(np.diff(y, axis=0))
    cols = np.arange(dx.shape[1])
    rows = np.arange(dy.shape[0])
    edge_x = dx[:, cols % period == period - 1].mean()
    inner_x = dx[:, cols % period != period - 1].mean()
    edge_y = dy[rows % period == period - 1, :].mean()
    inner_y = dy[rows % period != period - 1, :].mean()
    return float(0.5 * (edge_x / max(inner_x, 1e-6) + edge_y / max(inner_y, 1e-6)))

def sharpness(y):
    gx = cv2.Sobel(y, cv2.CV_32F, 1, 0, ksize=3)
    gy = cv2.Sobel(y, cv2.CV_32F, 0, 1, ksize=3)
    return float(np.mean(gx * gx + gy * gy) ** 0.5)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("test")
    ap.add_argument("reference", nargs="?")
    args = ap.parse_args()
    w, h, _ = probe(args.test)
    ref_iter = luma_frames(args.reference, w, h) if args.reference else None
    n = 0
    acc = {"psnr": 0.0, "ssim": 0.0, "blockiness": 0.0, "sharpness": 0.0}
    means = []
    for y in luma_frames(args.test, w, h):
        acc["blockiness"] += blockiness(y)
        acc["sharpness"] += sharpness(y)
        means.append(float(y.mean()))
        if ref_iter is not None:
            r = next(ref_iter)
            acc["psnr"] += psnr(y, r)
            acc["ssim"] += ssim(y, r)
        n += 1
    if n == 0:
        sys.exit("no frames")
    out = {k: round(v / n, 4) for k, v in acc.items() if ref_iter is not None or k in ("blockiness", "sharpness")}
    out["flicker"] = round(float(np.std(np.diff(means))), 4)
    out["frames"] = n
    print(json.dumps(out))

if __name__ == "__main__":
    main()
