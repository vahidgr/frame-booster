"""Generic per-frame pipeline for luma: optional artifact pre-filter, then x2 super-resolution.

usage: sr_pipeline.py INPUT.mkv OUTPUT.mkv --sr MODEL [--pre NAME] [--frames N]
  --sr  : swinir_s | swinir_m_classic | swinir_real_psnr | swinir_real_gan | realesrgan_x2plus
  --pre : none | fbcnn_gray | swinir_jpeg40
Model weights and network code live in /private/tmp/claude-501/work (official releases, see RESULTS.md).
Output is 2x the input size. Chroma is upscaled with bicubic. Each frame is processed alone.
"""
import argparse, json, os, subprocess, sys, time
# Cap GPU memory so a run fails cleanly instead of exhausting the machine (about 5 GB on a 16 GB laptop).
os.environ["PYTORCH_MPS_HIGH_WATERMARK_RATIO"] = "0.4"
os.environ["PYTORCH_MPS_LOW_WATERMARK_RATIO"] = "0.3"
import numpy as np
import torch
import torch.nn.functional as F

WORK = "/private/tmp/claude-501/work"
SR_SPECS = {
    "swinir_s":         dict(kind="swinir", weights=f"{WORK}/swinir/swinir_S_x2.pth",
                             kw=dict(upscale=2, img_size=64, window_size=8, embed_dim=60, depths=[6]*4, num_heads=[6]*4,
                                     mlp_ratio=2, upsampler="pixelshuffledirect", resi_connection="1conv")),
    "swinir_m_classic": dict(kind="swinir", weights=f"{WORK}/models/swinir_M_classic_x2.pth",
                             kw=dict(upscale=2, img_size=64, window_size=8, embed_dim=180, depths=[6]*6, num_heads=[6]*6,
                                     mlp_ratio=2, upsampler="pixelshuffle", resi_connection="1conv")),
    "swinir_real_psnr": dict(kind="swinir", weights=f"{WORK}/models/swinir_M_real_x2_psnr.pth",
                             kw=dict(upscale=2, img_size=64, window_size=8, embed_dim=180, depths=[6]*6, num_heads=[6]*6,
                                     mlp_ratio=2, upsampler="nearest+conv", resi_connection="1conv")),
    "swinir_real_gan":  dict(kind="swinir", weights=f"{WORK}/models/swinir_M_real_x2_gan.pth",
                             kw=dict(upscale=2, img_size=64, window_size=8, embed_dim=180, depths=[6]*6, num_heads=[6]*6,
                                     mlp_ratio=2, upsampler="nearest+conv", resi_connection="1conv")),
    "realesrgan_x2plus": dict(kind="rrdb", weights=f"{WORK}/models/realesrgan_x2plus.pth"),
}
PRE_SPECS = {
    "none": None,
    "swinir_dn15": dict(kind="swinir_pre", weights=f"{WORK}/models/swinir_M_colorDN_noise15.pth",
                        kw=dict(upscale=1, img_size=128, window_size=8, img_range=255.0, embed_dim=180, depths=[6]*6, num_heads=[6]*6,
                                mlp_ratio=2, upsampler="", resi_connection="1conv")),
    "fbcnn_gray": dict(kind="fbcnn", weights=f"{WORK}/fbcnn/fbcnn_gray.pth"),
    "swinir_jpeg40": dict(kind="swinir_pre", weights=f"{WORK}/models/swinir_M_colorCAR_jpeg40.pth",
                          kw=dict(upscale=1, img_size=126, window_size=7, img_range=255.0, embed_dim=180, depths=[6]*6, num_heads=[6]*6,
                                  mlp_ratio=2, upsampler="", resi_connection="1conv")),
}

def load_sr(name, dev):
    spec = SR_SPECS[name]
    if spec["kind"] == "swinir":
        sys.path.insert(0, f"{WORK}/swinir")
        from models.network_swinir import SwinIR
        model = SwinIR(in_chans=3, **spec["kw"])
    else:
        sys.path.insert(0, f"{WORK}/realesrgan/net")
        from rrdbnet_standalone import RRDBNet
        model = RRDBNet(num_in_ch=3, num_out_ch=3, num_feat=64, num_block=23, num_grow_ch=32, scale=2)
    state = torch.load(spec["weights"], map_location="cpu")
    if isinstance(state, dict) and "params_ema" in state:
        state = state["params_ema"]
    elif isinstance(state, dict) and "params" in state:
        state = state["params"]
    model.load_state_dict(state, strict=True)
    return model.eval().to(dev)

