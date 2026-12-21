# Classical-only Frame Booster: diagnosis, theory and work plan

Written by the consultant (Opus 5.5) on 2026-12-21, on top of `main` at `eae3ce4`. This note is the specification
for the `classical-only` branch. Code is written by the implementing agent exactly as specified here. A section
marked **Decision** is binding. Where a number is marked *verified*, I measured it in this session. Where it is
marked *inferred*, it is my reasoning and has not been measured.

---------------------------------------------------------------------------------------------------------------

## 1. Diagnosis: where the 0.571 dB gap comes from

### 1.1 Per-clip table (coordinator's re-measurement, lossless, six-clip set)

| Clip | Classical | Ensemble | Ensemble minus classical |
|---|---|---|---|
| 720p aerial overhead court | 41.75 | 41.74 | -0.01 |
| 720p father and son | 35.56 | 37.20 | +1.64 |
| 720p throw-in | 29.95 | 32.11 | +2.16 |
| 1080p beach soccer | 25.01 | 25.68 | +0.67 |
| 1440p Hofer (from 4K) | 30.98 | 30.63 | -0.35 |
| 4K Hofer | 30.47 | 29.79 | -0.68 |
| **Mean** | **32.287** | **32.858** | **+0.571** |

All of the gap comes from three clips. The total is +4.47 dB on three clips and -1.04 dB on the other three.

### 1.2 Checks I ran (two clips, 720p, lossless, `sdk/tools/eval_rgb.py`)

*Verified.* Every output came from `sdk/build/frame-booster-cli` on main. Outputs and per-frame statistics are in
`/private/tmp/claude-501/s/709763371757/scratchpad/diag/`.

| Run | Father and son | Throw-in |
|---|---|---|
| classical (baseline) | 35.56 | 29.95 |
| learned (RIFE single path, with acceleration and harmonic fill) | 36.39 | 31.83 |
| ensemble | 37.20 | 32.11 |
| avg(classical, learned) | 36.54 | 31.60 |
| classical `FB_COMPOSE=1` | 35.01 | 29.06 |
| classical `FB_FUSION=0` | 34.90 | 29.41 |
| avg(classical, `FB_COMPOSE=1`) | 35.53 | 29.90 |
| avg(classical, `FB_FUSION=0`) | 35.37 | 29.82 |
| classical `FB_MINSIDE=64` | 35.46 | 29.31 |
| classical `FB_RADIUS=4` | 35.56 | 29.97 |
| classical `FB_LKITERS=3` | 35.40 | 29.83 |
| avg(classical, `FB_LKITERS=3`) | 35.65 | 30.10 |
| avg of 4 classical flow variants (default, m64, r4, lk3) | 35.66 | 30.18 |

The averages were made with an FFmpeg `blend` or `mix` filter in planar RGB. The `blend` rounding is (A+B+1)/2.

**Per-frame PSNR** (FFmpeg `psnr` in `gbrp` on the odd frames, aligned by frame index):

- Father and son: the ensemble beats classical on **58 of 59** frames, by +0.4 to +3.2 dB, median about +1.6 dB.
- Throw-in: the ensemble beats classical on **46 of 47** frames, by +0.8 to +3.7 dB. The one exception is
  frame 41, where classical is better by 0.63 dB.

**Error maps** (4x the absolute difference): on the throw-in, the classical result tears and folds the arm, the
hand and the ball. The content there is sharp but wrong. The ensemble is wrong in the same region, but it is
blurred and has a lower amplitude. On father and son (static camera, gesturing people), both errors sit on the
textured moving bodies (plaid shirts, hands, the ball). The ensemble's errors are in the same places but weaker.

### 1.3 What the numbers say

**(a) The gap is not a few fast-motion frames, and it is not the search range.** *Verified.* The per-frame gain
is spread over nearly every frame. The search range is not the limit either: the pyramid has at most 6 levels
(`count < 6`), and radius 8 at the coarsest level covers ±256 full-resolution pixels at every size. Father and son
is a static camera with modest motion, so "large or fast motion" is the wrong description. Both clips have
**non-rigid motion with weak or ambiguous texture constraints** (bodies, hands, motion blur). In those regions
the motion posterior is wide.

**(b) Changing the blend rule cannot close the gap.** *Verified, approximately.* Write e₁ and e₂ for the errors
of two predictors, with MSEs m₁ and m₂ and cross term C = E[e₁e₂]. Then the MSE of their average is

  m̄ = (m₁ + m₂ + 2C)/4,  so  ρ = C/√(m₁m₂) = (4m̄ − m₁ − m₂) / (2√(m₁m₂)).

The table below uses m = 10^(−PSNR/10), applied to the clip means. This approximates the per-frame mean, so the
ρ values are indicative:

| Pair | ρ (father and son) | ρ (throw-in) |
|---|---|---|
| classical vs classical with another blend rule (`FB_FUSION=0`) | 0.93 | 0.89 |
| classical vs classical with another composition (`FB_COMPOSE=1`) | 0.89 | 0.84 |
| classical vs learned (RIFE flow) | 0.75 | 0.68 |

Averaging N predictors of equal MSE with pairwise correlation ρ multiplies the MSE by (1 + (N−1)ρ)/N (Girod 2000).
At ρ = 0.9 two predictors gain only 0.23 dB. At ρ = 0.7 they gain 0.71 dB, and three gain 0.97 dB. Variants that
share the flow are almost the same predictor. **Decorrelation has to come from different motion hypotheses, not
from different blend rules.** The four-variant classical average gained only +0.10 and +0.23 dB, because the
variants share the block-plus-LK estimator and their errors are highly correlated.

**(c) The research log's claim "flow quality is not the limit" is too strong.** *Verified.* The log tested DIS,
which is another source-anchored classical flow of similar quality, and saw no gain. That is true at the current
synthesis, and it says nothing about motion fields that are *better suited to synthesis*. RIFE's single path
beats classical by 0.83 dB (father and son) and 1.88 dB (throw-in). RIFE differs from classical in three ways:

1. Its flow is anchored at the *intermediate* frame. This gives a single-valued, fold-free field at the output
   pixel.
2. It is soft where it is uncertain: it was trained against an L2-type loss, so its output tends toward the
   conditional mean.
3. It has an acceleration (quadratic-motion) term.

**(d) Decomposing the gap.** *Inferred from (b) and (c).*

| Clip | Single-path quality (learned − classical) | Averaging (ensemble − learned) |
|---|---|---|
| Father and son | 0.83 dB | 0.81 dB |
| Throw-in | 1.88 dB | 0.28 dB |

The averaging part is the variance reduction of three partly decorrelated hypotheses.

**(e) Why classical wins at 1440p and 4K on this set.** *Inferred.* Both clips are the same 60 fps Hofer match,
decimated to 30 fps. The motion per pair is small and mostly rigid, and the ensemble's learned layers run their
flow at reduced scale at those sizes (RIFE 32,16,8; AMT flow scale 0.125). This is a content effect confounded
with size, not a size effect. *Consequence:* the classical changes must stay sharp where the motion is certain,
or they will give back the 1.04 dB of slack on these two clips.

### 1.4 Theory of the fix

PSNR is a mean squared error. For a fixed observation, the estimator with the lowest MSE is the posterior mean
(Kay 1993, ch. 10):

  Î(x) = E[I_t(x) | A, B] = ∫ P(x; v) p(v | A, B) dv,

where P(x; v) is the frame predicted under motion hypothesis v. A sharp prediction from the posterior mode (the
MAP vector) is optimal only when the posterior is narrow. When it is wide, the posterior mean is a blur along the
uncertain directions. A wrong sharp guess costs about twice the variance of that blur. This explains (a) through
(d):

- The classical pipeline picks one vector per side (MAP).
- The ensemble approximates the posterior mean with three hypotheses.
- RIFE learned to output the conditional mean.

