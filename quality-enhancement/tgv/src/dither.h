// Output dither (ROADMAPS section 9, step 6; SPEC.md section 3 item 6): a 64 x 64 void-and-cluster blue-noise threshold,
// +-0.5 LSB of the output bit depth, round down after adding the threshold, clamp to [0, 2^B - 1].
#pragma once

#include <cstdint>
#include <vector>

namespace tgv {

// Ulichney's void-and-cluster threshold of size n (n a power of two is not required), Gaussian energy with sigma,
// deterministic for a seed. Returns n * n thresholds (rank + 0.5) / (n * n), row-major.
std::vector<float> void_and_cluster(int n, double sigma, uint32_t seed);

// The 64 x 64 table used by the restoration, built once (the first call takes well under a second).
const std::vector<float> &blue_noise_tile();

// out[y * w + x] = clamp(floor(y[y * w + x] + t[y mod 64][x mod 64]), 0, max_code), y in codes.
void dither_luma(const std::vector<float> &luma, int w, int h, int bit_depth, std::vector<uint16_t> &out);

}  // namespace tgv
