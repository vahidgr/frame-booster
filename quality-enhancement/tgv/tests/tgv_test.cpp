// Milestone 4 tests of the TGV2 solver (src/tgv_solver.cpp, SPEC.md section 2 and section 4):
//   T-adj-grad: <grad u, p> = <u, grad^T p>                     (relative error below 1e-5)
//   T-adj-sym : <sym w, Q>_F = <w, sym^T Q>                     (relative error below 1e-5)
//   T-norm    : ||K||^2 < 12 by power iteration                 (SPEC: about 11.36 on a 48 x 48 grid)
//   T-mean    : without a constraint the mean of u is preserved (the divergence has zero sum)
//   T-box     : with a box constraint the output lies in the box, and the solver moves u
// Exit status 0 when all checks pass.
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <functional>
#include <vector>

#include "../src/tgv_solver.h"

using namespace tgv;

namespace {

struct Rng {
    uint32_t s;
    float next() {
        s = s * 1664525u + 1013904223u;
        return static_cast<float>(s >> 8) / static_cast<float>(1u << 24) * 2.0f - 1.0f;
    }
};

double dot(const std::vector<float> &a, const std::vector<float> &b)
{
    double acc = 0.0;
    for (size_t i = 0; i < a.size(); i++)
        acc += static_cast<double>(a[i]) * b[i];
    return acc;
}

double rel(double a, double b)
{
    return std::fabs(a - b) / std::max(1.0, std::max(std::fabs(a), std::fabs(b)));
}

}  // namespace

int main()
{
    int failures = 0;
    const int W = 48, H = 48, N = W * H;
    Rng rng{12345u};

    // T-adj-grad
    {
        std::vector<float> u(N), px(N), py(N), gx(N), gy(N), adj(N);
        for (int i = 0; i < N; i++) {
            u[i] = rng.next();
            px[i] = rng.next();
            py[i] = rng.next();
        }
        grad(u.data(), W, H, gx.data(), gy.data());
        grad_adjoint(px.data(), py.data(), W, H, adj.data());
        const double lhs = dot(gx, px) + dot(gy, py);
        const double rhs = dot(u, adj);
        const double e = rel(lhs, rhs);
        const bool ok = e < 1e-5;
        std::printf("T-adj-grad <grad u,p>=%.6f <u,grad^T p>=%.6f rel %.2e %s\n", lhs, rhs, e, ok ? "PASS" : "FAIL");
        failures += !ok;
    }

    // T-adj-sym (Frobenius: off-diagonal counted twice)
    {
        std::vector<float> wx(N), wy(N), q11(N), q22(N), q12(N), e11(N), e22(N), e12(N), ox(N), oy(N);
        for (int i = 0; i < N; i++) {
            wx[i] = rng.next();
            wy[i] = rng.next();
            q11[i] = rng.next();
            q22[i] = rng.next();
            q12[i] = rng.next();
        }
        sym(wx.data(), wy.data(), W, H, e11.data(), e22.data(), e12.data());
        sym_adjoint(q11.data(), q22.data(), q12.data(), W, H, ox.data(), oy.data());
        const double lhs = dot(e11, q11) + dot(e22, q22) + 2.0 * dot(e12, q12);
        const double rhs = dot(wx, ox) + dot(wy, oy);
        const double e = rel(lhs, rhs);
        const bool ok = e < 1e-5;
        std::printf("T-adj-sym <sym w,Q>_F=%.6f <w,sym^T Q>=%.6f rel %.2e %s\n", lhs, rhs, e, ok ? "PASS" : "FAIL");
        failures += !ok;
    }

    // T-norm
    {
        const double k2 = k_norm_squared(W, H, 300, 7u);
        const bool ok = k2 < 12.0;
        std::printf("T-norm ||K||^2 = %.4f (SPEC: about 11.36; must be below 12) %s\n", k2, ok ? "PASS" : "FAIL");
        failures += !ok;
    }

    // T-mean: identity projection (no constraint); the sum of u is preserved by every primal step
    {
        std::vector<float> u(N);
        for (int i = 0; i < N; i++)
            u[i] = rng.next() + 0.5f * static_cast<float>(i % W) / W;
        double mean0 = 0.0;
        for (float v : u)
            mean0 += v;
        mean0 /= N;
        TgvParams p;
        p.max_iterations = 200;
        const TgvResult r = solve(u, W, H, [](std::vector<float> &) {}, p);
        double mean1 = 0.0;
        for (float v : u)
            mean1 += v;
        mean1 /= N;
        const bool ok = std::fabs(mean1 - mean0) < 1e-4;
        std::printf("T-mean mean before %.6f after %.6f iterations %d rms %.3e %s\n", mean0, mean1, r.iterations,
                    r.rms_change, ok ? "PASS" : "FAIL");
        failures += !ok;
    }

    // T-box: a box around a noisy ramp; the output must lie in the box, and the solver must change u
    {
        std::vector<float> center(N), u(N);
        const float radius = 0.5f;
        for (int i = 0; i < N; i++) {
            center[i] = 0.02f * static_cast<float>(i % W) + 0.3f * rng.next();
            u[i] = center[i] + 0.4f * rng.next();
        }
        auto project = [&](std::vector<float> &v) {
            for (int i = 0; i < N; i++) {
                const float lo = center[i] - radius, hi = center[i] + radius;
                if (v[i] < lo)
                    v[i] = lo;
                else if (v[i] > hi)
                    v[i] = hi;
            }
        };
        project(u);
        const std::vector<float> u0 = u;
        TgvParams p;
        const TgvResult r = solve(u, W, H, project, p);
        double maxviol = 0.0, moved = 0.0;
        for (int i = 0; i < N; i++) {
            const double d = std::fabs(static_cast<double>(u[i]) - center[i]);
            maxviol = std::max(maxviol, d - radius);
            moved += std::fabs(static_cast<double>(u[i]) - u0[i]);
        }
        const bool ok = maxviol <= 1e-6 && moved > 0.0;
        std::printf("T-box max violation %.3e, mean |change| %.4e, iterations %d rms %.3e %s\n", maxviol,
                    moved / N, r.iterations, r.rms_change, ok ? "PASS" : "FAIL");
        failures += !ok;
    }

    std::printf("tgv_test %s (%d failing checks)\n", failures ? "FAIL" : "PASS", failures);
    return failures ? 1 : 0;
}
