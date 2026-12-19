// HEVC integer transform, bit-exact. See hevc_transform.h.
#include "hevc_transform.h"

#include <array>
#include <cmath>
#include <cstdlib>
#include <vector>

namespace tgv {
namespace {

// The HEVC coefficient table: entry m is the integer value for cos(m pi / 64), m = 0..31.
constexpr std::array<int32_t, 32> kCoef = {
    64, 90, 90, 90, 89, 88, 87, 85, 83, 82, 80, 78, 75, 73, 70, 67,
    64, 61, 57, 54, 50, 46, 43, 38, 36, 31, 25, 22, 18, 13, 9, 4};

// The integer value for cos(m pi / 64) with the cosine's sign and symmetry, for any m >= 0.
int32_t cos_entry(int m)
{
    m %= 128;                 // cos has period 2 pi, i.e. 128 in these units
    if (m > 64)
        m = 128 - m;          // cos(2 pi - x) = cos(x)
    if (m == 0)
        return 64;            // DC
    if (m == 32)
        return 0;             // cos(pi / 2)
    if (m == 64)
        return -64;           // cos(pi): not reached for valid k < N, kept for completeness
    if (m < 32)
        return kCoef[m];
    return -kCoef[64 - m];    // 32 < m < 64: cos is negative
}

struct Matrices {
    std::vector<int32_t> dct[4];  // N = 4, 8, 16, 32
    std::array<int32_t, 16> dst4;
    Matrices()
    {
        const int sizes[4] = {4, 8, 16, 32};
        for (int s = 0; s < 4; s++) {
            const int n = sizes[s];
            dct[s].resize(n * n);
            const int scale = 32 / n;
            for (int k = 0; k < n; k++)
                for (int j = 0; j < n; j++)
                    dct[s][k * n + j] = cos_entry(k * (2 * j + 1) * scale);
        }
        static const int32_t d[16] = {29, 55, 74, 84, 74, 74, 0, -74, 84, -29, -74, 55, 55, -84, 74, -29};
        for (int i = 0; i < 16; i++)
            dst4[i] = d[i];
    }
};

const Matrices &matrices()
{
    static const Matrices m;
    return m;
}

int clip16(int64_t v)
{
    if (v < -32768)
        return -32768;
    if (v > 32767)
        return 32767;
    return static_cast<int>(v);
}

}  // namespace

const int32_t *dct_matrix(int n)
{
    switch (n) {
    case 4: return matrices().dct[0].data();
    case 8: return matrices().dct[1].data();
    case 16: return matrices().dct[2].data();
    case 32: return matrices().dct[3].data();
    default: return nullptr;
    }
}

const int32_t *dst_matrix4()
{
    return matrices().dst4.data();
}

int32_t scale_coefficient(int32_t level, int qp_prime, int log2n, int bit_depth)
{
    static const int64_t level_scale[6] = {40, 45, 51, 57, 64, 72};
    const int bd_shift = bit_depth + log2n + 10 - 15;  // 15: coefficient range without extended precision
    const int64_t scale = level_scale[qp_prime % 6] << (qp_prime / 6);
    const int64_t v = (static_cast<int64_t>(level) * 16 * scale + (int64_t{1} << (bd_shift - 1))) >> bd_shift;
    return clip16(v);
}

void inverse_transform(const int32_t *d, int n, bool dst, int bit_depth, int32_t *r)
{
    const int32_t *t = dst ? dst_matrix4() : dct_matrix(n);
    if (!t)
        return;
    int32_t g[32 * 32];
    // Stage 1: columns. e[x][y] = sum over vertical frequency k of T[k][y] * d[k][x]; g = clip((e + 64) >> 7).
    for (int x = 0; x < n; x++)
        for (int y = 0; y < n; y++) {
            int64_t e = 0;
            for (int k = 0; k < n; k++)
                e += static_cast<int64_t>(t[k * n + y]) * d[k * n + x];
            g[y * n + x] = clip16((e + 64) >> 7);
        }
    // Stage 2: rows. r[x][y] = sum over horizontal frequency k of T[k][x] * g[k][y]; then (r + round) >> (20 - bit_depth).
    const int bd_shift = 20 - bit_depth;
    const int64_t round = int64_t{1} << (bd_shift - 1);
    for (int y = 0; y < n; y++)
        for (int x = 0; x < n; x++) {
            int64_t acc = 0;
            for (int k = 0; k < n; k++)
                acc += static_cast<int64_t>(t[k * n + x]) * g[y * n + k];
            r[y * n + x] = static_cast<int32_t>((acc + round) >> bd_shift);
        }
}

std::vector<float> analysis_matrix(int n, bool dst)
{
    if (!dst && !dct_matrix(n))
        return {};  // unsupported size
    std::vector<float> m(dst ? 16 : static_cast<size_t>(n) * n);
    if (dst) {
        for (int i = 0; i < 16; i++)
            m[i] = static_cast<float>(dst_matrix4()[i]) / 128.0f;
        return m;
    }
    const double norm = 64.0 * std::sqrt(static_cast<double>(n));
    const int32_t *t = dct_matrix(n);
    for (int i = 0; i < n * n; i++)
        m[i] = static_cast<float>(t[i] / norm);
    return m;
}

}  // namespace tgv
