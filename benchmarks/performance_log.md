# Performance log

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

## Next steps

- Half-precision flow storage (about 65 MB at 4K).
- Measure the ensemble with the encoder settings above.
