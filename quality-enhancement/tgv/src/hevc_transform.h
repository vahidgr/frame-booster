// HEVC integer transform, bit-exact (ITU-T H.265 clauses 8.6.2 and 8.6.4). Milestone 2 of SPEC.md section 3.
//
// Matrices: the N-point DCT basis is built from the 32-entry HEVC coefficient table, with
// T_N[k][n] = C(k * (2n + 1) * 32 / N), where C(m) is the table value for cos(m pi / 64) with the sign
// and symmetry of the cosine applied, and row k = 0 is the DC row (64). The 4-point DST-VII for intra
// 4x4 luma is given by its spec values. Matrices are row-major: entry [k * N + n] is basis k at sample n.
#pragma once

#include <cstdint>
#include <vector>

namespace tgv {

// N-point DCT matrix, N in {4, 8, 16, 32}. Returns a static table of N * N entries.
const int32_t* dct_matrix(int n);

// 4-point DST-VII matrix (intra 4x4 luma), 16 entries.
const int32_t* dst_matrix4();

// Orthonormal analysis matrix M = T / (64 sqrt(N)) for the DCT, D / 128 for the 4-point DST: row k is basis k,
// [k * N + n]. Forward transform C = M X M^T, inverse X = M^T C M (M is orthogonal).
std::vector<float> analysis_matrix(int n, bool dst);

// Scaling process for transform coefficients (8.6.2) with the flat scaling list (m = 16).
// qp_prime = QpY + 6 * (bit_depth - 8). Result clipped to the 16-bit coefficient range.
int32_t scale_coefficient(int32_t level, int qp_prime, int log2n, int bit_depth);

// Two-stage inverse transform (8.6.4). d holds the scaled coefficients, row-major [y * n + x] with y the
// vertical frequency. r receives the residual, row-major, after the final shift by 20 - bit_depth.
void inverse_transform(const int32_t *d, int n, bool dst, int bit_depth, int32_t *r);

}  // namespace tgv
