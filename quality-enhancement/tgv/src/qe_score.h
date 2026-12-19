// Quality scorer for the enhancement gate (ROADMAPS section 9; SPEC.md section 3 item 7, milestone 5).
// C++ port of the measurement definitions of the recorded Python scorer (quality-enhancement/gate/r1_score.py and
// r1_core.block_stats, git history commit f0635a0): psnr, vmaf_neg and cambi (libvmaf, through ffmpeg with one
// thread), blockiness at grids 4, 8, 16, 32, 64, and flicker over the flat pristine areas.
//
// Inputs are raw yuv420p10le files: the variant (already decoded by ffmpeg to exactly `frames` frames) and the
// pristine source. Luma is 10-bit codes; PSNR peak is 1023.
#pragma once

#include <string>

namespace tgv {

struct QeScores {
    int frames = 0;
    double psnr = 0.0;        // mean per-frame luma PSNR against the pristine, dB
    double vmaf_neg = 0.0;    // pooled VMAF with model vmaf_v0.6.1neg against the pristine
    double cambi = 0.0;       // pooled CAMBI of the variant
    double flicker = 0.0;     // mean frame-to-frame |change| of the variant over flat pristine pixels
    double blk[5] = {0, 0, 0, 0, 0};  // blockiness at grids 4, 8, 16, 32, 64 (1.0 = no grid)
};

struct QeScoreInput {
    std::string variant_raw;   // raw yuv420p10le, width x height, at least `frames` frames
    std::string pristine_raw;  // raw yuv420p10le, same geometry
    std::string fps;           // rate for libvmaf, e.g. "24000/1001" or "25"
    int width = 1280;
    int height = 720;
    int frames = 0;
};

// Scores one variant. Returns false and sets err on failure (missing file, short input, ffmpeg error).
bool qe_score(const QeScoreInput &in, QeScores &out, std::string &err);

// The scores as the JSON object of r1_score.py (key order and names as there).
std::string qe_scores_json(const QeScores &s);

}  // namespace tgv