Orchard and Sullivan (1994) derived overlapped block motion compensation as exactly this linear MMSE estimate
under motion uncertainty. Dane and Nguyen (2006) derived the optimal temporal interpolation filter for
frame-rate up-conversion by minimising the prediction-error variance under a statistical model of motion-vector
error. Girod (2000) quantified the gain of multi-hypothesis prediction. de Haan et al. (1993) give the classical
candidate-set construction:

- spatial candidates from neighbouring vectors;
- temporal candidates from the previous field;
- the zero vector;
- update vectors.

Here is the posterior. Let pA and pB be the two sampling positions of hypothesis k. Under Gaussian noise on the
bilateral residual (Simoncelli et al. 1991), with a uniform prior over a finite candidate set:

  p(k | A, B) ∝ exp(−N_eff · C_k / (2σ_d²)),  C_k = (1/|S|) Σ_{δ∈S} ρ_τ( L_A(pA_k + δ) − L_B(pB_k + δ) ),

- S is a 5-point cross stencil.
- ρ_τ(r) = min(r², τ²) is a truncated quadratic, which keeps occluded pixels from dominating (Blake and
  Zisserman 1987).
- σ_d² is the variance of a two-frame luma difference at the correct vector.
- N_eff is the effective number of independent samples.

The samples overlap (bilinear) and the model is misspecified, so take N_eff = 1. This is deliberately soft,
because an over-confident posterior turns back into MAP. Temperature: T = 2κσ_d², with κ = 1. Truncation:
τ = 3σ_d.

**Noise scale without a learned prior:** σ_d = √(π/2) · m̄. Here m̄ is the mean absolute luma difference at the
optimum of the finest-level block search. It is already computed per block, in the `z` of `blockForward_[0]` and
`blockBackward_[0]`. For a Gaussian difference, E|d| = σ_d √(2/π). Floor: σ_d ≥ 1 level.

The second lever is **intermediate-anchored (bilateral) flow**. For an output pixel x at time t, estimate one
vector v such that A(x − t·v) = B(x + (1−t)·v). See Alvarez et al. 2007 for symmetric flow estimation, and Choi
et al. 2007 for bilateral motion estimation in frame interpolation. The field is single-valued on the output grid
by construction, so the folds that composing the forward flow produces cannot occur. The Lucas–Kanade
linearisation is

  L_A(pA − t·du) ≈ L_A(pA) − t ∇L_A·du,  L_B(pB + (1−t)·du) ≈ L_B(pB) + (1−t) ∇L_B·du
  ⇒ J·du = e,  J = t∇L_A(pA) + (1−t)∇L_B(pB),  e = L_A(pA) − L_B(pB),
  du = (Σ_W J Jᵀ + λI)⁻¹ Σ_W J e.

This is exactly the form `lk_products`, `box_filter` and `lk_solve` already solve. Only the products kernel is
new.

