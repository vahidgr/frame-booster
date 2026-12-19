# Non-learned mathematical routes to the best reachable upscaling quality

Scope: HEVC at 440 kb/s to 1 Mb/s, 720p and 1080p; terracing, banding; C++ and Metal. Costs are my estimates.
Per method: (1) objective, (2) cost and GPU fit, (3) limits, (4) measurement, (5) ML-free.

## 0. Notation, and what "best" can mean

x: source; y: decoded picture; y_pre: y before deblocking and SAO, y_pre = p + T_bᵀ(ℓΔ_b) (prediction plus
dequantised levels); u: estimate; S = DH: blur, then decimation; T_b: transform of transform unit (TU) b, N = 4 to
32; Δ_b ≈ 2^((QP−4)/6), taken in orthonormal units.

**Perfection is not attainable.** The encoder is many-to-one: all sources whose coefficients fall in the same
quantiser cells give the same bitstream. For a dead-zone quantiser with offset f (ℓ = ⌊|c|/Δ + f⌋):

    T_b(x − y_pre)_j ∈ [−fΔ_b, (1−f)Δ_b)   (ℓ ≠ 0; mirrored for negative ℓ)
    |T_b(x − y_pre)_j| < (1−f)Δ_b            (ℓ = 0)                              (Q)

p and ℓ cancel: (Q) is a box around y_pre in each TU's transform domain, and, since encoder and decoder predict
identically, it holds in inter frames too. RDOQ, skip decisions, transform rounding (about ±1 code) and scaling lists
violate it. (HM's f = 1/3 intra, 1/6 inter: from memory, not checked; read x265's from its source.)

Every point of Q fits the bitstream equally; only an explicit prior can choose. The best reachable result is a point
of Q chosen by a prior that prefers ramps to plates, shown at 10 bits or dithered. Detail quantised to zero is gone;
adding it is invention, which VMAF NEG does not reward and PSNR punishes. The decoder's error is about Δ²/12 per
coefficient (uniform within a cell); a prior beats that only through correlation between coefficients, so expect
tenths of a dB. The visible gain is removing terraces and bands. Upscaling adds nothing above the coded Nyquist limit
except through multi-frame fusion, which this rate has mostly starved.

Worked estimate: a ramp rising R codes across a 32×32 TU has |c₁₀| ≈ 0.29·R·N ≈ 9.2R. At QP 37 (Δ ≈ 45, 8-bit),
f = 1/6, the zero band admits R up to about 4 codes: a ramp lies in an all-zero-AC cell; the decoder shows the plate.

## 1. Kernel regression and LARK (Takeda, Farsiu, Milanfar 2007, IEEE TIP)

1. Local polynomial fit at each output point x:
   min_β Σ_i [y_i − β₀ − β₁ᵀ(x_i−x) − β₂ᵀ vech((x_i−x)(x_i−x)ᵀ)]² K_{H_i}(x_i−x); closed form
   β̂ = (XᵀWX)⁻¹XᵀWy, û(x) = β̂₀. Steering kernel K ∝ exp(−tᵀC_i t / 2h²), C_i from the regularised local
   gradient covariance. Any output grid, so 1.5× is native.
2. Second order, 7×7 window: about 1.5 kflop per output pixel (3 GFLOP per 1080p frame); one thread per pixel.
3. Steers along plate borders and TU edges, so terraces survive; plates (26 to 58 px) exceed any useful window.
4. PSNR and VMAF NEG against the pristine at output resolution, versus Lanczos-3; CAMBI must not rise.
5. Yes: kernels are fixed functions of local gradients.

## 2. Edge-directed interpolation

1. NEDI (Li and Orchard 2001, IEEE TIP): a 4-tap AR model assumed equal across scales, y_{2i+1,2j+1} =
   Σ_k α_k y_{diag,k}, α = (CᵀC)⁻¹Cᵀy_w from an M×M low-resolution window; a second pass on the 45° lattice.
   DFDF is Lei Zhang and Xiaolin Wu, 2006 (not 2008): directional estimates x̂₄₅, x̂₁₃₅ fused by LMMSE; simplified,
   x̂ = w·x̂₄₅ + (1−w)·x̂₁₃₅, w = σ²₁₃₅/(σ²₄₅ + σ²₁₃₅). The 2008 paper is SAI (Xiangjun Zhang and Xiaolin Wu): a
   piecewise AR model fitted per window by least squares (not training), missing pixels solved jointly. Contour
   stencils (Getreuer 2011) pick the contour with least TV along candidate curves and interpolate along it.
