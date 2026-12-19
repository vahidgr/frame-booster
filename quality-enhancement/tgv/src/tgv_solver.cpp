#include "tgv_solver.h"

#include <algorithm>
#include <cmath>

namespace tgv {

namespace {

inline size_t at(int x, int y, int w) { return static_cast<size_t>(y) * w + x; }

// Adjoint of the forward difference along the axis selected by along_x, zero at the boundary as in grad:
// out[i] = p[i-1] (i >= 1) - p[i] (i <= n-2).
void adj_fwd(const float *p, int w, int h, bool along_x, float *out)
{
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++) {
            const int n = along_x ? w : h;
            const int i = along_x ? x : y;
            float v = 0.0f;
            if (i >= 1)
                v += p[along_x ? at(x - 1, y, w) : at(x, y - 1, w)];
            if (i <= n - 2)
                v -= p[at(x, y, w)];
            out[at(x, y, w)] = v;
        }
}

// Adjoint of the backward difference along one axis (d f)[i] = f[i] - f[i-1], zero at the first sample:
// out[i] = f[i] (i >= 1) - f[i+1] (i <= n-2).
void adj_bwd(const float *f, int w, int h, bool along_x, float *out)
{
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++) {
            const int n = along_x ? w : h;
            const int i = along_x ? x : y;
            float v = 0.0f;
            if (i >= 1)
                v += f[at(x, y, w)];
            if (i <= n - 2)
                v -= f[along_x ? at(x + 1, y, w) : at(x, y + 1, w)];
            out[at(x, y, w)] = v;
        }
}

}  // namespace

void grad(const float *u, int w, int h, float *gx, float *gy)
{
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++) {
            gx[at(x, y, w)] = (x + 1 < w) ? u[at(x + 1, y, w)] - u[at(x, y, w)] : 0.0f;
            gy[at(x, y, w)] = (y + 1 < h) ? u[at(x, y + 1, w)] - u[at(x, y, w)] : 0.0f;
        }
}

void grad_adjoint(const float *px, const float *py, int w, int h, float *out)
{
    const size_t n = static_cast<size_t>(w) * h;
    std::vector<float> ty(n);
    adj_fwd(px, w, h, true, out);
    adj_fwd(py, w, h, false, ty.data());
    for (size_t i = 0; i < n; i++)
        out[i] += ty[i];
}

void sym(const float *wx, const float *wy, int w, int h, float *e11, float *e22, float *e12)
{
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++) {
            const size_t i = at(x, y, w);
            e11[i] = (x >= 1) ? wx[i] - wx[at(x - 1, y, w)] : 0.0f;
            e22[i] = (y >= 1) ? wy[i] - wy[at(x, y - 1, w)] : 0.0f;
            const float dy_wx = (y >= 1) ? wx[i] - wx[at(x, y - 1, w)] : 0.0f;
            const float dx_wy = (x >= 1) ? wy[i] - wy[at(x - 1, y, w)] : 0.0f;
            e12[i] = 0.5f * (dy_wx + dx_wy);
        }
}

void sym_adjoint(const float *q11, const float *q22, const float *q12, int w, int h, float *ox, float *oy)
{
    // Frobenius: <sym w, Q>_F = sum e11 Q11 + e22 Q22 + 2 e12 Q12 with 2 e12 = d-y wx + d-x wy, so
    //   ox = (d-x)* Q11 + (d-y)* Q12,   oy = (d-y)* Q22 + (d-x)* Q12.
    const size_t n = static_cast<size_t>(w) * h;
    std::vector<float> a(n), b(n);
    adj_bwd(q11, w, h, true, ox);
    adj_bwd(q12, w, h, false, a.data());
    for (size_t i = 0; i < n; i++)
        ox[i] += a[i];
    adj_bwd(q22, w, h, false, oy);
    adj_bwd(q12, w, h, true, b.data());
    for (size_t i = 0; i < n; i++)
        oy[i] += b[i];
}

