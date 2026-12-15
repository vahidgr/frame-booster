# Frame Booster C++ SDK

Frame Booster inserts intermediate frames using block motion estimation and pixel warping on an Apple Metal GPU. FFmpeg reads common video formats, including MP4. The SDK writes MP4 for MP4 inputs and Matroska for Matroska inputs, adjusting the destination extension to match.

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
```

The optional number is the count of frames inserted between each source pair (1–8). The default doubles the frame rate. The default motion search range is ±12 pixels. Motion is estimated independently for every pixel, searching every integer displacement in that range; this gives a denser flow field and requires substantially more GPU processing than larger motion blocks.

GPU work is submitted one Metal threadgroup at a time, and concurrent calls through the SDK are serialized. This reduces GPU load at the cost of processing speed. The optional progress callback receives the number of input frames processed and an estimated total; the total is zero when the input duration is unavailable. Pass a `CancellationToken` to `interpolate_video` and call `cancel()` from another thread to stop the operation. Canceled operations set `Result.cancelled` and discard their temporary output.

For MP4 input, the SDK encodes audio as AAC and omits subtitles so the resulting file is broadly compatible. Matroska input produces Matroska output and copies available audio and subtitle streams.

## C++ API

Include `frame_booster.hpp` and link `libframe_booster`. `framebooster::interpolate_video(input, output, options)` returns source/output dimensions, frame rates, and frame counts. The default encoder is H.264 (`libx264`); `Options` also exposes insertion count, search radius, encoder, and quality value.

The first implementation targets macOS and requires a Metal-capable GPU. It uses per-pixel local motion matching, so fast motion, occlusion, and scene cuts can still produce artifacts. Output video is re-encoded as H.264; audio is stream-copied when present.
