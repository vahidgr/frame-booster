# Frame Booster

Frame Booster is a macOS app and C++ SDK that raises a video's frame rate by inserting interpolated frames. It runs on the Apple GPU through Metal, and writes Matroska (`.mkv`) or MP4 (`.mp4`).

It is free and non-profit, and it is licensed for noncommercial use only (see [Licence](#licence)).

## Results

The method is scored on the same clips: every other frame is removed, the method restores the removed frames, and the restored frames are compared with the originals (RGB PSNR; higher is better). The table is the lossless result of the current classical method on the six-clip research set. The output is FFV1, so only the synthesis is scored, not the encoder.

| Clip | Classical PSNR |
|---|---|
| 720p aerial overhead court | 42.06 dB |
| 720p father and son | 35.95 dB |
| 720p throw-in | 30.44 dB |
| 1080p beach soccer | 25.27 dB |
| 1440p Hofer (from 4K) | 31.05 dB |
| 4K Hofer | 30.55 dB |
| **Mean** | **32.55 dB** |

Earlier versions had learned and ensemble methods; their results are in benchmarks/REPORT.md (ML-era record).

## Setup guide

### 1. Requirements

- A Mac with Apple silicon (the GPU code path needs it).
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

The repository contains the SDK, the app and the Xcode project. The benchmark footage is not in the repository; step 6 fetches it.

### 3. Build the command-line tool

```sh
cmake -S sdk -B sdk/build -DCMAKE_BUILD_TYPE=Release
cmake --build sdk/build
```

This produces `sdk/build/frame-booster-cli`.

Check the build with a short run on any video of your own:

```sh
sdk/build/frame-booster-cli input.mp4 output.mp4        # doubles the frame rate
```

### 4. Build the Mac app

Open `frame-booster-app.xcodeproj` in Xcode and run the `frame-booster-app` scheme, or build from the terminal:

```sh
xcodebuild -project frame-booster-app.xcodeproj -scheme frame-booster-app \
  -configuration Release CODE_SIGNING_ALLOWED=NO build
```

Choose a source video and an output file. The optional reference video makes the app report PSNR once the export finishes.

### 5. Run the CLI

```sh
sdk/build/frame-booster-cli [--lossless] [--encoder NAME] [--preset NAME] [--crf N] [--encoder-params P] [--reference REF] INPUT OUTPUT [INSERTS]
```

- `INSERTS` is the number of frames inserted between each pair of frames (default 1).
- `--reference REF` scores the output against a reference video of the same size and frame count, and prints PSNR.
- The output container matches the input: MP4 in gives MP4 out, Matroska in gives Matroska out.
- Frame dimensions must be even, because the H.264 encoder requires it.

### 6. Run the benchmarks

The benchmarks use the four football clips. Fetch and build them once:

```sh
sh benchmarks/fetch_footage.sh          # needs curl, ffmpeg, ffprobe; writes benchmarks/footage/
python3 -m venv .venv && . .venv/bin/activate && pip install numpy
PYTHON=.venv/bin/python benchmarks/run.sh   # all clips; writes benchmarks/results.md
```

`run.sh` runs one clip at a time, so it should not run alongside another heavy job. To benchmark one clip, pass its path: `benchmarks/run.sh benchmarks/footage/football_1440p_2560x1440_30fps.mp4`.

Sources and licences of the footage are in [benchmarks/SOURCES.md](benchmarks/SOURCES.md).

## Troubleshooting

- **`Could not find the Metal shader library`.** Run `xcodebuild -downloadComponent MetalToolchain` and build again.
- **`ffmpeg` or `ffprobe` not found during the build.** Install them with Homebrew and run the CMake configure step again.

## Limits

- Works at any frame size; memory grows with the frame area (about 1 GB of GPU buffers at 4K).
- Results come from the six-clip research set and the four football clips. Fast motion, thin occluders and repetitive textures still produce artifacts, and the results change with the footage.
- Tiling larger frames was measured and not used: overlapping tiles scored about 0.2 dB lower than a full frame, with extra loss at the seams.

## Benchmarks

- `benchmarks/run.sh` scores every clip in `benchmarks/footage/` with the classical method and writes `benchmarks/results.md`.
- Run it again after any change to the SDK, so results stay comparable.
- The footage is regenerated with `benchmarks/fetch_footage.sh`; the clips themselves are not committed.

## Repository layout

- `frame-booster-app/` — the SwiftUI app.
- `sdk/` — the C++ SDK, the Metal shaders and the CLI. The method, measurements and the API are in [sdk/README.md](sdk/README.md).
- `sdk/tools/` — the scripts that reproduce the measurements.
- `benchmarks/` — the footage fetch script, the benchmark runner and the results.

## Licence

Frame Booster is released under the PolyForm Noncommercial License 1.0.0 (see [LICENSE](LICENSE)). It may be used, changed and shared for noncommercial purposes only. The project is free of charge and is not run for profit.
