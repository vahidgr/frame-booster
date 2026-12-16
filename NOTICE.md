# Third-party notices

This project is licensed under the PolyForm Noncommercial License 1.0.0 (see `LICENSE`). It is for noncommercial
purposes only. The components below keep their own licences.

## RIFE v4 (frame interpolation model), MIT

The Core ML model `sdk/models/RIFE_2560x1536_s16.mlpackage` and the copy in
`frame-booster-app/RIFE_2560x1536_s16.mlpackage` are a conversion of the RIFE v4 IFNet (block scales 16, 8, 4), Copyright (c) Megvii Inc.,
released under the MIT License. The original code is at https://github.com/hzwer/ECCV2022-RIFE and
https://github.com/hzwer/Practical-RIFE. The weights were obtained from the TensorForger/RIFE-safetensors
re-host (MIT) at https://huggingface.co/TensorForger/RIFE-safetensors.

The full licence text is in `sdk/models/RIFE-LICENSE.txt` and `frame-booster-app/RIFE-LICENSE.txt`. The model's
Python code in `sdk/tools/interpolation_model.py` is from the same MIT-licensed source.

## AMT-S (frame interpolation model), CC BY-NC 4.0 code and CC BY-NC-SA 4.0 weights

The Ensemble method uses AMT-S from "AMT: All-Pairs Multi-Field Transforms for Efficient Frame Interpolation"
(Li et al., CVPR 2023), https://github.com/MCG-NKU/AMT.

- The code in `third_party/AMT/` is CC BY-NC 4.0 (`third_party/AMT/LICENSE`).
- The weights `third_party/AMT/weights/amt-s.pth` and the converted models
  `sdk/models/AMT_S_1472x2560.mlpackage` and `frame-booster-app/AMT_S_1472x2560.mlpackage` are CC BY-NC-SA 4.0.
  See `third_party/AMT/WEIGHTS-LICENSE.md` for the source, checksum and licence reasoning.

Both licences are noncommercial. The Ensemble method, and the app built with it, may only be used for
noncommercial purposes. The AMT authors offer commercial licences through the contact in their README.

## Models evaluated but not included

Other interpolation models were benchmarked and are not part of this project. GIMM-VFI is non-commercial licensed
and is not distributed here. See `sdk/README.md` for the results.

## Test material

The benchmark clips used in the measurements are derived from a test video that is not distributed with this
repository.
