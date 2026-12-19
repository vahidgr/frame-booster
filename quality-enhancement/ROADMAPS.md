# Quality enhancement: pure-math GPU roadmaps

Status: planned, not implemented. Source: consultation (Opus) on pure-mathematics, GPU-only restoration for
HEVC at about 1 Mb/s, 1080p. All speed and gain figures are the consultant's estimates and must be measured.
Constraints: no neural networks; all heavy computation on the GPU (Metal); production code in C++; Python only
for measurement; the SDK in `sdk/` is not changed.

## 0. Diagnosis

HEVC is not H.264. Its in-loop deblocking already filters the 8 px grid, changing up to 3 pixels on each side,
using QP-dependent beta and tc. SAO runs on top of it. At 1 Mb/s, 1080p24 (0.020 bits per pixel), smooth and dark
areas are coded as 32x32 or 64x64 blocks with only the DC coefficient, or as skip.

What remains is not a 1 px step at 8 px. It is **terracing**: flat plates 26 to 58 px wide, with ramps about 6 px
wide between them. The eye sees this as Mach bands, which is what "visible squares" and "smeared gradients" are.
A step-energy ratio at the 8 px grid cannot see it, and an 8 px boundary filter has nothing left to remove.
Total variation made it worse, because ROF favours piecewise-constant images and turns ramps into plates.

## 1. Metrics to fix before any roadmap

- Blockiness at 4, 8, 16, 32 and 64 px grids (not only 8 px).
- CAMBI, Netflix's banding index, in libvmaf (`feature=name=cambi`).
- VMAF NEG alongside VMAF. Plain VMAF rewards sharpening; NEG keeps the sharpening numbers honest.
- Match the user's regime: 0.020 bpp at 720p24 is about 440 kb/s. Do not use "matched bitrate" in general.
- Samples in fp16 end to end. fp16 holds every 10-bit code exactly. Display through a 10-bit or rgba16Float
  CAMetalLayer, or dither down to 8 bits. Rounding 10 bits to 8 adds banding; check the present path first.

## 2. Shared infrastructure: decoder patch (about 2 days)

Implementation note: the implemented export uses a new public side-data type, `AV_FRAME_DATA_HEVC_CODING_INFO`, not
`AV_FRAME_DATA_VIDEO_ENC_PARAMS`. `AVVideoEncParams` cannot carry skip flags, boundary strengths, transform sizes or
motion. See `third_party/ffmpeg/README.md`, Decisions. Constraint: the export is supported only for single-threaded
decoding (frame and slice threads are refused at decoder setup).

libavcodec's HEVC decoder already holds the needed data internally but does not export it:
- `qp_y_tab`: QP per minimum coding block.
- `skip_flag`.
- `ref->tab_mvf`: motion vectors.
- `vertical_bs` / `horizontal_bs`: deblocking boundary strengths (TU and PU edges on the 8 px grid).
- `cbf_luma`: luma coded-block flag per 4x4 luma block (1 when the block has nonzero luma coefficients). The boundary-strength
  rule for inter edges depends on it (spec 8.7.2.4), so the decoder must export it for that rule to be checked.

Export them as `AV_FRAME_DATA_HEVC_CODING_INFO` (see the implementation note above; the roadmap originally named `AV_FRAME_DATA_VIDEO_ENC_PARAMS`) (as H.264 already does), plus two extra planes: log2 TU size, and the luma coded-block flag (`cbf_luma`, per 4x4 luma
block, appended after the TU plane, 0 or 1). The cbf plane is appended after the TU plane, so existing offsets hold; the header has no version field, so a consumer checks the
size of the block against the header dimensions.
Export cost is measured single-threaded by `third_party/ffmpeg/probe/bench_export.c` as the decode rate with the export
off and on, on the same machine; the README holds the measured values.
Without the patch: `slice_qp_delta` is Exp-Golomb coded in the slice header and can be parsed without CABAC;
per-CU adaptive-quantisation deltas are CABAC coded and need the patch.

Quantiser step: Qstep = 2^((QP − 4)/6) at the coded bit depth. One DC level on an N×N block moves the block mean by
about Qstep/N.

**Risk to weigh before starting:** this modifies a third-party library (libavcodec, LGPL) and changes what we
must distribute. The internal field names above are the consultant's; verify them against the library version
we ship. Approval needed.

