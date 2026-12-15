# Frame Booster

Frame Booster is a macOS video interpolation app with a C++ SDK. It inserts intermediate frames with a learned model (RIFE v4, MIT) run through Core ML, combined with an acceleration correction and harmonic occlusion fill. A classical Metal dense-flow pipeline is available with `--classical`. The app and SDK export Matroska (`.mkv`) or MP4 (`.mp4`).

## macOS app

Requires a Metal-capable Mac, Xcode, and FFmpeg/ffprobe:

```sh
brew install ffmpeg
open frame-booster-app.xcodeproj
```

Run the `frame-booster-app` target, choose a source video, then choose where to save the result as `.mkv` or `.mp4`. The default inserts one frame between each pair of source frames, doubling the frame rate. The app searches standard Homebrew locations and `PATH` for FFmpeg. Use Cancel to stop a running export; incomplete output is discarded.

## C++ SDK and CLI

Build the SDK and CLI with CMake:

```sh
cmake -S sdk -B sdk/build -DCMAKE_BUILD_TYPE=Release
cmake --build sdk/build
sdk/build/frame-booster-cli input.mp4 output.mp4
```

The CLI accepts an optional insert count from 1 to 8. See [sdk/README.md](sdk/README.md) for the C++ API and additional details.

The SDK matches the output container to the input: MP4 inputs produce `.mp4` output and Matroska inputs produce `.mkv` output, adjusting the destination extension as needed. MP4 output encodes audio as AAC and omits subtitles for compatibility; Matroska copies audio and subtitle streams. GPU work is deliberately serialized to limit resource use, so processing can be slow. The learned pipeline runs on inputs up to 2560×1440 and falls back to the classical pipeline for larger ones. Very fast motion and thin occluders can still produce artifacts. Measured accuracy: see [sdk/README.md](sdk/README.md#accuracy).
