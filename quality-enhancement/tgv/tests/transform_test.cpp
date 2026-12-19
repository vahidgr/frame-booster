// Unit checks of src/hevc_transform.cpp: exact matrix values from the spec, orthogonality of the analysis
// matrices, and a DC block. Exit status 0 on pass.
#include "../src/hevc_transform.h"

#include <cmath>
#include <cstdio>
#include <vector>

using namespace tgv;

int main()
{
    int failures = 0;
    auto check = [&](bool ok, const char *what) {
        std::printf("%s %s\n", ok ? "PASS" : "FAIL", what);
        if (!ok)
            failures++;
    };

    // Spec values (clause 8.6.4.2): 4-point DCT and the first rows of the 8-point DCT.
    const int32_t dct4_spec[16] = {64, 64, 64, 64, 83, 36, -36, -83, 64, -64, -64, 64, 36, -83, 83, -36};
    const int32_t *t4 = dct_matrix(4);
    bool ok4 = true;
    for (int i = 0; i < 16; i++)
        ok4 = ok4 && t4[i] == dct4_spec[i];
    check(ok4, "4-point DCT equals the spec matrix");

    const int32_t dct8_row1_spec[8] = {89, 75, 50, 18, -18, -50, -75, -89};
    const int32_t *t8 = dct_matrix(8);
    bool ok8 = true;
    for (int i = 0; i < 8; i++)
        ok8 = ok8 && t8[1 * 8 + i] == dct8_row1_spec[i];
    check(ok8, "8-point DCT row 1 equals the spec values");

    // Orthogonality of M_N = T_N / (64 sqrt(N)): max |M M^T - I|. Opus measured <= 0.0029 for DCT and DST.
    const int sizes[4] = {4, 8, 16, 32};
    for (int s = 0; s < 4; s++) {
        const int n = sizes[s];
        const int32_t *t = dct_matrix(n);
        double worst = 0.0;
        for (int a = 0; a < n; a++)
            for (int b = 0; b < n; b++) {
                double dot = 0.0;
                for (int i = 0; i < n; i++)
                    dot += static_cast<double>(t[a * n + i]) * t[b * n + i];
                const double m = dot / (64.0 * 64.0 * n);  // (M M^T)[a][b]
                const double err = std::fabs(m - (a == b ? 1.0 : 0.0));
                if (err > worst)
                    worst = err;
            }
        char msg[96];
        std::snprintf(msg, sizeof msg, "DCT-%d analysis matrix orthogonal (max error %.5f <= 0.0029)", n, worst);
        check(worst <= 0.0029, msg);
    }
    {
        const int32_t *d = dst_matrix4();
        double worst = 0.0;
        for (int a = 0; a < 4; a++)
            for (int b = 0; b < 4; b++) {
                double dot = 0.0;
                for (int i = 0; i < 4; i++)
                    dot += static_cast<double>(d[a * 4 + i]) * d[b * 4 + i];
                const double m = dot / (128.0 * 128.0);
                const double err = std::fabs(m - (a == b ? 1.0 : 0.0));
                if (err > worst)
                    worst = err;
            }
        char msg[96];
        std::snprintf(msg, sizeof msg, "DST-4 analysis matrix orthogonal (max error %.5f <= 0.0027)", worst);
        check(worst <= 0.0027, msg);
    }

    // DST-VII 4x4 values as the spec gives them (orthogonality alone would not catch a sign or order error).
    {
        const int32_t dst_spec[16] = {29, 55, 74, 84, 74, 74, 0, -74, 84, -29, -74, 55, 55, -84, 74, -29};
        bool ok = true;
        for (int i = 0; i < 16; i++)
            ok = ok && dst_matrix4()[i] == dst_spec[i];
        check(ok, "DST-VII 4x4 equals the spec matrix");
    }

    // DC block: a single DC coefficient gives a flat residual.
    for (int n : sizes) {
        std::vector<int32_t> d(n * n, 0), r(n * n, 0);
        d[0] = 64 * 16;
        inverse_transform(d.data(), n, false, 10, r.data());
        bool flat = true;
        for (int i = 1; i < n * n; i++)
            flat = flat && r[i] == r[0];
        char msg[64];
        std::snprintf(msg, sizeof msg, "DC block is flat for N=%d", n);
        check(flat, msg);
    }

    // Scaling: qP = 4 at 10 bits, N = 4, level 1 -> (1 * 16 * 64 * 2^0 + 2^6) >> 7 = 8.
    check(scale_coefficient(1, 4, 2, 10) == 8, "scaling of level 1 at qP 4, N 4, 10 bit gives 8");
    check(scale_coefficient(-1, 4, 2, 10) == -8, "scaling of level -1 is -8 (arithmetic shift of the negative product)");

    std::printf("%s transform checks: %d failure(s)\n", failures ? "FAIL" : "PASS", failures);
    return failures ? 1 : 0;
}