2. DFDF about 100 flops per pixel; NEDI about 1 kflop (M = 8); SAI several kflop. Per-pixel independent.
3. NEDI and DFDF are dyadic (1.5× needs 2× then resampling); NEDI's CᵀC is singular in flat areas. TU edges pass
   as image edges.
4. As section 1.
5. Yes.

## 3. Multi-frame super-resolution with explicit forward models

1. g_k = DHF_k u + n_k (F_k: warp). Elad and Feuer (1997, IEEE TIP) unify ML, MAP and POCS. Farsiu et al. (2004):
   û = argmin Σ_k ‖DHF_k u − g_k‖₁ + λ Σ_{l,m=−P..P} α^{|l|+|m|} ‖u − S_x^l S_y^m u‖₁ (bilateral TV), by steepest
   descent on sign terms.
   Gunturk et al. (2004, IEEE TIP) add DCT-domain quantisation (POCS and MAP); Segall et al. (2004, IEEE TIP) use
   the bitstream's motion vectors and coefficients in a Bayesian model. Here: impose (Q) on T_b(DHF_k u − y_pre,k).
2. K = 5, P = 2: 300 to 500 flops per pixel per iteration, 20 to 50 iterations: 20 to 50 GFLOP per 1080p frame;
   gathers and stencils, memory-bound.
3. Needs sub-pixel motion and aliasing; this rate removed the aliased frequencies, HEVC vectors are not true
   motion, and skip blocks copy errors (noise correlated in time).
4. PSNR and VMAF NEG at output resolution; static and panning segments separately.
5. Yes.

## 4. TV, Huber, Tikhonov and TGV, solved by Chambolle-Pock

1. min_u ½‖Su − y‖² + λR(u), or min R(u) subject to u ∈ Q.
   - Tikhonov, R = ½‖∇u‖²: linear, (SᵀS + λ∇ᵀ∇)u = Sᵀy by conjugate gradients. Blurs.
   - TV, R = Σ|∇u| (Rudin, Osher, Fatemi 1992): staircasing turns ramps into plates, as the project saw. Marquina
     and Osher (2008, J. Sci. Comput.): TV plus Bregman iteration for single-frame super-resolution.
   - Huber, φ_ε(t) = t²/2ε for t ≤ ε, else t − ε/2: quadratic on gentle slopes.
   - TGV² (Bredies, Kunisch, Pock 2010, SIAM J. Imaging Sci.): R = min_w α₁‖∇u − w‖₁ + α₀‖Ew‖₁ (E: symmetrised
     gradient). Its kernel is the affine functions: ramps cost nothing; no staircasing.
   - Bredies and Holler (2015, SIAM J. Imaging Sci.): min TGV(u) subject to Au ∈ J (coefficient intervals), for
     JPEG decompression and zooming: the closest published model to this problem.

   Chambolle-Pock (2011, JMIV), min_x G(x) + F(Kx): y⁺ = prox_{σF*}(y + σKx̄), x⁺ = prox_{τG}(x − τKᵀy⁺),
   x̄ = 2x⁺ − x, στ‖K‖² < 1. For TGV, x = (u, w), K = [∇, −I; 0, E]; prox_{σF*} is p ← p / max(1, |p|/α); ‖K‖² < 12
   (from memory). prox_{τG} = P_Q: per TU, c = T_b(u − y_pre), clip c to its box, u ← y_pre + T_bᵀc. For joint
   zooming, put S into K; the box on T_b(Su − y_pre) becomes a dual variable whose prox is again a clip.
2. 60 to 80 flops per pixel per iteration plus a TU transform pair; about 10 state arrays, so memory-bound. 100
   iterations at 720p: roughly 10 to 30 ms on a base M2. Stencils plus `simdgroup_matrix`.
3. Cartoon prior: erases low-contrast texture and grain, creates no detail. Without Q, a weak data term drifts and a
   strong one keeps the plates.
4. CAMBI and 16 to 64 px blockiness should fall; PSNR must not; VMAF NEG guards texture.
5. Yes.

## 5. Non-local means and classical patch methods

1. NLM (Buades et al. 2005, CVPR): û(i) = Σ_j w_ij y_j / Σ_j w_ij, w_ij = exp(−‖P_i y − P_j y‖²_{2,a}/h²).
   Protter et al. (2009, IEEE TIP): super-resolution without explicit motion,
   min_u Σ_t Σ_{(k,l)} Σ_{(i,j)} w_{klijt} ‖R_{kl}Hu − R_{ij}g_t‖² + λTV(u), R = patch extraction.
2. 21×21 search, 7×7 patch: about 22 kflop per pixel (3 kflop with integral images), times K frames for SR.
3. Artefacts are self-similar: plates match plates, so terraces are averaged with terraces. Q is not enforced.
4. PSNR and VMAF NEG; CAMBI to check that bands are not reinforced.
5. Yes: the weights are a fixed formula.

