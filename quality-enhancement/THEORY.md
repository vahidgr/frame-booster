# Quality enhancement: mathematical theory

Status: theory only. No benchmark in this file is a result. Every design choice here is a hypothesis to test
after the implementation exists. Production code is C++ with Metal, under `quality-enhancement/enhance/`.
Python is only for throwaway measurement. The SDK in `sdk/` is not changed by this work.

## 1. Forward model of the codec

Let x be the source frame. A block-transform codec (H.264/HEVC) decodes as follows.

- Prediction p_b comes from the decoded reference via motion compensation (vector v_b, filter phase phi).
- The residual c_b = T_b(x_b - p_b) is quantised to integer levels l_k = sgn(c_k) floor(|c_k|/Delta_k + f),
  with Delta_k = s_k Delta(QP) and Delta(QP) proportional to 2^(QP/6).
- The decoder rebuilds u_b = clip_[0,255](p_b + round(T_b^-1 (l_k Delta_k))), and outputs y = D(u),
  where D is the deblocking filter (and SAO in HEVC).

Consequences:

- Without deblocking, each coefficient lies in a known quantisation cell I_k(l_k). Each block's constraint set
  is a box in the transform domain, so the set of admissible sources is convex. The clip to [0,255] is also a box.
- The deblocking filter is nonlinear and conditional. It only touches samples within three of a block edge, and
  its change is clipped to +-tC. So the exact cell constraints survive only for blocks with no touched samples. For
  touched samples, use the relaxation u = y + e with |e| <= tC there and e = 0 elsewhere. The admissible set stays
  convex.
- Quantisation noise per coefficient is about Delta_k/sqrt(12). Restoration can never beat this bound from the
  bitstream alone. The prior has to supply anything better.

## 2. Estimators for single-frame restoration

Maximum a posteriori: x_hat = argmin over x in C of -log p(x). The likelihood is an indicator of consistency with
the cells. The prior chooses a point inside the set.

- Total variation prior: preserves edges and suppresses ringing. It stair-cases smooth ramps and smooths away fine
  texture.
- Gaussian prior in a transform basis: linear shrinkage, sigma_k^2/(sigma_k^2 + nu_k^2) per coefficient. It reduces
  ringing but blurs edges.
- l1 sparsity prior in a wavelet basis: soft thresholding. Use a wavelet, not the codec's own DCT, because the
  codec's DCT would reinforce blocking.

**Recommended core A (hard-constrained TV, primal-dual):** solve

    min_x lambda ||grad x||_{2,1}   subject to   A x in (d + B),   x in [0,255]

where A is the normalised block transform and B is the widened box for deblocking and rounding. Use
Chambolle-Pock with step sizes satisfying tau sigma (1 + 8) < 1. Each iteration is pointwise projections plus one
forward and one adjoint transform. Expect 150 to 300 iterations per frame.

**Recommended core B (texture-preserving):** FISTA on a soft box penalty with a wavelet l1 term. Convergence is
O(1/k^2). It preserves more texture than A, at the cost of more ringing risk.

**Identifiability from the decoded frame alone:**

- Block size: identifiable where there are nonzero levels. Ambiguous in flat regions.
- QP: identifiable from the lattice spacing of coefficients on unfiltered blocks, but only modulo the QP scaling
  pattern. An all-zero block gives only a bound, so expect an error of about one QP step on dead-zone blocks.
- Skip flags: exact equality u = p on unfiltered interiors. False positives in flat regions.
- Motion vectors: exact for skip blocks, with the filter taps known. For coded blocks the admissible error is about
  |dv| <= Delta/(2 |grad y|).

**Limit:** neither A nor B restores detail erased by the dead zone. They remove blocking, ringing and deblock
smearing inside the admissible set. This is the expected scope of the classical enhancement.

## 3. Temporal estimation under compression

Model: y_t = x + eps_t, with eps_t = d_t + e_t. Here d_t is the warping residual (motion error, occlusion), and e_t is
the compression error.

