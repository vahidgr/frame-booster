# Frame Booster C++ SDK

Frame Booster inserts intermediate frames using block motion estimation and pixel warping on an Apple Metal GPU. It reads and writes Matroska (`.mkv`) through FFmpeg. Original audio streams are copied to the output.

## macOS app

Open `frame-booster-app.xcodeproj` in Xcode and run the `frame-booster-app` target. The app lets you choose an input video, shows frame progress and errors, and prompts for an `.mkv` destination. Install FFmpeg with `brew install ffmpeg`; the app searches the standard Homebrew locations and `PATH`.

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
sdk/build/frame-booster-cli input.mkv output.mkv
sdk/build/frame-booster-cli input.mkv output.mkv 2
```

The optional number is the count of frames inserted between each source pair (1–8). The default doubles the frame rate. The default motion search range is ±12 pixels, with an 8×8 motion block.

GPU work is submitted one Metal threadgroup at a time, and concurrent calls through the SDK are serialized. This reduces GPU load at the cost of processing speed. The optional progress callback receives the number of input frames processed and an estimated total; the total is zero when the input duration is unavailable.

## C++ API

Include `frame_booster.hpp` and link `libframe_booster`. `framebooster::interpolate_video(input, output, options)` returns source/output dimensions, frame rates, and frame counts. The default encoder is H.264 (`libx264`); `Options` also exposes insertion count, search radius, encoder, and quality value.

The first implementation targets macOS and requires a Metal-capable GPU. It uses a simple local block matcher, so fast motion, occlusion, and scene cuts can produce artifacts. Output video is re-encoded as H.264; audio is stream-copied when present.
