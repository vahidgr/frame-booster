"""Experiments on top of RIFE v4 flows (MIT). Metric: RGB PSNR of odd frames vs truth.
usage: exp.py HALF.mkv TRUTH.mkv VARIANT[,VARIANT...]
VARIANT: native | tvl1 | harmonic | tvl1+harmonic"""
import subprocess, sys, json, time, os
import numpy as np, torch, torch.nn.functional as F
from safetensors.torch import load_file
import interpolation_model as im

dev = torch.device("mps")
im.device, im.dtype = dev, torch.float32
model = im.IFNet(); model.load_state_dict(load_file("flownet.safetensors")); model.to(dev).eval()
for p in model.parameters(): p.requires_grad_(False)
SCALES = [8, 4, 2]

def load(path):
    info = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v:0",
                       "-show_entries", "stream=width,height", "-of", "json", path]))["streams"][0]
    w, h = info["width"], info["height"]
    raw = subprocess.check_output(["ffmpeg", "-v", "error", "-i", path, "-f", "rawvideo", "-pix_fmt", "rgb24", "-"])
    return np.frombuffer(raw, np.uint8).reshape(-1, h, w, 3)

def to_t(frame):
    return torch.from_numpy(frame).to(dev).permute(2, 0, 1).float().div(255).unsqueeze(0)

@torch.no_grad()
def ifnet(i0, i1):
    """Upstream IFNet forward, returning final flow (4ch), mask, and the two warps."""
    x = torch.cat([i0, i1], 1)
    img0, img1 = x[:, :3], x[:, 3:]
    flow = torch.zeros(1, 4, *x.shape[2:], device=dev)
    mask = torch.zeros(1, 1, *x.shape[2:], device=dev)
    blocks = [model.block0, model.block1, model.block2]
    w0, w1, masks, merged = img0, img1, [], []
    for i in range(3):
        f0, m0 = blocks[i](torch.cat((w0, w1, mask), 1), flow, scale=SCALES[i])
        f1, m1 = blocks[i](torch.cat((w1, w0, -mask), 1), torch.cat((flow[:, 2:4], flow[:, :2]), 1), scale=SCALES[i])
        flow = flow + (f0 + torch.cat((f1[:, 2:4], f1[:, :2]), 1)) / 2
        mask = mask + (m0 + (-m1)) / 2
        masks.append(mask)
        w0 = im.warp(img0, flow[:, :2]); w1 = im.warp(img1, flow[:, 2:4])
        merged.append((w0, w1))
    m = torch.sigmoid(masks[2])
    return flow, m, merged[2][0], merged[2][1]

def synth(i0, i1, F0, F1, m):
    return m * im.warp(i0, F0) + (1 - m) * im.warp(i1, F1)

def tv(Fl):
    dx = Fl[..., :, 1:] - Fl[..., :, :-1]
    dy = Fl[..., 1:, :] - Fl[..., :-1, :]
    return torch.sqrt(dx.pow(2).sum(1).mean() + 1e-6) + torch.sqrt(dy.pow(2).sum(1).mean() + 1e-6)

import os
TV_STEPS = int(os.environ.get("TV_STEPS", 60)); TV_LR = float(os.environ.get("TV_LR", 0.3)); TV_LAM = float(os.environ.get("TV_LAM", 0.05))
def tvl1(i0, i1, F0, F1, steps=TV_STEPS, lr=TV_LR, lam=TV_LAM, eps=1e-3):
    """Variational refinement: photometric agreement of the two warps at t=0.5 plus TV smoothness."""
    F0 = F0.clone().requires_grad_(True); F1 = F1.clone().requires_grad_(True)
    opt = torch.optim.Adam([F0, F1], lr=lr)
    for _ in range(steps):
        d = im.warp(i0, F0) - im.warp(i1, F1)
        data = torch.sqrt(d.pow(2).sum(1) + eps ** 2).mean()
        loss = data + lam * (tv(F0) + tv(F1))
        opt.zero_grad(); loss.backward(); opt.step()
    return F0.detach(), F1.detach()

@torch.no_grad()
def harmonic(mid, invalid, iters=int(os.environ.get('HARM_ITERS', 400))):
    """Fill invalid pixels by solving Laplace's equation (Jacobi) from the valid boundary."""
    x = mid.clone(); known = ~invalid
    for _ in range(iters):
        p = F.pad(x, (1, 1, 1, 1), mode="replicate")
        avg = 0.25 * (p[..., 1:-1, :-2] + p[..., 1:-1, 2:] + p[..., :-2, 1:-1] + p[..., 2:, 1:-1])
        x = torch.where(known, mid, avg)
    return x

def psnr(a, b):
    mse = np.mean((a.astype(np.float64) - b.astype(np.float64)) ** 2)
    return 99.0 if mse == 0 else 10 * np.log10(255.0 ** 2 / mse)

def to_u8(t):
    return t.clamp(0, 1).mul(255).round().byte()[0].permute(1, 2, 0).cpu().numpy()

half = load(sys.argv[1]); truth = load(sys.argv[2])
cache = {}
def F0_of(j):
    """RIFE flow from the middle frame to frame j of pair j (first frame), cached."""
    if j not in cache:
        cache[j] = ifnet(to_t(half[j]), to_t(half[j + 1]))[0][:, :2].clone()
    return cache[j]
def accel(k):
    """Per-pixel acceleration over pair k from the neighbouring pairs.
    With D = -2*F0 the pair displacement, a = (D[k+1] - D[k-1]) / 2 = F0[k-1] - F0[k+1]."""
    if k - 1 < 0 or k + 1 >= len(half) - 1:
        return torch.zeros_like(F0_of(k))
    return F0_of(k - 1) - F0_of(k + 1)
variants = sys.argv[3].split(",")
results = {v: [] for v in variants}
times = {v: 0.0 for v in variants}
import os
LIMIT = int(os.environ.get('LIMIT', len(half) - 1))
for k in range(min(LIMIT, len(half) - 1)):
    i0, i1 = to_t(half[k]), to_t(half[k + 1])
    ref = truth[2 * k + 1]
    flow, m, w0, w1 = ifnet(i0, i1)
    F0, F1 = flow[:, :2], flow[:, 2:4]
    for v in variants:
        t0 = time.time()
        Fa, Fb = F0, F1
        if "accel" in v:
            corr = float(os.environ.get("ACCEL_SCALE", 0.5)) * accel(k) / 8
            Fa, Fb = F0 + corr, F1 + corr
        if "tvl1" in v:
            Fa, Fb = tvl1(i0, i1, F0, F1)
        mid = synth(i0, i1, Fa, Fb, m)
        if "harmonic" in v:
            disagree = (im.warp(i0, Fa) - im.warp(i1, Fb)).abs().mean(1, keepdim=True) * 255
            mid = harmonic(mid, disagree > float(os.environ.get('HARM_T', 25.0)))
        times[v] += time.time() - t0
        results[v].append(psnr(to_u8(mid), ref))
for v in variants:
    r = results[v]
    print(f"{v:18s} mean PSNR-RGB {np.mean(r):6.2f} dB  min {np.min(r):6.2f}  time/pair {times[v]/len(r):.2f}s")
