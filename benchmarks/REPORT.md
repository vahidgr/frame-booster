# Benchmark report: football corpus

> **ML-era record.** The measurements below were made before the `classical-only` branch (up to commit
> `eae3ce4`), when the SDK also had the learned (RIFE), hybrid and ensemble (RIFE + classical + AMT-S) methods.
> Those methods were removed; see `benchmarks/classical_theory.md`.

Protocol: the even frames of each clip are the input (half the frame rate); the interpolated frames are
scored against the original odd frames, RGB PSNR, higher is better. Each row of `results.csv` is one
method on one clip. Wall-clock time includes the process start-up and the model loads.

## Corpus

| Size | Clips | Native | Derived | Sources | Frame rates (source) |
|---|---|---|---|---|---|
| 720p | 60 | 60 | 0 | commons, mixkit | 24.0, 25.0, 30.0 |
| 1080p | 6 | 6 | 0 | commons | 25.0, 30.0 |
| 1440p | 3 | 0 | 3 | commons | 24.0, 30.0 |
| 4k | 3 | 3 | 0 | commons | 24.0, 30.0 |

## 720p

60 clips. Mean PSNR per method, with each method's wins and its difference to the default ensemble on the same clips.

| Method | Clips | Mean PSNR (dB) | Median | Std | Wins | Mean diff. to ensemble (dB) | 95% CI | Mean time (s) |
|---|---|---|---|---|---|---|---|---|
| classical | 60 | 33.23 | 34.09 | 4.77 | 10 | -0.98 | [-1.20, -0.76] | 1.3 |
| learned | 60 | 33.43 | 34.02 | 4.34 | 3 | -0.78 | [-0.99, -0.58] | 2.9 |
| hybrid | 60 | 33.81 | 34.73 | 4.45 | 2 | -0.40 | [-0.48, -0.32] | 3.4 |
| ensemble | 60 | 34.21 | 34.95 | 4.40 | 45 | — | — | 5.3 |

## 1080p

6 clips. Mean PSNR per method, with each method's wins and its difference to the default ensemble on the same clips.

| Method | Clips | Mean PSNR (dB) | Median | Std | Wins | Mean diff. to ensemble (dB) | 95% CI | Mean time (s) |
|---|---|---|---|---|---|---|---|---|
| classical | 6 | 26.60 | 27.28 | 6.42 | 1 | -0.51 | [-0.81, -0.17] | 3.8 |
| learned | 6 | 26.43 | 27.60 | 6.15 | 0 | -0.68 | [-0.93, -0.46] | 5.1 |
| hybrid | 6 | 26.96 | 27.90 | 6.18 | 0 | -0.16 | [-0.23, -0.07] | 6.2 |
| ensemble | 6 | 27.11 | 28.06 | 6.12 | 5 | — | — | 8.9 |

## 1440p

3 clips. Mean PSNR per method, with each method's wins and its difference to the default ensemble on the same clips.

| Method | Clips | Mean PSNR (dB) | Median | Std | Wins | Mean diff. to ensemble (dB) | 95% CI | Mean time (s) |
|---|---|---|---|---|---|---|---|---|
| classical | 3 | 36.06 | 35.66 | 4.54 | 2 | +0.20 | [-0.78, +1.07] | 4.7 |
| learned | 3 | 35.18 | 35.91 | 4.27 | 0 | -0.67 | [-0.76, -0.53] | 7.7 |
| hybrid | 3 | 35.83 | 36.26 | 4.24 | 0 | -0.03 | [-0.18, +0.05] | 11.3 |
| ensemble | 3 | 35.85 | 36.44 | 4.25 | 1 | — | — | 13.4 |

## 4k

3 clips. Mean PSNR per method, with each method's wins and its difference to the default ensemble on the same clips.

| Method | Clips | Mean PSNR (dB) | Median | Std | Wins | Mean diff. to ensemble (dB) | 95% CI | Mean time (s) |
|---|---|---|---|---|---|---|---|---|
| classical | 3 | 36.01 | 35.51 | 4.91 | 2 | +0.94 | [-0.49, +2.69] | 9.4 |
| learned | 3 | 34.62 | 35.08 | 4.79 | 0 | -0.45 | [-1.10, +0.67] | 14.0 |
| hybrid | 3 | 35.62 | 35.97 | 4.55 | 0 | +0.56 | [-0.03, +1.45] | 16.3 |
| ensemble | 3 | 35.07 | 36.00 | 4.11 | 1 | — | — | 23.5 |

## Method notes

- classical: Metal dense optical flow only. learned: RIFE v4 (half-resolution flow) only.
- hybrid: learned and classical averaged. ensemble: learned, classical and AMT-S averaged (the default).
- A method's 'Wins' counts the clips on which it scored highest among the four.
- 95% CI: bootstrap over clips of the mean paired difference to the ensemble (10,000 resamples).
- 1440p clips are downscaled from the 4K clips, so they share content with the 4K row.
- 4K clips from the same source match share a camera and a game, so they are not independent.
