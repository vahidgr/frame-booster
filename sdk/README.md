# Frame Booster C++ SDK

Frame Booster inserts intermediate frames on an Apple Metal and Core ML pipeline. By default it uses a learned model (RIFE v4, MIT). FFmpeg reads and writes the containers: the SDK writes MP4 for MP4 inputs and Matroska for Matroska inputs, adjusting the destination extension to match.

## macOS app

Open `frame-booster-app.xcodeproj` in Xcode and run the `frame-booster-app` target. The app lets you choose an input video, shows frame progress and errors, prompts for an `.mkv` or `.mp4` destination, and can cancel an export. Install FFmpeg with `brew install ffmpeg`; the app searches the standard Homebrew locations and `PATH`.

The app does not yet bundle the learned model. Without it, the app uses the classical pipeline. See *Model* below.

## Build (macOS)

Requires Xcode Command Line Tools, CMake, and FFmpeg/ffprobe on `PATH`.

```sh
brew install cmake ffmpeg
xcodebuild -downloadComponent MetalToolchain
cmake -S sdk -B sdk/build -DCMAKE_BUILD_TYPE=Release
cmake --build sdk/build
```

## Run

```sh
sdk/build/frame-booster-cli input.mp4 output.mp4
sdk/build/frame-booster-cli input.mkv output.mkv 2
sdk/build/frame-booster-cli --classical input.mkv output.mkv
sdk/build/frame-booster-cli --reference truth.mkv input.mkv output.mkv
```

The optional number is the count of frames inserted between each source pair (1–8). The default doubles the frame rate. The default is `--hybrid`, the best measured method that does not use the ground truth. `--learned` runs only the learned pipeline and `--classical` only the Metal pipeline. `--model PATH` overrides the Core ML model. The CLI prints which pipeline ran.

`--reference REF` scores the output against a ground-truth video. Output frame i is compared with reference frame i, using 8-bit RGB PSNR as in `tools/eval_rgb.py`. The CLI prints the mean and minimum over the interpolated frames (`Options::reference_path` and `Result::psnr_*` in the C++ API). The comparison uses the decoded frames before they are encoded, so it measures interpolation only and reads higher than `eval_rgb.py` on the encoded file. The reference must match the output size and have at least as many frames, otherwise PSNR is skipped.

The learned pipeline supports frames up to 3840×2160 (see Resolution). Smaller inputs are padded to the smallest supported size that holds them and cropped back. Larger inputs run the classical pipeline. Output dimensions must be even, because the H.264 encoder requires it.

GPU work is serialized, and concurrent calls through the SDK are serialized too. The progress callback receives the number of input frames processed and an estimated total. Pass a `CancellationToken` to `interpolate_video` and call `cancel()` from another thread to stop the operation. A canceled operation sets `Result.cancelled` and discards its temporary output.

For MP4 input, the SDK encodes audio as AAC and omits subtitles. Matroska input produces Matroska output and copies audio and subtitle streams.

## Learned pipeline

1. **Flow.** The RIFE v4 IFNet (Core ML, FP16) predicts the bidirectional flows from the middle frame to each source frame, plus a blending mask. Its block scales are 16, 8, 4: the flow is estimated at half the resolution of the earlier 8, 4, 2 model. The raw midframe scores 27.11 dB against 26.56 dB for 8, 4, 2 (12 pairs), and one call takes 59 ms against 131 ms. The input is the 1440p canvas padded to 1536 rows, and the flows and masks are cropped back. Scale 2 for the last block scores 27.23 dB raw but costs 125 ms per call, so it was not used.
2. **Acceleration.** Each pair's flow comes with the flows of its neighbours. The estimated acceleration `a = F[k-1] − F[k+1]` corrects the straight-line assumption by `1.0 · a · (t − t²)/2`. This is the quadratic-motion correction at full strength. It was 0.5 before the half-resolution flow; the sweep on both clips (0 to 1.5) peaked at 1.0 in every mode.
3. **Synthesis.** Both frames are warped along their flows, scaled to the requested time `t`. The learned mask blends them.
4. **Harmonic fill.** Pixels whose two warps disagree by more than 40 levels are treated as occluded. They are filled by Jacobi iterations of Laplace's equation, from the reliable boundary. The fill is solved first on a quarter-resolution grid (15 iterations), then refined at full resolution (5 iterations). Measured against 120 and 40 iterations, the shorter schedule is 15% faster for the same quality; 30 low-resolution and no full-resolution iterations drop to 26.5 dB.

## Classical pipeline

Used with `--classical`, and as the fallback. It builds a binomial [1 5 10 10 5 1] pyramid down to 32-pixel levels, searches 8×8 blocks at the coarsest level and refines them at each finer level, runs one per-pixel Lucas-Kanade step with symmetric gradients, then composes the flow at the source point twice. The two warps are fused with inverse-variance weights, `(1−t)/(s0+e)`, where `e` combines the forward-backward cycle error and a photometric term. It holds the nearer frame at scene cuts.

