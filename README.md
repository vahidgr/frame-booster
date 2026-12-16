# Frame Booster

Frame Booster is a macOS app and C++ SDK that raises a video's frame rate by inserting interpolated frames. It runs on the Apple GPU through Metal and Core ML, and writes Matroska (`.mkv`) or MP4 (`.mp4`).

It is free and non-profit, and it is licensed for noncommercial use only (see [Licence](#licence)).

## Results

Each method was scored on the same clips: every other frame is removed, the method restores the removed frames, and the restored frames are compared with the originals (RGB PSNR; higher is better). Full tables are in [benchmarks/results.md](benchmarks/results.md) and [sdk/README.md](sdk/README.md).

**Test video, 1440p, 49 inserted frames** (the clip the methods were tuned on):

| Method | PSNR | Time |
|---|---|---|
| Ensemble (default) | **28.47 dB** | about 9 s |
| Hybrid | 28.29 dB | about 8 s |
| Learned (RIFE) | 27.84 dB | about 6 s |
| Classical | 27.27 dB | about 4 s |

**Football footage, 4 seconds per clip** (not the clip the methods were tuned on):

| Size | Best method | PSNR | Ensemble | Classical |
|---|---|---|---|---|
| 720p | Learned | 27.07 dB | 26.33 dB | 25.09 dB |
| 1080p | Ensemble | 32.88 dB | 32.88 dB | 30.85 dB |
| 1440p | Classical | 37.81 dB | 36.49 dB | 37.81 dB |
| 4K (upscaled from 1440p) | Classical | 38.40 dB | 35.35 dB | 38.40 dB |

The ensemble is not the best method on every clip. It was tuned on the test video, and on these football clips the classical method scored higher at 1440p and 4K. Choosing a default across real footage is still open; see [Benchmarks](#benchmarks).

## Setup guide

### 1. Requirements

- A Mac with Apple silicon (the GPU and Neural Engine code paths need it).
- macOS with Xcode 27 or later (tested with Xcode 27.3 on macOS 27.2). Install Xcode from the App Store, then run `sudo xcodebuild -license accept` once.
- The Metal toolchain, which Xcode downloads separately:
  ```sh
  xcodebuild -downloadComponent MetalToolchain
  ```
- Homebrew (https://brew.sh), then:
  ```sh
  brew install cmake ffmpeg
  ```
  FFmpeg provides `ffmpeg` and `ffprobe`. The build finds them on your `PATH`.

### 2. Get the code

```sh
git clone https://github.com/vahidgr/frame-booster.git
cd frame-booster
```

The repository contains the models, the AMT code and weights, and the Xcode project. The benchmark footage is not in the repository; step 7 fetches it.

### 3. Build the command-line tool

```sh
cmake -S sdk -B sdk/build -DCMAKE_BUILD_TYPE=Release
cmake --build sdk/build
```

This produces `sdk/build/frame-booster-cli`. The build records where the models are: `frame-booster-app/`, the same folder the app bundles.

Check the build with a short run on any video of your own:

```sh
sdk/build/frame-booster-cli input.mp4 output.mp4        # ensemble, the default
```

The last line of output names the method that actually ran. If it says `classical` when you asked for a learned method, the learned models were not found (see [Troubleshooting](#troubleshooting)).

### 4. Build the Mac app

Open `frame-booster-app.xcodeproj` in Xcode and run the `frame-booster-app` scheme, or build from the terminal:

```sh
xcodebuild -project frame-booster-app.xcodeproj -scheme frame-booster-app \
  -configuration Release CODE_SIGNING_ALLOWED=NO build
```

The app bundles all the models it needs, so no extra setup is required. Choose a source video, a method and an output file. The optional reference video makes the app report PSNR once the export finishes.

### 5. Models

The learned methods use Core ML models, one pair per frame size. They are in `frame-booster-app/` and nowhere else; the SDK and the app read the same copy.

| Size | RIFE model | AMT model |
|---|---|---|
| 1280×720 | `RIFE_1280x768_s8` | `AMT_S_768x1280_s05` |
| 1920×1080 | `RIFE_1920x1088_s16` | `AMT_S_1088x1920` |
| 2560×1440 | `RIFE_2560x1536_s16` | `AMT_S_1472x2560` |
| 3840×2160 | `RIFE_3840x2176_s32` | `AMT_S_2176x3840_s0125` |

To use other model files, pass `--model PATH` (RIFE) and `--amt PATH` (AMT) to the CLI, or set `FB_MODELS_DIR` to another folder that holds the same names. The licences of the models are in [NOTICE.md](NOTICE.md).

### 6. Run the CLI

```sh
sdk/build/frame-booster-cli [--ensemble|--hybrid|--learned|--classical] \
  [--model PATH] [--amt PATH] [--reference REF] INPUT OUTPUT [INSERTS]
```

- `INSERTS` is the number of frames inserted between each pair of frames (default 1).
- `--reference REF` scores the output against a reference video of the same size and frame count, and prints PSNR.
- The output container matches the input: MP4 in gives MP4 out, Matroska in gives Matroska out.
- Frame dimensions must be even, because the H.264 encoder requires it.

### 6a. Re-export the models (optional)

You only need this to change how a model is built. It needs a Python environment with the packages below, and the weights:

```sh
python3 -m venv .venv && . .venv/bin/activate
pip install torch==2.7.0 torchvision==0.22.0 coremltools==9.0 numpy safetensors omegaconf einops
```

- **RIFE:** download `flownet.safetensors` from https://huggingface.co/TensorForger/RIFE-safetensors (MIT) into `sdk/tools/`, then run `sdk/tools/export_rife_coreml.py OUT HEIGHT WIDTH SCALES` (for example `1088 1920 16,8,4`).
- **AMT:** the code and the weights are in `third_party/AMT`. Run `sdk/tools/export_amt_coreml.py OUT HEIGHT WIDTH FLOW_SCALE`. The weights are CC BY-NC-SA 4.0; see [third_party/AMT/WEIGHTS-LICENSE.md](third_party/AMT/WEIGHTS-LICENSE.md).

The export scripts verify nothing by themselves. Compare a new model with PyTorch on a real frame pair before using it (the checks used for these models are described in [sdk/README.md](sdk/README.md)).

### 7. Run the benchmarks

The benchmarks use the four football clips. Fetch and build them once:

```sh
sh benchmarks/fetch_footage.sh          # needs curl, ffmpeg, ffprobe; writes benchmarks/footage/
python3 -m venv .venv && . .venv/bin/activate && pip install numpy
PYTHON=.venv/bin/python benchmarks/run.sh   # all clips, all four methods; writes benchmarks/results.md
```

`run.sh` runs one method at a time, so it should not run alongside another heavy job. To benchmark one clip, pass its path: `benchmarks/run.sh benchmarks/footage/football_1440p_2560x1440_30fps.mp4`.

Sources and licences of the footage are in [benchmarks/SOURCES.md](benchmarks/SOURCES.md).

## Troubleshooting

- **The output says `classical` when you asked for another method.** The learned models were not found, or the video is larger than 4K. Check that `frame-booster-app/` contains the `.mlpackage` folders for your size, or pass `--model` and `--amt` explicitly.
- **`Could not find the Metal shader library`.** Run `xcodebuild -downloadComponent MetalToolchain` and build again.
- **`ffmpeg` or `ffprobe` not found during the build.** Install them with Homebrew and run the CMake configure step again.
- **The ensemble reports `hybrid`.** The AMT model was not found. Check the AMT folders in `frame-booster-app/`.

## Limits

- Learned, hybrid and ensemble methods support frames up to 4K. Larger frames use the classical method, which works at any size and scores lower.
- Results come from the test video and the four football clips. Fast motion, thin occluders and repetitive textures still produce artifacts, and the methods' ranking changes with the footage.
- Tiling larger frames was measured and not used: overlapping tiles scored about 0.2 dB lower than a full frame, with extra loss at the seams.

## Benchmarks

- `benchmarks/run.sh` scores every clip in `benchmarks/footage/` with every method and writes `benchmarks/results.md`.
- Run it again after any change to the SDK or the models, so results stay comparable.
- The footage is regenerated with `benchmarks/fetch_footage.sh`; the clips themselves are not committed.

## Repository layout

- `frame-booster-app/` — the SwiftUI app, and all the Core ML models (one copy).
- `sdk/` — the C++ SDK, the Metal shaders and the CLI. Methods, measurements and the API are in [sdk/README.md](sdk/README.md).
- `sdk/tools/` — the scripts that reproduce the measurements and export the models.
- `benchmarks/` — the footage fetch script, the benchmark runner and the results.
- `third_party/AMT/` — the AMT code and weights, with their licences.

## Licence

Frame Booster is released under the PolyForm Noncommercial License 1.0.0 (see [LICENSE](LICENSE)). It may be used, changed and shared for noncommercial purposes only. The project is free of charge and is not run for profit.

The bundled components keep their own licences. RIFE is MIT-licensed (Megvii Inc.). AMT-S code is CC BY-NC 4.0, and its weights and converted models are CC BY-NC-SA 4.0. The details are in [NOTICE.md](NOTICE.md) and [third_party/AMT](third_party/AMT).