GPU reference (base M2): about 3.6 TFLOPS fp32, about 100 GB/s. A 1080p luma plane in fp16 is 4.1 MB.

## 3. Roadmap 1: plates to ramps (multi-scale de-terracing)

Order of work within the roadmap: detect plates, build a smooth surface, correct each pixel, smooth what remains,
dither the output, clamp mosquito noise.

Mathematical core:
- **Detect plates.** Find plate edges at every 4-pixel line using the step statistic. Use `bs` and TU size from the
  patched decoder when available. A block is a plate when its interior AC energy is below 0.1·Qstep² and the
  structure-tensor eigenvalue λ₁ is below τ.
- **Build a smooth surface.** Collect plate means m_k on the block lattice. Interpolate with a cubic B-spline. Where
  the lattice is irregular, use a thin-plate (biharmonic) fill, solved by 3 to 4 multigrid V-cycles on the coarse
  lattice. Result: a smooth surface s(x).
- **Correct each pixel.** y′ = y + clamp(G_σ * (s − y)_low, ±Qstep/(2N)). Only the low-pass part is replaced, so
  texture inside the block is kept. The clamp is the quantisation-consistency bound on the DC term.
- **Smooth what remains.** An f3kdb-style randomised-reference average: 4 to 8 taps at radius 12 to 20 px, accepted
  only where |y_i − y| < θ.
- **Dither the output.** A 64×64 blue-noise mask at 0.5 LSB of the output bit depth.
- **Mosquito noise.** Ring mask: within N/2 of edges where λ₁ is strong, inside blocks that have AC. Inside the mask,
  a bilateral filter with σ_r = 0.3·Qstep/N, then clamp to the local min and max of the 3×3 neighbourhood before
  filtering (avoids new overshoot).

GPU work:
- Kernels: 8 to 10 compute kernels: block statistics (threadgroup reduction per block); lattice interpolation (about
  8k nodes); correction; debanding; ring mask; bilateral (5×5); dither.
- Layout: planar fp16 textures; luma full resolution, chroma half.
- Memory under 40 MB. Cost about 0.3 GFLOP and 120 MB of traffic per frame. Estimated time **3 to 5 ms**.

Codec information: QP (slice header at minimum), TU size and `bs` (patch, or detected), skip flags.

Expected (estimates): large-grid blockiness down 50% or more; CAMBI down 30 to 60%; PSNR ±0.1 dB (dither costs about
0.05 dB); VMAF +0 to +1.

**One-day test:** prototype in numpy on 3 clips at 440 kb/s, 720p x265, with the multi-grid blockiness metric and CAMBI.
**Drop it if** CAMBI falls less than 25%, or VMAF NEG falls more than 0.5.

## 4. Roadmap 2: shift-averaged transform shrinkage, then clamped edge sharpening