The *symmetrised flow* rejected in the log (each direction averaged with the other direction's endpoint) is a
different operation: a post-hoc average of two source-anchored fields. Bilateral estimation minimises the
synthesis residual itself, at the output grid. The new reason to try it is §1.3(c).

Three further levers, each standard:

- **Robust Lucas–Kanade by IRLS.** Use the Lorentzian weight w(e) = 1/(1 + e²/(2σ²)) (Black and Anandan 1996).
  Windows that straddle two motions, such as the edges of moving bodies, stop averaging the two motions.
- **A constant-acceleration (quadratic) trajectory** from the previous pair's backward flow. With frame spacing 1
  and G_prev(p) the flow from A to the previous frame, anchored at A:
  x(s) = p + v₀s + ½as², with x(1) − p = F(p) and x(−1) − p = G_prev(p),
  so v₀ = (F − G_prev)/2 and a = F + G_prev. This is plain kinematics. The same parameterisation appears in
  Xu et al. 2019, but nothing learned is used here.
- **First-order variance propagation for the two-sided fusion** (the log's open idea). Write c for the
  forward–backward cycle vector at p and r for the photometric residual. The displacement error of one side at
  time t is about t·c/√2, so that side's colour variance is

    σ_A² ≈ σ_n² + t²·(½‖∇L(p)‖²‖c‖² + r²),  with σ_n² = σ_d²/2.

  The best linear unbiased fusion weights are w ∝ 1/σ² (Gauss–Markov). The current weights use the linear
  heuristic 1/(s0 + ‖c‖ + |r|).

---------------------------------------------------------------------------------------------------------------

## 2. Feasibility, stated plainly

*Inferred.* Expected cumulative gains if steps 1 to 6 all work:

| Clip | Expected gain | Needed to come within 0.1 dB of the ensemble |
|---|---|---|
| Father and son | +0.5 to +1.0 dB | +1.54 dB |
| Throw-in | +0.6 to +1.2 dB | +2.06 dB |
| Beach | +0.2 to +0.5 dB | +0.57 dB |
| 720p aerial, 1440p, 4K | −0.05 to +0.1 dB each | (already ahead) |

That puts the expected six-clip mean at about 32.5 to 32.75 dB, against a target of ≥ 32.858.

- I put the mean target at roughly 25% likely.
- The per-clip target (no clip more than 0.1 dB below the ensemble) is under 10% likely, because of the throw-in.

The plan is still the best classical route I can derive. If after step 6 it falls short, the team reports the
numbers as they are. It does not relax the measurement and it does not add tuning.

---------------------------------------------------------------------------------------------------------------

## 3. Stripping specification (Step 0)

Branch `classical-only` from `main`.

**Acceptance:** the six classical outputs must be **bit-identical** before and after the strip.

1. Before any edit, on `main`, write `ffmpeg -v error -i OUT.mkv -f framemd5 -` for each of the six
   `--classical --lossless` outputs to `benchmarks/.work/strip_md5/<clip>.md5`.
2. Repeat after the strip and run `diff`. Every file must match.

Also:

- The CLI must run on a 5120×2880 input: 10 frames, made with
  `ffmpeg -i <4K six-set clip> -vf scale=5120:2880 -frames:v 10 -c:v ffv1 big.mkv`.
- The app must build with `xcodebuild ... CODE_SIGNING_ALLOWED=NO build`.

### 3.1 Delete (`git rm -r`)

- `frame-booster-app/AMT_S_1088x1920.mlpackage`
- `frame-booster-app/AMT_S_1472x2560.mlpackage`
- `frame-booster-app/AMT_S_2176x3840_s0125.mlpackage`
- `frame-booster-app/AMT_S_768x1280_s05.mlpackage`
- `frame-booster-app/RIFE_1280x768_s8.mlpackage`
- `frame-booster-app/RIFE_1920x1088_s16.mlpackage`
- `frame-booster-app/RIFE_2560x1536_s16.mlpackage`
- `frame-booster-app/RIFE_3840x2176_s32.mlpackage`
- `frame-booster-app/RIFE-LICENSE.txt`
- `third_party/AMT/` (the whole directory, including `weights/amt-s.pth`)
- `sdk/tools/export_amt_coreml.py`
- `sdk/tools/export_rife_coreml.py`
- `sdk/tools/interpolation_model.py`
- `sdk/tools/learned_experiments.py`

### 3.2 `sdk/src/frame_booster.mm`

- Remove `#import <CoreML/CoreML.h>` and `#import <Accelerate/Accelerate.h>`. Every `vDSP_*` call is in the AMT
  and RIFE input code that is removed below.
- Remove the `#ifndef FB_MODELS_DIR` block.
- Remove everything from the comment line `// Learned pipeline: RIFE v4 flows from a Core ML model, then Metal
  synthesis.` (about line 817) to the end of `runLearned` (the `}` before `} // namespace`, about line 1437),
  **except `videoEncodeArgs`**, which must be kept unchanged. The removed symbols:
  - `Layout`, `kLayouts`, `chooseLayout`
  - `gProfile`, `nowSeconds`
  - `kLearnedAccelScale`, `kHarmonicThreshold`, `kHarmonicIterations`, `kLowHarmonicIterations`,
    `kAmtVariantsMax`
  - `LearnedParams`, `HarmonicParams`, `EnsembleParams`, and any `HarmonicScale*` struct
  - `loadCoreMLModel`, `modelFile`, `loadLearnedModel`, `loadAmtModel`
  - `padToCanvas`, `fillPlanarInput`, `makeModelInput`, `accumulateAmt`, `unpackModelOutputs`
  - `runLearned`
- In `interpolate_video_file`, remove:
  - the comment `// The learned methods use the smallest layout...`;
  - `const bool blended = ...`;
  - `const Layout* layout = ...`;
  - the whole `if ((opt.method == Method::Learned || blended) && layout) { ... }` block.

  Keep `result = {width, height, fps, fps * (opt.inserts + 1), 0, 0, false};`. With the fields removed in §3.3,
  the 7th value is `cancelled`.
- Comment fixes:
  - `gpuWorkMutex`: change the comment to `// serialises GPU work across concurrent SDK calls`. Keep it
    recursive.
  - The `ClassicalEngine` header comment: replace "so the classical runner and the hybrid method share the same
    code and no intermediate file is needed" with "so the frame loop stays simple and no intermediate file is
    needed".
- The env names `FB_ACCEL`, `FB_HARM`, `FB_HLOW`, `FB_HFULL`, `FB_NO_CLASSICAL`, `FB_AMT_VARIANTS`,
  `FB_AMT_MODEL`, `FB_OVERLAP` and `FB_COMPUTE_UNITS` disappear with the code. Keep `FB_PROFILE` (GPU seconds and
  engine buffer MB).

### 3.3 `sdk/include/frame_booster.hpp` (public API after the change)

```cpp
namespace framebooster {
struct Options {
    unsigned inserts = 1;                 // frames inserted between each source pair (1-8)
    int search_radius = 8;                // block search radius at the coarsest pyramid level
    std::string encoder = "libx265";
    std::string quality = "18";           // CRF
    std::string preset = "medium";
    std::string encoder_params;           // empty = memory-first defaults; "none" = no extra params
    bool lossless = false;                // FFV1 Matroska, to measure the synthesis alone
    std::string reference_path;           // optional ground truth for PSNR
};
struct Result {
    std::uint32_t width = 0, height = 0;
    double input_fps = 0, output_fps = 0;
    std::uint64_t input_frames = 0, output_frames = 0;
    bool cancelled = false;
    bool has_psnr = false;
    double psnr_mean_interpolated = 0, psnr_min_interpolated = 0, psnr_mean_all = 0;
};
class CancellationToken { /* unchanged */ };
using ProgressCallback = /* unchanged */;
Result interpolate_video(const std::string& input_path, const std::string& output_path,
                         const Options& options = {}, const ProgressCallback& progress = {},
                         const CancellationToken* cancellation = nullptr);
}
```

- Remove `enum class Method`, `Options::method`, `model_dir`, `model_path`, `amt_model_path`, `Result::learned`
  and `Result::amt`.
- Rewrite the header comments: one method, a Metal dense-flow pipeline, any frame size.
- Keep the field order shown above. It is the existing order with the removed fields taken out.

### 3.4 `sdk/src/main.cpp`

- Remove the `--learned`, `--hybrid`, `--ensemble`, `--amt` and `--model` branches.
- Keep `--classical` as an accepted no-op: `it=args.erase(it);`. Scripts pass it.
- Any other argument that starts with `--` and is not one of `--classical`, `--lossless`, `--encoder`,
  `--preset`, `--crf`, `--encoder-params` or `--reference`: print
  `frame-booster: unknown option <arg>` to stderr and return 2.
- Usage line:
  `Usage: frame-booster-cli [--lossless] [--encoder NAME] [--preset NAME] [--crf N] [--encoder-params P] [--reference REF] INPUT OUTPUT [INSERTS]`.
- Summary line: always end with ` frames (classical)`. `run.sh` parses `([a-z]*)$`.

### 3.5 `sdk/CMakeLists.txt`

- `target_link_libraries(frame_booster PRIVATE "-framework Foundation" "-framework Metal")`, so CoreML and
  Accelerate are removed.
- Remove the `FB_MODELS_DIR=...` compile definition.

### 3.6 `sdk/src/interpolate.metal`

Delete everything after `make_middle` (from the comment `// Learned synthesis (RIFE flows)...` to the end of
the file). That removes:

- `LearnedParams`, `learned_synthesis`
- `HarmonicParams`, `harmonic_step`, `to_rgba`
- `HarmonicScaleParams`, `harmonic_downsample`, `harmonic_upsample`
- `average_rgba`
- `EnsembleParams`, `ensemble_rgba`

`frame-booster-app/Interpolate.metal` stays as it is (it includes the SDK shader).

### 3.7 App

**`frame-booster-app/ContentView.swift`:**

- Remove `@State private var method`, the whole `GroupBox("Method") { ... }`, `methodDescription` and
  `methodName(_:)`.
- `startExport(inputURL:outputURL:referenceURL:)` loses its `method` parameter, and so does its call site.
- In the completion handler, delete the `usedLearned`/`usedAmt` logic. Start `lines` empty and append only the
  PSNR text, or the "PSNR not computed" line.

**`frame-booster-app/FrameBoosterBridge.h`:**

- The second selector becomes
  `processInputPath:outputPath:referencePath:progress:completion:` (no `method`).
- Update the comment: `info` has `meanInterpolated`, `minInterpolated` and `meanAll` when PSNR was computed, and
  is empty otherwise.

**`frame-booster-app/FrameBoosterBridge.mm`:**

- Match the new selector.
- Remove the `method:3` argument, the method `switch`, `modelDirectory`, `options.model_dir`, and the
  `learned`/`amt` info keys.

**`frame-booster-app.xcodeproj/project.xcproj`:**

- In `OTHER_LDFLAGS`, delete the four entries `"-framework", "CoreML", "-framework", "Accelerate"`.
- The `frame-booster-app` folder reference drops the deleted packages automatically.

### 3.8 Benchmarks and tools

- `benchmarks/run.sh`: change `for method in classical learned hybrid ensemble` to `for method in classical`.
  Change the header comment from "with every method" to "with the classical method".
- `benchmarks/run_corpus.py`:
  - `METHODS = ["classical"]`.
  - Change the docstring line "one model at a time" to "one run at a time".
- `benchmarks/report.py`:
  - `METHODS = ["classical"]`.
  - Delete `BASELINE`, `bootstrap_ci`, and the "Mean diff. to ensemble" and "95% CI" columns and their
    computation.
  - Replace the "Method notes" bullets about learned, hybrid, ensemble and CI with one bullet:
    `- classical: Metal dense optical flow (the only method since the classical-only branch).`
  - Keep the 1440p and 4K caveat bullets.
  - Do not regenerate `REPORT.md` now.
- `sdk/tools/README.md`: rewrite to describe only `eval_rgb.py`, `measure_accuracy.sh` and `test_formats.sh`.
  Remove the model source section.

### 3.9 Docs

**Prepend the ML-era banner.** Put this exact block at the top of `benchmarks/classical_research.md`,
`benchmarks/performance_log.md`, `benchmarks/REPORT.md` and `benchmarks/results.md`, after the H1:

> **ML-era record.** The measurements below were made before the `classical-only` branch (up to commit
> `eae3ce4`), when the SDK also had the learned (RIFE), hybrid and ensemble (RIFE + classical + AMT-S) methods.
> Those methods were removed; see `benchmarks/classical_theory.md`.

**In `benchmarks/classical_research.md` only:** after the existing content, append the heading
`## Classical-only work (branch classical-only)`, followed by the frozen six-clip ensemble reference table from
§1.1. Later step results go under this heading.

**`README.md`:**

- **Intro:** "through Metal and Core ML" becomes "through Metal".
- **Results section:** replace it with:
  - one paragraph and table: the six-clip lossless classical baseline (§1.1 per clip and mean);
  - the football held-out baseline from Step 0b;
  - one sentence: "Earlier versions had learned and ensemble methods; their results are in
    benchmarks/REPORT.md (ML-era record)."
- **Setup guide:**
  - 1: remove "and Neural Engine".
  - 2: "The repository contains the models, the AMT code and weights, and the Xcode project." becomes
    "The repository contains the SDK, the app and the Xcode project."
  - 3: remove "The build records where the models are...". Change the example comment to `# doubles the frame
    rate`. Delete the paragraph about `classical` versus learned.
  - 4: delete "The app bundles all the models it needs, so no extra setup is required." Change "a source video,
    a method and an output file" to "a source video and an output file".
  - Delete sections 5 (Models) and 6a (Re-export the models). Renumber 6 → 5 and 7 → 6.
  - CLI usage: the new usage line from §3.4.
  - In the benchmark step, "all clips, all four methods" becomes "all clips".
- **Troubleshooting:** delete the first bullet (output says `classical`) and the last bullet (ensemble reports
  `hybrid`).
- **Limits:** replace the first bullet with "Works at any frame size; memory grows with the frame area (about
  1 GB of GPU buffers at 4K)."
- **Repository layout:**
  - `frame-booster-app/` becomes "the SwiftUI app".
  - `sdk/tools/` becomes "the scripts that reproduce the measurements".
  - Delete the `third_party/AMT/` line.
- **Licence:** delete the second paragraph (RIFE and AMT licences). Keep the first paragraph. `LICENSE` is not
  changed (see §6, Q6).

**`sdk/README.md`:**

- Intro: "inserts intermediate frames on an Apple Metal pipeline" (no Core ML, no default learned model).
- Delete the app sentence about the learned model.
- Run block: remove `--classical` from the examples.
- Rewrite the method paragraph: one method; `--lossless`, the encoder flags and `--reference` as before.
- Delete the paragraph "The learned pipeline supports frames up to 3840×2160...". Put "The classical pipeline
  works at any frame size. Output dimensions must be even." in its place.
- Delete the sections *Learned pipeline*, *Ensemble*, *Resolution*, *Hybrid* and *Model*.
- *Accuracy*: keep the protocol text and a table with the classical column only. Delete the learned settings
  table and the IFRNet sentence. Keep the reference points (minterpolate, cross-fade, synthetic translation).
- *Classical pipeline*: change "Used with `--classical`, and as the fallback." to "The only method."
- *C++ API*: describe the §3.3 API.

**`NOTICE.md`:**

- Delete the RIFE, AMT-S and "Models evaluated but not included" sections.
- Keep the licence header and *Test material*.
- Add: "Versions before the classical-only branch bundled RIFE v4 (MIT) and AMT-S (CC BY-NC 4.0 / CC BY-NC-SA
  4.0); see the git history for their notices."