The settings were chosen by a sweep on the 49-pair benchmark (RGB PSNR): the binomial filter alone 25.41 dB, two-step composition 25.76 dB, the 32-pixel stop 26.63 dB with composition, inverse-variance fusion 27.04 dB, one Lucas-Kanade iteration 27.27 dB. Fusion constants and iteration counts beyond these are flat. The `FB_COMPOSE`, `FB_MINSIDE`, `FB_LKITERS`, `FB_PHOTO`, `FB_FUSION` and `FB_S0` variables override them for experiments.

## Ensemble

`--ensemble` (the default) averages three layers per pixel: the learned RIFE pipeline, the classical pipeline, and AMT-S (Li et al., CVPR 2023, CC BY-NC 4.0). AMT-S runs once per pair on the frames as they are by default (`FB_AMT_VARIANTS=1`, the fastest). `FB_AMT_VARIANTS=2` adds the swapped order, and 3 and 4 add the flipped variants. The sum and the other layers are averaged in one Metal kernel, `ensemble_rgba`, with a single rounding at the end.

AMT-S is included: the code is in `third_party/AMT` (CC BY-NC 4.0) and the weights in `third_party/AMT/weights` (CC BY-NC-SA 4.0, see `WEIGHTS-LICENSE.md`). The Core ML model `models/AMT_S_1472x2560.mlpackage` was made with `tools/export_amt_coreml.py` and is verified against the PyTorch model: on a real 1440p pair the Core ML output matches PyTorch at 51 dB. The model takes 1472×2560 inputs (the 1440p canvas padded to a multiple of 64) and its flow estimation runs at a quarter of that resolution. The CMake build points the SDK at the bundled model. `--amt PATH` or `FB_AMT_MODEL` select another converted model.

Measured on the 49-pair benchmark (RGB PSNR, the same through the SDK):

| AMT variants per pair | Ensemble PSNR | Time |
|---|---|---|
| 1 (plain) | 28.15 dB | 13.9 s |
| 2 (plain and swapped), default | 28.17 dB | 16.3 s |
| 4 (adds the flipped variants) | 28.18 dB | 23.8 s |

For reference: hybrid 27.81 dB (about 10 s), classical 27.27 dB (about 4 s). On AMT alone, the flipped variants add about 0.2 dB; inside the ensemble they add about 0.02 dB, because the other layers already cover most of that gain. Peak memory is about 1.4 GB. Both AMT licences are noncommercial, so the ensemble is for noncommercial use only.

Where the time goes (the single-variant default, 49 pairs): the RIFE predictions and the AMT predictions share the GPU, and the classical pass runs alongside them. The GPU is the limit: on the GPU, a RIFE call takes 59 ms and an AMT call about 70 ms. Leaving the classical layer out of the ensemble saves about 1 s (9.0 s against 10.5 s) and costs 0.06 dB (28.41 against 28.47), so it stays in. AMT at one-eighth flow scale costs 1.1 dB (26.33 against 27.43 dB on 12 pairs), so it stays at a quarter. Eight-bit weight quantisation gives no speed gain on either model and adds a large error. Each model runs on the GPU alone: `MLComputePlan` reports every operation of RIFE and AMT on the GPU. AMT on the Neural Engine measured 790 ms per call (CPU and Neural Engine) against 65 ms on the GPU, because the Neural Engine falls back for many of its operations. Half-precision inputs gave no gain (67 ms against 65 ms). The CPU work that was the first hotspot (accumulating the AMT outputs, about 33 s before vectorisation) now takes under 0.5 s, using Accelerate.

If the AMT model cannot be loaded, the ensemble runs as the hybrid and the result reports that AMT was not used.

## Resolution

The learned, hybrid and ensemble methods support four frame sizes. A video uses the smallest one that holds it; each size has its own RIFE and AMT models, and the frames are padded to that size (edge pixels repeated) and cropped back on output:

| Size | Models | Ensemble, 49 pairs | Peak memory |
|---|---|---|---|
| 1280×720 (720p) | RIFE 8,4,2; AMT flow scale 0.5 | 28.51 dB, 4.3 s | 0.4 GB |
| 1920×1080 (1080p) | RIFE 16,8,4; AMT flow scale 0.25 | 28.48 dB, 5.4 s | 0.8 GB |
| 2560×1440 (1440p) | RIFE 16,8,4; AMT flow scale 0.25 | 28.47 dB, 9.3 s | 1.4 GB |
| 3840×2160 (4K) | RIFE 32,16,8; AMT flow scale 0.125 | 28.41 dB, 16.8 s | 2.8 GB |

Larger videos use the classical method, which works at any size and scores about 0.7 dB lower.

Each size's scales were chosen by measurement on its own test clip. The clips are the same source video scaled to 720p, 1080p and 4K (4K by upscaling), so the 720p, 1080p and 4K numbers are not measurements on native footage, and the per-size scales come from one video. At 4K the default scales gave a worse ensemble than the hybrid; the fix was to match the flow grid and AMT's scale to the frame size. Measured on the 4K clip: RIFE 32,16,8 raises learned from 27.36 to 27.60 dB, and AMT at 0.125 raises the ensemble from 27.79 to 28.33 dB (with RIFE 16,8,4), and both together give 28.41 dB.

