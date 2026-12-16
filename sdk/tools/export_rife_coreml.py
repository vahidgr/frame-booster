"""Export RIFE v4 IFNet (MIT) to Core ML, returning the merged middle frame,
the final bidirectional flows (middle -> frame0, middle -> frame1) and the mask.
usage: export_rife_coreml.py OUT.mlpackage HEIGHT WIDTH [SCALES]

SCALES are the three IFNet block scales, default "8,4,2" (the original model). "16,8,4" runs the
flow estimation at half resolution: about 27.1 dB raw against 26.6 dB for "8,4,2" on the benchmark
clip, and the blocks are cheaper. HEIGHT must be a multiple of 128 for "16,8,4" (the flows are
upsampled from 1/16 resolution).
"""
import sys, torch, torch.nn as nn
from safetensors.torch import load_file
import coremltools as ct
import interpolation_model as im

out_path, H, W = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
SCALES = [int(v) for v in (sys.argv[4] if len(sys.argv) > 4 else "8,4,2").split(",")]
im.device, im.dtype = torch.device("cpu"), torch.float32
net = im.IFNet(); net.load_state_dict(load_file("flownet.safetensors")); net.eval()

class RifeMid(nn.Module):
    def __init__(self, net):
        super().__init__(); self.net = net
    def forward(self, img0, img1):
        x = torch.cat([img0, img1], 1)
        # Zeros derived from the input so the converter keeps them as graph ops, not full-size constants.
        flow = x[:, :4] * 0.0; mask = x[:, :1] * 0.0
        blocks = [self.net.block0, self.net.block1, self.net.block2]
        w0, w1 = img0, img1
        for i in range(3):
            f0, m0 = blocks[i](torch.cat((w0, w1, mask), 1), flow, scale=SCALES[i])
            f1, m1 = blocks[i](torch.cat((w1, w0, -mask), 1), torch.cat((flow[:, 2:4], flow[:, :2]), 1), scale=SCALES[i])
            flow = flow + (f0 + torch.cat((f1[:, 2:4], f1[:, :2]), 1)) / 2
            mask = mask + (m0 + (-m1)) / 2
            w0 = im.warp(img0, flow[:, :2]); w1 = im.warp(img1, flow[:, 2:4])
        m = torch.sigmoid(mask)
        merged = w0 * m + w1 * (1 - m)
        return merged, flow, m

def make_warp(H, W):
    """Same bilinear, border-padded warp as interpolation_model.warp. The sampling grid is
    built from two small 1-D ramps inside the graph, so no full-size grid constant is stored."""
    hz = torch.linspace(-1.0, 1.0, W).view(1, 1, 1, W)
    vt = torch.linspace(-1.0, 1.0, H).view(1, 1, H, 1)
    def warp_fixed(img, flow):
        fx = flow[:, 0:1] / ((W - 1.0) / 2.0)
        fy = flow[:, 1:2] / ((H - 1.0) / 2.0)
        g = torch.cat([hz + fx, vt + fy], 1).permute(0, 2, 3, 1)
        return torch.nn.functional.grid_sample(img, g, mode="bilinear", padding_mode="border", align_corners=True)
    return warp_fixed
im.warp = make_warp(H, W)
wrapper = RifeMid(net).eval()
ex0, ex1 = torch.rand(1, 3, H, W), torch.rand(1, 3, H, W)
with torch.no_grad():
    traced = torch.jit.trace(wrapper, (ex0, ex1))
mlmodel = ct.convert(traced,
                     inputs=[ct.TensorType(name="img0", shape=(1, 3, H, W)),
                             ct.TensorType(name="img1", shape=(1, 3, H, W))],
                     outputs=[ct.TensorType(name="merged"), ct.TensorType(name="flow"), ct.TensorType(name="mask")],
                     convert_to="mlprogram", compute_precision=ct.precision.FLOAT16,
                     minimum_deployment_target=ct.target.macOS15)
mlmodel.save(out_path)
print("saved", out_path)