### 3.10 Step 0b: measurement tooling (separate commit, after Step 0)

**`benchmarks/classical_eval.py`:**

- **Timing.** Time each CLI run with `time.monotonic()` around `subprocess.run`. Store it as `seconds` in each
  clip's JSON entry and print it as a column.
- **`--set football`.** Uses `benchmarks/footage/football_*.mp4`, sorted. The size label is the second
  underscore field of the file name. The default stays `--set six`.
- **`--reference PATH`.** Loads a JSON list of `{clip, psnr}` and prints `diff` = this run minus the reference,
  per clip. Also print `ref` and `diff` columns for the mean.
- **Method argument.** `--method` stays and accepts only `classical`.

**`benchmarks/ensemble_reference_sixclip.json`:** the frozen §1.1 ensemble numbers, with the clip ids exactly as
`classical_eval.py` prints them (720p clips by name, the others by the manifest's first clip of that size).

**`benchmarks/.gitignore` is not needed:** `.work` is already ignored.

**Baseline runs to record** in `classical_research.md` under the new heading:

- `classical_eval.py --set six --json` (must give 32.287);
- `classical_eval.py --set football --json`;
- `FB_PROFILE=1` on the 4K six-set clip, for the engine buffer MB.

---------------------------------------------------------------------------------------------------------------

## 4. Enhancement steps (in order)

Common rules for every step:

- Each step adds an env switch whose `0` value reproduces the previous adopted state exactly. The adopted state is
  the default `1`.
- Measure both settings with the same binary.
- Adopt a step only if:
  - the six-clip mean gain over the previous adopted state is **≥ +0.02 dB**, AND
  - **no clip regresses by more than 0.10 dB**, AND
  - every clip's wall time is ≤ 2.0× its Step 0b time, AND
  - the engine buffers at 4K are < 1500 MB.
- Otherwise revert the code for that step. Record the result in the log anyway.
- Report-only on every adopted step: run `--set football`. It is never used to choose anything. It is the final
  gate (§5).

Host conventions:

- New Metal structs go in `interpolate.metal`, with mirror structs in `frame_booster.mm`, in the same field order.
- New pipelines are created in the `ClassicalEngine` constructor with the existing `pipeline(@"name")` lambda.
- New buffers use the existing `make()` lambda, so they are counted in `gAllocatedBytes`.
- All dispatches go through the existing `dispatch()` helper, which inserts the buffer barrier.

### Step 1: Posterior-mean (multi-hypothesis) synthesis from the existing flows

**Hypothesis.** Replacing the single dual-vector prediction with a posterior-weighted mean over a candidate set
of motion hypotheses raises PSNR where the motion is uncertain. Where all candidates agree, the result is
unchanged.

**Sources:** Orchard and Sullivan 1994; Dane and Nguyen 2006; Girod 2000; de Haan et al. 1993 (candidate set and
zero vector); Simoncelli et al. 1991 (flow posterior); Buades et al. 2005 (exponential similarity weights); Kay
1993 (MMSE = posterior mean).

**Host.**

- Add these constants:
  - `kHypothesisRadius = 4.0f` (half an 8-pixel block, as in OBMC);
  - `kTemperatureScale = 1.0f` (κ, env `FB_KAPPA`);
  - `kTruncationSigmas = 3.0f`;
  - `kMinNoiseSigma = 1.0f`.
- Add `float noiseVar_ = 16.0f;` to `ClassicalEngine`.
- In `advance()`, right after the analysis `submit` (next to `matchError`):
  ```cpp
  const size_t fineBlocks = size_t(levels_[0].blocksX) * levels_[0].blocksY;
  const double mad = 0.5 * (meanMotionError(blockForward_[0], fineBlocks) + meanMotionError(blockBackward_[0], fineBlocks));
  const double sigma = std::max(double(kMinNoiseSigma), mad * std::sqrt(M_PI / 2.0));
  noiseVar_ = float(sigma * sigma);
  ```
- Add `synth` (unsigned) to `ClassicalTuning`, from env `FB_SYNTH`, default 1. Add `kappa` (float) from
  `FB_KAPPA`, default `kTemperatureScale`.
- Mirror struct:
  `struct HypothesisParams { uint32_t width, height; float t; uint32_t compose; float s0; float invTemperature; float truncation2; float radius; uint32_t hold; uint32_t useBilateral; uint32_t useTemporal; uint32_t fusion; float noiseVar; };`.
  The last four fields are used by later steps. In Step 1, set `useBilateral = 0`, `useTemporal = 0`,
  `fusion = 1`, `noiseVar = noiseVar_`.
- Parameter values:
  - `invTemperature = 1.0f / (2.0f * kappa * noiseVar_)`;
  - `truncation2 = kTruncationSigmas * kTruncationSigmas * noiseVar_`;
  - `radius = kHypothesisRadius`;
  - `compose = tuning_.compose`;
  - `s0 = tuning_.s0`.
- In `encodeWarps`: if `tuning_.synth == 0`, dispatch `make_middle` exactly as today. Otherwise dispatch
  `synthesize_hypotheses`: grid width×height, group 16×16, with these buffers:

  | Index | Buffer |
  |---|---|
  | 0 | `frameA_` |
  | 1 | `frameB_` |
  | 2 | `flowF_[0]` |
  | 3 | `flowG_[0]` |
  | 4 | `errorForward_` |
  | 5 | `errorBackward_` |
  | 6 | `lumaA_[0]` |
  | 7 | `lumaB_[0]` |
  | 8 | `outputs_[slot][index]` |
  | 9 | `HypothesisParams` (setBytes) |
  | 10 | `flowF_[0]` (placeholder for flowM, Step 2) |
  | 11 | `flowF_[0]` (placeholder for prevBackward, Step 4) |

**Metal.** Add these helpers and the kernel:

```metal
struct HypothesisParams { uint width; uint height; float t; uint compose; float s0; float invTemperature;
                          float truncation2; float radius; uint hold; uint useBilateral; uint useTemporal;
                          uint fusion; float noiseVar; };

constant uint kMaxHypotheses = 18;

// Truncated bilateral SSD over a 5-point cross (centre, +-1 in x, +-1 in y), mean of the 5 terms.
inline float bilateralCost(device const float* la, device const float* lb, float2 pA, float2 pB,
                           uint w, uint h, float trunc2) {
    const float2 o[5] = {float2(0,0), float2(1,0), float2(-1,0), float2(0,1), float2(0,-1)};
    float s = 0.0f;
    for (int k = 0; k < 5; k++) {
        const float d = sampleLinear(la, pA + o[k], w, h) - sampleLinear(lb, pB + o[k], w, h);
        s += min(d * d, trunc2);
    }
    return s * 0.2f;
}

// Two-sided fusion of one hypothesis (identical to make_middle's fusion==1 path when p.fusion == 1).
inline float3 fusedColour(device const uchar4* a, device const uchar4* b, device const float* eF,
                          device const float* eG, float2 pA, float2 pB, constant HypothesisParams& p) {
    const float3 cA = sampleRGB(a, pA, p.width, p.height);
    const float3 cB = sampleRGB(b, pB, p.width, p.height);
    const float errA = sampleLinear(eF, pA, p.width, p.height);
    const float errB = sampleLinear(eG, pB, p.width, p.height);
    float wA, wB;
    if (p.fusion == 2) {                       // Step 5 only
        const float n2 = 0.5f * p.noiseVar;
        wA = 1.0f / (n2 + p.t * p.t * errA);
        wB = 1.0f / (n2 + (1.0f - p.t) * (1.0f - p.t) * errB);
    } else {
        wA = (1.0f - p.t) / (p.s0 + errA);
        wB = p.t / (p.s0 + errB);
    }
    return (wA * cA + wB * cB) / (wA + wB);
}

// Hypothesis k for output pixel x. Returns false when hypothesis k is disabled.
// posA/posB: the composed source points of the baseline (as make_middle computes them).
inline bool hypothesis(uint k, float2 x, uint i, float2 posA, float2 posB,
                       device const float2* F, device const float2* G, device const float2* M,
                       device const float2* P, constant HypothesisParams& p,
                       thread float2& pA, thread float2& pB) {
    const float t = p.t, s = 1.0f - p.t, R = p.radius;
    const float2 d[4] = {float2(R, 0), float2(-R, 0), float2(0, R), float2(0, -R)};
    if (k == 0) { pA = posA; pB = posB; return true; }                                   // baseline pair
    if (k == 1) { const float2 v = sampleLinear(F, posA, p.width, p.height); pA = x - t * v; pB = x + s * v; return true; }
    if (k == 2) { const float2 g = sampleLinear(G, posB, p.width, p.height); pA = x + t * g; pB = x - s * g; return true; }
    if (k <= 6) { const float2 v = sampleLinear(F, posA + d[k - 3], p.width, p.height); pA = x - t * v; pB = x + s * v; return true; }
    if (k <= 10) { const float2 g = sampleLinear(G, posB + d[k - 7], p.width, p.height); pA = x + t * g; pB = x - s * g; return true; }
    if (k == 11) { pA = x; pB = x; return true; }                                          // zero vector
    if (k <= 16) {                                                                        // Step 2
        if (p.useBilateral == 0) return false;
        const float2 v = (k == 12) ? M[i] : sampleLinear(M, x + d[k - 13], p.width, p.height);
        pA = x - t * v; pB = x + s * v; return true;
    }
    if (k == 17) {                                                                        // Step 4
        if (p.useTemporal == 0) return false;
        // Constant acceleration: D(q) = t (F - Gp)/2 + t^2 (F + Gp)/2 at q; solve x = q + D(q) by fixed point.
        float2 f = F[i], g = P[i];
        float2 q = x - (0.5f * t * (f - g) + 0.5f * t * t * (f + g));
        for (uint c = 1; c < p.compose; ++c) {
            f = sampleLinear(F, q, p.width, p.height); g = sampleLinear(P, q, p.width, p.height);
            q = x - (0.5f * t * (f - g) + 0.5f * t * t * (f + g));
        }
        pA = q; pB = q + sampleLinear(F, q, p.width, p.height); return true;
    }
    return false;
}

inline void composedSources(float2 x, uint i, device const float2* F, device const float2* G,
                            constant HypothesisParams& p, thread float2& posA, thread float2& posB) {
    posA = x - p.t * F[i];
    for (uint c = 1; c < p.compose; ++c) posA = x - p.t * sampleLinear(F, posA, p.width, p.height);
    posB = x - (1.0f - p.t) * G[i];
    for (uint c = 1; c < p.compose; ++c) posB = x - (1.0f - p.t) * sampleLinear(G, posB, p.width, p.height);
}

kernel void synthesize_hypotheses(device const uchar4* a [[buffer(0)]], device const uchar4* b [[buffer(1)]],
                                  device const float2* F [[buffer(2)]], device const float2* G [[buffer(3)]],
                                  device const float* eF [[buffer(4)]], device const float* eG [[buffer(5)]],
                                  device const float* la [[buffer(6)]], device const float* lb [[buffer(7)]],
                                  device uchar4* out [[buffer(8)]], constant HypothesisParams& p [[buffer(9)]],
                                  device const float2* M [[buffer(10)]], device const float2* P [[buffer(11)]],
                                  uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.width || gid.y >= p.height) return;
    const uint i = gid.y * p.width + gid.x;
    float3 colour;
    if (p.hold != 0) {
        colour = p.t < 0.5f ? float3(a[i].rgb) : float3(b[i].rgb);
    } else {
        const float2 x = float2(gid);
        float2 posA, posB;
        composedSources(x, i, F, G, p, posA, posB);
        // Online soft-min (numerically stable): weights exp(-(C_k - C_min) * invTemperature).
        float cmin = INFINITY, sumW = 0.0f;
        float3 sumC = float3(0.0f);
        for (uint k = 0; k < kMaxHypotheses; ++k) {
            float2 pA, pB;
            if (!hypothesis(k, x, i, posA, posB, F, G, M, P, p, pA, pB)) continue;
            const float c = bilateralCost(la, lb, pA, pB, p.width, p.height, p.truncation2);
            const float3 col = fusedColour(a, b, eF, eG, pA, pB, p);
            if (c < cmin) {
                const float scale = (cmin == INFINITY) ? 0.0f : exp(-(cmin - c) * p.invTemperature);
                sumW *= scale; sumC *= scale; cmin = c;
            }
            const float w = exp(-(c - cmin) * p.invTemperature);
            sumW += w; sumC += w * col;
        }
        colour = sumC / sumW;
    }
    out[i] = uchar4(uchar(clamp(round(colour.r), 0.0f, 255.0f)), uchar(clamp(round(colour.g), 0.0f, 255.0f)),
                    uchar(clamp(round(colour.b), 0.0f, 255.0f)), 255);
}
```

**Self-check required in review:** with `FB_KAPPA` → 0⁺, the weights collapse to the minimum-cost hypothesis.
Run once with `FB_KAPPA=1e-6` on one 720p clip and report the score. It is only a sanity check: it must run and
give a finite PSNR.

**Cost.** 12 hypotheses × (10 bilinear luma + 2 RGB + 2 error + up to 1 flow sample) ≈ 180 bilinear samples per
pixel per inserted frame. That is roughly 2 to 3 times `make_middle`. No new buffers.

**Expected.** +0.2 to +0.5 dB on father and son and on the throw-in; ±0.05 on the 1440p and 4K clips. Mean +0.1
to +0.2. Time +10 to 25% (*inferred*).

**Falsified if:** the six-clip mean gain is < +0.02 dB, or the 1440p or 4K clips lose > 0.1 dB. The second
outcome would mean the soft weights blur certain regions, so T is too high. In that case run `FB_KAPPA=0.5` once
before rejecting.

**Depends on:** Step 0 and Step 0b.

### Step 2: Intermediate-anchored (bilateral) flow, refined by symmetric Lucas–Kanade

**Hypothesis.** Refining the best hypothesis by minimising the synthesis residual A(x−tv) − B(x+(1−t)v) on the
output grid gives a fold-free, more accurate vector at each output pixel. It also gives a new hypothesis whose
errors are less correlated with the source-anchored ones.

**Sources:** Alvarez et al. 2007 (symmetric flow); Choi et al. 2007 (bilateral motion estimation for
interpolation); Lucas and Kanade 1981 and Bouguet 2000 (windowed LK); Baker et al. 2011 (interpolation-error
evaluation).

**Host.**

- New buffer `flowM_ = make(pixels_ * sizeof(float) * 2)`.
- `ClassicalTuning` gains `bilateral` (env `FB_BILATERAL`, default 1) and `bilateralIters` (env `FB_BLITERS`,
  default 2).
- New struct `struct BilateralParams { uint32_t width, height; float t; float robustInvScale; };`. Use
  `robustInvScale = 0` until Step 3.
- In `encodeWarps`, for each inserted index with `synth == 1 && bilateral == 1 && !hold`, dispatch in this
  order:

  1. `select_hypothesis`, with these buffers:

     | Index | Buffer |
     |---|---|
     | 0–7 | as in Step 1 |
     | 8 | `flowM_` (the output) |
     | 9 | `HypothesisParams`, with `useBilateral = 0` |
     | 10 | `flowF_[0]` (placeholder, never read) |
     | 11 | as in `synthesize_hypotheses` |

     Never bind `flowM_` at index 10 in this kernel.
  2. Repeat `bilateralIters` times:
     - `bilateral_products`, with buffers:

       | Index | Buffer |
       |---|---|
       | 0 | `lumaA_[0]` |
       | 1 | `lumaB_[0]` |
       | 2 | `gradA_[0]` |
       | 3 | `gradB_[0]` |
       | 4 | `flowM_` |
       | 5 | `products_[0]` |
       | 6 | `productsY_[0]` |
       | 7 | `BilateralParams` |

     - `box_filter` horizontal: in `products_[0]`/`productsY_[0]`, out `scratch_[0]`/`scratchY_[0]`, with
       `BoxParams{width, height, kLkRadius, 0}`.
     - `box_filter` vertical: in `scratch_`, out `products_`, with `vertical = 1`.
     - `lk_solve` on (`products_[0]`, `productsY_[0]`, `flowM_`, `ImageParams{width, height}`). This is the
       existing kernel, unchanged.
  3. `synthesize_hypotheses` with buffer 10 = `flowM_` and `useBilateral = 1`.

- When `bilateral == 0` or `hold`: skip steps 1–2 and dispatch `synthesize_hypotheses` with `useBilateral = 0`.

**Metal.**

```metal
struct BilateralParams { uint width; uint height; float t; float robustInvScale; };

// Writes the vector v = pB - pA of the minimum-cost hypothesis (ties: lowest k). Hold pairs write 0.
kernel void select_hypothesis(device const uchar4* a [[buffer(0)]], device const uchar4* b [[buffer(1)]],
                              device const float2* F [[buffer(2)]], device const float2* G [[buffer(3)]],
                              device const float* eF [[buffer(4)]], device const float* eG [[buffer(5)]],
                              device const float* la [[buffer(6)]], device const float* lb [[buffer(7)]],
                              device float2* M [[buffer(8)]], constant HypothesisParams& p [[buffer(9)]],
                              device const float2* unusedM [[buffer(10)]], device const float2* P [[buffer(11)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.width || gid.y >= p.height) return;
    const uint i = gid.y * p.width + gid.x;
    if (p.hold != 0) { M[i] = float2(0.0f); return; }
    const float2 x = float2(gid);
    float2 posA, posB;
    composedSources(x, i, F, G, p, posA, posB);
    // Initialised from hypothesis 0 (always enabled), not INFINITY: fast-math may assume no infinities.
    float2 pA, pB;
    hypothesis(0, x, i, posA, posB, F, G, unusedM, P, p, pA, pB);
    float best = bilateralCost(la, lb, pA, pB, p.width, p.height, p.truncation2);
    float2 v = pB - pA;
    for (uint k = 1; k < kMaxHypotheses; ++k) {
        if (!hypothesis(k, x, i, posA, posB, F, G, unusedM, P, p, pA, pB)) continue;
        const float c = bilateralCost(la, lb, pA, pB, p.width, p.height, p.truncation2);
        if (c < best) { best = c; v = pB - pA; }
    }
    M[i] = v;
}

// Symmetric LK term at the output grid: J = t gradA(pA) + (1-t) gradB(pB), e = LA(pA) - LB(pB).
// Same storage layout as lk_products, so box_filter and lk_solve are reused unchanged.
kernel void bilateral_products(device const float* la [[buffer(0)]], device const float* lb [[buffer(1)]],
                               device const float2* gradA [[buffer(2)]], device const float2* gradB [[buffer(3)]],
                               device const float2* M [[buffer(4)]], device float4* products [[buffer(5)]],
                               device float* productsY [[buffer(6)]], constant BilateralParams& p [[buffer(7)]],
                               uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.width || gid.y >= p.height) return;
    const uint i = gid.y * p.width + gid.x;
    const float2 x = float2(gid), v = M[i];
    const float2 pA = x - p.t * v, pB = x + (1.0f - p.t) * v;
    const float e = sampleLinear(la, pA, p.width, p.height) - sampleLinear(lb, pB, p.width, p.height);
    const float2 g = p.t * sampleLinear(gradA, pA, p.width, p.height) + (1.0f - p.t) * sampleLinear(gradB, pB, p.width, p.height);
    const float w = 1.0f / (1.0f + e * e * p.robustInvScale);     // = 1 until Step 3
    products[i] = w * float4(g.x * g.x, g.x * g.y, g.y * g.y, g.x * e);
    productsY[i] = w * g.y * e;
}
```

**Sign check** (the reviewer verifies this): `lk_solve` computes du = M⁻¹·(Σ gₓe, Σ g_y e) and adds it to v.
From §1.4, J·du = e with e = L_A(pA) − L_B(pB). Same convention.

**Note on `gradA_`/`gradB_` at `encodeWarps` time:** they belong to `frameA_`/`frameB_` respectively, because
the swap happens after the warps.

**Cost.** Selection ≈ 12 cost evaluations (≈ 120 bilinear luma samples per pixel). Two LK iterations ≈ 2 × (4
bilinear + 2 box passes + 1 solve). Five more hypotheses in the synthesis. Memory +8 bytes per pixel (66 MB at
4K).

**Expected.** +0.2 to +0.6 dB on the three gap clips, about 0 on 1440p and 4K. Time +20 to 40% on top of Step 1
(*inferred*).

**Falsified if:** the mean gain is < +0.02 dB with `FB_BILATERAL=1` against `0`. Before rejecting, run once with
`FB_BLITERS=4`. If that is also < +0.02, reject: the intermediate anchoring adds nothing beyond the hypothesis
set.

**Depends on:** Step 1 (hypothesis machinery and `select_hypothesis`'s use of it).

**Result: rejected.**
- Six-clip mean 32.347, −0.048 dB against Step 1; the throw-in lost 0.13 dB.
- The `FB_BLITERS=4` fallback scored 32.343.
- The code was reverted to 0df9e60. `flowM_`, `select_hypothesis`, `bilateral_products` and `BilateralParams` do
  not exist, and `useBilateral` stays 0.

**Diagnosis.** Refining the single lowest-cost vector against the two-frame matching residual hurts where that
residual is lowest on the wrong match, at occlusions and under motion blur. This is the known failure of
bilateral motion estimation, which Choi et al. 2007 needed adaptive overlapped compensation to contain. Step 1
gained by averaging hypotheses, not by sharpening vectors.

### Step 3: Robust (IRLS, Lorentzian) weighting in the source-anchored Lucas–Kanade solver (revised after Step 2)

**Hypothesis.** Least squares over a 9×9 window averages two motions at the boundaries of moving bodies. A
redescending Lorentzian weight on the brightness residual lets the window follow its dominant motion, which
sharpens the flow at motion edges, where the error maps concentrate.

**Sources:** Black and Anandan 1996; Holland and Welsch 1977 (IRLS); Huber 1981.

**Host.**

- `ClassicalTuning` gains `robust` (env `FB_ROBUST`, default 1).
- Add `float prevNoiseVar_ = 16.0f;` to the engine.
  - In `encodeAnalysis`, use `robustInvScale = robust ? 1.0f / (2.0f * prevNoiseVar_) : 0.0f` for every
    `lk_products` dispatch. This must be the previous pair's estimate, because the current one is not known
    until the analysis has run.
  - In `advance()`, after computing `noiseVar_` (Step 1), set `prevNoiseVar_ = noiseVar_` **after** the warps
    are submitted.
- `start()` leaves `prevNoiseVar_` at 16.0f for the first pair.
- Analysis only. Step 2 was rejected, so there is no `bilateral_products` and no `BilateralParams`. Do not add
  them.

**Metal.** `lk_products` gains `constant float& robustInvScale [[buffer(8)]]`. After computing `e`, set
`const float w = 1.0f / (1.0f + e * e * robustInvScale);` and multiply both stored products by `w`:
`products[i] = w * float4(...)` and `productsY[i] = w * g.y * e`. `refineLevel` passes the value with `setBytes`
at index 8, for both directions and every level.

**Acceptance.**
- With `FB_ROBUST=0`, `robustInvScale = 0`, so `w = 1` exactly. The six-clip framemd5s must then be identical to
  commit 0df9e60.
- Measure `FB_ROBUST=1` against `0` under the common adoption rule.

**Cost.** Negligible: one multiply-add per pixel per pass.

**Expected.** +0.03 to +0.15 dB (*inferred*).

**Falsified if:** the mean gain is < +0.02 dB.

**Depends on:** Step 1 (for `noiseVar_`).

### Step 4: Constant-acceleration (quadratic) trajectory hypothesis from the previous pair

**Hypothesis.** Hand, arm and ball motions accelerate within a 2-frame gap. A quadratic trajectory fitted
through three frames (I_{k−1}, I_k, I_{k+1}) gives a hypothesis whose errors are largely independent of the
current pair's estimation errors. That is the temporal candidate of de Haan et al. 1993, with second-order
kinematics.

**Sources:** de Haan et al. 1993 (temporal candidates); the kinematics derivation is in §1.4. Xu et al. 2019 use
the same parameterisation inside a learned system, and only the closed-form kinematics are used here.

**Host.**

- New buffer `prevBackward_ = make(pixels_ * sizeof(float) * 2)`.
- Add `bool hasPrevFlow_ = false;`.
- `ClassicalTuning` gains `temporal` (env `FB_TEMPORAL`, default 1).
- In `advance()`, after the warps are submitted and before the swaps:
  - `std::swap(flowG_[0], prevBackward_);`
  - `hasPrevFlow_ = !hold;`

  This is safe: the next analysis overwrites `flowG_[0]` entirely, through `upsample_flow` and `blocks_to_flow`
  on all pixels.
- Synthesis only (revised after Step 2 was rejected). There is no `select_hypothesis` and no `flowM_`.
- Bind `prevBackward_` at buffer 11 of `synthesize_hypotheses`.
- Buffer 10 stays the `flowF_[0]` placeholder, and `useBilateral` stays 0.
- `useTemporal = (temporal && hasPrevFlow_ && !hold) ? 1 : 0`.
- `start()` sets `hasPrevFlow_ = false`.
- A hold pair sets `hasPrevFlow_ = false` through `hasPrevFlow_ = !hold` above, so the pair after a scene cut
  never uses a flow from across the cut.

**Metal.** Already in `hypothesis()` at k = 17. No other change.

**Acceptance.** With `FB_TEMPORAL=0`, the six-clip framemd5s must be identical to the previous adopted commit.

**Check in review:** at the first pair, and at the pair after a scene-cut hold, the hypothesis is disabled.

**Cost.** One hypothesis (~15 samples). Memory +66 MB at 4K.

**Expected.** +0.03 to +0.2 dB, mostly on the throw-in (*inferred*).

**Falsified if:** the mean gain is < +0.02 dB.

**Depends on:** Step 1.

### Step 5: First-order variance model for the two-sided fusion

**Hypothesis.** The linear heuristic 1/(s0 + ‖c‖ + |r|) mis-weights the two sides:

- In flat regions, a flow error costs nothing, so both sides should be averaged, which halves the sensor noise.
- In textured regions, the same flow error costs ‖∇L‖·‖δ‖.

Taylor-propagated variances and best-linear-unbiased weights fix both cases. This is the log's open idea, "weights
from the forward–backward disagreement itself".

**Sources:** Gauss–Markov / BLUE (Kay 1993, ch. 6); first-order error propagation; forward–backward checks
(Sundaram et al. 2010; Herbst et al. 2009).

**Host.**

- `ClassicalTuning::fusion` default becomes 2 (env `FB_FUSION`; 1 = previous behaviour).
- When `fusion == 2`, pass the source gradient to `flow_consistency`:
  - `gradA_[0]` for the forward call;
  - `gradB_[0]` for the backward call.

  Both use buffer 7, and a `uint mode` at buffer 8 (2 = variance, otherwise the old output).
- `HypothesisParams.fusion = tuning_.fusion`; `noiseVar = noiseVar_`.
- The host passes `mode = (tuning_.synth == 1 && tuning_.fusion == 2) ? 2 : 1` to `flow_consistency`. That way
  `make_middle` (used only when `FB_SYNTH=0`) always receives the old error units.
- When `synth == 1` and `fusion == 2`, pass `fusion = 2` to `synthesize_hypotheses` and `select_hypothesis`.
  Otherwise pass 1. `make_middle` itself is not changed.

**Metal.** In `flow_consistency`, add `device const float2* sourceGradient [[buffer(7)]]` and
`constant uint& mode [[buffer(8)]]`:

```metal
const float2 c = v + back;
const float r = photometricWeight * (source[i] - matched);
if (mode == 2) {
    const float2 g = sourceGradient[i];
    error[i] = 0.5f * dot(g, g) * dot(c, c) + r * r;      // colour variance per unit time^2 (luma levels^2)
} else {
    error[i] = length(c) + photometricWeight * fabs(source[i] - matched);
}
```

`fusedColour` already contains the `fusion == 2` branch. When `mode != 2`, the host passes `gradA_[0]` anyway, so
the binding is always valid.

**Cost.** Negligible.

**Expected.** +0.02 to +0.1 dB; the sign is uncertain on the 1440p and 4K clips (*inferred*).

**Falsified if:** the mean gain is < +0.02 dB, or any clip regresses > 0.1 dB.

**Depends on:** Step 1.

### Step 6: Calibrate the posterior temperature κ

**Hypothesis.** N_eff = 1 is a conservative guess. The MMSE-optimal softness lies between κ = 0.5 and κ = 2,
which corresponds to an effective sample count between 2 and 0.5.

**Change.** None in code. Run the six-clip set at `FB_KAPPA=0.5` and at `FB_KAPPA=2` against the adopted
`κ = 1`.

**Decision rule.**

- If one setting passes the adoption rule, change the default constant `kTemperatureScale` to it.
- If both pass, take the one with the higher mean.
- If neither passes, keep 1.

No further values are tried, so there is no fine search on the tuning set.

**Sources:** Kay 1993 (posterior mean); Simoncelli et al. 1991.

**Depends on:** all adopted steps.

---------------------------------------------------------------------------------------------------------------

## 5. Final gate

After the last step, on the final binary, check:

1. Six-clip lossless mean, and per clip against `benchmarks/ensemble_reference_sixclip.json`: report whether the
   targets are met (mean ≥ 32.858; every clip ≥ ensemble − 0.10 dB).
2. Football held-out, lossless (`--set football`): every clip ≥ the Step 0b football baseline − 0.05 dB. That is
   about the run-to-run noise. The method is deterministic, so any difference is a real change.
   - If it fails, revert adopted steps in reverse order (6, 5, 4, ...) one at a time until it passes.
   - Record each revert.
3. Wall time per clip ≤ 2× the Step 0b time. `FB_PROFILE=1` engine buffers on the 4K clip < 1500 MB.
4. A >4K smoke run (5120×2880, 10 frames, from §3) completes, and its output has 19 frames.
5. `benchmarks/classical_research.md` holds one row per step: hypothesis, switch, six-clip per-clip table, mean,
   delta, times, decision.
6. `README.md` and `sdk/README.md` "Classical pipeline" sections describe the adopted pipeline and its constants.

---------------------------------------------------------------------------------------------------------------

## 6. Questions the team will need answered (decisions)

**Q1. Is a step measured against the original baseline or the previous adopted state?**
Against the previous adopted state, with the same binary and the step's switch at 0. Also report the
cumulative difference against 32.287.

**Q2. What exactly is the adoption rule?**
All of the following:

- mean gain ≥ +0.02 dB;
- no clip below −0.10 dB;
- time ≤ 2× the Step 0b time per clip;
- 4K engine buffers < 1500 MB.

There is no discretion. This is stricter than "< 0.02 with a regression above 0.1": either failure rejects.

**Q3. A step fails. Do we try other parameter values?**
Only the single fallback named in that step: Step 1 `FB_KAPPA=0.5`, Step 2 `FB_BLITERS=4`. Nothing else.

**Q4. How is wall time measured?**
The `classical_eval.py` per-clip seconds (lossless FFV1 path), one job at a time, on an idle machine. When a run
is within 10% of a limit, repeat it twice and use the median of three.

**Q5. Do the football clips get re-measured after each step?**
Yes, report-only. They never choose a value. The binding check is the final gate.

**Q6. Should LICENSE change, now that AMT (non-commercial) is gone?**
No. Licensing is the owner's decision, not part of this science work. Only NOTICE.md changes.

**Q7. Keep `--classical`?**
Yes, as an accepted no-op, so scripts and habits keep working. Every other removed flag fails with "unknown
option".

**Q8. Raise the 6-level pyramid cap for frames above 4K?**
No. It would change the 1080p to 4K behaviour (more levels) and needs its own hypothesis. Above 4K the method
works functionally (verified by the smoke run). Its search range stays ±256 px, which is enough for the targets
in this plan.

**Q9. `inserts > 1`?**
Every new kernel takes t and runs per inserted frame. The bilateral refinement (Step 2) runs once per t. Not
measured in this plan; the six-clip set uses 1.

**Q10. Where do the frozen ensemble numbers live?**
In `benchmarks/ensemble_reference_sixclip.json` and in the research log table. They are data, not a method.

**Q11. Metal struct alignment.**
`HypothesisParams` has 13 four-byte fields and `BilateralParams` has 4, so there is no padding issue. The
mirror structs must use `uint32_t` and `float` in the same order. The reviewer checks with
`static_assert(sizeof(HypothesisParams) == 52)` and `static_assert(sizeof(BilateralParams) == 16)` in
`frame_booster.mm`.

**Q12. Does `kMaxHypotheses = 18` risk register spills?**
The kernel keeps no per-hypothesis arrays: the soft-min runs online. If the 4K time exceeds the budget, report
it; do not restructure without a review.

**Q13. Can Python scripts be added?**
Only throwaway measurement scripts under the scratchpad. The repository changes are the C++/Metal code, the
benchmark scripts listed in §3, and the markdown.

---------------------------------------------------------------------------------------------------------------

## 7. References

DOIs marked ✓ were checked in this session. The others are as recorded in the literature; verify before
external citation.

- S. Baker, D. Scharstein, J. P. Lewis, S. Roth, M. J. Black, R. Szeliski. A database and evaluation
  methodology for optical flow. IJCV 92(1):1–31, 2011. doi:10.1007/s11263-010-0390-2
- L. Alvarez, R. Deriche, T. Papadopoulo, J. Sánchez. Symmetrical dense optical flow estimation with occlusions
  detection. IJCV 75(3):371–385, 2007. doi:10.1007/s11263-007-0041-4
- C. Barnes, E. Shechtman, A. Finkelstein, D. B. Goldman. PatchMatch: a randomized correspondence algorithm for
  structural image editing. ACM TOG (SIGGRAPH) 28(3), 2009. doi:10.1145/1531326.1531330
- M. J. Black, P. Anandan. The robust estimation of multiple motions: parametric and piecewise-smooth flow
  fields. CVIU 63(1):75–104, 1996. doi:10.1006/cviu.1996.0006
- A. Blake, A. Zisserman. Visual Reconstruction. MIT Press, 1987.
- J.-Y. Bouguet. Pyramidal implementation of the Lucas–Kanade feature tracker. Intel Corporation, 2000.
- A. Buades, B. Coll, J.-M. Morel. A non-local algorithm for image denoising. CVPR 2005.
  doi:10.1109/CVPR.2005.38
- B.-D. Choi, J.-W. Han, C.-S. Kim, S.-J. Ko. Motion-compensated frame interpolation using bilateral motion
  estimation and adaptive overlapped block motion compensation. IEEE TCSVT 17(4):407–416, 2007.
  doi:10.1109/TCSVT.2007.893835 ✓
- G. Dane, T. Q. Nguyen. Optimal temporal interpolation filter for motion-compensated frame rate up conversion.
  IEEE TIP 15(4):978–991, 2006. doi:10.1109/TIP.2005.863947 ✓
- G. de Haan, P. W. A. C. Biezen, H. Huijgen, O. A. Ojo. True-motion estimation with 3-D recursive search block
  matching. IEEE TCSVT 3(5):368–379, 1993. doi:10.1109/76.246088 ✓
- B. Girod. Efficiency analysis of multihypothesis motion-compensated prediction for video coding. IEEE TIP
  9(2):173–183, 2000. doi:10.1109/83.821595 ✓
- A. Herbst, S. Seitz, S. Baker. Occlusion reasoning for temporal interpolation using optical flow. Microsoft
  Research Tech. Rep. MSR-TR-2009-2014, 2009.
- P. W. Holland, R. E. Welsch. Robust regression using iteratively reweighted least-squares. Commun. Statist.
  6(9):813–827, 1977.
- P. J. Huber. Robust Statistics. Wiley, 1981.
- S. M. Kay. Fundamentals of Statistical Signal Processing: Estimation Theory. Prentice Hall, 1993.
- B. D. Lucas, T. Kanade. An iterative image registration technique with an application to stereo vision. IJCAI
  1981.
- M. T. Orchard, G. J. Sullivan. Overlapped block motion compensation: an estimation-theoretic approach. IEEE
  TIP 3(5):693–699, 1994. doi:10.1109/83.334974 (single-source check)
- E. P. Simoncelli, E. H. Adelson, D. J. Heeger. Probability distributions of optical flow. CVPR 1991.
  doi:10.1109/CVPR.1991.139707
- N. Sundaram, T. Brox, K. Keutzer. Dense point trajectories by GPU-accelerated large displacement optical flow.
  ECCV 2010. doi:10.1007/978-3-642-15549-9_32
- X. Xu, L. Siyao, W. Sun, Q. Yin, M.-H. Yang. Quadratic video interpolation. NeurIPS 2019. arXiv:1911.00627.
  Cited only for the trajectory parameterisation; its learned components are not used.
