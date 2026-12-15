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

## Models evaluated but not included

Several other interpolation models were benchmarked and are not part of this
project. AMT and GIMM-VFI are non-commercial licensed and are not distributed
here. See `sdk/README.md` for the results.

## Test material

The benchmark clips used in the measurements are derived from a test video that
is not distributed with this repository.
