"""Per-frame timing of the sweet-spot pipeline stages at 720p input (SR x2 gives 1440p, then 1080p output).
Also compares half precision against full precision for the super-resolution model."""
import sys, time
import numpy as np
import torch
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/research")
from sr_pipeline import load_sr, load_pre, run_model, SR_SPECS, PRE_SPECS

dev = torch.device("mps")
h, w = 720, 1280
x = torch.rand(1, 1, h, w, device=dev)

def timed(fn, n=3):
    fn()
    torch.mps.synchronize()
    t = time.time()
    for _ in range(n):
        out = fn()
    torch.mps.synchronize()
    return (time.time() - t) / n, out

pre = load_pre("fbcnn_gray", dev)
t_pre, xp = timed(lambda: run_model("fbcnn", pre, x).clamp(0, 1))
print(f"FBCNN gray 720p: {t_pre*1000:.0f} ms/frame", flush=True)

sr = load_sr("swinir_real_psnr", dev)
t32, y32 = timed(lambda: run_model("swinir", sr, xp).clamp(0, 1))
print(f"SwinIR real x2 fp32 (720p->1440p): {t32*1000:.0f} ms/frame", flush=True)

sr16 = load_sr("swinir_real_psnr", dev).half()
x16 = xp.half()
t16, y16 = timed(lambda: run_model("swinir", sr16, x16).float().clamp(0, 1))
diff = (y16 - y32).abs().mean().item() * 255
print(f"SwinIR real x2 fp16: {t16*1000:.0f} ms/frame, mean abs diff vs fp32 {diff:.3f} levels", flush=True)

ylan = torch.nn.functional.interpolate(y32, size=(1080, 1920), mode="bilinear", align_corners=False)
t_ds, _ = timed(lambda: torch.nn.functional.interpolate(y32, size=(1080, 1920), mode="bilinear", align_corners=False))
print(f"downscale 1440p->1080p (bilinear, GPU): {t_ds*1000:.1f} ms/frame", flush=True)