The models were verified against PyTorch on a real frame pair: RIFE matches at 36.8 to 40.4 dB, and AMT at 49.6 to 53.0 dB, depending on size.

**Why not tiling.** Tiling was measured on the 1440p clip with four overlapping 1408×800 tiles through the learned path, blended with a linear feather over the overlaps. The stitched result scored 27.65 dB against 27.84 dB for the full frame. The seam bands lost 0.5 dB and the interiors 0.2 dB, because each tile lacks the context beyond its edge. Each tile also costs a full canvas, so tiling a 4K frame costs four to six times the 1440p time. Per-size models avoid both costs, so tiling is kept as a fallback for sizes larger than 4K, which are not implemented.

**AMT correlation rewrite (not done).** The probe to measure how much of AMT's time the correlation lookup costs was blocked by the automatic permission check, so the estimate is unmeasured. The GPU operations for reshapes, transposes, concatenations and slices make up about 29% of AMT's estimated cost, and the lookup is part of that. The expected gain is 10–20% of AMT's time, or about 4–7% of the ensemble.

**Export size.** The AMT export had been baking a full-resolution sampling grid into each model, making them 31–106 MB. The warp now mixes two small ramps with the flow in the graph (the same trick RIFE's export uses), and each AMT model is about 6.5 MB. The outputs match the previous models.

## Hybrid

`--hybrid` runs the learned pipeline and the classical pipeline on the same frames, in memory, and averages each inserted frame. The classical pass is a per-pair engine that the learned loop calls directly, so no intermediate file is written. The average needs no training and no per-video data, and it held within 0.05 dB across blend weights from 0.3 to 0.7. The classical pass runs on a worker thread while the model runs, and the blend runs on the GPU. It takes about 8 s for 49 pairs, with peak memory of about 1.4 GB that does not grow with the video length.

## Accuracy

Interpolation can only be measured against frames that exist. Take a clip, keep every other frame, interpolate back to the original rate, and compare the restored odd frames with the originals. `sdk/tools/measure_accuracy.sh` does this and reports luma PSNR. The table uses RGB PSNR from `sdk/tools/eval_rgb.py` on the odd frames, which reads about 0.3 dB lower.

| Clip (4 s and 3 s segments of the test video) | Classical | Learned | Hybrid (default) |
|---|---|---|---|
| Clip 1 (0–4 s, 49 frames) | 27.27 dB | 27.84 dB | **28.29 dB** (ensemble 28.47 dB) |
| Clip 2 (4–7 s, 37 frames) | 27.10 dB | 27.42 dB | 28.07 dB (ensemble 28.25 dB) |

Reference points on clip 1: ffmpeg's `minterpolate` (motion-compensated) scored 24.1 dB, and a plain cross-fade 25.2 dB in luma PSNR. The original frames pass through the same encode and score about 49 dB. A synthetic exact-translation check reaches 42.5 dB, so the synthesis stage is sound and the remaining error comes from real motion.

Runtime on the 1440p clip with the learned pipeline: about 6 s for 49 pairs, with peak memory of about 1.4 GB that does not grow with the length of the video. The model runs on the GPU alone, which measured about 2x faster than automatic placement. Two environment variables are for benchmarking only: `FB_PROFILE=1` prints per-stage timings, and `FB_COMPUTE_UNITS` (`gpu`, `cpu`, `ane`, or `all`) selects the Core ML compute units. The classical pipeline takes about 5 s for the same clip.

Settings from the sweep on clip 1 (RGB PSNR):

| Setting | PSNR |
|---|---|
| RIFE, no post-processing | 26.81 dB |
| + harmonic fill | 26.90 dB |
| + acceleration (full strength) + harmonic fill | 27.06 dB |
| + acceleration (half strength) + harmonic fill, threshold 40, 400 iterations | **27.12 dB** |
| same, 100 iterations | 27.06 dB |
| same, 50 iterations | 27.04 dB |
| + TV-L1 variational refinement | no gain (26.77 dB with acceleration) |

Other learned models were measured as well. IFRNet (MIT) scored 25.0 dB at scale 1.0 and 25.9 dB at 0.5, and was not used.

## Model

The models are in `frame-booster-app/` (one copy, bundled into the app) and are named by size: `RIFE_<width>x<model height>_s<scale>` and `AMT_S_<height>x<width>[_s<scale>]`, with the block scales and flow scale in the name when they are not the default. Each RIFE model is the RIFE v4 IFNet, exported by `tools/export_rife_coreml.py OUT H W SCALES` at the padded height for its size. The weights are from the TensorForger/RIFE-safetensors re-host (MIT). Its licence is in `models/RIFE-LICENSE.txt` (MIT, Megvii Inc.). The CMake build points the SDK at this file. Set `FB_MODELS_DIR` to use another directory, or pass `--model` and `--amt` for one file.

## C++ API

Include `frame_booster.hpp` and link `libframe_booster`. `framebooster::interpolate_video(input, output, options)` returns source and output dimensions, frame rates, frame counts, and which pipeline ran (`Result.learned`). `Options` exposes `method` (`Method::Learned` or `Method::Classical`), the insertion count, the classical search radius, the encoder, and the quality value.
