"""Learned x2 upscaling of luma, frame by frame (research prototype). Chroma is upscaled with bicubic.

usage: swinir_upscale.py INPUT.mkv OUTPUT.mkv WEIGHTS.pth NET_DIR
  WEIGHTS: 002_lightweightSR_DIV2K_s64w8_SwinIR-S_x2.pth from the official SwinIR release v0.0
  NET_DIR: folder holding models/network_swinir.py from the SwinIR repository (Apache 2.0)
Loading the weights was approved by the user; the checkpoint is the colour (3-channel) model.
"""
import sys, subprocess, json, time
import numpy as np
import torch
import torch.nn.functional as F

def probe(path):
    out = subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                                   "stream=width,height,pix_fmt", "-of", "json", path])
    s = json.loads(out)["streams"][0]
    return s["width"], s["height"], s["pix_fmt"]

def main(inp, out, weights, net_dir, device="mps"):
    sys.path.insert(0, net_dir)
    from models.network_swinir import SwinIR
    w, h, pf = probe(inp)
    assert pf == "yuv420p", pf
    W, H = 2 * w, 2 * h
    model = SwinIR(upscale=2, in_chans=3, img_size=64, window_size=8, img_range=1.0, depths=[6, 6, 6, 6],
                   embed_dim=60, num_heads=[6, 6, 6, 6], mlp_ratio=2, upsampler="pixelshuffledirect",
                   resi_connection="1conv")
    state = torch.load(weights, map_location="cpu")
    model.load_state_dict(state["params"] if "params" in state else state, strict=True)
    dev = torch.device(device)
    model.eval().to(dev)
    cw, ch = (w + 1) // 2, (h + 1) // 2
    dec = subprocess.Popen(["ffmpeg", "-v", "error", "-i", inp, "-f", "rawvideo", "-pix_fmt", "yuv420p", "-"],
                           stdout=subprocess.PIPE)
    enc = subprocess.Popen(["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "yuv420p", "-s", f"{W}x{H}",
                            "-r", "24000/1001", "-i", "-", "-c:v", "ffv1", "-pix_fmt", "yuv420p", out],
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
            # pad to a multiple of the window size (8), then crop
            ph, pw = (-h) % 8, (-w) % 8
            xp = F.pad(x.repeat(1, 3, 1, 1), (0, pw, 0, ph), mode="reflect")  # colour model: luma as 3 equal channels
            sr = model(xp)[:, :1, : 2 * h, : 2 * w]
            y2 = (sr.clamp(0, 1)[0, 0].cpu().numpy() * 255.0 + 0.5).astype(np.uint8)
            enc.stdin.write(y2.tobytes())
            # chroma: plain resampling of the 4:2:0 planes to the new size
            u = np.frombuffer(buf, np.uint8, count=cw * ch, offset=w * h).reshape(ch, cw)
            v = np.frombuffer(buf, np.uint8, count=cw * ch, offset=w * h + cw * ch).reshape(ch, cw)
            for plane in (u, v):
                t = torch.from_numpy(plane.astype(np.float32))[None, None]
                up = F.interpolate(t, size=(H // 2, W // 2), mode="bicubic", align_corners=False)[0, 0]
                enc.stdin.write(up.clamp(0, 255).round().to(torch.uint8).numpy().tobytes())
            n += 1
    enc.stdin.close(); enc.wait(); dec.stdout.close(); dec.wait()
    print(json.dumps({"frames": n, "sec_per_frame": round((time.time() - t0) / max(n, 1), 3)}))

if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4])
