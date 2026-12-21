# Frame Booster C++ SDK

Frame Booster inserts intermediate frames on an Apple Metal pipeline. FFmpeg reads and writes the containers: the SDK writes MP4 for MP4 inputs and Matroska for Matroska inputs, adjusting the destination extension to match.

## macOS app

Open `frame-booster-app.xcodeproj` in Xcode and run the `frame-booster-app` target. The app lets you choose an input video, shows frame progress and errors, prompts for an `.mkv` or `.mp4` destination, and can cancel an export. Install FFmpeg with `brew install ffmpeg`; the app searches the standard Homebrew locations and `PATH`.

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
sdk/build/frame-booster-cli --reference truth.mkv input.mkv output.mkv
```

The optional number is the count of frames inserted between each source pair (1–8). The default doubles the frame rate. There is one method, the Metal dense-flow pipeline described below. `--lossless` writes FFV1 Matroska instead of the encoder output, to measure the synthesis alone. `--encoder`, `--preset`, `--crf` and `--encoder-params` set the encoder; `--encoder-params none` passes no extra parameters. `--classical` is still accepted and does nothing, so older scripts keep working.

`--reference REF` scores the output against a ground-truth video. Output frame i is compared with reference frame i, using 8-bit RGB PSNR as in `tools/eval_rgb.py`. The CLI prints the mean and minimum over the interpolated frames (`Options::reference_path` and `Result::psnr_*` in the C++ API). The comparison uses the decoded frames before they are encoded, so it measures interpolation only and reads higher than `eval_rgb.py` on the encoded file. The reference must match the output size and have at least as many frames, otherwise PSNR is skipped.

The classical pipeline works at any frame size. Output dimensions must be even.

GPU work is serialized, and concurrent calls through the SDK are serialized too. The progress callback receives the number of input frames processed and an estimated total. Pass a `CancellationToken` to `interpolate_video` and call `cancel()` from another thread to stop the operation. A canceled operation sets `Result.cancelled` and discards its temporary output.

For MP4 input, the SDK encodes audio as AAC and omits subtitles. Matroska input produces Matroska output and copies audio and subtitle streams.

## Classical pipeline

The only method. It builds a binomial [1 5 10 10 5 1] pyramid down to 32-pixel levels, searches 8×8 blocks at the coarsest level and refines them at each finer level, runs one per-pixel Lucas-Kanade step with symmetric gradients, then composes the flow at the source point twice. The two warps are fused with inverse-variance weights, `(1−t)/(s0+e)`, where `e` combines the forward-backward cycle error and a photometric term. It holds the nearer frame at scene cuts.

The settings were chosen by a sweep on the 49-pair benchmark (RGB PSNR): the binomial filter alone 25.41 dB, two-step composition 25.76 dB, the 32-pixel stop 26.63 dB with composition, inverse-variance fusion 27.04 dB, one Lucas-Kanade iteration 27.27 dB. Fusion constants and iteration counts beyond these are flat. The `FB_COMPOSE`, `FB_MINSIDE`, `FB_LKITERS`, `FB_PHOTO`, `FB_FUSION` and `FB_S0` variables override them for experiments.

## Accuracy

Interpolation can only be measured against frames that exist. Take a clip, keep every other frame, interpolate back to the original rate, and compare the restored odd frames with the originals. `sdk/tools/measure_accuracy.sh` does this and reports luma PSNR. The table uses RGB PSNR from `sdk/tools/eval_rgb.py` on the odd frames, which reads about 0.3 dB lower.

| Clip (4 s and 3 s segments of the test video) | Classical |
|---|---|
| Clip 1 (0–4 s, 49 frames) | 27.27 dB |
| Clip 2 (4–7 s, 37 frames) | 27.10 dB |

Reference points on clip 1: ffmpeg's `minterpolate` (motion-compensated) scored 24.1 dB, and a plain cross-fade 25.2 dB in luma PSNR. The original frames pass through the same encode and score about 49 dB. A synthetic exact-translation check reaches 42.5 dB, so the synthesis stage is sound and the remaining error comes from real motion.

Runtime on the 1440p clip: about 5 s for 49 pairs. `FB_PROFILE=1` prints GPU time and engine buffer size.

## C++ API

Include `frame_booster.hpp` and link `libframe_booster`. `framebooster::interpolate_video(input, output, options, progress, cancellation)` returns a `Result` with the output dimensions and frame rates, the input and output frame counts, `cancelled`, and the PSNR fields (`has_psnr`, `psnr_mean_interpolated`, `psnr_min_interpolated`, `psnr_mean_all`), which are set only when a reference was given. `Options` has the insertion count (`inserts`), the classical search radius (`search_radius`), the encoder (`encoder`), the quality value (`quality`, CRF), the preset (`preset`), the extra encoder parameters (`encoder_params`), `lossless`, and the reference path (`reference_path`).
