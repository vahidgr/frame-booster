#include "dither.h"

#include <algorithm>
#include <cmath>
#include <random>

namespace tgv {

namespace {

// Energy as the periodic convolution of the binary pattern with a Gaussian (exp(-(dx^2 + dy^2) / (2 sigma^2)),
// dx = min(d, n - d)). Kept incrementally: toggling a sample adds or removes its Gaussian over all positions.
struct Energy {
    int n;
    std::vector<double> g;  // g[dy * n + dx], offsets modulo n
    std::vector<double> e;  // current energy per position

    Energy(int size, double sigma) : n(size), g(static_cast<size_t>(size) * size), e(static_cast<size_t>(size) * size, 0.0)
    {
        for (int dy = 0; dy < n; dy++)
            for (int dx = 0; dx < n; dx++) {
                const double ax = std::min(dx, n - dx), ay = std::min(dy, n - dy);
                g[static_cast<size_t>(dy) * n + dx] = std::exp(-(ax * ax + ay * ay) / (2.0 * sigma * sigma));
            }
    }

    // Adds s * gaussian centred at sample p to every position.
    void add(int p, double s)
    {
        const int py = p / n, px = p % n;
        for (int y = 0; y < n; y++) {
            const int dy = (y - py + n) % n;
            for (int x = 0; x < n; x++) {
                const int dx = (x - px + n) % n;
                e[static_cast<size_t>(y) * n + x] += s * g[static_cast<size_t>(dy) * n + dx];
            }
        }
    }

    // Energy of a full pattern, computed directly once (initialisation).
    void rebuild(const std::vector<uint8_t> &b)
    {
        std::fill(e.begin(), e.end(), 0.0);
        for (int p = 0; p < n * n; p++)
            if (b[p])
                add(p, 1.0);
    }
};

}  // namespace

std::vector<float> void_and_cluster(int n, double sigma, uint32_t seed)
{
    const int N = n * n;
    Energy en(n, sigma);
    std::mt19937 rng(seed);
    std::vector<uint8_t> B(N, 0);
    {
        std::vector<int> perm(N);
        for (int i = 0; i < N; i++)
            perm[i] = i;
        std::shuffle(perm.begin(), perm.end(), rng);
        const int ones = static_cast<int>(std::lround(0.1 * N));
        for (int i = 0; i < ones; i++)
            B[perm[i]] = 1;
    }
    en.rebuild(B);

    // Phase 1: move the ones to a blue-noise pattern (swap the densest one with the emptiest zero).
    for (int it = 0; it < 10 * N; it++) {
        int c = -1;
        double best = -1e300;
        for (int p = 0; p < N; p++)
            if (B[p] && (c < 0 || en.e[p] > best)) {
                c = p;
                best = en.e[p];
            }
        B[c] = 0;
        en.add(c, -1.0);
        int v = -1;
        double low = 1e300;
        for (int p = 0; p < N; p++)
            if (!B[p] && (v < 0 || en.e[p] < low)) {
                v = p;
                low = en.e[p];
            }
        B[v] = 1;
        en.add(v, 1.0);
        if (v == c)
            break;
    }
    const std::vector<uint8_t> P0 = B;
    const int M = static_cast<int>(std::count(P0.begin(), P0.end(), uint8_t{1}));

    std::vector<int> rank(N, 0);
    // Phase 2: rank the ones by removing the densest one at a time (ranks M-1 down to 0).
    B = P0;
    en.rebuild(B);
    for (int k = M - 1; k >= 0; k--) {
        int c = -1;
        double best = -1e300;
        for (int p = 0; p < N; p++)
            if (B[p] && (c < 0 || en.e[p] > best)) {
                c = p;
                best = en.e[p];
            }
        rank[c] = k;
        B[c] = 0;
        en.add(c, -1.0);
    }
    // Phase 3: rank the zeros by adding the emptiest zero at a time (ranks M to N-1).
    B = P0;
    en.rebuild(B);
    for (int k = M; k < N; k++) {
        int v = -1;
        double low = 1e300;
        for (int p = 0; p < N; p++)
            if (!B[p] && (v < 0 || en.e[p] < low)) {
                v = p;
                low = en.e[p];
            }
        rank[v] = k;
        B[v] = 1;
        en.add(v, 1.0);
    }
    std::vector<float> t(N);
    for (int p = 0; p < N; p++)
        t[p] = static_cast<float>((rank[p] + 0.5) / N);
    return t;
}

const std::vector<float> &blue_noise_tile()
{
    static const std::vector<float> tile = void_and_cluster(64, 1.5, 12345u);
    return tile;
}

void dither_luma(const std::vector<float> &luma, int w, int h, int bit_depth, std::vector<uint16_t> &out)
{
    const std::vector<float> &t = blue_noise_tile();
    const float max_code = static_cast<float>((1 << bit_depth) - 1);
    out.resize(static_cast<size_t>(w) * h);
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++) {
            const float v = std::floor(luma[static_cast<size_t>(y) * w + x] + t[(y & 63) * 64 + (x & 63)]);
            out[static_cast<size_t>(y) * w + x] = static_cast<uint16_t>(std::min(std::max(v, 0.0f), max_code));
        }
}

}  // namespace tgv
