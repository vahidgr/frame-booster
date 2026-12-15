# Frame Booster

Frame Booster is a macOS video interpolation app with a C++ SDK. It inserts intermediate frames using block motion estimation on an Apple Metal GPU. Exports are Matroska (`.mkv`) files; audio and subtitle streams are copied from the source when available.

## macOS app

Requires a Metal-capable Mac, Xcode, and FFmpeg/ffprobe:

```sh
brew install ffmpeg
open frame-booster-app.xcodeproj
```

Run the `frame-booster-app` target, choose a source video, then choose where to save the interpolated `.mkv`. The default inserts one frame between each pair of source frames, doubling the frame rate. The app searches standard Homebrew locations and `PATH` for FFmpeg.

## C++ SDK and CLI

Build the SDK and CLI with CMake:

```sh
cmake -S sdk -B sdk/build -DCMAKE_BUILD_TYPE=Release
cmake --build sdk/build
sdk/build/frame-booster-cli input.mkv output.mkv
```

The CLI accepts an optional insert count from 1 to 8. See [sdk/README.md](sdk/README.md) for the C++ API and additional details.

GPU work is deliberately serialized to limit resource use, so processing can be slow. The motion estimator is simple and may produce artifacts around fast motion, occlusions, or scene cuts.