def load_pre(name, dev):
    spec = PRE_SPECS[name]
    if spec is None:
        return None
    if spec["kind"] == "fbcnn":
        sys.path.insert(0, f"{WORK}/fbcnn")
        from models.network_fbcnn import FBCNN
        model = FBCNN(in_nc=1, out_nc=1)
    else:
        sys.path.insert(0, f"{WORK}/swinir")
        from models.network_swinir import SwinIR
        model = SwinIR(in_chans=3, **spec["kw"])
    state = torch.load(spec["weights"], map_location="cpu")
    if isinstance(state, dict) and "params" in state:
        state = state["params"]
    model.load_state_dict(state, strict=True)
    return model.eval().to(dev)

def run_model(kind, model, x):
    """x: (1,1,H,W) in [0,1]. Returns (1,1,H',W') in [0,1] (x2 for SR models, same size for pre-filters)."""
    if kind == "swinir_pre" or kind == "swinir":
        x3 = x.repeat(1, 3, 1, 1)
        h, w = x.shape[-2:]
        ph, pw = (-h) % 8, (-w) % 8
        x3 = F.pad(x3, (0, pw, 0, ph), mode="reflect")
        y = model(x3)[:, :1]
        return y[..., : (h * 2 if kind == "swinir" else h), : (w * 2 if kind == "swinir" else w)]
    if kind == "rrdb":
        h, w = x.shape[-2:]
        y = model(x.repeat(1, 3, 1, 1))[:, :1]
        return y[..., : 2 * h, : 2 * w]
    if kind == "fbcnn":
        out, _ = model(x)
        return out
    raise ValueError(kind)

def probe(path):
    out = subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                                   "stream=width,height,pix_fmt", "-of", "json", path])
    s = json.loads(out)["streams"][0]
    return s["width"], s["height"], s["pix_fmt"]

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("inp"); ap.add_argument("out")
    ap.add_argument("--sr", required=True, choices=list(SR_SPECS))
    ap.add_argument("--pre", default="none", choices=list(PRE_SPECS))
    ap.add_argument("--frames", type=int, default=0)
    ap.add_argument("--device", default="mps")
    a = ap.parse_args()
    dev = torch.device(a.device)
    w, h, pf = probe(a.inp)
    assert pf == "yuv420p", pf
    W, H = 2 * w, 2 * h
    cw, ch = (w + 1) // 2, (h + 1) // 2
    sr_spec = SR_SPECS[a.sr]
    sr = load_sr(a.sr, dev)
    pre_spec = PRE_SPECS[a.pre]
    pre = load_pre(a.pre, dev)
    dec = subprocess.Popen(["ffmpeg", "-v", "error", "-i", a.inp, "-f", "rawvideo", "-pix_fmt", "yuv420p", "-"], stdout=subprocess.PIPE)
    enc = subprocess.Popen(["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "yuv420p", "-s", f"{W}x{H}",
                            "-r", "24000/1001", "-i", "-", "-c:v", "ffv1", "-pix_fmt", "yuv420p", a.out], stdin=subprocess.PIPE)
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
            if pre is not None:
                x = run_model(pre_spec["kind"], pre, x).clamp(0, 1)
            sr_out = run_model(sr_spec["kind"], sr, x).clamp(0, 1)
            enc.stdin.write((sr_out[0, 0].cpu().numpy() * 255.0 + 0.5).astype(np.uint8).tobytes())
            u = np.frombuffer(buf, np.uint8, count=cw * ch, offset=w * h).reshape(ch, cw)
            v = np.frombuffer(buf, np.uint8, count=cw * ch, offset=w * h + cw * ch).reshape(ch, cw)
            for plane in (u, v):
                t = torch.from_numpy(plane.astype(np.float32))[None, None]
                up = F.interpolate(t, size=(H // 2, W // 2), mode="bicubic", align_corners=False)[0, 0]
                enc.stdin.write(up.clamp(0, 255).round().to(torch.uint8).numpy().tobytes())
            n += 1
            if a.frames and n >= a.frames:
                break
    enc.stdin.close(); enc.wait(); dec.stdout.close(); dec.wait()
    print(json.dumps({"sr": a.sr, "pre": a.pre, "frames": n, "sec_per_frame": round((time.time() - t0) / max(n, 1), 3)}))

if __name__ == "__main__":
    main()
