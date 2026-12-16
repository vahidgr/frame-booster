# Third-party notices

## RIFE v4 (frame interpolation model)

The Core ML model `sdk/models/RIFE_2560x1440.mlpackage` and the copy in
`frame-booster-app/RIFE_2560x1440.mlpackage` are a conversion of the RIFE v4
IFNet, Copyright (c) Megvii Inc., released under the MIT License. The original
code is at https://github.com/hzwer/ECCV2022-RIFE and
https://github.com/hzwer/Practical-RIFE. The weights were obtained from the
TensorForger/RIFE-safetensors re-host (MIT) at https://huggingface.co/TensorForger/RIFE-safetensors.

The full licence text is in `sdk/models/RIFE-LICENSE.txt` and
`frame-booster-app/RIFE-LICENSE.txt`. The model's Python code in
`sdk/tools/interpolation_model.py` is from the same MIT-licensed source.

## AMT-S (optional, non-commercial)

The Ensemble method uses AMT-S, from "AMT: All-Pairs Multi-Field Transforms for
Efficient Frame Interpolation" (Li et al., CVPR 2023), code at
https://github.com/MCG-NKU/AMT. AMT is licensed under CC BY-NC 4.0, which
permits non-commercial use only. Commercial licensing is through the authors.

Neither the AMT code nor its weights are distributed with this project.
`sdk/tools/export_amt_coreml.py` imports the code from your own clone and
converts the weights you supply. A converted model is a derivative of those
weights and carries the same non-commercial restriction. Use of the ensemble
method is therefore limited to non-commercial purposes.

## Models evaluated but not included

Other interpolation models were benchmarked and are not part of this project.
GIMM-VFI is non-commercial licensed and is not distributed here. See
`sdk/README.md` for the results.

## Test material

The benchmark clips used in the measurements are derived from a test video that
is not distributed with this repository.
