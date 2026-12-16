"""PSNR (RGB, 8-bit) of the interpolated frames of RESTORED against TRUTH.
Interpolated frames are the odd indices of TRUTH's frame sequence. Frames are streamed, so memory does
not grow with the clip length or the frame size.
usage: eval_rgb.py RESTORED.mkv TRUTH.mkv   (prints: interpolated frames: N  mean PSNR-RGB X dB  min Y dB)"""
import json, subprocess, sys
import numpy as np

def size(path):
    out = subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                                   "stream=width,height", "-of", "json", path])
    s = json.loads(out)["streams"][0]
    return s["width"], s["height"]

def frame_stream(path, w, h):
    proc = subprocess.Popen(["ffmpeg", "-v", "error", "-i", path, "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
                            stdout=subprocess.PIPE)
    n = w * h * 3
    index = 0
    while True:
        buf = proc.stdout.read(n)
        if len(buf) < n:
            break
        yield index, np.frombuffer(buf, np.uint8).reshape(h, w, 3)
        index += 1
    proc.stdout.close()
    proc.wait()

def main(restored_path, truth_path):
    w, h = size(truth_path)
    rw, rh = size(restored_path)
    if (rw, rh) != (w, h):
        raise SystemExit("size mismatch: restored %dx%d, truth %dx%d" % (rw, rh, w, h))
    restored = frame_stream(restored_path, w, h)
    truth = frame_stream(truth_path, w, h)
    psnr = []
    for (ri, rf), (ti, tf) in zip(restored, truth):
        if ti % 2 == 0:
            continue
        mse = np.mean((rf.astype(np.float64) - tf.astype(np.float64)) ** 2)
        psnr.append(99.0 if mse == 0 else 10 * np.log10(255.0 ** 2 / mse))
    if not psnr:
        raise SystemExit("no interpolated frames to score")
    print(f"interpolated frames: {len(psnr)}  mean PSNR-RGB {np.mean(psnr):6.2f} dB  min {np.min(psnr):6.2f} dB")

if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
