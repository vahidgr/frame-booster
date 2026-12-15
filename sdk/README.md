# Frame Booster C++ SDK

Frame Booster inserts intermediate frames using coarse-to-fine dense optical flow and bidirectional pixel warping on an Apple Metal GPU. FFmpeg reads common video formats, including MP4. The SDK writes MP4 for MP4 inputs and Matroska for Matroska inputs, adjusting the destination extension to match.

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

The optional number is the count of frames inserted between each source pair (1–8). The default doubles the frame rate.

## How the frames are made

Each pair of source frames is processed as follows:

1. **Luma pyramid.** Each frame is reduced to a luma pyramid with a centred [1 3 3 1] filter. Pyramid levels stop once the shorter side would fall below 64 pixels, so a 2560×1440 frame has five levels.
2. **Coarse block search.** At each level, 8×8 blocks are matched in both directions. The coarsest level searches the full `search_radius` (default 12 blocks at that scale), which covers about ±192 pixels at 1440p. Finer levels search a small window around the flow inherited from the coarser level.
3. **Dense refinement.** The block vectors seed a per-pixel Lucas-Kanade solve, which runs a few iterations at each level. Gradients are symmetric, which removes first-order bias. The result is one sub-pixel vector per pixel in each direction.
4. **Reliability.** Forward and backward flows are checked against each other (cycle error), and each match is checked photometrically against its source pixel. Where either test fails, the pixel is occluded or unreliable.
5. **Synthesis.** Each intermediate frame is built by sampling both source frames along their flows and blending them by temporal distance and by consistency. An occluded side gives way to the side that is visible.
6. **Scene cuts.** If the block matches in both directions are poor on average, the pair is treated as a cut. Its intermediate frames repeat the nearer source frame rather than blending two unrelated images.

Motion beyond the coarse search range, very repetitive textures, and occlusions that are thin relative to the pixel grid can still produce artifacts. Measured accuracy is described in [Accuracy](#accuracy).

## Accuracy

Frame interpolation can only be measured against frames that exist. To measure it, take a clip, keep every other frame, interpolate back to the original rate, and compare the restored odd frames with the originals. On a 4-second 2560×1440 test clip, the interpolated frames average **26.7 dB** luma PSNR. The original frames that went through the same encode average 49.3 dB. The earlier per-pixel matcher scored 24.8 dB on the same clip, a plain cross-fade scores 25.2 dB, and ffmpeg's built-in motion-compensated `minterpolate` scores 25.4 dB (about 60× slower). On a synthetic exact-translation check, the pipeline reaches 42.5 dB.

The remaining gap is the limit of classical optical flow on fast motion and fine detail. Learned frame interpolation models are the next step for closer results.

GPU work is submitted one Metal threadgroup at a time, and concurrent calls through the SDK are serialized. This reduces GPU load at the cost of processing speed. The optional progress callback receives the number of input frames processed and an estimated total; the total is zero when the input duration is unavailable. Pass a `CancellationToken` to `interpolate_video` and call `cancel()` from another thread to stop the operation. Canceled operations set `Result.cancelled` and discard their temporary output.

For MP4 input, the SDK encodes audio as AAC and omits subtitles so the resulting file is broadly compatible. Matroska input produces Matroska output and copies available audio and subtitle streams.

## C++ API

Include `frame_booster.hpp` and link `libframe_booster`. `framebooster::interpolate_video(input, output, options)` returns source/output dimensions, frame rates, and frame counts. The default encoder is H.264 (`libx264`); `Options` also exposes insertion count, search radius, encoder, and quality value.

The first implementation targets macOS and requires a Metal-capable GPU. Output video is re-encoded as H.264; audio is stream-copied when present.