- Independent errors: the mean of K frames has variance sigma^2/K.
- Equicorrelated errors with correlation rho: Var(mean) = sigma^2 (rho + (1 - rho)/K). The effective gain
  saturates at 1/rho. The floor sigma^2 rho is the stuck-error floor.
- Compression makes rho large. In a skip block, e_t = W e_ref exactly, so rho = 1 along the chain. A coded block
  inherits alpha_t times the warped previous error plus fresh residual. The alpha values fall as QP rises.

**Optimal weights.** For independent errors, w_t is proportional to sigma_t^-2, where sigma_t^2 = M_t + q(QP_t). Here
M_t is the expected squared warping error and q(QP) is quantisation noise. For correlated errors, the weights
follow from Sherman-Morrison on the covariance (1 - rho) D + rho g g'. Impose w >= 0 and renormalise. A negative
weight signals a misspecified rho.

**Robust estimator.** Mean-squared weighting fails because d_t is heavy-tailed. One occlusion can move the estimate
by an unbounded amount. Use an M-estimator with iteratively reweighted means:

- Huber, with c = 1.345, bounds the influence at c sigma_t.
- Tukey biweight, with c = 4.685, rejects gross outliers completely. It is non-convex, so start from Huber or a median.

A consistently wrong warp across most frames still produces ghosting, because the estimator agrees with the
majority. Robust weights do not remove correlated compression error, since that error is consistent and gives small
residuals.

**Recursive (Kalman-type) fusion.** State x_t = W x_{t-1} + eta_t, with Var(eta_t) = Q_t. Observation y_t = x_t +
eps_t, with Var(eps_t) = R_t. With cross-correlation alpha between the prior error and the new noise, the gain is

    K = (P^- - alpha P) / (P^- + R - 2 alpha P)

For a skip chain (alpha = 1), K = Q/(Q + R - P), so the gain vanishes as Q goes to zero. That is the stuck-block
mechanism. Ghosting occurs when Q is too small to forget an old object position. The forgetting time is about
sqrt(R/Q). At scene cuts, reset with Q to infinity, so K = 1. At I-frames, alpha = 0, and use the I-frame's own R.

**Recommended estimator (C++/Metal).** Per pixel and channel:

    x^- = W x_hat,  P^- = P + Q_t,  R = M_hat_t + q(QP_t)
    d = y - x^-,  z = d / sqrt(P^- + R - 2 alpha P)
    omega = min(1, 1.345/|z|)  (zero when |z| > 4.685)
    K = omega (P^- - alpha P) / (omega (P^- - 2 alpha P) + R)
    x_hat = x^- + K d,  P = P^- - K (P^- - alpha P), with a positive floor on P

Cost: O(1) per pixel per channel, about 30 to 40 flops, 20 to 28 bytes of memory traffic, independent of the number of
frames. It is bandwidth-bound on the GPU.

**Caveat:** M_t is estimated from a local mean of the squared innovation minus q(QP). That estimate is itself
noisy, and it needs a test before trust.

## 4. Upscaling as restoration

**Sampling.** A band-limited scene sampled at the source resolution aliases above the source Nyquist frequency.
Compression adds noise. Any upscaler output is a linear combination of samples, and it reproduces the content below
the source Nyquist frequency only where aliasing is absent. Content between the source and target Nyquist
frequencies cannot come from the samples and must come from a prior.

**Wiener interpolation.** For a stationary spectrum S, the optimal interpolator at phase mu is

    H_mu(f) = sum_k S(f + k f_s) exp(j 2 pi (f + k f_s) mu T) / sum_k S(f + k f_s)

Coding noise adds to the denominator. The result is that the gain falls where noise dominates. That is the correct
form of smoothing under compression. Bicubic is close to this, but it corresponds to one fixed implicit spectrum.

