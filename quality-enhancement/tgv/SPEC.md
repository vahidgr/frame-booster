# TGV2 restoration with the HEVC constraint: implementation spec

Source: Opus consultation (implementation spec), branch tgv-restoration. Requirements from
`quality-enhancement/research/upscaling_math.md`. Roadmap: `quality-enhancement/ROADMAPS.md`, section 5.
Language: C++ only (no Python in the product). Decoder: patched libavcodec (`third_party/ffmpeg`), approved by the owner for this work.
Status of every number: "unverified" means not checked in the repository or the source; T-tests settle them.
Values marked measured or verified come from the Opus consultation and were not re-run in this repository.

## 1. Decoder export

**Constraint.** For x265 with rdoq-level 0, the source x satisfies, per luma TU coefficient j, with c = M(x−p)Mᵀ:
- ℓ > 0: c − ℓΔ ∈ [−fΔ, (1−f)Δ)
- ℓ < 0: c − ℓΔ ∈ (−(1−f)Δ, fΔ]
- ℓ = 0: |c| < (1−f)Δ

The box sits around y_pre (p cancels in the centre). The box shape depends on sign(ℓ), so the signed levels must be exported. Zero flags alone are not enough. p = y_pre − r′(ℓ) is recovered exactly with the bit-exact inverse (section 3).

**f.** A fixed constant of x265's non-RDOQ quantiser, chosen by slice type:
- I slices: 171/512 = 0.334
- P and B slices: 85/512 = 0.166, intra CUs included
Source: x265 `source/common/quant.cpp` line 467 at tags 4.1 and 4.2; in the 4.3 release (e9b8812) the same expression is at line 497. RDOQ is bypassed when rdoq-level is 0 (line 485); sign hiding at line 509.
f is valid only when the encoder settings are rdoq-level=0, nr-intra=0, nr-inter=0 and no-tskip. The engine reads these from the x265 SEI string in the packets. If the settings are unknown, use the union box: [−Δ/2, Δ) for nonzero levels (mirrored for negative), and ±Δ for zero levels.

**Our streams (verified in SPS/PPS and SEI):** flat scaling lists, sign hiding on, transform skip off, transquant bypass off, cu_qp_delta on, WPP on, 10-bit, rdoq-level=0, psy-rdoq=0. The 1080p test file is x265 1.9; its f is unverified.

**Capture point.** In `hls_decode_entry` (libavcodec/hevc/hevcdec.c): after `hls_coding_quadtree` returns for CTB (x, y) and before `ff_hevc_hls_filters(...)`, copy the CTB rectangle from `l->cur_frame->f`. Exact if deblocking and SAO only touch a CTB in later calls. Test T0a checks it.

**New patch 0012.** Side-data type `AV_FRAME_DATA_HEVC_PRE_LF`, behind a private option `export_pre_lf`. Contents:
- Header: version; width, height; bit depth; slice type (I or P/B); the PPS/SPS flags (sign hiding, scaling list, transform skip, transquant bypass).
- `y_pre`: uint16 per luma sample.
- `level`: int16 per luma sample, TU-aligned: coefficient (u, v) of the TU at (x0, y0) is stored at (x0+u, y0+v). Captured from `trans_coeff_level` in the residual-coding function, before the dequant multiply. The plane is cleared at `hevc_frame_start`.
- `flags`: uint8 on the existing 4×4 bs grid. Bit 0: `sign_hidden` for that coefficient group, as the decoder evaluates it on the final levels. Bit 1: the CU has any coded residual (luma or chroma cbf), so its QP is certain. Bits 2–3 (patch 0014): the scan order (0 diagonal, 1 horizontal, 2 vertical) of the luma transform block covering the cell.
- Debug only: int16 `resid` (r′ just before `add_residual`), for test T0c.

**Size per frame (luma):** 720p ≈ 3.74 MB; 1080p ≈ 8.42 MB. The existing payload is 3,178,232 B at 1080p (measured) and 1,413,232 B at 720p (computed).

