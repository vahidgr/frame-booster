# Frame Booster

Frame Booster is a macOS app and C++ SDK that doubles (or multiplies) the frame rate of a video by inserting interpolated frames. It runs on the Apple GPU through Metal and Core ML, and exports Matroska (`.mkv`) or MP4 (`.mp4`).

## Methods

Three methods are available. The default is **hybrid**.

| Method | What it does | PSNR, 49 inserted frames¹ | Time for 49 pairs² |
|---|---|---|---|
| Hybrid (default) | Averages the learned and classical results for each inserted frame | **27.76 dB** | about 15 s |
| Learned | RIFE v4 optical flow on Core ML, with an acceleration correction and harmonic occlusion fill | 27.10 dB | about 10 s |
| Classical | Metal-only dense optical flow (binomial pyramid, Lucas-Kanade, inverse-variance fusion) | 27.27 dB | about 4 s |

¹ Measured on the first 4 seconds of a 2560×1440 test video: every other frame is kept, the method restores the removed frames, and the restored frames are compared with the originals (RGB PSNR, odd frames only). Higher is better.
² On the same 1440p clip on an Apple Silicon Mac.

The hybrid method is the best measured result that does not need the original frames at run time. It writes the classical pass to a temporary file beside the output while it runs, and deletes that file afterwards. Learned and classical runs keep memory use flat, at about 1.3 GB, whatever the length of the video.

## Requirements

- macOS on Apple Silicon, with Xcode and the Metal toolchain (`xcodebuild -downloadComponent MetalToolchain`).
- FFmpeg and ffprobe, for example from Homebrew: `brew install ffmpeg`.
- CMake, to build the command-line tool: `brew install cmake`.

## Mac app

Open `frame-booster-app.xcodeproj` in Xcode and run the `frame-booster-app` target. Choose a source video, choose a method (Hybrid, Learned or Classical), and choose where to save the result. The optional reference video makes the app report PSNR against the original frames once the export finishes. The RIFE model is bundled in the app, so the learned and hybrid methods work without any extra setup. Videos larger than 2560×1440 use the classical method.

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

- The learned and hybrid methods need inputs no larger than 2560×1440. Larger inputs use the classical method.
- Frame dimensions must be even, because the H.264 encoder requires it.
- The hybrid method needs free disk space beside the output for its temporary file.
- Measurements come from one test video. Fast motion, thin occluders and repetitive textures still produce artifacts.

## Repository layout

- `sdk/` — the C++ SDK, Metal shaders, Core ML model and command-line tool. See [sdk/README.md](sdk/README.md) for the methods, the measurements and the API.
- `sdk/tools/` — scripts that reproduce the measurements and export the model.
- `frame-booster-app/` — the SwiftUI app.

## Licence

Frame Booster is released under the MIT License (see [LICENSE](LICENSE)). The bundled RIFE model is also MIT-licensed, by Megvii Inc. Third-party notices are in [NOTICE.md](NOTICE.md).
