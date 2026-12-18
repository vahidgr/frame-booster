# Quality enhancement: classical research log

Goal: enhance a compressed video (remove block and mosquito artifacts, keep or add sharpness) with
classical mathematics, same resolution, optional upscale later. Kept separate from the SDK in `sdk/`.

## Reference update: user-supplied 720p original (supersedes the Commons reference above)

The user supplied `test-subjects/720p.mkv` (H.264 Main, 1280x720, 1.58 Mb/s, same 19:47 duration) as the reference.
Check: the 1080p test file scaled to 720p matches it at 37.3 dB on frame 300, so they are the same content, aligned.
Single-frame check at 1080p: the test file vs the 720p reference upscaled with Lanczos or bicubic: 37.4 / 37.5 dB.
So the test file is the reference, upscaled and then compressed.

Segments (12 s, 288 frames, cut from the same times in both files): `data/ref720/` (not tracked).
- Main test: `bad1080_t300.mkv` (the user's file) vs `ref1080_up_t300.mkv` (reference, Lanczos to 1080p).
- Control at native 720p: `ref720_t300.mkv` (no scoring yet; no 720p encode made from it).

Baseline (test file vs upscaled reference, full 288 frames, t=300): PSNR 41.08, SSIM 0.9762, sharpness 159.0,
blockiness 1.006. The upscaled reference alone: sharpness 156.2, blockiness 1.005.

Grid blockiness averaged over the segment shows no excess at periods 8, 16, 32 or 64 (values 0.99 to 1.00), so the
visible squares are local, not a whole-frame grid. A full scan (one frame per second, 1187 frames, `research/scan_full.py`)
gave mean blockiness 1.016 (period 8) and 1.014 (period 16), with strongest seconds near 1186, 1124, 128, 602, 105, 601.
Stills of 105 s and 601 s show ordinary scenes. I did not confirm the squares in a still image, so the source of
what the user sees is still open. Per-frame analysis of motion is the next step.

Denoising on the 48-frame segment at t=300 (PSNR / SSIM / sharpness):

| step | PSNR dB | SSIM | sharpness |
|---|---|---|---|
| baseline | 41.571 | 0.97683 | 138.3 |
| TV lambda 3 | 41.866 | 0.97901 | 135.1 |
| TV lambda 6 | 41.920 | 0.97933 | 132.5 |
| temporal r=1 h=12 | 41.811 | 0.97816 | 136.0 |
| temporal + TV lambda 6 | 41.981 | 0.97948 | 130.6 |

Caveat: the reference is an upscaled 720p source, so it has little high-frequency detail. Smoothing steps score well
against it. The gains above are therefore likely overstated. A native-720p control (an encode of the 720p
reference, scored at 720p) is needed to check.

## Correction and control (supersedes the 0.35 to 0.41 dB gains above)

The gains in the previous section are not real improvements. They come from the upscaled reference being smooth.
Native-720p control: an x265 CRF 30 encode of the 720p reference (41.3 dB, matching the 41.1 dB of the test file,
655 kb/s; `data/ctl720/`), scored at 720p against its own reference, 48 frames:

| step | PSNR dB | SSIM | sharpness |
|---|---|---|---|
| baseline | 41.299 | 0.97484 | 179.8 |
| TV lambda 6 | 41.109 | 0.97379 | 172.1 |
| temporal r=1 h=12 | 41.378 | 0.97539 | 177.0 |
| temporal + TV lambda 6 | 41.019 | 0.97330 | 169.7 |

On native content, TV and temporal+TV reduce quality. Temporal averaging alone gives +0.08 dB. None of the current
classical steps is a validated improvement.

## Order benchmark: enhancement and interpolation

Protocol: the test file's frames at 12 fps (every other frame) are interpolated with the SDK's classical method
(`--classical --lossless`, one inserted frame per gap). The interpolated frames are scored against the upscaled 720p
reference at 24 fps (`sdk/tools/eval_rgb.py`, odd frames, 143 frames, 8-bit RGB). The reference is smooth, so
smoothing steps are favoured here too. Read the differences as indicative.

| variant | mean PSNR-RGB dB | min dB |
|---|---|---|
| interpolate only (raw input) | 32.81 | 13.19 |
| enhance first (TV), then interpolate | 32.86 | 13.20 |
| enhance first (temporal + TV), then interpolate | 32.86 | 13.21 |
| interpolate first, then enhance (TV) | 32.12 | 13.28 |

Enhancement before interpolation is neutral to slightly positive (+0.05 dB). Enhancement after interpolation lowers
quality by about 0.7 dB. The SDK itself is unchanged.

## Open items (updated)

- The source of the visible squares is not confirmed.
- The enhancement steps (TV, temporal + TV) give no validated gain on native content.
- The upscale sweet spot needs an equal-bitrate comparison.

## Superseded: Commons-based reference (first pass)

## Test setup (first pass, superseded)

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

## H.264 temporal fusion prototype (C++, `enhance/src/fuse.cpp`)

Test: 12 s of the 720p reference (`data/ref720/ref720_t300.mkv`, 8-bit), encoded with x264 CRF 30 (836 kb/s,
`data/ctl720/bad720_x264_crf30.mkv`), scored against the 720p reference. Input score: 41.19 dB, SSIM 0.9761.

Sanity checks passed: pass-through reproduces the input (41.19 dB), and a very large process noise gives the input back
(41.18 dB). The pipeline is correct.

| variant | PSNR dB | SSIM | blockiness | sharpness |
|---|---|---|---|---|
| input (no fusion) | 41.19 | 0.9761 | 1.029 | 197.3 |
| recursive, integer block motion, radius 8, qscale 0.01, Q 8 | 25.52 | 0.8404 | 1.356 | 199.9 |
| recursive, zero motion | 21.81 | 0.8078 | 1.011 | 175.7 |
| recursive, quarter-pel motion, qscale 0.05, Q 8 | 26.27 | 0.8601 | 1.362 | 180.0 |
| window (t-1, t, t+1), Huber, sigma 3 | 40.84 | 0.9757 | 1.116 | 194.3 |
| window, Huber, sigma 6 | 40.48 | 0.9750 | 1.144 | 193.6 |

Findings:
1. The recursive filter (THEORY section 3) fails on this input at every noise setting tried. The quantiser noise
   term barely changes the result, so the warp error dominates R. Repeated resampling of the history also blurs and
   loses sharpness (the chain effect). The recursive form is not usable as implemented.
2. The window form does not beat the input. It adds block seams: blockiness rises from 1.03 to 1.12-1.14 as the
   integer-and-quarter-pel 8x8 vectors disagree at block edges.
3. The quarter-pixel search helps the recursive form (25.5 to 26.3 dB) but does not close the gap.
4. Conclusion for the plan: temporal fusion with block motion is not yet a validated improvement. Two causes to test
   next: block-edge seams (overlapped block motion compensation, or smaller blocks) and vector accuracy (the
   decoder's own H.264 vectors, which the encoder chose for its own prediction). Port to HEVC waits until one
   variant beats the input on the H.264 control.

Caveats: the window mode keeps all frames in memory (prototype only). The motion search costs about 1 minute per
288 frames of 720p, unoptimised.

## Smooth motion field and decoder vectors (P-only H.264 control)

Control: x264 CRF 30, `--bframes 0` (every vector points to the previous frame), 856 kb/s. Input 40.35 dB, SSIM 0.9713,
blockiness 1.052, sharpness 194.6. Scored against the 720p reference.

| variant | PSNR dB | SSIM | blockiness | sharpness |
|---|---|---|---|---|
| input | 40.35 | 0.9713 | 1.052 | 194.6 |
| own motion, smooth field, sigma 3 | 39.98 | 0.9712 | 1.025 | 191.1 |
| decoder vectors, sign +1, sigma 1.5 | 40.15 | 0.9713 | 1.038 | 191.9 |
| decoder vectors, sign +1, sigma 3 | 39.83 | 0.9708 | 1.035 | 190.8 |
| decoder vectors, sign +1, sigma 6 | 39.30 | 0.9696 | 1.032 | 189.6 |
| decoder vectors, sign -1, sigma 3 | 39.24 | 0.9686 | 1.038 | 188.4 |

Findings:
1. The smooth motion field removes the block seams: blockiness drops below the input's value. PSNR still does not
   reach the input's.
2. The decoder's vectors are a little better than ours at small sigma, and the sign convention +1 is the correct one.
   The decoder vectors still lose to the input at every sigma.
3. Fusion weakens as it strengthens: PSNR falls monotonically with sigma, and sharpness falls with it. So averaging
   costs more than the noise it removes.

Error correlation (`research/error_corr.py`, P-only control, luma, no motion compensation): the compression error
(decoded minus reference, 10-bit codes, std 10.4) has correlation 0.56 between consecutive frames, 0.44 at lag 2 and
0.33 at lag 4.

Ceiling from the theory (THEORY section 3, equicorrelated errors): averaging K = 3 frames with rho = 0.56 gives error
variance sigma^2 (rho + (1 - rho)/K) = 0.70 sigma^2, which is at most about 1.5 dB even with perfect motion and no
signal change. The uncompensated lag-1 correlation is an estimate; the motion-compensated value is probably higher, which
would lower the ceiling further. Measured fusion results are below the input, so motion error is the larger term on
top of this ceiling.

Status: temporal averaging of MC neighbours is not a validated improvement on H.264 (both motion sources, all sigmas
tried). The HEVC port is not started. Next candidates are spatial restoration inside the admissible set (THEORY section
2, core A), tested against the input on the same control.

## Spatial TV restoration inside a QP band (core A approximation, `enhance/src/tvbox.cpp`)

Same P-only control (input 40.35 dB). Each frame is restored alone, with no temporal term. The band is
|x - y| <= kappa * Delta(QP), Delta = 0.625 * 2^(QP/6) (H.264 step; QP 30 gives Delta = 20). The TV weight is lambda,
solved by Chambolle-Pock with 100 iterations.

Approximation, stated plainly: the exact constraint is on transform coefficients (quantisation cells), which
libavcodec does not export. The band here is in the pixel domain, with the frame QP only (no per-block QP, no
deblocking model). So this tests the idea, not the exact core A.

| lambda | kappa | PSNR dB | SSIM | blockiness | sharpness |
|---|---|---|---|---|---|
| near 0 (check) | 0.1 | 40.35 | 0.9713 | 1.052 | 194.6 |
| 0.5 | 0.1 | 39.85 | 0.9690 | 1.010 | 185.2 |
| 2 | 0.1 | 39.58 | 0.9683 | 1.012 | 184.7 |
| 2 | 0.25 | 36.74 | 0.9504 | 1.012 | 171.3 |
| 0.5 | 0.25 | 38.27 | 0.9567 | 1.011 | 174.3 |
| 10 | 0.5 | 31.51 | 0.9073 | 1.013 | 148.6 |

The near-zero check reproduces the input exactly, so the pipeline is correct. Every setting that changes the image loses
PSNR and sharpness, and the loss grows with lambda and with kappa. Blockiness does fall (1.05 to 1.01), but that is a
smoothing effect, not a removal of the artifact, and the reference-based scores show it costs more than it gains.

Status: no restoration setting tried beats the input on this control. The exact core A (coefficient-domain constraints
from the codec's own levels) is not tested. Testing it needs a residual-coefficient parser, which libavcodec does not
provide.

## First learned per-frame model: FBCNN grayscale (`research/ml_frames.py`)

Model: FBCNN, grayscale weights `fbcnn_gray.pth` from the project's GitHub release v1.0 (287,745,895 bytes, matching
the release). Applied to each frame's luma on its own, no temporal input. Chroma is passed through. Input: the P-only
H.264 control (40.35 dB, VMAF 86.70). Speed on the laptop GPU (PyTorch MPS): 1.5 s per 720p frame.

Licence check (upstream files read directly, not from search results):
- FBCNN code: Apache 2.0 (LICENSE file and README). Weights: from the same project's release.
- NAFNet code: MIT (LICENSE file), with Apache 2.0 for the BasicSR parts it uses. Its weights' terms were not confirmed,
  so NAFNet is not used.
- SwinIR code: Apache 2.0 (LICENSE file). Weights not yet checked.
- All of the above are non-commercial-compatible. Keep the notices in any distributed model.

| variant | PSNR dB | SSIM | blockiness | sharpness | VMAF (mean) |
|---|---|---|---|---|---|
| input (P-only control) | 40.35 | 0.9713 | 1.052 | 194.6 | 86.70 |
| FBCNN grayscale | 40.46 | 0.9722 | 1.041 | 194.1 | 84.69 |

Reading: FBCNN raises PSNR and SSIM by a little and lowers blockiness, but VMAF falls by 2.0 points. The perceptual
measure says the output is worse. A one-frame crop looked almost identical to the input. So the PSNR gain is not a
quality gain, the same smoothing bias seen with the earlier classical steps.

VMAF was computed with ffmpeg libvmaf against the 720p reference. The first attempts wrote no output, because the
reference path was wrong; the corrected run is the one reported here.

Status: no learned model has a validated quality gain yet. Next candidates need a perceptual measure as the main
criterion, not PSNR: a stronger general restoration model, and a super-resolution model that adds detail. Both
trade PSNR for detail, so they must be judged by VMAF, and checked for hallucination.

## Resolution upscaling: protocol and classical baseline (360p to 720p)

Protocol (THEORY section 4): a native 720p master (the 720p reference, 12 s) is the target. The input is that master
downscaled to 640x360 with Lanczos, then encoded with x264 CRF 23 (691 kb/s). The output is upscaled 2x to 720p, then
scored against the native master. Upscaling against a smooth upscaled reference would reward smoothing, so it is not used.

| variant | PSNR dB | SSIM | blockiness | sharpness | VMAF (mean) |
|---|---|---|---|---|---|
| Lanczos x2 from the 360p coded input (baseline) | 38.36 | 0.9609 | 1.094 | 179.9 | 84.21 |

Learned x2 upscaling: `research/swinir_upscale.py` (SwinIR lightweight x2, DIV2K; code Apache 2.0, weights from the
official release v0.0). The script is written but has NOT been run. Loading the downloaded weight file was denied by the
auto-mode permission check, so the comparison against this baseline is still open. It needs the user's approval for
loading that file.

The baseline is only a classical reference. The learned variant has to beat 84.21 VMAF, and be checked for invented
detail, because a super-resolution model adds detail that PSNR will not reward.

## Learned x2 upscaling result (SwinIR lightweight x2, 360p to 720p)

Same protocol as the Lanczos baseline above (input: 360p x264 encode, 691 kb/s; target: native 720p master, 12 s,
288 frames). SwinIR-S x2, DIV2K, colour checkpoint, run on the luma replicated to three channels; chroma bicubic.
Speed: 1.9 s per 720p output frame on the laptop GPU (PyTorch MPS).

| variant | PSNR dB | SSIM | blockiness | sharpness | VMAF (mean) |
|---|---|---|---|---|---|
| Lanczos x2 (baseline) | 38.36 | 0.9609 | 1.094 | 179.9 | 84.21 |
| SwinIR-S x2 | 39.09 | 0.9641 | 1.122 | 203.7 | 86.27 |
| native 720p master (reference) | - | - | 1.029 | 202.9 | - |

Reading:
1. VMAF rises by 2.06 points and PSNR by 0.73 dB, so both measures favour the learned upscale.
2. The sharpness of the SwinIR output (203.7) matches the native master (202.9), not above it. So this is not
   overshoot or invented detail on the measure used. The Lanczos output is blurrier (179.9).
3. Blockiness rises slightly (1.094 to 1.122), so the upscaler carries some of the coded grid into the output.
   The reference's own blockiness is 1.029, so the grid is an artefact of the input, not of the master.
4. Visual check (frame 150, crop): the SwinIR panel has cleaner cable edges and more legible text than Lanczos, and
   nothing that looks invented.

Limits: one 12 s clip, one source, one scale factor (x2), one coded bitrate. Scores at other scales and bitrates are
not measured. The output also includes the input artefacts; the earlier per-frame models did not remove them.

## Upscaling benchmark: three clips, two scales, two bitrates

Set: `research/make_upscale_set.sh`, run: `research/run_upscale_set.sh`, scoring: `research/score_set.py`
(data in `data/upscale_set/`, not tracked). Targets are 720p masters, 4 s each (96 frames, 23.976 fps):
- ref300 and ref420: 4 s cut from the 720p reference at 300 s and 420 s.
- beach: 4 s of a 1080p corpus clip (FIFA beach soccer), downscaled to a 720p master.

Inputs: x2 = 640x360 x264 (CRF 23 and CRF 30). x1.5 = 854x480 x264 (CRF 23). Methods: Lanczos to 720p, or SwinIR-S
x2 (for x1.5: SwinIR x2 to 960p, then Lanczos to 720p).

Note: a 600 s segment was dropped. It is a black fade (mean luma near zero), which gave meaningless 70 dB scores.

Full results (`results.csv`):

| clip | scale | CRF | method | PSNR | SSIM | blockiness | sharpness | VMAF |
|---|---|---|---|---|---|---|---|---|
| beach | x2 | 23 | Lanczos | 30.33 | 0.9014 | 1.062 | 356.7 | 83.84 |
| beach | x2 | 23 | SwinIR | 32.03 | 0.9243 | 1.062 | 435.9 | 92.23 |
| beach | x2 | 30 | Lanczos | 28.31 | 0.8459 | 1.064 | 336.7 | 65.61 |
| beach | x2 | 30 | SwinIR | 28.76 | 0.8582 | 1.084 | 392.4 | 71.30 |
| ref300 | x2 | 23 | Lanczos | 38.22 | 0.9590 | 1.068 | 188.4 | 84.62 |
| ref300 | x2 | 23 | SwinIR | 38.69 | 0.9609 | 1.091 | 207.3 | 85.75 |
| ref300 | x2 | 30 | Lanczos | 35.59 | 0.9338 | 1.075 | 180.0 | 70.52 |
| ref300 | x2 | 30 | SwinIR | 35.60 | 0.9331 | 1.106 | 195.0 | 71.25 |
| ref420 | x2 | 23 | Lanczos | 38.46 | 0.9593 | 1.088 | 166.5 | 86.75 |
| ref420 | x2 | 23 | SwinIR | 38.59 | 0.9605 | 1.119 | 181.3 | 88.00 |
| ref420 | x2 | 30 | Lanczos | 35.21 | 0.9299 | 1.098 | 156.8 | 68.92 |
| ref420 | x2 | 30 | SwinIR | 35.10 | 0.9286 | 1.138 | 168.4 | 69.86 |
| beach | x1.5 | 23 | Lanczos | 33.39 | 0.9452 | 1.003 | 405.0 | 93.87 |
| beach | x1.5 | 23 | SwinIR | 34.14 | 0.9507 | 1.005 | 453.5 | 97.10 |
| ref300 | x1.5 | 23 | Lanczos | 40.66 | 0.9729 | 1.000 | 201.3 | 90.71 |
| ref300 | x1.5 | 23 | SwinIR | 40.73 | 0.9725 | 1.003 | 212.5 | 89.49 |
| ref420 | x1.5 | 23 | Lanczos | 40.47 | 0.9722 | 1.003 | 176.6 | 92.87 |
| ref420 | x1.5 | 23 | SwinIR | 40.38 | 0.9716 | 1.009 | 185.2 | 92.34 |

SwinIR minus Lanczos (VMAF, PSNR dB, sharpness, blockiness):

| clip | scale | CRF | dVMAF | dPSNR | dSharp | dBlock |
|---|---|---|---|---|---|---|
| beach | x2 | 23 | +8.39 | +1.70 | +79.3 | +0.000 |
| beach | x2 | 30 | +5.70 | +0.45 | +55.7 | +0.019 |
| ref300 | x2 | 23 | +1.12 | +0.47 | +18.8 | +0.023 |
| ref300 | x2 | 30 | +0.72 | +0.01 | +15.0 | +0.031 |
| ref420 | x2 | 23 | +1.25 | +0.12 | +14.8 | +0.031 |
| ref420 | x2 | 30 | +0.94 | −0.12 | +11.6 | +0.040 |
| beach | x1.5 | 23 | +3.23 | +0.75 | +48.5 | +0.002 |
| ref300 | x1.5 | 23 | −1.21 | +0.08 | +11.1 | +0.003 |
| ref420 | x1.5 | 23 | −0.53 | −0.09 | +8.5 | +0.006 |

Reading:
1. At x2, SwinIR beats Lanczos on VMAF in all six settings (mean +3.0, range +0.7 to +8.4). The two reference clips
   gain about +1, and the beach clip gains more (+6 to +8).
2. At x1.5 the result is mixed: one clip gains +3.2, two lose (−1.2, −0.5). The x1.5 path goes through a 960p
   intermediate and a second resample, which removes the detail the model adds. So x2 is the scale to use with this
   model; x1.5 is not supported by this benchmark.
3. Blockiness rises with SwinIR in every x2 setting (+0.00 to +0.04). The upscaler carries part of the input's grid into
   the output. This is the main open defect of the learned upscale.
4. Sharpness rises in every setting, and on the reference clips it stays below or near the master's own sharpness, so
   this is not clear overshoot.
5. PSNR changes are small on the reference clips (−0.12 to +0.47 dB), so VMAF is the clearer signal here.

Limits: three clips, 4 s each, one model (SwinIR-S x2), two CRFs at x2 and one at x1.5. The beach master is derived from
a 1080p source, so its gain may not carry to native 720p content. These are the first multi-clip numbers, not a
general claim.

## Blockiness-targeted upscaling: model, preprocessing and scale sweep

Goal (set by the user): remove the blockiness that x2 super-resolution carries from the input, even at 1.5x or 1.25x.
Target for blockiness: the native master's own value, not 1.0. The masters carry some grid (blockiness 1.007 beach,
1.023 ref300, 1.035 ref420), so the output should match those values.

Models tested (all official release weights; code licences checked upstream):
- SwinIR-S classical x2 (Apache 2.0 code)
- SwinIR-M classical x2 DF2K (Apache 2.0 code)
- SwinIR-M real-world x2 BSRGAN, PSNR and GAN variants (Apache 2.0 code)
- Real-ESRGAN x2plus (BSD-3-Clause code; vendored network from BasicSR, Apache 2.0)
Preprocessing tested (luma, per frame, before super-resolution):
- none; FBCNN grayscale (Apache 2.0); SwinIR-M colour JPEG-artifact removal, quality 40 (Apache 2.0);
  SwinIR-M colour denoising, noise 15 (Apache 2.0)

Two mistakes found and corrected during the work, recorded here so the earlier numbers are read correctly:
1. The JPEG and denoising SwinIR models need an input range of 255 (img_range=255). With range 1 they returned
   near-black frames (VMAF about 1). The first screen of these pre-filters was discarded and rerun.
2. The scale comparison was confounded: at the same CRF, a smaller coded frame has more bits per pixel. CRF 23 gave
   763, 1037 and 1293 kb/s for 360p, 480p and 576p on one clip. The equal-bitrate comparison matches each scale's CRF to
   the 360p CRF 23 bitrate (within about 6%; `research/make_equal_bitrate.sh`).

Screen 1 (x2, 24 frames, 3 clips, CRF 23; VMAF, blockiness):

| model | pre | ref300 | ref420 | beach | blockiness ref300 / ref420 / beach |
|---|---|---|---|---|---|
| Lanczos | none | 89.4 | 81.4 | 83.8 | 1.084 / 1.092 / 1.057 |
| SwinIR-S classical | none | 88.9 | 85.2 | 92.1 | 1.112 / 1.109 / 1.050 |
| SwinIR-M classical | none | 88.6 | 84.9 | 91.5 | 1.119 / 1.113 / 1.058 |
| SwinIR-M real PSNR | none | 98.2 | 91.1 | 97.9 | 1.024 / 1.072 / 0.996 |
| SwinIR-M real PSNR | FBCNN | 98.9 | 91.2 | 97.5 | 1.022 / 1.069 / 0.993 |
| SwinIR-M real PSNR | JPEG40 colour | 99.7 | 86.6 | 93.6 | 1.015 / 1.066 / 0.983 |
| SwinIR-M real PSNR | denoise 15 | 97.5 | 89.7 | 96.9 | 1.019 / 1.064 / 0.985 |
| SwinIR-M real GAN | none | 90.0 | 81.6 | 87.6 | 1.022 / 1.067 / 1.016 |
| Real-ESRGAN x2plus | none | 92.1 | 83.2 | 86.0 | 0.989 / 1.021 / 1.015 |

Reading: the real-world model is clearly best for quality. Real-ESRGAN gives the lowest blockiness but lower VMAF, and
its beach output has a brightness offset of about −2.4 levels, which VMAF penalises. The GAN variant is weaker here.
The preprocessing filters change little: FBCNN is neutral, and the other two help one clip and hurt the others.

Screen 2 (equal bitrate, 24 frames, real-world model with FBCNN preprocessing and Lanczos baseline):

| method | ref300 VMAF | ref420 VMAF | beach VMAF | ref300 blk | ref420 blk | beach blk |
|---|---|---|---|---|---|---|
| SR x2 (360p input) | 98.9 | 91.2 | 97.5 | 1.022 | 1.069 | 0.993 |
| SR x1.5 (480p input, 960p, to 720p) | 96.6 | 88.8 | 96.8 | 1.006 | 1.042 | 0.998 |
| SR x1.25 (576p input, 1152p, to 720p) | 95.9 | 88.2 | 95.9 | 1.006 | 1.044 | 0.996 |
| Lanczos x2 | 89.4 | 81.4 | 83.8 | 1.084 | 1.092 | 1.057 |
| Lanczos x1.5 | 88.3 | 82.8 | 87.7 | 1.006 | 1.029 | 1.003 |
| Lanczos x1.25 | 87.7 | 84.0 | 87.8 | 1.021 | 1.041 | 1.007 |

Masters: ref300 1.023, ref420 1.035, beach 1.007.

Reading: x2 gives the best quality, and its blockiness is at the master's level on two clips, but not on ref420. x1.5 and
x1.25 bring blockiness to the master's level on all three clips, and x1.5 is better than x1.25 on VMAF. The sweet
spot for this blockiness problem is 1.5x with the real-world model and FBCNN preprocessing: about 2 VMAF below x2,
about 7 to 8 above Lanczos at the same scale, and blockiness within 0.02 of the master on every clip.

Limits: 24 frames per clip in the screens, three clips, one bitrate tier (CRF 23 equivalent). The confirmation at 96
frames is in progress. No model has been tested on the user's HEVC test file, and no bitrate tier below CRF 23 equivalent
has been tested.

## Bitrate tiers and HEVC: confirmation of the 1.5x sweet spot (24 frames, 3 clips)

Tiers (each scale matched to the 360p input's bitrate, within about 10%; `research/make_tier.sh`):
- CRF 23 H.264 (screen 2, above).
- Low tier: H.264 at the 360p CRF 30 bitrate (446 to 524 kb/s per clip).
- HEVC: x265 at the 360p CRF 23 bitrate (715 to 1626 kb/s per clip). This matches the codec of the user's test file.
The source is always the 720p master, so the HEVC tier is a test of the upscaler on HEVC-coded input. A 720p master is
used because the user's 1080p file is an upscale of 720p content.

Mean VMAF across three clips, and blockiness excess over the master (mean):

| tier | method | VMAF mean | blockiness excess (mean) |
|---|---|---|---|
| CRF 23 H.264 | SR x2, real-world + FBCNN | 95.9 | +0.02 |
| CRF 23 H.264 | SR x1.5 | 94.1 | −0.01 |
| CRF 23 H.264 | SR x1.25 | 93.4 | −0.01 |
| CRF 23 H.264 | Lanczos x2 | 84.9 | +0.05 |
| low H.264 | SR x2 | 82.1 | −0.00 |
| low H.264 | SR x1.5 | 80.1 | −0.00 |
| low H.264 | SR x1.25 | 74.1 | +0.01 |
| low H.264 | Lanczos x2 | 69.8 | +0.06 |
| HEVC | SR x2 | 96.8 | +0.00 |
| HEVC | SR x1.5 | 97.1 | −0.00 |
| HEVC | SR x1.25 | 96.7 | −0.00 |
| HEVC | Lanczos x2 | 86.4 | +0.05 |
| HEVC | Lanczos x1.5 | 90.0 | −0.00 |

Real-ESRGAN x2plus (with its brightness offset on the beach clip) stays below the real-world SwinIR at every tier and
scale, so it is not the candidate.

Reading:
1. The real-world SwinIR model with FBCNN preprocessing is the best of the tested models at every tier.
2. ×1.5 is the sweet spot for blockiness. At the HEVC tier it also matches ×2 on quality (97.1 against 96.8). At the
   CRF 23 and low H.264 tiers it gives up about 1.8 and 2.0 VMAF against ×2, and in return blockiness is at or below
   the master's level on average.
3. ×1.25 is consistently a little below ×1.5 on quality, and its blockiness gain over ×1.5 is small. It is not the
   sweet spot.
4. The residual problem is the hard clip (ref420). With ×2 its blockiness stays 0.03 to 0.07 above the master at
   every tier except the CRF 23 tier, and ×1.5 reduces that to about +0.01 to +0.02.

Not resolved: ×1.5 still leaves ref420 slightly above its master's blockiness, and only three 4-second clips from two
sources are tested. The 96-frame confirmation was stopped to free the GPU for these tiers. It should be rerun for the
final candidate before any claim of a general solution.

## Optimisation of the sweet-spot pipeline at 720p input (1080p output at 1.5x)

Measured on the laptop GPU (PyTorch MPS), per frame, inference only (`research/bench_*.py`):

| stage | time | memory | notes |
|---|---|---|---|
| FBCNN grayscale, 720p | 1.4 s | small | warm |
| SwinIR real-world x2, whole 720p frame, fp32 | not run whole: exceeds the 4.7 GB cap | > 4.7 GB | |
| SwinIR real-world x2, tiles 256 (overlap 32) | 44 s | small | tile overhead |
| SwinIR real-world x2, tiles 128 (overlap 16) | 47 s | 0.07 GB | many small tiles |
| SwinIR real-world x2, whole 720p frame, fp16 | not run: exceeds cap | > 4.7 GB | |
| Real-ESRGAN x2plus, whole 720p, fp32 | 2.8 s | 0.11 GB | finite output |
| Real-ESRGAN x2plus, whole 720p, fp16 | 1.75 s | 0.09 GB | finite output |

Findings:
1. The SwinIR super-resolution is compute-bound. At 720p input it takes 40 to 50 s per frame, about 20 minutes per
   second of video at 24 fps, so a 20-minute video would take about 16 hours. This is not usable as is.
2. Tiling does not help: smaller tiles add overhead, and the whole-frame version needs more memory than the cap allows.
3. Half precision is not safe for SwinIR: its output on a 360p crop is NaN. It is not a route to speed here.
4. Real-ESRGAN x2plus is about 15 to 25 times faster and stays finite in fp16. Its quality is lower in the earlier
   benchmark (about 6 VMAF below SwinIR at equal bitrate on HEVC) and it has the brightness offset noted above.
5. The memory cap is now set in `sr_pipeline.py` (MPS high watermark 0.4, low 0.3). A run fails with an error at about
   5 GB instead of exhausting the machine.

Not done: a Core ML export of either model, and a quality-speed check of Real-ESRGAN at the 1.5x sweet spot.

## Tiles with blended seams and a tile cache (prototype, Python research)

Plan from the user: (1) process each frame in tiles, so memory is bounded; (2) reuse a tile's result when the same
content recurs in the next frame (shifted, with a small brightness change); (3) keep gradients, so the tiles blend
without visible seams. Design: `research/tile_cache.py`. Tiles are 128 px input windows at stride 96, super-resolved
x2 by the real-world SwinIR, and blended with Hann weights normalised by their sum.

Seams (`research/seam_check.py`, one 360p frame where the whole frame fits): tiled against whole-frame output is
50.4 dB. The mean error is 0.25 levels within 8 px of a seam, 0.22 at 8 to 32 px and 0.15 in the interior. The seams
are not visible.

Cache, first premise check (`research/tile_hits.py`, 128 px tiles, previous frame, +-24 px search, NCC >= 0.97):
- 300 s clip: 86% of tiles match, median residual 1.6 levels after the brightness correction.
- 420 s clip: 75% match, residual 2.2 levels.
- beach (football, camera movement): 39% match, residual 4.9 levels.

Cache prototype (8 frames per clip, `research/tile_cache.py`):

| clip | hit rate | full tiled, s/frame | with cache, s/frame | cache error vs full (PSNR) |
|---|---|---|---|---|
| 300 s | 61% | 50 | 20 | 41.0 dB |
| beach | 27% | 54 | 40 | 41.1 dB |

Reading:
1. Tiling with blended seams works. Memory is bounded by the tile size.
2. The cache helps static or slow content (2.5x) and little on camera-movement football (1.35x).
3. The cache error is small (41 dB against the full tiled output). The premise "most tiles repeat" holds for static
   scenes only, and the user's main content (football) is the weaker case.
4. The cache alone is far from real time: 20 to 40 s per 720p frame with SwinIR. The per-tile model cost is the limit.
   The next measurement should be the same tiling and cache with a faster per-tile model (Real-ESRGAN was 15 to 25 times
   faster on whole frames). Its per-tile cost was not measured here.

Status: research prototype only, in Python. Production code must be C++ per the user's rule. Not done: the C++
implementation, a Real-ESRGAN tile benchmark, and an end-to-end VMAF check of the tiled output against a master.
