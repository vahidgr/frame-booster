# Classical method: research log

> **ML-era record.** The measurements below were made before the `classical-only` branch (up to commit
> `eae3ce4`), when the SDK also had the learned (RIFE), hybrid and ensemble (RIFE + classical + AMT-S) methods.
> Those methods were removed; see `benchmarks/classical_theory.md`.

Measured with `benchmarks/classical_eval.py`: the six-clip set (three 720p Mixkit clips, one 1080p, one 1440p
derived from 4K, one 4K), lossless output (`--lossless`), RGB PSNR of the synthesised frames. Higher is better.
Each experiment changes one thing against the same baseline.

## Measurement finding

H.264 at the default CRF 18 adds error on top of the method. On the first 720p clip the classical method scores
41.75 dB lossless and 37.98 dB encoded, so the encoder costs about 3.8 dB there. Over the six clips it costs
0.85 dB on average. Earlier benchmark numbers include this loss; they are comparable with each other, not with
lossless numbers. From now on the classical research uses lossless output.

## Baseline

| Setting | Six-clip mean |
|---|---|
| Starting point, lossless | 32.243 dB |
| Defaults after this log: search radius 8, minimum pyramid side 16 | 32.287 dB |

## Existing knobs (lossless, one at a time)

| Knob | Values tried | Result |
|---|---|---|
| Composition steps (`FB_COMPOSE`) | 1, 2 (default), 3 | 1 step is equal on one clip, 3 is flat, see below |
| Fusion (`FB_FUSION`) | 0 (exponential weights), 1 (inverse variance, default) | 0 is worse on the encoded sweep (31.15 vs 31.40 dB); default kept |
| Error offset (`FB_S0`) | 2, 4 (default), 8 | flat (within 0.01 dB) |
| Photometric weight (`FB_PHOTO`) | 0, 1 (default), 2 | 0 is worse (-0.04 dB); 2 is flat |
| LK iterations (`FB_LKITERS`) | 1 (default), 2 | flat (+0.01 dB) |
| Search radius (`FB_RADIUS`) | 8, 12 (old default), 16 | 8 is best (+0.03 dB); 16 is worse |
| Minimum pyramid side (`FB_MINSIDE`) | 16, 32 (old default), 64 | 16 is best (+0.02 dB); 64 is worse |

The knob sweep above was first run through the encoder, and the lossless re-check kept the same ordering.

## New ideas

| Idea | Change | Six-clip result | Decision |
|---|---|---|---|
| Median filter on the finest flow (3x3) | Median per component before the consistency check and the warps | +0.002 dB | Rejected |
| Symmetrised flow | Each direction averaged with the other direction seen from its endpoint | -0.09 dB (encoded) | Rejected |
| Bicubic colour sampling in the warps | Catmull-Rom instead of bilinear | +0.04 dB, but one clip gains +0.65 dB and five lose 0.03 to 0.17 dB | Rejected: not consistent |
| Radius 8 and minimum side 16 together | Both knobs above | +0.044 dB; never worse on any clip (+0.21 dB on one) | Adopted as defaults |

## Flow quality versus synthesis

An offline check with OpenCV DIS flow (a stronger classical flow) and a numpy version of the same blend scored
35.6 dB on three 720p clips, against 34.2 dB for the SDK on the same clips (encoded). Imported into the SDK, the
same DIS flows give 34.19 dB, the SDK's own flow 34.16 dB. The flow is therefore not the limit at the current
synthesis. The offline gap was the encoder, not the synthesis: the SDK and the numpy version agree on the same
pair once the encoder loss is included.

## Multi-layer effect

The adopted settings also affect the layered methods (they use the classical layer):

| Method (six clips, lossless) | Before | After |
|---|---|---|
| Classical | 32.243 dB | 32.287 dB |
| Hybrid | 32.723 dB | 32.740 dB |
| Ensemble | 32.848 dB | 32.858 dB |

Run time at 1440p: 3.00 s before, 3.12 s after (within run-to-run noise).

## Harmonic occlusion fill (offline, first 24 pairs of one clip)

The learned path fills pixels where the two warps disagree with a Laplace solve. The same fill on the classical
synthesis (DIS flow, numpy blend) lowers the score: 43.26 dB without it, 43.14 dB with a 40-level threshold,
42.83 dB with 20. Rejected; not implemented in the SDK.

## Gap to the offline synthesis

The offline numpy synthesis (43.3 dB on the first pair) looked better than the SDK (39.3 dB) on the same flow.
The gap was the H.264 encoder: the encoded SDK output and the numpy output were compared on the same pair. Once
the output is lossless, the SDK and the numpy version agree; the synthesis is not the problem.

## Next ideas (not yet tried)

