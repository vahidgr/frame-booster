// The HEVC quantisation constraint. See constraint.h and SPEC.md section 2.
#include "constraint.h"

#include <algorithm>
#include <utility>
#include <cmath>
#include <limits>

#include "hevc_transform.h"

namespace tgv {
namespace {

// The coding-info grids index 4x4 blocks; the pre-LF planes are full resolution.
inline size_t bs_index(const FramePacket &pk, int x, int y)
{
    return static_cast<size_t>(y >> 2) * pk.bs_w + (x >> 2);
}

int qp_at(const FramePacket &pk, int x, int y)
{
    return pk.qp[static_cast<size_t>(y >> pk.log2_min_cb) * pk.min_cb_w + (x >> pk.log2_min_cb)];
}

// Transform blocks from the 4x4 grid: raster scan, each uncovered cell starts a block of its recorded size.
void enumerate_blocks(const FramePacket &pk, std::vector<TransformBlock> &out)
{
    const int cells_w = pk.width >> 2, cells_h = pk.height >> 2;
    std::vector<uint8_t> covered(static_cast<size_t>(pk.bs_w) * pk.bs_h, 0);
    for (int y4 = 0; y4 < cells_h; y4++)
        for (int x4 = 0; x4 < cells_w; x4++) {
            const size_t cell = static_cast<size_t>(y4) * pk.bs_w + x4;
            if (covered[cell])
                continue;
            const int log2 = pk.tu_log2[cell];
            const int n = 1 << log2;
            const int x0 = x4 * 4, y0 = y4 * 4;
            covered[cell] = 1;
            if (log2 < 2 || log2 > 6 || (x0 % n) || (y0 % n))
                continue;  // malformed: left without a category
            for (int by = 0; by < n / 4; by++)
                for (int bx = 0; bx < n / 4; bx++)
                    if (y4 + by < cells_h && x4 + bx < cells_w)
                        covered[static_cast<size_t>(y4 + by) * pk.bs_w + (x4 + bx)] = 1;
            TransformBlock b;
            b.x0 = x0;
            b.y0 = y0;
            b.log2 = log2;
            b.qp = qp_at(pk, x0, y0);
            b.cbf = pk.cbf[cell] != 0;
            b.intra = pk.pred_flag[static_cast<size_t>(y0 >> 2) * pk.min_pu_w + (x0 >> 2)] == 0;
            b.dst = b.intra && n == 4;
            b.coded = (pk.flags[cell] & 2) != 0;  // bit 1: the coding unit has a coded residual
            out.push_back(b);
        }
}

// Scan order of an S x S array (S = 1, 2, 4, 8): type 0 up-right diagonal, 1 horizontal, 2 vertical (6.5.3 to 6.5.5).
std::vector<std::pair<int, int>> scan_order(int s, int type)
{
    std::vector<std::pair<int, int>> out;
    if (type == 1) {
        for (int y = 0; y < s; y++)
            for (int x = 0; x < s; x++)
                out.emplace_back(x, y);
    } else if (type == 2) {
        for (int x = 0; x < s; x++)
            for (int y = 0; y < s; y++)
                out.emplace_back(x, y);
    } else {
        for (int d = 0; d < 2 * s - 1; d++)
            for (int y = d; y >= 0; y--) {
                const int x = d - y;
                if (x < s && y < s)
                    out.emplace_back(x, y);
            }
    }
    return out;
}

// Applies the group rules of SPEC.md section 1 to one category-H block: per 4x4 coefficient group, in scan order,
// the decoded first and last nonzero positions; unflagged groups get candidate zeros after the last nonzero whose
// span would reach 4 (box widened to (1 + 1/256) Delta).
void apply_group_rules(const FramePacket &pk, const TransformBlock &b, const std::vector<float> &delta_of, ConstraintModel &m,
                       float eps)
{
    const int N = 1 << b.log2;
    const int S = N / 4;
    const int type = static_cast<int>((pk.flags[bs_index(pk, b.x0, b.y0)] >> 2) & 3);  // bits 2-3: scan order
    const auto cgs = scan_order(S, type);
    const auto inner = scan_order(4, type);
    for (const auto &cg : cgs) {
        const int cgx = cg.first * 4, cgy = cg.second * 4;
        const bool flagged = (pk.flags[bs_index(pk, b.x0 + cgx, b.y0 + cgy)] & 1) != 0 && pk.sign_hiding;
        int first = -1, last = -1;
        for (int p = 0; p < 16; p++) {
            const size_t i = static_cast<size_t>(b.y0 + cgy + inner[p].second) * pk.width + (b.x0 + cgx + inner[p].first);
            if (pk.level[i] != 0) {
                if (first < 0)
                    first = p;
                last = p;
            }
        }
        if (first < 0)
            continue;  // no nonzero: nothing modelled beyond the zero boxes
        if (flagged) {
            for (int p = 0; p < 16; p++) {
                const size_t i = static_cast<size_t>(b.y0 + cgy + inner[p].second) * pk.width + (b.x0 + cgx + inner[p].first);
                m.mg[i] = 1;
            }
            continue;
        }
        // Unflagged: candidate zeros after the last nonzero, such that the span would reach 4 (SBH_THRESHOLD). The
        // rule applies only when sign data hiding is on for the picture.
        if (!pk.sign_hiding)
            continue;
        bool any_cand = false;
        for (int q = last + 1; q < 16; q++) {
            if (q - first < 4)
                continue;
            const size_t i = static_cast<size_t>(b.y0 + cgy + inner[q].second) * pk.width + (b.x0 + cgx + inner[q].first);
            const float delta = delta_of[i];
            m.cand[i] = 1;
            m.lo[i] = -(1.0f + 1.0f / 256.0f) * delta - eps;
            m.hi[i] = (1.0f + 1.0f / 256.0f) * delta + eps;
            any_cand = true;
        }
        if (any_cand) {
            for (int p = 0; p < 16; p++) {
                const size_t i = static_cast<size_t>(b.y0 + cgy + inner[p].second) * pk.width + (b.x0 + cgx + inner[p].first);
                m.mg[i] = 1;
            }
        }
    }
}

// Dead-zone interval [lo, hi] of one coefficient (SPEC.md section 1), widened for sign-hidden groups and by eps.
void coefficient_box(int level, float delta, float f, bool sign_hidden, float eps, float &lo, float &hi)
{
    if (level > 0) {
        lo = (level - f) * delta;
        hi = (level + 1 - f) * delta;
    } else if (level < 0) {
        lo = (level - 1 + f) * delta;
        hi = (level + f) * delta;
    } else {
        lo = -(1 - f) * delta;
        hi = (1 - f) * delta;
    }
    if (sign_hidden) {
        lo -= delta;
        hi += delta;
    }
    lo -= eps;
    hi += eps;
}

// Forward transform of the block (float model): C = M X M^T with X the N x N block of v.
void forward(const std::vector<float> &m, int n, const std::vector<float> &x, std::vector<float> &c, std::vector<float> &tmp)
{
    tmp.assign(static_cast<size_t>(n) * n, 0.0f);
    c.assign(static_cast<size_t>(n) * n, 0.0f);
    for (int k = 0; k < n; k++)                       // tmp = M X
        for (int j = 0; j < n; j++) {
            float acc = 0.0f;
            for (int i = 0; i < n; i++)
                acc += m[k * n + i] * x[i * n + j];
            tmp[k * n + j] = acc;
        }
    for (int k = 0; k < n; k++)                       // c = tmp M^T
        for (int l = 0; l < n; l++) {
            float acc = 0.0f;
            for (int j = 0; j < n; j++)
                acc += tmp[k * n + j] * m[l * n + j];
            c[k * n + l] = acc;
        }
}

// Inverse: X = M^T C M.
void inverse(const std::vector<float> &m, int n, const std::vector<float> &c, std::vector<float> &x, std::vector<float> &tmp)
{
    tmp.assign(static_cast<size_t>(n) * n, 0.0f);
    x.assign(static_cast<size_t>(n) * n, 0.0f);
    for (int i = 0; i < n; i++)                       // tmp = M^T C
        for (int l = 0; l < n; l++) {
            float acc = 0.0f;
            for (int k = 0; k < n; k++)
                acc += m[k * n + i] * c[k * n + l];
            tmp[i * n + l] = acc;
        }
    for (int i = 0; i < n; i++)                       // x = tmp M
        for (int j = 0; j < n; j++) {
            float acc = 0.0f;
            for (int l = 0; l < n; l++)
                acc += tmp[i * n + l] * m[l * n + j];
            x[i * n + j] = acc;
        }
}

}  // namespace

float quant_step(int qp, int bit_depth)
{
    static const float level_scale[6] = {40, 45, 51, 57, 64, 72};
    const int qp_prime = qp + 6 * (bit_depth - 8);
    return level_scale[qp_prime % 6] * std::ldexp(1.0f, qp_prime / 6) / 64.0f;
}

ConstraintModel build_model(const FramePacket &pk, float eps)
{
    ConstraintModel m;
    m.width = pk.width;
    m.height = pk.height;
    m.bit_depth = pk.bit_depth;
    m.f = (pk.slice_intra ? 171.0f : 85.0f) / 512.0f;
    const size_t n = static_cast<size_t>(pk.width) * pk.height;
    m.p.resize(n);
    for (size_t i = 0; i < n; i++)
        m.p[i] = static_cast<float>(pk.y_pre[i]) - static_cast<float>(pk.resid[i]);
    m.lo.assign(n, -std::numeric_limits<float>::infinity());
    m.hi.assign(n, std::numeric_limits<float>::infinity());
    m.delta_map.assign(n, 0.0f);
    m.mg.assign(n, 0);
    m.cand.assign(n, 0);

    enumerate_blocks(pk, m.blocks);
    const int maxv = (1 << pk.bit_depth) - 1;
    for (TransformBlock &b : m.blocks) {
        const int N = 1 << b.log2;
        // Samples at the range limits may be clipped by the decoder: such blocks are not modelled.
        bool clipped = false;
        for (int v = 0; v < N && !clipped; v++)
            for (int u = 0; u < N && !clipped; u++) {
                const int s = pk.y_pre[static_cast<size_t>(b.y0 + v) * pk.width + (b.x0 + u)];
                clipped = s == 0 || s == maxv;
            }
        const bool certain = b.coded;
        if (!certain || clipped) {
            b.category = Category::S;
            continue;
        }
        if (b.cbf || b.intra) {
            b.category = Category::H;
        } else {
            b.category = Category::S;
            continue;
        }
        const float delta = quant_step(b.qp, pk.bit_depth);
        for (int v = 0; v < N; v++)
            for (int u = 0; u < N; u++) {
                const size_t i = static_cast<size_t>(b.y0 + v) * pk.width + (b.x0 + u);
                const bool sign_hidden = (pk.flags[bs_index(pk, b.x0 + u, b.y0 + v)] & 1) != 0;
                float lo, hi;
                coefficient_box(pk.level[i], delta, m.f, sign_hidden && pk.sign_hiding, eps, lo, hi);
                m.lo[i] = lo;
                m.hi[i] = hi;
                m.delta_map[i] = delta;
            }
        apply_group_rules(pk, b, m.delta_map, m, eps);
    }
    return m;
}

void project(const ConstraintModel &m, const std::vector<float> &u, std::vector<float> &out)
{
    out = u;
    for (const TransformBlock &b : m.blocks) {
        if (b.category != Category::H)
            continue;
        const int N = 1 << b.log2;
        const bool dst = b.dst;
        const std::vector<float> M = analysis_matrix(N, dst);
        std::vector<float> x(static_cast<size_t>(N) * N), c, tmp, xr;
        for (int v = 0; v < N; v++)
            for (int k = 0; k < N; k++) {
                const size_t i = static_cast<size_t>(b.y0 + v) * m.width + (b.x0 + k);
                x[v * N + k] = u[i] - m.p[i];
            }
        forward(M, N, x, c, tmp);
        for (int v = 0; v < N; v++)
            for (int k = 0; k < N; k++) {
                const size_t i = static_cast<size_t>(b.y0 + v) * m.width + (b.x0 + k);
                c[v * N + k] = std::min(std::max(c[v * N + k], m.lo[i]), m.hi[i]);
            }
        inverse(M, N, c, xr, tmp);
        for (int v = 0; v < N; v++)
            for (int k = 0; k < N; k++) {
                const size_t i = static_cast<size_t>(b.y0 + v) * m.width + (b.x0 + k);
                out[i] = m.p[i] + xr[v * N + k];
            }
    }
}

}  // namespace tgv
