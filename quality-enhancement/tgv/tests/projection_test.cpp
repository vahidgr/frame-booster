// Milestone 6, projection: the projection P_Q of the constraint model (SPEC.md section 2) is idempotent, leaves the
// decoded luma nearly unchanged (asserted: mean move below 0.05 code), and every category H coefficient of the output
// lies in its box.
//   projection_test STREAM [PICTURE]
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

#include "../src/constraint.h"
#include "../src/decoder_source.h"
#include "../src/hevc_transform.h"
#include "../src/residual.h"

using namespace tgv;

int main(int argc, char **argv)
{
    if (argc < 2) {
        std::fprintf(stderr, "usage: projection_test STREAM [PICTURE]\n");
        return 2;
    }
    const long pick = argc > 2 ? std::atol(argv[2]) : 1;
    DecoderSource src;
    std::string err;
    if (!src.open(argv[1], false, err)) {
        std::fprintf(stderr, "%s\n", err.c_str());
        return 2;
    }
    DecodedPicture pic;
    for (long i = 0; i <= pick; i++)
        if (!src.next(pic, err)) {
            std::fprintf(stderr, "no picture %ld\n", pick);
            return 2;
        }
    fill_residual(pic.pk);
    const int W = pic.pk.width, H = pic.pk.height;
    const size_t n = static_cast<size_t>(W) * H;
    const ConstraintModel m = build_model(pic.pk, 1.0f);

    std::vector<float> dec(n), p1, p2;
    for (size_t i = 0; i < n; i++)
        dec[i] = pic.y_out[i];
    project(m, dec, p1);
    project(m, p1, p2);
    double idem = 0.0, moved = 0.0;
    for (size_t i = 0; i < n; i++) {
        idem = std::fmax(idem, std::fabs(p2[i] - p1[i]));
        moved += std::fabs(p1[i] - dec[i]);
    }
    const bool idempotent = idem < 1e-2;  // float32 round-off through two transforms
    const bool near_decoded = moved / n < 0.05;

    // every H coefficient of the output inside its box, using the analysis matrices
    double worst = 0.0;
    long h_coeffs = 0;
    for (const TransformBlock &b : m.blocks) {
        if (b.category != Category::H)
            continue;
        const int N = 1 << b.log2;
        const std::vector<float> M = analysis_matrix(N, b.dst);
        for (int k = 0; k < N; k++)
            for (int l = 0; l < N; l++) {
                double c = 0.0;
                for (int v = 0; v < N; v++)
                    for (int u = 0; u < N; u++) {
                        const size_t i = static_cast<size_t>(b.y0 + v) * W + (b.x0 + u);
                        const double x = p1[i] - m.p[i];
                        c += M[k * N + v] * x * M[l * N + u];
                    }
                const size_t i0 = static_cast<size_t>(b.y0 + k) * W + (b.x0 + l);
                const double lo = m.lo[i0], hi = m.hi[i0];
                worst = std::fmax(worst, std::fmax(lo - c, c - hi));
                h_coeffs++;
            }
    }
    const bool inside = worst < 1e-2;
    std::printf("projection h_coefficients=%ld max_outside_box=%.3g idempotent_max_change=%.3g "
                "mean_move_of_decoded=%.4f %s\n",
                h_coeffs, worst, idem, moved / n, (idempotent && inside && near_decoded) ? "PASS" : "FAIL");
    return (idempotent && inside && near_decoded) ? 0 : 1;
}