- Temporal prediction for the block search from the previous pair's flow (helps fast motion).
- 4x4 block search at the finest level.
- Occlusion-aware weights that use the forward-backward disagreement directly (not the warped error alone).

## Classical-only work (branch classical-only)

Frozen reference from the ML era (the ensemble column is the frozen ensemble result; the classical column is the
coordinator's re-measurement). Lossless, six-clip set, PSNR in dB.

| Clip | Classical | Ensemble | Ensemble minus classical |
|---|---|---|---|
| 720p aerial overhead court | 41.75 | 41.74 | -0.01 |
| 720p father and son | 35.56 | 37.20 | +1.64 |
| 720p throw-in | 29.95 | 32.11 | +2.16 |
| 1080p beach soccer | 25.01 | 25.68 | +0.67 |
| 1440p Hofer (from 4K) | 30.98 | 30.63 | -0.35 |
| 4K Hofer | 30.47 | 29.79 | -0.68 |
| **Mean** | **32.287** | **32.858** | **+0.571** |

### Step 0b baselines (commit de99aa1, lossless, single runs)

Six-clip set (`classical_eval.py --set six`):

| Clip | Size | Classical (dB) | Seconds | Ensemble (dB) | Classical minus ensemble (dB) |
|---|---|---|---|---|---|
| 720p aerial overhead court | 720p | 41.75 | 1.05 | 41.74 | +0.01 |
| 720p father and son | 720p | 35.56 | 1.11 | 37.20 | -1.64 |
| 720p throw-in | 720p | 29.95 | 0.86 | 32.11 | -2.16 |
| 1080p beach soccer | 1080p | 25.01 | 1.78 | 25.68 | -0.67 |
| 1440p Hofer (from 4K) | 1440p | 30.98 | 3.08 | 30.63 | +0.35 |
| 4K Hofer | 4K | 30.47 | 6.14 | 29.79 | +0.68 |
| **Mean** | | **32.287** | | **32.858** | **-0.571** |

Football held-out (`classical_eval.py --set football`):

| Clip | Size | Classical (dB) | Seconds |
|---|---|---|---|
| football_1080p_1920x1080_30fps | 1080p | 31.14 | 2.17 |
| football_1440p_2560x1440_30fps | 1440p | 39.31 | 3.96 |
| football_4k_3840x2160_30fps_upscaled | 4K | 39.75 | 7.75 |
| football_720p_1280x720_24fps | 720p | 25.10 | 1.00 |
| **Mean** | | **33.825** | |

Held-out: never used to choose a setting; final-gate floor = each clip − 0.05 dB.

Engine buffers (FB_PROFILE=1, MB = 1e6 bytes): 720p 109, 1440p 435, 4K 979 (gate: 4K < 1500).

Time budget per clip for every later step: 2.0 × the Seconds column above.

Later step results go under this heading.

### Step 1: posterior-mean synthesis (FB_SYNTH), adopted

Hypothesis: weighted average over 12 motion candidates (current prediction, forward and backward flow vectors,
4+4 neighbours at ±4 px, zero vector), weight exp(-cost/temperature), temperature from the finest-level block
error, kappa = 1. Switch: `FB_SYNTH` (default 1; 0 = make_middle), `FB_KAPPA` (default 1.0).

Six-clip lossless, default (FB_SYNTH=1):

| Clip | dB | Change vs Step 0b | Seconds | Time ratio |
|---|---|---|---|---|
| 720p aerial overhead court | 42.04 | +0.29 | 1.27 | 1.21 |
| 720p father and son | 35.78 | +0.22 | 1.31 | 1.18 |
| 720p throw-in | 30.01 | +0.06 | 1.04 | 1.21 |
| 1080p beach soccer | 25.02 | +0.01 | 2.16 | 1.21 |
| 1440p Hofer (from 4K) | 31.01 | +0.03 | 3.45 | 1.12 |
| 4K Hofer | 30.51 | +0.04 | 7.13 | 1.16 |
| **Mean** | **32.395** | **+0.108** | | max 1.21 |

Worst clip +0.01 dB (no regression). Time ratio is against the Step 0b Seconds column. 4K engine buffers: 979 MB
(gate 1500). Adopted under the Step 1 rule.

Fallback `FB_KAPPA=0.5`: mean 32.275 (not adopted; kappa = 1 stays). Sanity check `FB_KAPPA=1e-6` on 720p father
and son gives a finite 35.37 dB.

Football held-out, **REPORT-ONLY** (never used to choose; mean 33.877 vs 33.825):

| Clip | Step 0b (dB) | Step 1 (dB) | Change |
|---|---|---|---|
| football_1080p_1920x1080_30fps | 31.14 | 31.43 | +0.29 |
| football_1440p_2560x1440_30fps | 39.31 | 39.23 | -0.08 |
| football_4k_3840x2160_30fps_upscaled | 39.75 | 39.63 | -0.12 |
| football_720p_1280x720_24fps | 25.10 | 25.22 | +0.12 |
| **Mean** | **33.825** | **33.877** | **+0.052** |

Notes:
- FB_FUSION is ignored under FB_SYNTH=1 until Step 5.
- 1440p and 4K football lose 0.08-0.12 dB: watch in Steps 5-6.

### Step 2: anchored bilateral refinement (FB_BILATERAL), rejected

Hypothesis: refine the Step 1 best hypothesis by symmetric Lucas-Kanade on the output grid (anchored at x),
plus 5 candidates from that field. Switch: `FB_BILATERAL` (default 0), `FB_BLITERS` (default 2).

Six-clip lossless, FB_BILATERAL=1:

| Clip | dB | vs Step 1 | Seconds | Time ratio vs Step 1 |
|---|---|---|---|---|
| 720p aerial overhead court | 42.04 | 0.00 | 1.49 | 1.17 |
| 720p father and son | 35.77 | -0.01 | 1.49 | 1.14 |
| 720p throw-in | 29.88 | -0.13 | 1.20 | 1.15 |
| 1080p beach soccer | 24.88 | -0.14 | 2.88 | 1.33 |
| 1440p Hofer (from 4K) | 31.01 | 0.00 | 4.47 | 1.30 |
| 4K Hofer | 30.50 | -0.01 | 10.25 | 1.44 |
| **Mean** | **32.347** | **-0.048** | | |

Rejected: the mean gain is below +0.02 and the throw-in loses more than 0.10 dB.

Fallback `FB_BLITERS=4` (run once): mean 32.343 (-0.052). Also rejected.

Football, FB_BILATERAL=1, REPORT-ONLY: mean 33.778 vs Step 1 33.877 (-0.099).

4K engine buffers: 1045 MB with FB_BILATERAL=1 against 979 MB at Step 1 (+66 MB, gate 1500).

Code removed (not committed); kept in the notes of this log for the record only; the switch is not in the tree.

### Step 3: robust Lucas-Kanade weighting (FB_ROBUST), rejected

Hypothesis: a Lorentzian (IRLS) weight on the LK brightness residual lets the 9x9 window follow its dominant motion at
motion edges.

Six-clip lossless, FB_ROBUST=1:

| Clip | dB | vs Step 1 | Seconds | Time ratio vs Step 1 |
|---|---|---|---|---|
| 720p aerial overhead court | 42.09 | +0.05 | 1.38 | 1.09 |
| 720p father and son | 35.79 | +0.01 | 1.28 | 0.98 |
| 720p throw-in | 30.04 | +0.03 | 0.98 | 0.94 |
| 1080p beach soccer | 25.00 | -0.02 | 2.21 | 1.02 |
| 1440p Hofer (from 4K) | 30.99 | -0.02 | 3.16 | 0.92 |
| 4K Hofer | 30.51 | 0.00 | 7.19 | 1.01 |
| **Mean** | **32.403** | **+0.008** | | |

Rejected: the mean gain is below +0.02.

Football, FB_ROBUST=1, REPORT-ONLY: mean 33.828 vs Step 1 33.877 (-0.049).

4K engine buffers: 979 MB with FB_ROBUST=1 (gate 1500).

No fallback named for Step 3. Code removed (not committed).

### Step 4: constant-acceleration temporal hypothesis (FB_TEMPORAL), adopted

Hypothesis: a quadratic trajectory through the previous and current pairs gives one extra synthesis hypothesis (k = 17)
whose errors are largely independent of the current pair's estimation errors. It uses the previous pair's backward flow,
kept in `prevBackward_`, and is disabled on the first pair and after a scene cut.

Six-clip lossless, default (FB_TEMPORAL=1):

| Clip | dB | vs Step 1 | Seconds | Time ratio vs Step 1 |
|---|---|---|---|---|
| 720p aerial overhead court | 42.05 | +0.01 | 1.33 | 1.05 |
| 720p father and son | 35.91 | +0.13 | 1.30 | 0.99 |
| 720p throw-in | 30.27 | +0.26 | 0.97 | 0.93 |
| 1080p beach soccer | 25.08 | +0.06 | 2.31 | 1.07 |
| 1440p Hofer (from 4K) | 31.03 | +0.02 | 3.38 | 0.98 |
| 4K Hofer | 30.53 | +0.02 | 7.72 | 1.08 |
| **Mean** | **32.478** | **+0.083** | | |

Adopted: the mean gain is above +0.02, no clip loses, and the largest time ratio is 1.08. Default changed to FB_TEMPORAL=1.

4K engine buffers: 1045 MB (gate 1500). `prevBackward_` is always allocated, so FB_TEMPORAL=0 also reports 1045 MB.

Football, FB_TEMPORAL=1, REPORT-ONLY: mean 34.000 vs Step 1 33.877 (+0.123).

| Clip | dB | vs Step 1 |
|---|---|---|
| 720p | 25.49 | +0.27 |
| 1080p | 31.58 | +0.15 |
| 1440p | 39.26 | +0.03 |
| 4K | 39.67 | +0.04 |

Cumulative football, against Step 0b: 4K about -0.08 and 1440p about -0.05, against the per-clip floor of -0.05; decided at the final gate.

### Step 5: per-side variance weights (FB_FUSION=2), rejected

Hypothesis: first-order variances from the forward-backward disagreement give BLUE per-side weights, which should beat the linear heuristic.

Six-clip lossless, FB_FUSION=2 (default FB_FUSION=1 measured fresh at 32.478):

| Clip | dB | vs Step 4 | Seconds | Time ratio vs Step 4 |
|---|---|---|---|---|
| 720p aerial overhead court | 41.92 | -0.13 | 1.33 | 0.99 |
| 720p father and son | 35.81 | -0.10 | 1.24 | 0.97 |
| 720p throw-in | 30.20 | -0.07 | 1.03 | 1.07 |
| 1080p beach soccer | 25.05 | -0.03 | 2.33 | 1.10 |
| 1440p Hofer (from 4K) | 31.02 | -0.01 | 3.33 | 1.07 |
| 4K Hofer | 30.52 | -0.01 | 8.03 | 1.04 |
| **Mean** | **32.420** | **-0.058** | | |

Rejected: the mean is below +0.02 and the aerial clip loses more than 0.10 dB.

Football, FB_FUSION=2, REPORT-ONLY: mean 33.917 vs Step 4 34.000.

4K engine buffers: 1045 MB with FB_FUSION=2 (gate 1500), the same as the default.

Spec deviation: the variance could not go into `flow_consistency`. Any edit to that kernel's body changed the FB_FUSION=1 output through fast-math codegen, so the variance was in its own kernel. Code removed (not committed).

### Step 6: temperature kappa (FB_KAPPA), adopted at 2.0

Hypothesis: kappa scales the posterior temperature, so it sets how sharply the synthesis commits to the minimum-cost hypothesis. The spec allowed 0.5 and 2 only.

Six-clip lossless, default (FB_KAPPA=2):

| Clip | dB | vs Step 4 | Seconds | Time ratio vs Step 4 |
|---|---|---|---|---|
| 720p aerial overhead court | 42.06 | +0.01 | 1.27 | 0.95 |
| 720p father and son | 35.95 | +0.04 | 1.33 | 1.04 |
| 720p throw-in | 30.44 | +0.17 | 1.02 | 0.99 |
| 1080p beach soccer | 25.27 | +0.19 | 2.35 | 1.02 |
| 1440p Hofer (from 4K) | 31.05 | +0.02 | 3.10 | 0.92 |
| 4K Hofer | 30.55 | +0.02 | 7.73 | 1.00 |
| **Mean** | **32.553** | **+0.075** | | |

Adopted: the mean gain is above +0.02 and no clip loses. The largest time ratio is 1.04.

kappa 0.5 was lower (32.275 at FB_TEMPORAL=0, measured before Step 4). It was not re-run, so only the kappa=2 result is the adopted comparison.

4K engine buffers: 1045 MB (gate 1500), unchanged.

Football, FB_KAPPA=2, REPORT-ONLY: 1080p 31.72, 1440p 39.28, 4K 39.76, 720p 25.56; mean 34.08 vs 34.00 at Step 4. Every clip is up. Against the Step 0b floor (Step 0b football minus 0.05 dB: 1080p 31.09, 1440p 39.26, 4K 39.70, 720p 25.05): all four pass.

Default changed to FB_KAPPA=2.

### Summary: adopted and rejected steps

- Adopted: Step 1 (posterior-mean synthesis), Step 4 (temporal hypothesis), Step 6 (kappa = 2).
- Rejected: Step 2 (anchored bilateral), Step 3 (robust LK weights), Step 5 (per-side variance weights).

Final-gate state (commit 2433905):

| Check | Result |
|---|---|
| Six-clip mean | 32.553 dB (start 32.287, ensemble 32.858, remaining gap 0.305 dB) |
| Per-clip target: classical no more than 0.1 dB below the ensemble | met on 3 of 6 clips (aerial, 1440p, 4K) |
| Football floor (each clip vs Step 0b minus 0.05 dB) | passes on all four clips |
| 4K engine buffers | 1045 MB (gate 1500) |
| Per-clip time ratio vs Step 0b | 1.01 to 1.32 (gate 2.0) |
| 5120×2880 smoke test | passes (19 frames) |

Target not met: the mean is 0.305 dB below the ensemble. κ above 2 would be a new step with its own hypothesis.