## 6. Transform-domain shrinkage and BM3D without learned parts

1. BM3D (Dabov et al. 2007, IEEE TIP): group similar blocks, fixed 3-D transform, hard threshold at λσ, invert,
   aggregate; second pass with Wiener gains c²_pilot/(c²_pilot + σ²). Roadmap 2 is this without matching. X. Zhang
   et al. (2013, IEEE TIP) combine each quantised DCT coefficient with a non-local average from similar blocks.
2. Shift-averaged 8×8 DCT shrinkage, 16 shifts: 1 to 2 kflop per pixel; BM3D 10 to 50 kflop.
3. Assumes white noise of known σ; codec error is TU-aligned, and correlated after upscaling (shrink first). Terrace
   steps are large coefficients and survive.
4. PSNR, 4 and 8 px blockiness; expect CAMBI to change little.
5. Yes: fixed transforms, no learned dictionary.

## 7. PDE and inpainting interpolation of smooth regions

1. Keep samples on a mask K, fill the rest: Δu = 0 on Ω\K, u = y on K; biharmonic Δ²u = 0 avoids Laplace's spikes
   at isolated points; edge-enhancing diffusion ∂_t u = div(g(∇u_σ∇u_σᵀ)∇u) (Galić et al. 2008, JMIV) handles
   edges. In 1-D, Laplace interpolation between plate centres is linear: plates become ramps.
2. Multigrid, a few V-cycles of 50 to 100 flops per pixel; red-black relaxation on Metal.
3. The mask decides everything (centres of DC-only TUs is principled); the fill ignores Q unless projected after.
   Roadmap 1, a heuristic relative, failed its gate.
4. CAMBI and 16 to 64 px blockiness; PSNR to show no damage.
5. Yes.

## 8. Explicit codec models: POCS and constrained reconstruction

1. C_Q from (Q); C_S = {u : ‖Bu‖² ≤ E}, B = differences across block boundaries (Yang, Galatsanos, Katsaggelos
   1995). POCS, u ← P_S P_Q u, reaches C_Q ∩ C_S if non-empty; Rosenholtz and Zakhor (1992) paired band-limiting
   with the quantisation set. P_Q: transform-domain clip; P_S: quadratic projection, one Lagrange multiplier.
   Bredies and Holler replace C_S by min TGV, giving a definite answer.
2. P_Q: one transform pair, ≤ 4N multiply-adds per pixel.
3. Needs y_pre, TU partition, transform type, QP; y_pre is not yet exported. RDOQ and skip make (Q) soft: widen
   the box on skipped blocks, and to ±Δ when f is unknown.
4. Against the pristine: the fraction of coefficients of T_b(x − y_pre) inside the box.
5. Yes.

## 9. Banding and terracing specifically

Huang et al. (2018, IEEE TCSVT) detect false contours in decoded HEVC and smooth only there. Tu et al. (2020, IEEE
SPL) smooth adaptively, then re-quantise with dither. Neither uses Q.
Two facts matter more: a correct ramp rounded to 8 bits without dither is re-terraced in one-code steps (process in
fp16, dither the final quantisation); and CAMBI (Tandon et al. 2021, PCS) is no-reference, so noise alone can lower
it: pair it with PSNR and VMAF NEG against a pristine at the scored resolution.

## 10. Ranking for this project

1. TGV² with Q, by Chambolle-Pock: the only objective here that turns plates into ramps and stays consistent.
2. Shift-averaged DCT Wiener shrinkage (Roadmap 2): small, reliable PSNR gain; can warm-start 1.
3. Dithered final quantisation: required, nearly free.
4. Upscaling after restoration: LARK or contour stencils; joint TGV zooming if 1 passes.
5. PDE inpainting of plates: fits terracing; heuristic mask.
6. DFDF, NEDI, SAI: cheap, dyadic, blind to artefacts.
7. NLM, NLM super-resolution, BM3D: costly; reinforce self-similar artefacts.
8. Multi-frame super-resolution: highest ceiling, lowest yield here, highest cost.

## 11. Recommendation and one-day falsification test

Recommend first: min_u TGV²_α(u) subject to T_b(u − y_pre) ∈ box_b for every TU b, at the coded resolution, then
upscale. Two corrections to Roadmap 3: the box is around y_pre, so p and ℓ need not be exported, and it holds in
inter frames apart from RDOQ and skip; and a dead-zone box is asymmetric, not ±Δ/2.

