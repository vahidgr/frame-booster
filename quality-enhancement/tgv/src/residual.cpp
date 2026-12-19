#include "residual.h"

#include <cstdint>
#include <vector>

#include "constraint.h"
#include "hevc_transform.h"

namespace tgv {

bool fill_residual(FramePacket &pk)
{
    const size_t n = static_cast<size_t>(pk.width) * pk.height;
    pk.resid.assign(n, 0);
    std::vector<TransformBlock> blocks;
    enumerate_blocks(pk, blocks);
    std::vector<int32_t> d, r;
    for (const TransformBlock &b : blocks) {
        if (!b.cbf || b.log2 < 2 || b.log2 > 5)  // uncoded blocks carry no residual; coded blocks are at most 32
            continue;
        const int N = 1 << b.log2;
        const int qp_prime = b.qp + 6 * (pk.bit_depth - 8);
        d.assign(static_cast<size_t>(N) * N, 0);
        r.assign(static_cast<size_t>(N) * N, 0);
        for (int v = 0; v < N; v++)
            for (int u = 0; u < N; u++) {
                const size_t i = static_cast<size_t>(b.y0 + v) * pk.width + (b.x0 + u);
                d[static_cast<size_t>(v) * N + u] = scale_coefficient(pk.level[i], qp_prime, b.log2, pk.bit_depth);
            }
        inverse_transform(d.data(), N, b.dst, pk.bit_depth, r.data());
        for (int v = 0; v < N; v++)
            for (int u = 0; u < N; u++) {
                const size_t i = static_cast<size_t>(b.y0 + v) * pk.width + (b.x0 + u);
                pk.resid[i] = static_cast<int16_t>(r[static_cast<size_t>(v) * N + u]);
            }
    }
    pk.has_resid = true;
    return true;
}

}  // namespace tgv