**Inter frames.** The constraint holds exactly in inter frames: p is bit-identical in encoder and decoder, and u is never fed back to the decoder. The drift caveat in ROADMAPS section 5 does not apply. Blocks where x265 overrides rounding:
- Skip CUs, whole-residual drops and null-cost-zeroed inter TUs (`encodeResAndCalcRdInterCU`: `cbf0Cost < costs.rdcost`; `estimateResidualQT`: `nullCostY < singleCostY`; seen on the GitHub mirror's master, unverified for 4.3): category S (measured box).
- Sign hiding (encoder side, x265 `signBitHidingHDQ`): in a group whose pre-change span (last minus first nonzero, in scan order) is at least 4, the encoder may change one level by ±1 to fix the parity. The change can zero a level of magnitude 1, which can shrink the span below 4 so that the decoder no longer flags the group. Groups flagged by the decoder: widen all 16 coefficient boxes by Δ on both sides. Unflagged groups that the encoder may have changed (group "MG", below): when sign hiding is on for the picture, an unflagged group with a nonzero level has candidate zeros at the positions q after the last decoded nonzero (scan order) with q − first ≥ 4 (first = the first decoded nonzero); each candidate gets a box of |c| < (1 + 1/256)Δ. A group with no candidate is not modifiable. Known limit: x265 can also zero the first nonzero coefficient of a group (quant.cpp lines 323 to 346); the model does not cover that case. T1 would report it as a mismatch outside the modifiable groups, and it did not occur on the two streams tested (crf 28 and crf 22).
- RDOQ: absent in our streams. If present: ℓ ≠ 0 gives c − ℓΔ ∈ [−Δ/2, 3Δ/2), mirrored (unverified); ℓ = 0 gives category S.
- CUs with no coded residual: x265 `checkDQP` resets their QP, so Δ is unknown: category S.
- TUs with a y_pre sample at 0 or 2^B − 1 (possible clipping): category S.

## 2. Math

**Transform.** M_N = T_N / (64√N), where T_N is the HEVC integer matrix built from the 32-entry table 64, 90, 90, 90, 89, 88, 87, 85, 83, 82, 80, 78, 75, 73, 70, 67, 64, 61, 57, 54, 50, 46, 43, 38, 36, 31, 25, 22, 18, 13, 9, 4: T[k][n] = C(k(2n+1)·32/N), row 0 = 64.
- DST-VII for intra 4×4 luma: {29, 55, 74, 84; 74, 74, 0, −74; 84, −29, −74, 55; 55, −84, 74, −29} / 128.
- Do not use the float DCT: the 4-point integer basis is rotated about 1° from it (36 vs 34.64).
- Use the exact M for analysis and the precomputed M⁻¹ for synthesis. Measured orthogonality error: max |MMᵀ − I| ≤ 0.0029 (DCT), 0.0027 (DST).

**Step size.** Δ = levelScale[qP % 6] · 2^⌊qP/6⌋ / 64 in codes at bit depth B, with levelScale = {40, 45, 51, 57, 64, 72}, qP = QpY + 6(B − 8), flat m = 16. This is the exact dequant step; 2^((qP−4)/6) is within 0.8%.

**Box per coefficient (category H).** Applies to cbf = 1 TUs and to intra cbf = 0 TUs, in CUs whose QP is certain. With c(u) = M(u − p)Mᵀ:
- lo, hi = ℓΔ + the dead-zone intervals above, ± ε.
- ε = 1 code (forward-transform rounding; unverified).
- Category S: |c| ≤ κ_S·Δ, κ_S = 1.0 (unverified, measured by T2). Skip CUs are tiled into 32×32 blocks with M₃₂.

**Projection P_Q.** Per TU: c = M(u − p)Mᵀ, clamp to [lo, hi], u = p + M⁻¹ c M⁻ᵀ. Run every iteration (ROADMAPS section 5 says every 5; this spec replaces that).

**TGV2 with Chambolle-Pock.** Solve min TGV(u) subject to u ∈ Q, with x = (u, w) and K = [∇, −I; 0, E]:
- ∇: forward differences with Neumann boundary.
- E: symmetrised backward differences; the off-diagonal is weighted ×2 in the norm.
- ||K||² = (17 + √33)/2 ≈ 11.37 < 12. Power iteration on a 48×48 grid gave 11.360.

Iteration (θ = 1):
```
p ← p / max(1, |p|/α₁)    after p += σ(∇ū − w̄)
q ← q / max(1, |q|/α₀)    after q += σ·E w̄
u⁺ = P_Q(u + τ div p)
w⁺ = w + τ(p + div_E q)
ū = 2u⁺ − u,  w̄ = 2w⁺ − w
```

Defaults:
- Weights: with the hard constraint only β = α₀/α₁ matters. α₁ = 1, β = 2 (unverified); sweep {1, 2, 4}.
- Scaling and steps: scale u by 1/Δ_med (median Δ of the frame's category-H TUs). Then τ = σ = 1/√12, so στ||K||² = 0.948.
- Warm start: u₀ = P_Q(decoder output y_out); w₀ = ∇u₀; p = q = 0.
- Stopping: every 10 iterations, stop when the RMS change is under 0.01 code per iteration, or at 300 iterations. Nominal 200 (unverified, fixed by T5).
- No loop filters: deblocking and SAO are not re-applied; TGV replaces them.
- Output: luma only at the coded resolution, then upscale. Chroma is copied from the decoder. Dither to 10 bits with the blue-noise table of ROADMAPS section 9.

## 3. C++ components (`quality-enhancement/tgv/`, fp32 planar, CPU first)

1. Patch 0012 and `pre_lf_source.{h,cpp}`. Class `DecoderSource`: libavcodec with `thread_count = 1`, the export flags and `export_pre_lf`. Produces `FramePacket` (y_out, y_pre, level, flags, qp, skip, tu_log2, cbf, pred_flag, slice type, B), copied out of the side data. Tests T0a and T0b.
2. `hevc_transform.{h,cpp}`:
   - Integer matrices; `inverse_residual_bitexact` (spec 8.6.2–8.6.4: dequant clip, column pass >> 7, row pass >> (20 − B)).
   - `Basis{M, Minv}` for N = 4..32 plus DST.
   - Forward plus quantise, for T1 only, written from the spec matrices, not copied from GPL x265. Forward shifts are log2N + B − 9 and log2N + 6 (verified in x265 `dct.cpp`, mirror master); qbits = 14 + ⌊qP/6⌋ + 15 − B − log2N; quantScale = {26214, 23302, 20560, 18396, 16384, 14564} (unverified).
   - Test T0c.
3. `tu_map.{h,cpp}`: `TuMap build(const FramePacket&)` gives the TU list {x, y, log2, Δ, category, intra/DST, sign-hidden mask}, then p = y_pre − r′.
4. `box.{h,cpp}`: `build_boxes` gives the lo and hi planes; `project(u, p, TuMap, lo, hi)`. Tests T1 and T2.
5. `tgv_solver.{h,cpp}`: `TgvSolver::solve(u0, box, Params, ThreadPool&)`, plus test T-norm (power iteration must give < 12).
6. `dither.cpp` and `tgv_cli.cpp` (`tgv-restore`, with `--dump`).
7. `qe_score.cpp`: calls ffmpeg's libvmaf with one thread on raw inputs. Blockiness and flicker are ported from the definitions in the recorded Python scorer (git history, commit bddc57f^3, quality-enhancement/gate/r1_score.py and r1_core.py).

Threading:
- One decode thread (single-threaded libavcodec, as the export requires) feeds a queue of depth 2.
- One solver frame at a time on a worker pool: row bands with a barrier per half-step; P_Q parallel per CTB row.
- A writer thread dithers and pipes to ffmpeg.
- State is about 16 fp32 planes: about 60 MB at 720p, 133 MB at 1080p.
- Metal comes only after the gate passes, with a kernel check against this CPU reference.

Order: 1, 2, 3 and 4 (stop if T1 fails), 5, 7 with T4, then Metal.

## 4. Acceptance tests

Clips:
- The three section 9 gate clips: `720p.mkv` from 2 s, and `clean_A_12s.mkv` at 0 s and 4 s scaled to 720p, 4 s each.
- Pristine as raw 10-bit; ffmpeg libx265 `-b:v 440k -preset medium -pix_fmt yuv420p10le`.
- Plus a `--no-deblock --no-sao` encode for T0b.

Tests:
- T0 (pass = 0 mismatches):
  - T0a: y_pre of every I-frame equals a second decode with `skip_loop_filter=all`.
  - T0b: on the no-filter encode, y_pre equals y_out on every frame.
  - T0c: the C++ inverse residual equals the debug `resid` plane on every TU.
  - T0d: every cbf = 0 TU has all-zero levels.
- T1 (model check, the go/no-go): re-quantise the pristine source, Quant(Fwd(x − p)), on category-H coefficients.
  - Group MG = a group flagged by the decoder, or an unflagged group with a candidate position (section 1, sign hiding). The model is the quantiser of the encoder applied to the forward coefficients (integer transform as x265 computes it).
  - Pass: 100% equal ℓ outside MG groups.
  - In MG groups: at most 1 coefficient per group differs, by exactly 1; in an unflagged MG group that coefficient must be a candidate position with decoded level 0 and model level ±1.
  - Diagnostic T1b (instrumented encoder only): the model's levels equal the encoder's levels before sign hiding on 100% of coefficients, using the trace record whose forward coefficients equal ours.
  - The thresholds (100%, at most one, exactly one) are unchanged. This corrects the group definition, approved by the owner on 2026-12-19.
  - Then on the restored u with ε = 0: at least 99.9% equal, and every mismatch within 1 code of a box edge.
- T2: fraction of the source inside each category's box. H must be 100%. Set κ_S to the 99th percentile. The research's falsifier applies: under 90% inside ±Δ on non-skipped TUs stops the project.
- T3 (synthetic, 1280×720, 10-bit): ramps of 0.05 to 2 codes/px, a radial ramp, stepped plates and a sharp rectangle; x265 `--qp 37`, rdoq-level 0. Pass:
  - T1 holds on the output.
  - A pure affine image stays within 0.5 code.
  - PSNR at least +0.2 dB over y_out (unverified threshold).
  - Second-difference energy inside ramps down at least 50%.
  - 10–90% edge width up by at most 1 px.
- T-norm: ||K||² < 12.
- T4 gate (section 9 thresholds, unchanged), V3 = TGV against V0, both re-encoded crf 18, aq-mode 3, Main10. Sweep β on 1 s, then run the best setting on the full clips. Pass:
  - CAMBI down at least 25% on average and at least 15% on every clip.
  - VMAF NEG (vmaf_v0.6.1neg, against the pristine) down at most 0.5.
  - Blockiness at 16, 32, 64 down; at 4 and 8 not up.
  - PSNR down at most 0.15 dB.
  - Flat-area flicker up at most 10%.
  - The C++ scorer must first reproduce the recorded R1 V0 values in `r1_gate_results.csv` (from git history).
- T5: CAMBI and PSNR against iteration count (50 to 1000). The default is the smallest count within 0.02 dB and 1% CAMBI of the 1000-iteration result.

## 5. Open items

1. FFmpeg filter lag at the capture point: resolved by T0a.
2. f and the line numbers for x265 4.3 (verified only at 4.1 and 4.2): resolved by T1 on the source.
3. The null-cost and `checkDQP` behaviour in 4.3 (seen on the mirror's master only): T2 shows the category S distribution.
4. ε, κ_S, β and the iteration count: T1, T2 and T5.
5. The 1080p test file (x265 1.9, no pristine): f cannot be checked. Use it only for CAMBI and timing.
6. Chroma (QP mapping table): later, with its own T1.
7. Temporal flicker from per-frame solves: the T4 flicker metric. If it fails, warm-start skip areas from the previous frame.
8. SAO offsets carry information about the source and are currently discarded. A possible extra constraint, untested.
9. Licence: a patched libavcodec must not link into the app (ROADMAPS section 8 invariant); CLI only until distribution is approved.
10. Milestone 6 result (tests/milestone6_output.txt): the restoration pipeline works end to end, and its output is valid 10-bit HEVC. At these defaults the restored luma is 5.8 to 8.6 dB below the decoded picture on the first 12 pictures of the 440 kb/s clip (mean 46.5 dB decoded, 39.5 dB restored), which fails the T3 and T4 gates. The warm start is the identity and the solver converges (its rms change falls from 0.25 to 0.025 code over 1000 iterations), so the loss is in the model: at QP about 37 the step is Delta of about 180 codes in 10-bit, and zero-level coefficients get boxes of about plus or minus 120 codes; the TGV prior flattens the texture inside those dead zones. beta from 0.25 to 8 and iteration counts from 50 to 1000 do not change this. A decision is needed before milestone 7 (the gate): change the model (for example, the dead-zone boxes or the category S width), or stop the feature.
