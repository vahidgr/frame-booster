// TGV2 solver with a hard constraint (SPEC.md section 2, milestone 4): the discrete operators with their exact adjoints,
// the Chambolle-Pock iteration of min TGV2(u) subject to u in Q, and the operator norm ||K||^2 (test T-norm).
//
// Planes are row-major fp32 of width w and height h. Operators:
//   grad:   forward differences, zero at the last column/row (Neumann):   (Du)_x = u[x+1] - u[x]
//   sym:    backward differences, zero at the first column/row:           e11 = d-x wx, e22 = d-y wy,
//           e12 = (d-y wx + d-x wy) / 2 (symmetric tensor, stored as 3 planes)
//   The dual of the tensor q is measured with the Frobenius norm, |q|^2 = q11^2 + q22^2 + 2 q12^2; the adjoint
//   sym_adjoint is the exact adjoint of sym with that inner product (checked by test T-adj).
//   K = [grad, -I; 0, sym] acts on x = (u, w); K^T y = (grad_adjoint(p), -p + sym_adjoint(q)).
#pragma once

#include <cstdint>
#include <functional>
#include <vector>

namespace tgv {

// Forward differences, zero at the last column and row.
void grad(const float *u, int w, int h, float *gx, float *gy);

// Exact adjoint of grad: out = grad^T (px, py). The TGV divergence is div = -grad_adjoint.
void grad_adjoint(const float *px, const float *py, int w, int h, float *out);

// Symmetrised backward differences of the vector field (wx, wy), stored as the symmetric tensor (e11, e22, e12).
void sym(const float *wx, const float *wy, int w, int h, float *e11, float *e22, float *e12);

// Exact adjoint of sym with respect to the Frobenius inner product on the tensor and the plain inner product on w.
void sym_adjoint(const float *q11, const float *q22, const float *q12, int w, int h, float *ox, float *oy);

struct TgvParams {
    double alpha1 = 1.0;          // first-order weight (dual ball radius of p)
    double alpha0 = 2.0;          // second-order weight, beta = alpha0 / alpha1 (SPEC: 2, unverified, swept by T4)
    double tau = 0.28867513459481287;   // 1 / sqrt(12); tau = sigma so that tau * sigma * ||K||^2 < 1
    double sigma = 0.28867513459481287;
    int max_iterations = 300;     // SPEC default cap
    int check_every = 10;         // stopping test interval
    double tol = 0.01;            // stop when the RMS change of u per iteration, in the units of the u passed in, is below this
};

struct TgvResult {
    int iterations = 0;           // iterations performed
    double rms_change = 0.0;      // RMS change of u in the last iteration
};

// Solves for u with the hard constraint given by project, which replaces u by its projection onto Q in place and is
// applied after every primal update. u is the warm start on input and the feasible solution on output. The caller
// scales u (e.g. by 1 / Delta_med) and makes project consistent with that scale.
TgvResult solve(std::vector<float> &u, int w, int h, const std::function<void(std::vector<float> &)> &project,
                const TgvParams &params);

// Operator norm squared ||K||^2 by power iteration on K^T K (test T-norm). Deterministic for a given seed.
double k_norm_squared(int w, int h, int iterations, uint32_t seed);

}  // namespace tgv