One-day test (numpy, throwaway, the three gate clips):
1. Re-encode at 440 kb/s with x265 `--no-deblock --no-sao` (so y = y_pre); export QP and TU size (existing patch).
2. Model check (one hour): per TU, T_b(x − y); fraction of coefficients inside the f = 1/6 box and inside ±Δ_b.
3. 300 Chambolle-Pock iterations of TGV² with P_Q (±Δ on skipped CUs), 30 frames per clip, α₀/α₁ in {1, 2, 4}.
4. Score against V0: CAMBI; VMAF NEG and PSNR against the pristine; multi-grid blockiness.

**Falsified if** under 90% of coefficients on non-skipped TUs lie inside ±Δ_b (no anchor); or the best setting
lowers mean CAMBI by under 25% or VMAF NEG by over 0.5 (Roadmap 1 gate thresholds); or PSNR falls below V0. A pass
proves the mechanism only; production needs y_pre from the decoder, or a box widened by t_c and the SAO bound.

## References

"Checked": abstract or indexed summary read in this session; no full text read.
IEEE TIP = IEEE Trans. Image Processing; JMIV = J. Mathematical Imaging and Vision.

- Takeda, Farsiu, Milanfar. Kernel regression for image processing and reconstruction. IEEE TIP 16(2), 2007. Checked.
- Li, Orchard. New edge-directed interpolation. IEEE TIP 10(10), 2001. Checked.
- L. Zhang, X. Wu. Edge-guided image interpolation via directional filtering and data fusion. IEEE TIP 15(8), 2006. Checked.
- X. Zhang, X. Wu. Image interpolation by adaptive 2-D autoregressive modeling and soft-decision estimation. IEEE TIP 17(6), 2008. Checked.
- Getreuer. Contour stencils: total variation along curves for adaptive image interpolation. SIAM J. Imaging Sci. 4(3), 2011. Checked.
- Elad, Feuer. Restoration of a single superresolution image from several blurred, noisy, and undersampled measured images. IEEE TIP 6(12), 1997. Checked.
- Farsiu, Robinson, Elad, Milanfar. Fast and robust multiframe super resolution. IEEE TIP 13(10), 2004. Checked.
- Gunturk, Altunbasak, Mersereau. Super-resolution reconstruction of compressed video using transform-domain statistics. IEEE TIP 13(1), 2004. Checked.
- Segall, Katsaggelos, Molina, Mateos. Bayesian resolution enhancement of compressed video. IEEE TIP 13(7), 2004. Checked.
- Rudin, Osher, Fatemi. Nonlinear total variation based noise removal algorithms. Physica D 60, 1992. Not checked.
- Marquina, Osher. Image super-resolution by TV-regularization and Bregman iteration. J. Sci. Comput. 37(3), 2008. Checked.
- Bredies, Kunisch, Pock. Total generalized variation. SIAM J. Imaging Sci. 3(3), 2010. Checked.
- Bredies, Holler. A TGV-based framework for variational image decompression, zooming, and reconstruction, Parts I and II. SIAM J. Imaging Sci., 2015. Checked (volume and pages not).
- Chambolle, Pock. A first-order primal-dual algorithm for convex problems with applications to imaging. JMIV 40, 2011. Checked.
- Buades, Coll, Morel. A non-local algorithm for image denoising. CVPR 2005. Checked.
- Protter, Elad, Takeda, Milanfar. Generalizing the nonlocal-means to super-resolution reconstruction. IEEE TIP 18(1), 2009. Checked.
- Dabov, Foi, Katkovnik, Egiazarian. Image denoising by sparse 3-D transform-domain collaborative filtering. IEEE TIP 16(8), 2007. Checked.
- X. Zhang, Xiong, Fan, Ma, Gao. Compression artifact reduction by overlapped-block transform coefficient estimation with block similarity. IEEE TIP 22(12), 2013. Checked.
- Galić, Weickert, Welk, Bruhn, Belyaev, Seidel. Image compression with anisotropic diffusion. JMIV 31, 2008. Checked.
- Y. Yang, Galatsanos, Katsaggelos. Projection-based spatially adaptive reconstruction of block-transform compressed images. IEEE TIP 4(7), 1995. Checked (one index says volume 5).
- Rosenholtz, Zakhor. Iterative procedures for reduction of blocking effects in transform image coding. IEEE TCSVT 2(1), 1992. Checked (indexes differ on authors).
- Huang, Kim, Tsai, Jeong, Choi, Kuo. Understanding and removal of false contour in HEVC compressed images. IEEE TCSVT 28, 2018. Checked (indexes differ on author order).
- Tu, Lin, Wang, Adsumilli, Bovik. Adaptive debanding filter. IEEE SPL 27, 2020. Checked.
- Tandon, Afonso, Sole, Krasula. CAMBI: contrast-aware multiscale banding index. PCS 2021. Checked.
