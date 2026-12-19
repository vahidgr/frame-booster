#include "restore.h"

#include <algorithm>
#include <cmath>

#include "constraint.h"
#include "tgv_solver.h"

namespace tgv {

bool restore_luma(const DecodedPicture &pic, const RestoreOptions &opt, std::vector<float> &out, RestoreStats &st)
{
    const FramePacket &pk = pic.pk;
    const size_t n = static_cast<size_t>(pk.width) * pk.height;
    out.assign(pic.y_out.begin(), pic.y_out.end());  // float copy of the decoded luma
    st = RestoreStats{};
    if (!pk.has_resid || pic.y_out.size() != n)
        return false;

    const ConstraintModel m = build_model(pk, static_cast<float>(opt.eps));
    std::vector<float> deltas;
    for (const TransformBlock &b : m.blocks) {
        if (b.category == Category::H) {
            st.h_blocks++;
            deltas.push_back(m.delta_map[static_cast<size_t>(b.y0) * pk.width + b.x0]);
        } else if (b.category == Category::S) {
            st.s_blocks++;
        }
    }
    if (deltas.empty())
        return true;  // nothing to hold the solution to: no restoration
    std::nth_element(deltas.begin(), deltas.begin() + deltas.size() / 2, deltas.end());
    const double dmed = deltas[deltas.size() / 2];
    st.delta_median = dmed;

    // Warm start u0 = P_Q(y_out), in the scaled variable v = u / Delta_median.
    std::vector<float> y_out(n), u0;
    for (size_t i = 0; i < n; i++)
        y_out[i] = static_cast<float>(pic.y_out[i]);
    project(m, y_out, u0);
    std::vector<float> v(n);
    for (size_t i = 0; i < n; i++)
        v[i] = u0[i] / static_cast<float>(dmed);

    std::vector<float> codes, projected;
    const auto project_scaled = [&](std::vector<float> &vv) {
        codes.resize(n);
        for (size_t i = 0; i < n; i++)
            codes[i] = vv[i] * static_cast<float>(dmed);
        project(m, codes, projected);
        for (size_t i = 0; i < n; i++)
            vv[i] = projected[i] / static_cast<float>(dmed);
    };

    TgvParams params;
    params.max_iterations = opt.max_iterations;
    params.tol = 0.01 / dmed;  // 0.01 code per iteration, in the scaled units
    const TgvResult r = solve(v, pk.width, pk.height, project_scaled, params);
    st.iterations = r.iterations;
    st.rms_change = r.rms_change * dmed;
    st.solved = true;

    double acc = 0.0;
    for (size_t i = 0; i < n; i++) {
        out[i] = v[i] * static_cast<float>(dmed);
        acc += std::fabs(out[i] - static_cast<double>(pic.y_out[i]));
    }
    st.mean_abs_change = acc / static_cast<double>(n);
    return true;
}

}  // namespace tgv
