"""Super-resolution model at 720p input (1280x720): whole frame vs tiles, fp32 vs fp16 (inference only)."""
import sys, time
import torch
torch.set_grad_enabled(False)
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/research")
from sr_pipeline import load_sr, run_model
dev = torch.device("mps")
x = torch.rand(1, 1, 720, 1280, device=dev)

def sync(): torch.mps.synchronize()

def bench(label, fn):
    try:
        fn(); sync()
        t = time.time(); out = fn(); sync()
        print(f"{label}: {(time.time()-t)*1000:.0f} ms, mps alloc {torch.mps.current_allocated_memory()/1e9:.2f} GB", flush=True)
        return out
    except RuntimeError as e:
        print(f"{label}: FAILED ({str(e)[:90]})", flush=True)

sr = load_sr("swinir_real_psnr", dev)
y32 = bench("whole frame fp32", lambda: run_model("swinir", sr, x))
sr16 = load_sr("swinir_real_psnr", dev).half()
y16 = bench("whole frame fp16", lambda: run_model("swinir", sr16, x.half()))
if y32 is not None and y16 is not None:
    print(f"fp16 vs fp32 mean abs diff: {(y16.float()-y32).abs().mean().item()*255:.3f} levels", flush=True)