Mathematical core:
- **Shrinkage.** Translation-invariant DCT shrinkage (in the line of Nosratinia's re-application of JPEG and Yu &
  Sapiro's DCT denoising). For each of S shifts s of an 8×8 (luma) or 4×4 (chroma) grid: take the DCT D, apply a
  coefficient-wise empirical Wiener gain c²/(c² + σ_q²), invert, and average with a Kaiser window.
  σ_q² ≈ Qstep²/12 × w(u,v), where w rises with frequency to mimic codec quantisation, from QP.
  Coefficients (0,0), (0,1) and (1,0) are never shrunk, so affine ramps pass through exactly.
- **Pilot pass.** Hard thresholding at 2.7σ_q gives a pilot; the pilot sets the Wiener gains (BM3D's two-stage scheme
  without block matching).
- **Sharpening, after cleaning only.** Gain 1 + α·coh·(1 − ring), with coh = ((λ₁ − λ₂)/(λ₁ + λ₂))² from the structure
  tensor, applied to a difference-of-Gaussians band (σ 0.7 to 1.6). Output clamped to the local 3×3 min and max of the
  cleaned image (no overshoot, no ringing).

GPU work:
- 8×8 DCTs map onto `simdgroup_matrix<half,8,8>`: one transform is two matrix multiplies.
- One kernel per 32×32 output tile with a 7 px halo in threadgroup memory (39×39 fp16 is about 3 KB).
- S = 16 shifts (stride 2) for both passes: about 2 GFLOP luma plus chroma. S = 64: about 6 GFLOP.
- Estimated time **6 to 12 ms** at S = 16, **15 to 25 ms** at S = 64. Memory under 50 MB.

Codec information: QP per region (slice QP works but over- or under-smooths areas shifted by adaptive quantisation;
the patch fixes that). Skip flags let the previous result be reused on skipped CTUs (30 to 60% of the time saved).

Expected (estimates): +0.15 to +0.4 dB PSNR; 8 px-scale blockiness down 20 to 40%; with the sharpener, VMAF +1 to +3
and VMAF NEG +0.3 to +1.

**One-day test:** scipy DCT, S = 16, sweep a λ multiplier on σ_q (0.5 to 2), per-frame QP from x265's `--csv` log.
**Drop it if** the best λ gives less than +0.1 dB with no drop in blockiness.

## 5. Roadmap 3: TGV² decompression with a true quantisation constraint

Mathematical core: min_u TGV²_α(u) subject to u ∈ Q, where
- TGV²(u) = min_w α₁‖∇u − w‖₁ + α₀‖ε(w)‖₁ (favours piecewise-affine images, so gradients survive);
- Q = {u : |T_TU(u_pre − p) − ℓ·Qstep| ≤ Qstep/2 per coefficient}, with the real HEVC integer DCT or DST per TU,
  prediction p and levels ℓ.

Solver: Chambolle-Pock primal-dual. The projection onto Q is one transform, a clip, and the inverse transform per TU.
This is where the earlier band constraint was heading. It failed because a pixel-domain box is not the codec's
constraint set. Q must be applied to the reconstruction before the loop filters, then deblocking and SAO are applied.

Codec information: export p, ℓ and the pre-loop-filter picture from inside `hls_residual_coding` / `transform_add`
(about 8 MB per frame). `skip_loop_filter` cannot be used instead (it corrupts reference frames). Plan 3 to 5 days
for this patch. Caveat: inter prediction depends on earlier reconstructions, so treating p as fixed is an approximation.

GPU work: 9 fp16 state arrays (about 75 MB traffic per iteration unfused, 0.75 ms each). Fuse 4 iterations per
dispatch on 32×32 tiles with a 4 px halo. Project onto Q every 5 iterations.

| iterations | time, base M2 | real time? |
|---|---|---|
| 100 | 30 to 45 ms | borderline, low confidence |
| 100 on M-Pro | about 20 ms | yes |
| 20, warm-started from Roadmap 2 | about 8 ms | yes, the realistic setting |

Expected (estimates): +0.2 to +0.5 dB on top of Roadmap 2 in the best case. Low confidence.

**One-day test:** intra frames only, where ℓ and p are clean. 300 iterations on I-frames from an x265 encode (needs
the patch, or the HM reference decoder's trace). **Drop it if** it does not beat Roadmap 2 by at least 0.2 dB on
I-frames.

## 6. Combined pipeline and budget

Order: decode → Roadmap 2 (shrinkage) → Roadmap 1 (de-terracing; ring handling partly redundant) → sharpening →
dither → present. Estimated 12 to 20 ms per 1080p frame on a base M2, under 150 MB GPU memory. Adding the warm-started
Roadmap 3 brings it to about 28 ms. If upscaling to 1.5×, do it after cleaning, with directional cubic convolution
(about 2 ms), never before restoration.

## 7. Ranking and risks

Ranking by payoff per engineering day:
1. Roadmap 1: 2 to 3 days. Targets the artefact that is actually left; high confidence on speed.
2. Roadmap 2: 3 to 4 days. Established mathematics, direct fit to `simdgroup_matrix`; modest but reliable gain.
3. Decoder patch: 2 days. Does not improve the picture itself, but lets Roadmaps 1 and 2 adapt to QP and roughly
   halves cost through skip reuse.
4. Roadmap 3: 2 or more weeks. Highest ceiling, worst cost and risk.

Most likely to fail: Roadmap 3's quantisation constraint on inter frames (prediction from changed reconstructions and
SAO's per-CTU offsets break the convex model). Expect most of its gain to vanish outside I-frames.

Measurement risk: VMAF may not move for Roadmap 1 even when the picture is clearly better. Decide in advance that
CAMBI and the multi-grid blockiness metric are its main targets.

## 8. Process

Each roadmap is implemented in steps. At every step, a Haiku review agent checks the code against this file for that
roadmap and reports any drift, before the next step starts.
