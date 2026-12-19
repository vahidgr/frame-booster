// Milestone 5 check: the C++ scorer must reproduce the recorded Python scores (ROADMAPS section 9, R1 V0 rows).
//
//   qe_score_check VARIANT_RAW PRISTINE_RAW WIDTH HEIGHT FRAMES FPS EXPECTED_JSON
//
// VARIANT_RAW is the variant decoded by ffmpeg to raw yuv420p10le (the recorded runs used -frames:v FRAMES),
// PRISTINE_RAW the source in the same format. EXPECTED_JSON is the recorded r1_score.py output for that variant.
// Tolerances: psnr 1e-4 dB; vmaf_neg and cambi 1e-4 absolute (libvmaf, same ffmpeg); flicker and blockiness 1e-5
// relative. Exit status 0 when every key agrees.
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <sstream>
#include <string>

#include "../src/qe_score.h"

using namespace tgv;

namespace {

// Reads a numeric value for "key" from a flat JSON object written by r1_score.py.
bool json_value(const std::string &text, const std::string &key, double &value)
{
    const std::string needle = "\"" + key + "\"";
    const size_t k = text.find(needle);
    if (k == std::string::npos)
        return false;
    const size_t colon = text.find(':', k + needle.size());
    if (colon == std::string::npos)
        return false;
    value = std::strtod(text.c_str() + colon + 1, nullptr);
    return true;
}

}  // namespace

int main(int argc, char **argv)
{
    if (argc != 8) {
        std::fprintf(stderr, "usage: qe_score_check VARIANT_RAW PRISTINE_RAW WIDTH HEIGHT FRAMES FPS EXPECTED_JSON\n");
        return 2;
    }
    QeScoreInput in;
    in.variant_raw = argv[1];
    in.pristine_raw = argv[2];
    in.width = std::atoi(argv[3]);
    in.height = std::atoi(argv[4]);
    in.frames = std::atoi(argv[5]);
    in.fps = argv[6];
    std::ifstream ef(argv[7]);
    if (!ef) {
        std::fprintf(stderr, "cannot read %s\n", argv[7]);
        return 2;
    }
    std::stringstream ss;
    ss << ef.rdbuf();
    const std::string expected = ss.str();

    QeScores got;
    std::string err;
    if (!qe_score(in, got, err)) {
        std::fprintf(stderr, "score failed: %s\n", err.c_str());
        return 2;
    }
    std::printf("%s", qe_scores_json(got).c_str());

    struct Item {
        const char *key;
        double value;
        double tol;
        bool relative;
    };
    const Item items[] = {
        {"frames", static_cast<double>(got.frames), 0.0, false},
        {"psnr", got.psnr, 1e-4, false},
        {"vmaf_neg", got.vmaf_neg, 1e-4, false},
        {"cambi", got.cambi, 1e-4, false},
        {"flicker", got.flicker, 1e-5, true},
        {"blk_4", got.blk[0], 1e-5, true},
        {"blk_8", got.blk[1], 1e-5, true},
        {"blk_16", got.blk[2], 1e-5, true},
        {"blk_32", got.blk[3], 1e-5, true},
        {"blk_64", got.blk[4], 1e-5, true},
    };
    int failures = 0;
    for (const Item &it : items) {
        double ref = 0.0;
        if (!json_value(expected, it.key, ref)) {
            std::printf("%-9s missing in the expected file\n", it.key);
            failures++;
            continue;
        }
        const double diff = std::fabs(it.value - ref);
        const double scale = it.relative ? std::max(std::fabs(ref), 1e-12) : 1.0;
        const bool ok = diff <= it.tol * scale || (!it.relative && it.tol == 0.0 && diff == 0.0);
        std::printf("%-9s got %.9g recorded %.9g diff %.3g %s\n", it.key, it.value, ref, diff, ok ? "ok" : "MISMATCH");
        failures += !ok;
    }
    std::printf("qe_score_check %s\n", failures ? "FAIL" : "PASS");
    return failures ? 1 : 0;
}
