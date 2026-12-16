# Quality enhancement: classical research log

Goal: enhance a compressed video (remove block and mosquito artifacts, keep or add sharpness) with
classical mathematics, same resolution, optional upscale later. Kept separate from the SDK in `sdk/`.

## Test setup

- Test subject given by the user: `test-subjects/1080p_x265_bad_quality.mkv` (HEVC Main 10, 1920x1080, 24000/1001 fps,
  about 1050 kb/s, 19:47). No clean original was supplied.
- Reference built locally: 12 s of clean 1080p footage, from three licensed corpus clips (Wikimedia Commons, see
  `benchmarks/SOURCES.md`), at 25 fps, 10-bit. Stored in `data/clean/` (not tracked).
- Emulated encode: x265 Main 10, medium preset, CRF 39 from the reference, giving 1006 kb/s, close to the test file's
  bitrate. Stored in `data/bad/` (not tracked). This is an emulation, not the user's file. It has the same codec and
  bitrate, but it was not made from the same source.
- Measurements (`tools/qmetrics.py`): PSNR and SSIM on luma against the reference; sharpness (Sobel gradient
  magnitude); blockiness (8-pixel grid boundary-to-interior step ratio, 1.0 means no grid effect); flicker.

Clean reference scores blockiness 1.25 and the encoded file 1.15. The blockiness measure is confounded: the Commons
source was already lossy and has its own grid, so a lower score does not mean fewer artifacts. Treat PSNR and SSIM
against the reference as the main measures, and the visual crops as the check.

## Results (first 30 frames, luma)

| step | PSNR dB | SSIM | sharpness | notes |
|---|---|---|---|---|
| encoded (baseline) | 31.197 | 0.9030 | 323.5 | |
| deblock, 8-px grid, median-scaled thresholds (mult 2,4,8) | 31.197 to 31.199 | 0.9030 to 0.9032 | 323.5 | no meaningful change |
| temporal MC average, r=1, h=12 | 31.238 | 0.9046 | 319.5 | Farneback flow, exp(-err/h) weights |
| TV (Chambolle), lambda 2 / 3 / 4 / 6 | 31.241 / 31.253 / 31.261 / 31.265 | 0.9052 to 0.9062 | 319.5 to 312.2 | monotone trade: more denoise, less sharpness |
| temporal + TV lambda 4 | 31.276 | 0.9064 | 311.9 | +0.08 dB, sharpness -12 |
| unsharp mask 0.5 | 30.701 | 0.8975 | 369.5 | rejected: amplifies codec noise |
| clean reference | (99) | 1.0 | 362.5 | sharpness target |

## Findings so far

1. The gains from denoising are real but small: at best about +0.08 dB PSNR and +0.003 SSIM. They come with less sharpness.
2. The 8-pixel deblocking filter, with thresholds tied to the median step, has almost no effect on this content. The
   thresholds need to follow the quantiser (QP), which the decoder can read from the bitstream. That needs a
   bitstream-level path (ffmpeg side data), which is the next step.
3. Unsharp masking lowers PSNR by about 0.5 dB, because it amplifies what the reference does not have. Any sharpening
   must be regularised, not a plain high-boost.
4. The one visible crop (`qe/compare_t10.png`, outside the repo) shows the enhanced version smoother, with no clear
   removal of block squares. The squares the user sees are not visible in this crop, so a crop with strong blocking
   is needed before judging visually.

## Upscale test (equal CRF, not equal bitrate)

Clean reference encoded at a smaller size (x265 CRF 39), decoded, upscaled to 1920x1080 with Lanczos, and scored
against the clean 1080p reference over the full 12 s:

| coded size | bitrate kb/s | PSNR dB | SSIM | blockiness | sharpness |
|---|---|---|---|---|---|
| 1920x1080 (native, no upscale) | 1006 | 33.09 | 0.9348 | 1.15 | 250.5 |
| 1536x864 (x1.25) | 727 | 31.65 | 0.9206 | 1.04 | 243.6 |
| 1280x720 (x1.5) | 578 | 30.70 | 0.9095 | 1.07 | 235.7 |
| 960x540 (x2) | 404 | 29.26 | 0.8878 | 1.13 | 216.8 |

At equal CRF, the native encode wins on every full-reference score. The bitrates differ, so this does not find a sweet
spot. A fair test needs equal bitrate, and a higher-resolution reference (the 4K corpus clips can give one).
The upscale option is therefore not settled yet.

## Open items

- Get QP and block-type side data from the decoder, and make the deblocking thresholds depend on it.
- Upscale sweet spot: equal-bitrate comparison, with a 4K reference from the corpus.
- Score on 12 s of footage with more visible blocking, and on a second clean source.
- Test the decoder-side approach on the real test file once a reference exists.

## Tools

- `tools/qmetrics.py`: PSNR, SSIM, sharpness, blockiness, flicker. Streams the video; memory stays flat.
- `research/proto.py`, `research/sweep1.py`, `research/sweep2.py`, `research/visual.py`: experiment scripts (numpy and OpenCV).
