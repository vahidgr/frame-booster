# Model tools

These scripts regenerate and evaluate the learned backend. Run them from this directory.

## Model source

`interpolation_model.py` is the RIFE v4 IFNet (MIT License, Megvii Inc.), taken from
[TensorForger/RIFE-safetensors](https://huggingface.co/TensorForger/RIFE-safetensors),
which re-hosts the weights of [hzwer/ECCV2022-RIFE](https://github.com/hzwer/ECCV2022-RIFE).
Download `flownet.safetensors` into this directory. The licence text is in
`../../frame-booster-app/RIFE-LICENSE.txt`.

## Scripts

- `export_rife_coreml.py OUT.mlpackage HEIGHT WIDTH` converts the IFNet to Core ML, returning the
  merged middle frame, the bidirectional flows, and the mask. The shipped model is 1440 x 2560.
  Conversion was run with torch 2.7 and coremltools 9 (newer torch is untested with coremltools).
- `eval_rgb.py RESTORED.mkv TRUTH.mkv` scores interpolated frames as RGB PSNR against the
  original clip. This is the metric used for every number in `../README.md`.
- `learned_experiments.py HALF.mkv TRUTH.mkv VARIANTS` reproduces the flow experiments on top
  of RIFE: `native`, `harmonic`, `tvl1`, `accel`, `accelhalf`, and their combinations. Environment
  variables `ACCEL_SCALE`, `HARM_T`, `HARM_ITERS`, `TV_LAM`, `TV_LR`, `TV_STEPS`, and `LIMIT` set
  the parameters.

Build the test clips with `../tools/measure_accuracy.sh` (it writes them to a temporary directory),
or follow its steps by hand.
