"""Whole 720p frame through the real-world SwinIR x2, fp16, with the memory cap of sr_pipeline. Also checks accuracy against fp32 on a 360p crop."""
import sys, time
import torch
torch.set_grad_enabled(False)
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/research")
from sr_pipeline import load_sr, run_model
dev = torch.device("mps")
sr16 = load_sr("swinir_real_psnr", dev).half()
x = torch.rand(1, 1, 720, 1280, device=dev).half()
try:
    run_model("swinir", sr16, x); torch.mps.synchronize()
    t = time.time(); run_model("swinir", sr16, x); torch.mps.synchronize()
    print(f"whole 720p frame fp16: {time.time()-t:.1f} s; mps alloc {torch.mps.current_allocated_memory()/1e9:.2f} GB", flush=True)
except RuntimeError as e:
    print("whole 720p frame fp16 FAILED:", str(e)[:120], flush=True)
sr32 = load_sr("swinir_real_psnr", dev)
xc = torch.rand(1, 1, 360, 640, device=dev)
y32 = run_model("swinir", sr32, xc); y16 = run_model("swinir", sr16, xc.half()).float()
print(f"fp16 vs fp32 on 360p crop: mean abs diff {(y16-y32).abs().mean().item()*255:.3f} levels", flush=True)
