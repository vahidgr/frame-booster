"""Per-frame learned enhancement on luma (research prototype). Chroma is passed through unchanged.

usage: ml_frames.py INPUT.mkv OUTPUT.mkv WEIGHTS.pth [--device mps|cpu] [--frames N]
Model: FBCNN grayscale (Apache 2.0, Jiang, Zhang, Timofte, ICCV 2021). Its weights file is the official release.
Each frame is processed alone: no temporal information is used.
"""
import sys, subprocess, json, time, argparse
import numpy as np
import torch
sys.path.insert(0, "/private/tmp/claude-501/work/fbcnn")
from models.network_fbcnn import FBCNN

def probe(path):
    out = subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                                   "stream=width,height,pix_fmt", "-of", "json", path])
    s = json.loads(out)["streams"][0]
    return s["width"], s["height"], s["pix_fmt"]

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("inp"); ap.add_argument("out"); ap.add_argument("weights")
    ap.add_argument("--device", default="mps")
    ap.add_argument("--frames", type=int, default=0)
    a = ap.parse_args()
    w, h, pf = probe(a.inp)
    assert pf == "yuv420p", pf
    cw, ch = (w + 1) // 2, (h + 1) // 2
    dev = torch.device(a.device)
    model = FBCNN(in_nc=1, out_nc=1)
    state = torch.load(a.weights, map_location="cpu")
    model.load_state_dict(state, strict=True)
    model.eval().to(dev)

    dec = subprocess.Popen(["ffmpeg", "-v", "error", "-i", a.inp, "-f", "rawvideo", "-pix_fmt", "yuv420p", "-"],
                           stdout=subprocess.PIPE)
    enc = subprocess.Popen(["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "yuv420p", "-s", f"{w}x{h}",
                            "-r", "24000/1001", "-i", "-", "-c:v", "ffv1", "-pix_fmt", "yuv420p", a.out],
                           stdin=subprocess.PIPE)
    fsize = w * h + 2 * cw * ch
    n = 0
    t0 = time.time()
    with torch.no_grad():
        while True:
            buf = dec.stdout.read(fsize)
            if len(buf) < fsize:
                break
            y = np.frombuffer(buf, np.uint8, count=w * h).reshape(h, w)
            x = torch.from_numpy(y.astype(np.float32) / 255.0)[None, None].to(dev)
            out, _qf = model(x)
            y2 = (out.clamp(0, 1)[0, 0].cpu().numpy() * 255.0 + 0.5).astype(np.uint8)
            enc.stdin.write(y2.tobytes())
            enc.stdin.write(buf[w * h:])
            n += 1
            if a.frames and n >= a.frames:
                break
    enc.stdin.close(); enc.wait(); dec.stdout.close(); dec.wait()
    print(json.dumps({"frames": n, "seconds": round(time.time() - t0, 1), "sec_per_frame": round((time.time() - t0) / max(n, 1), 3)}))

if __name__ == "__main__":
    main()
