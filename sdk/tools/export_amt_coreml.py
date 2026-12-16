"""Export AMT-S (one midframe, fixed input size, flow scale baked in) to a Core ML package.

The model code and weights belong to the AMT authors (CC BY-NC 4.0). This script imports the code from
your own clone at AMT_REPO and loads AMT_WEIGHTS; neither is distributed with this project, and the
converted package is a derivative of those weights, so it stays non-commercial.

usage: AMT_REPO=/path/to/AMT AMT_WEIGHTS=/path/to/amt-s.pth \
       python3 export_amt_coreml.py OUT.mlpackage 1472 2560 0.25

For the SDK's ensemble use H=1472 and W=2560 (the 1440p canvas padded to a multiple of 64).
"""
import os, sys, torch, torch.nn as nn
AMT = os.environ["AMT_REPO"]  # your clone of https://github.com/MCG-NKU/AMT
sys.path.insert(0, AMT)
from omegaconf import OmegaConf
from utils.build_utils import build_from_cfg
import coremltools as ct

# Core ML allows rank <= 5. The official correlation builds a rank-6 tensor; this builds the same
# values with rank <= 4 by using the matrix product directly (verified against the original in verify_amt.py).
from networks.blocks import raft as _raft
def _corr_init(self, fmap1, fmap2, num_levels=4, radius=4):
    self.num_levels = num_levels
    self.radius = radius
    self.corr_pyramid = []
    self.corr_pyramid_T = []
    b, dim, ht, wd = fmap1.shape
    f1 = fmap1.reshape(b, dim, ht * wd)
    f2 = fmap2.reshape(b, dim, ht * wd)
    corr = torch.matmul(f1.transpose(1, 2), f2) / torch.sqrt(torch.tensor(float(dim)))   # (b, HW1, HW2)
    corr_T = corr.transpose(1, 2)                                                    # (b, HW2, HW1)
    corr = corr.reshape(b * ht * wd, 1, ht, wd)
    corr_T = corr_T.reshape(b * ht * wd, 1, ht, wd)
    self.corr_pyramid.append(corr)
    self.corr_pyramid_T.append(corr_T)
    for _ in range(self.num_levels - 1):
        corr = torch.nn.functional.avg_pool2d(corr, 2, stride=2)
        corr_T = torch.nn.functional.avg_pool2d(corr_T, 2, stride=2)
        self.corr_pyramid.append(corr)
        self.corr_pyramid_T.append(corr_T)
_raft.BidirCorrBlock.__init__ = _corr_init

out, H, W, scale = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), float(sys.argv[4])
net = build_from_cfg(OmegaConf.load(AMT + "/cfgs/AMT-S.yaml").network)
net.load_state_dict(torch.load(os.environ["AMT_WEIGHTS"], map_location="cpu", weights_only=True)["state_dict"])  # amt-s.pth from the AMT authors' release
net.eval()

class MidFrame(nn.Module):
    def __init__(self, m):
        super().__init__()
        self.m = m
        self.register_buffer("embt", torch.full((1, 1, 1, 1), 0.5))
    def forward(self, img0, img1):
        return self.m(img0, img1, self.embt, scale_factor=scale, eval=True)["imgt_pred"]

wrapper = MidFrame(net).eval()
example = (torch.rand(1, 3, H, W), torch.rand(1, 3, H, W))
with torch.no_grad():
    ep = torch.export.export(wrapper, example)
    ep = ep.run_decompositions({})
mlmodel = ct.convert(
    ep,
    inputs=[ct.TensorType(name="img0", shape=(1, 3, H, W)), ct.TensorType(name="img1", shape=(1, 3, H, W))],
    outputs=[ct.TensorType(name="mid")],
    convert_to="mlprogram",
    compute_precision=ct.precision.FLOAT16,
    minimum_deployment_target=ct.target.macOS15,
)
mlmodel.save(out)
print("saved", out)
