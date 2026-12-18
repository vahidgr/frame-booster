"""Real-ESRGAN x2plus on a whole 720p frame (fp32 and fp16), under the memory cap of sr_pipeline."""
import sys, time
import torch
torch.set_grad_enabled(False)
sys.path.insert(0, "/Users/air/frame-booster/quality-enhancement/research")
from sr_pipeline import load_sr, run_model
dev = torch.device("mps")
for label, half in (("fp32", False), ("fp16", True)):
    try:
        m = load_sr("realesrgan_x2plus", dev)
        x = torch.rand(1, 1, 720, 1280, device=dev)
        if half:
            m = m.half(); x = x.half()
        run_model("rrdb", m, x); torch.mps.synchronize()
        t = time.time(); y = run_model("rrdb", m, x); torch.mps.synchronize()
        print(f"Real-ESRGAN x2 whole 720p {label}: {time.time()-t:.2f} s/frame; finite={bool(torch.isfinite(y).all())}; mps {torch.mps.current_allocated_memory()/1e9:.2f} GB", flush=True)
    except RuntimeError as e:
        print(f"Real-ESRGAN {label} FAILED: {str(e)[:100]}", flush=True)
