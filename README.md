# Frame Booster

Frame Booster is a macOS app and C++ SDK that doubles (or multiplies) the frame rate of a video by inserting interpolated frames. It runs on the Apple GPU through Metal and Core ML, and exports Matroska (`.mkv`) or MP4 (`.mp4`).

## Methods

Four methods are available. The default is the **ensemble**, which needs the AMT-S model (see below). Without that model it runs as the hybrid.

| Method | What it does | PSNR, 49 inserted frames¹ | Time for 49 pairs² |
|---|---|---|---|
| Ensemble (default) | Averages three layers per pixel: learned (RIFE), classical, and AMT-S | **28.47 dB** | about 10 s |
| Hybrid | Averages the learned and classical results for each inserted frame | 28.29 dB | about 8 s |
| Learned | RIFE v4 optical flow on Core ML at half resolution, with an acceleration correction and harmonic occlusion fill | 27.84 dB | about 6 s |
| Classical | Metal-only dense optical flow (binomial pyramid, Lucas-Kanade, inverse-variance fusion) | 27.27 dB | about 4 s |

¹ Measured on the first 4 seconds of a 2560×1440 test video: every other frame is kept, the method restores the removed frames, and the restored frames are compared with the originals (RGB PSNR, odd frames only). Higher is better.
² On the same 1440p clip on an Apple Silicon Mac.

The ensemble is the best measured result that does not need the original frames at run time. It adds AMT-S, a second learned model, to the learned and classical layers. Its scores were measured on the benchmark clip and on a second clip of the same video (27.4, 28.1 and 28.3 dB for learned, hybrid and ensemble on the second clip). AMT-S is included in this repository under its own licences: the code is CC BY-NC 4.0 and the weights and the converted model are CC BY-NC-SA 4.0. The ensemble is therefore for noncommercial use only (see Licence). The CLI uses the bundled model by default; `--amt PATH` or `FB_AMT_MODEL` select another one. Memory use stays flat in the length of the video, at about 1.4 GB in every method, and nothing is written to disk beyond the output.

## Requirements

- macOS on Apple Silicon, with Xcode and the Metal toolchain (`xcodebuild -downloadComponent MetalToolchain`).
- FFmpeg and ffprobe, for example from Homebrew: `brew install ffmpeg`.
- CMake, to build the command-line tool: `brew install cmake`.

## Mac app

Open `frame-booster-app.xcodeproj` in Xcode and run the `frame-booster-app` target. Choose a source video, choose a method (Ensemble, Hybrid, Learned or Classical), and choose where to save the result. The AMT-S model is bundled, so the Ensemble works out of the box. The optional reference video makes the app report PSNR against the original frames once the export finishes. The RIFE model is bundled in the app, so the learned and hybrid methods work without any extra setup. Videos larger than 4K (3840×2160) use the classical method.

## Command line

```sh
cmake -S sdk -B sdk/build -DCMAKE_BUILD_TYPE=Release
cmake --build sdk/build
sdk/build/frame-booster-cli input.mp4 output.mp4          # hybrid (default)
sdk/build/frame-booster-cli --learned input.mkv output.mkv 2
sdk/build/frame-booster-cli --classical input.mkv output.mkv
sdk/build/frame-booster-cli --reference original.mkv input.mkv output.mkv
```

The optional number after the files is the number of frames inserted between each pair (1 to 8). The output container matches the input: MP4 in gives MP4 out, and Matroska in gives Matroska out.

## Limits

- The learned, hybrid and ensemble methods support 720p, 1080p, 1440p and 4K frames. Each video uses the smallest size that holds it. Larger inputs use the classical method. The numbers in the table above are at 1440p; see sdk/README.md for the other sizes.
- Frame dimensions must be even, because the H.264 encoder requires it.
- Measurements come from one test video. Fast motion, thin occluders and repetitive textures still produce artifacts.

## Repository layout

- `sdk/` — the C++ SDK, Metal shaders, Core ML model and command-line tool. See [sdk/README.md](sdk/README.md) for the methods, the measurements and the API.
- `sdk/tools/` — scripts that reproduce the measurements and export the model.
- `frame-booster-app/` — the SwiftUI app.

## Licence

Frame Booster is released under the PolyForm Noncommercial License 1.0.0 (see [LICENSE](LICENSE)). It may be used, changed and shared for noncommercial purposes only. The project is free of charge and is not run for profit.

The bundled components keep their own licences. RIFE is MIT-licensed (Megvii Inc.). AMT-S code is CC BY-NC 4.0 and its weights and converted model are CC BY-NC-SA 4.0. Their terms are in [third_party/AMT](third_party/AMT). Third-party notices are in [NOTICE.md](NOTICE.md).
