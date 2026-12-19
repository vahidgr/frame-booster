// Milestone 6, dither: the 64 x 64 void-and-cluster table is a permutation of its ranks (all thresholds distinct, in (0,1)),
// is deterministic, and the dither is unbiased on a ramp (the mean of the output equals the mean of the input).
#include <cmath>
#include <cstdio>
#include <set>
#include <vector>

#include "../src/dither.h"

using namespace tgv;

int main()
{
    const std::vector<float> &t = blue_noise_tile();
    std::set<float> distinct(t.begin(), t.end());
    bool in_range = true;
    for (float v : t)
        in_range = in_range && v > 0.0f && v < 1.0f;
    const std::vector<float> again = void_and_cluster(64, 1.5, 12345u);
    const bool deterministic = again == t;

    // a ramp of 10-bit codes with fractional parts: the output mean must match the input mean
    const int w = 256, h = 64;
    std::vector<float> ramp(static_cast<size_t>(w) * h);
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++)
            ramp[static_cast<size_t>(y) * w + x] = 100.0f + 0.37f * x + 0.25f * y;
    std::vector<uint16_t> out;
    dither_luma(ramp, w, h, 10, out);
    double mi = 0.0, mo = 0.0;
    for (size_t i = 0; i < ramp.size(); i++) {
        mi += ramp[i];
        mo += out[i];
    }
    mi /= ramp.size();
    mo /= ramp.size();
    const bool unbiased = std::fabs(mo - mi) < 0.05;

    const bool ok = distinct.size() == t.size() && in_range && deterministic && unbiased;
    std::printf("dither table=%zu distinct=%zu in_range=%d deterministic=%d ramp_mean_in=%.4f ramp_mean_out=%.4f %s\n",
                t.size(), distinct.size(), (int)in_range, (int)deterministic, mi, mo, ok ? "PASS" : "FAIL");
    return ok ? 0 : 1;
}