TgvResult solve(std::vector<float> &u, int w, int h, const std::function<void(std::vector<float> &)> &project,
                const TgvParams &p)
{
    const size_t n = static_cast<size_t>(w) * h;
    std::vector<float> wx(n), wy(n), px(n, 0.0f), py(n, 0.0f), q11(n, 0.0f), q22(n, 0.0f), q12(n, 0.0f);
    grad(u.data(), w, h, wx.data(), wy.data());  // w0 = grad u0
    std::vector<float> ub = u, wbx = wx, wby = wy;  // extrapolated iterates (warm start)
    std::vector<float> gx(n), gy(n), e11(n), e22(n), e12(n), tmp(n), ex(n), ey(n);
    std::vector<float> unew(n), wxn(n), wyn(n);
    const int check = std::max(1, p.check_every);
    const float sigma = static_cast<float>(p.sigma), tau = static_cast<float>(p.tau);
    const float a1 = static_cast<float>(p.alpha1), a0 = static_cast<float>(p.alpha0);

    TgvResult res;
    for (int it = 1; it <= p.max_iterations; it++) {
        // dual p: p += sigma (grad ub - wb), projected onto the ball of radius alpha1
        grad(ub.data(), w, h, gx.data(), gy.data());
        for (size_t i = 0; i < n; i++) {
            px[i] += sigma * (gx[i] - wbx[i]);
            py[i] += sigma * (gy[i] - wby[i]);
            const float s = std::max(1.0f, std::sqrt(px[i] * px[i] + py[i] * py[i]) / a1);
            px[i] /= s;
            py[i] /= s;
        }
        // dual q: q += sigma sym wb, projected onto the Frobenius ball of radius alpha0
        sym(wbx.data(), wby.data(), w, h, e11.data(), e22.data(), e12.data());
        for (size_t i = 0; i < n; i++) {
            q11[i] += sigma * e11[i];
            q22[i] += sigma * e22[i];
            q12[i] += sigma * e12[i];
            const float norm = std::sqrt(q11[i] * q11[i] + q22[i] * q22[i] + 2.0f * q12[i] * q12[i]);
            const float s = std::max(1.0f, norm / a0);
            q11[i] /= s;
            q22[i] /= s;
            q12[i] /= s;
        }
        // primal u: u+ = P_Q(u + tau div p), div p = -grad_adjoint(p)
        grad_adjoint(px.data(), py.data(), w, h, tmp.data());
        for (size_t i = 0; i < n; i++)
            unew[i] = u[i] - tau * tmp[i];
        project(unew);
        // primal w: w+ = w + tau (p + div_sym q), div_sym q = -sym_adjoint(q)
        sym_adjoint(q11.data(), q22.data(), q12.data(), w, h, ex.data(), ey.data());
        for (size_t i = 0; i < n; i++) {
            wxn[i] = wx[i] + tau * (px[i] - ex[i]);
            wyn[i] = wy[i] + tau * (py[i] - ey[i]);
        }
        // extrapolation and bookkeeping
        double sq = 0.0;
        for (size_t i = 0; i < n; i++) {
            const double d = static_cast<double>(unew[i]) - u[i];
            sq += d * d;
            ub[i] = 2.0f * unew[i] - u[i];
            wbx[i] = 2.0f * wxn[i] - wx[i];
            wby[i] = 2.0f * wyn[i] - wy[i];
        }
        u.swap(unew);
        wx.swap(wxn);
        wy.swap(wyn);
        res.iterations = it;
        res.rms_change = std::sqrt(sq / static_cast<double>(n));
        if (it % check == 0 && res.rms_change < p.tol)
            break;
    }
    return res;
}

double k_norm_squared(int w, int h, int iterations, uint32_t seed)
{
    const size_t n = static_cast<size_t>(w) * h;
    std::vector<float> ux(n), wx(n), wy(n), gx(n), gy(n), e11(n), e22(n), e12(n), zx(n), zy(n), ex(n), ey(n), zu(n);
    uint32_t s = seed ? seed : 1u;
    auto rnd = [&s]() {
        s = s * 1664525u + 1013904223u;
        return static_cast<float>(s >> 8) / static_cast<float>(1u << 24) * 2.0f - 1.0f;
    };
    for (size_t i = 0; i < n; i++) {
        ux[i] = rnd();
        wx[i] = rnd();
        wy[i] = rnd();
    }
    double lambda = 0.0;
    for (int it = 0; it < iterations; it++) {
        // y = K x: p = grad u - w, Q = sym w (Frobenius)
        grad(ux.data(), w, h, gx.data(), gy.data());
        sym(wx.data(), wy.data(), w, h, e11.data(), e22.data(), e12.data());
        double kx2 = 0.0, x2 = 0.0;
        std::vector<float> pxv(n), pyv(n);
        for (size_t i = 0; i < n; i++) {
            pxv[i] = gx[i] - wx[i];
            pyv[i] = gy[i] - wy[i];
            kx2 += static_cast<double>(pxv[i]) * pxv[i] + static_cast<double>(pyv[i]) * pyv[i] +
                   static_cast<double>(e11[i]) * e11[i] + static_cast<double>(e22[i]) * e22[i] +
                   2.0 * static_cast<double>(e12[i]) * e12[i];
            x2 += static_cast<double>(ux[i]) * ux[i] + static_cast<double>(wx[i]) * wx[i] +
                  static_cast<double>(wy[i]) * wy[i];
        }
        lambda = kx2 / x2;
        // z = K^T y: (grad^T p, -p + sym^T Q)
        grad_adjoint(pxv.data(), pyv.data(), w, h, zu.data());
        sym_adjoint(e11.data(), e22.data(), e12.data(), w, h, ex.data(), ey.data());
        double z2 = 0.0;
        for (size_t i = 0; i < n; i++) {
            zx[i] = -pxv[i] + ex[i];
            zy[i] = -pyv[i] + ey[i];
            z2 += static_cast<double>(zu[i]) * zu[i] + static_cast<double>(zx[i]) * zx[i] +
                  static_cast<double>(zy[i]) * zy[i];
        }
        const double inv = 1.0 / std::sqrt(z2);
        for (size_t i = 0; i < n; i++) {
            ux[i] = static_cast<float>(zu[i] * inv);
            wx[i] = static_cast<float>(zx[i] * inv);
            wy[i] = static_cast<float>(zy[i] * inv);
        }
    }
    return lambda;
}

}  // namespace tgv
