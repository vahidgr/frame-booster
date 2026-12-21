# Performance log

> **ML-era record.** The measurements below were made before the `classical-only` branch (up to commit
> `eae3ce4`), when the SDK also had the learned (RIFE), hybrid and ensemble (RIFE + classical + AMT-S) methods.
> Those methods were removed; see `benchmarks/classical_theory.md`.

Measured on the 4-second corpus clips (see `benchmarks/manifest.csv`), one run at a time. Peak memory is the
maximum resident set size reported by `/usr/bin/time -l`; the encoder runs as a child process and is included.

## Baseline (before this log)

| Size | Classical | Learned | Ensemble | Peak memory (classical / ensemble) |
|---|---|---|---|---|
| 720p | 1.15 s | 2.59 s | 4.90 s | 0.39 GB / 0.39 GB |
| 1080p | 2.33 s | 3.46 s | 5.69 s | 0.84 GB / 0.85 GB |
| 1440p | 3.15 s | 4.86 s | 8.41 s | 1.40 GB / 1.44 GB |
| 4K | 7.62 s | 9.96 s | 16.73 s | 3.16 GB / 2.77 GB |

## What dominates

- **Encoder memory and time at 4K.** Encoding four seconds of 4K with x264 at the default preset takes about
  7 s and peaks near 3.2 GB, on its own. The classical run at 4K is limited by the encoder: its GPU time is about
  3.6 s of a 7 s run. The CLI itself peaks near 1.2 GB at 4K.
- **Encoder settings (4K, four seconds, same CRF 18):**

  | Settings | Time | Peak memory | PSNR against the source |
  |---|---|---|---|
  | medium (default) | 7.1 s | 3.2 GB | 42.6 dB |
  | medium, rc-lookahead 10 | 7.5 s | 2.5 GB | 42.2 dB |
  | medium, rc-lookahead 20, threads 4 | 12.4 s | 1.75 GB | 42.5 dB |
  | medium, threads 2 | 16.3 s | 2.2 GB | — |
  | VideoToolbox H.264, 40 Mb/s | 2.8 s | 0.8 GB | 40.8 dB (at a similar file size) |
  | veryfast preset (1080p-class clip) | 24% faster | — | 2 dB lower against lossless |

  The default stays at medium: quality first. Memory-saving settings are available with
  `--encoder-params "rc-lookahead=20:threads=4"` and the other encoder flags.
- **Classical engine buffers.** At 4K the classical engine allocates about 1.09 GB of Metal buffers (most of the
  1.2 GB CLI peak).
- **Core ML at 4K.** The RIFE model takes about 190 ms per call and the AMT model about 190 ms, and both run
  on the GPU. Their full-resolution warps are needed by the networks, so the time is in the model.

## Experiments

| Change | Result |
|---|---|
| Write output through a CPU copy of each frame | no change in memory |
| Write output to a plain file instead of the encoder pipe | memory 1.21 GB instead of 3.17 GB, which shows the encoder process is the difference |
| Encoder with 2 threads | 2.2 GB, but 16 s instead of 7 s |
| VideoToolbox H.264 | fastest and leanest, but 1.8 dB lower at the same size, so not the default |

## Changes measured

| Change | Result |
|---|---|
| Refinement buffers shared across pyramid levels | classical engine buffers 1089 MB -> 979 MB at 4K; six-clip score unchanged (32.287 dB) |

## Default changed: memory first

The x264 default is now `rc-lookahead=20:threads=4` (decided by the maintainer). Measured with the final code:

| Run (4K) | Before (encoder defaults) | Now (memory default) |
|---|---|---|
| Ensemble | 16.0 s, 2.55 GB | 16.3 s, 1.96 GB |
| Classical | 7.2 s, 3.17 GB | 10.4 s, 1.82 GB |

The time cost falls almost entirely on classical, where the encoder is the bottleneck. The ensemble is limited by
the Core ML models, so it barely changes. 720p keeps AMT at flow scale 0.5 (quality first).

## Encoder: x265 is the default

Chosen by the maintainer. Rate-distortion against the source, same four-second clips, medium preset:

| Source | Encoder, CRF | File size | PSNR (dB) | SSIM |
|---|---|---|---|---|
| 4K | x264 18 (memory settings) | 15.7 MB | 42.49 | 0.9906 |
| 4K | x265 18 | 10.4 MB | 41.76 | 0.9887 |
| 4K | x264 20 | 10.2 MB | 41.31 | 0.9878 |
| 4K | x265 20 | 7.1 MB | 41.00 | 0.9871 |
| 4K | x264 22 | 6.8 MB | 40.33 | 0.9855 |
| 4K | x265 22 | 5.0 MB | 40.25 | 0.9855 |
| 720p | x264 18 | 1.36 MB | 43.27 | 0.9928 |
| 720p | x265 18 | 1.47 MB | 42.30 | 0.9912 |
| 720p | x264 20 | 1.07 MB | 41.65 | 0.9896 |
| 720p | x265 20 | 1.13 MB | 41.14 | 0.9886 |

At 4K, x265 gives about 0.5 dB more quality at the same size. At 720p on this short clip, x264 is better by about
0.5 dB at the same size. Memory and time at 4K (x265 settings, CRF 18):

| x265 settings | Time | Peak memory | PSNR |
|---|---|---|---|
| default | 12.0 s | 2.48 GB | 41.76 |
| frame-threads=2 | 12.4 s | 2.39 GB | 41.76 |
| rc-lookahead=10 | 11.2 s | 2.17 GB | 41.66 |
| rc-lookahead=10:frame-threads=2 (default now) | 12.0 s | 2.07 GB | 41.66 |

The default now uses `rc-lookahead=10:frame-threads=2` for x265 and `rc-lookahead=20:threads=4` for x264. MP4
output gets the `hvc1` tag. To use x264 again: `--encoder libx264`. The 4K ensemble with these defaults: 16.8 s,
1.96 GB.

## Next steps

- Half-precision flow storage (about 65 MB at 4K).
- Measure the ensemble with the encoder settings above.