**Rate-distortion view of scale.** At a fixed target size and a fixed bit budget, coding at the source grid gives each
coded coefficient s^2 times more bits, but covers only 1/s^2 of the band. Upscaling therefore wins only when the
uncoded high band is small. That is more likely at low bitrates, where the codec already zeroes the high band, and
less likely at high bitrates. The result depends on the scene's spectrum. Learned priors would enter as a
reduction of the uncoded-band error.

**Why the earlier upscale test was not valid.** Two things made it unfair. First, the smaller encodes had
fewer bits, so the comparison was not at equal bitrate. Second, the reference was smooth, which rewards
smoothing. The correct protocol is as follows:

- Take a native master at the target resolution, with the same frames for every scale factor.
- Make the input by a documented anti-alias downscale, and use more than one kernel to test sensitivity.
- Encode the input across a bitrate ladder, counting bytes of the input.
- Upscale to the exact target grid, and score against the master at target resolution, with full-reference
  metrics.
- Compare scale factors at equal coded bytes, using BD-rate.

**Recommended upscaling stages:**

1. Baseline: separable Lanczos-3, six taps per axis, fp16, with a precomputed phase table per scale factor.
2. Noise-aware Wiener: per 64 by 64 tile, fit a power-law spectrum from the decoded frame, take the noise level from
   QP, and use a filter bank indexed by mu = frac(x/s). Check the error of the separable approximation.
3. Optional learned residual, streamed by tile so it fits in 16 GB. Not in scope until 1 and 2 are measured.

## 5. Recommended pipeline and order

The order follows from the theory: temporal fusion is the only step that adds information, so it comes first.

1. Decode with metadata: QP per block, frame type, skip flags, motion vectors.

   Checked (`enhance/src/sideinfo.cpp`, FFmpeg 9.0.2 libavcodec):
   - H.264 (the 720p reference): exports frame QP (21, constant), per-block QP offsets, and motion vectors.
   - HEVC (the 1080p test file): exports picture type only. No QP and no motion vectors.
   So for the HEVC test file the QP and motion inputs of section 2 and section 3 are not available from the
   decoder. They must come from a bitstream parser (frame QP from the slice header) and from our own motion
   estimation. Block-level QP needs a coding-unit parse, which is much larger.
2. Temporal fusion (section 3), with the robust, QP-aware estimator.
3. Single-frame restoration (section 2, core A or B), inside the admissible set.
4. Upscaling (section 4), only if a target size is chosen.
5. Frame interpolation in the existing SDK, unchanged.

The earlier benchmark (enhancement before interpolation is neutral to slightly positive; after interpolation it costs
about 0.7 dB) is consistent with this order. That benchmark used a smooth reference, so it needs repeating under the
corrected protocol.

## 6. Hypotheses to test, in order

- H1: Temporal fusion with QP-aware weights beats plain averaging on a native-resolution control, at equal
  bitrate. Measure the change in PSNR and VMAF.
- H2: Core A (TV inside the admissible set) reduces blocking without losing sharpness on the control. Measure
  sharpness and blockiness together, with the reference-free measures on the native control.
- H3: The squares the user sees are caused by specific blocks or frames, not a global grid. Find them by per-block
  residual analysis, not by global averages.
- H4 (upscaling): at fixed coded bytes, the quality against the native master is unimodal in the scale factor, and
  the best scale factor falls as bitrate rises. Measure BD-rate against scale factor.
- H5: noise-aware Wiener beats Lanczos at scale factors of 1.5 or more, at low bitrate. Measure the gap at each
  bitrate.

## 7. What is still unknown

- The source of the squares the user sees. The theory says where to look (per block, per frame), not what it is.
- Whether the codec metadata is exposed well enough through ffmpeg for the QP and skip estimates in section 2.
- The accuracy of M_t and rho in practice. Both are estimated, and both matter for the temporal weights.
- The reference for the test file. The 720p original is the best available. Any scoring at 1080p compares against an
  upscaled reference, so it needs the same caution as in section 4.
