// Restoration of one picture (SPEC.md section 3 items 3 to 5 with the solver of milestone 4): model, warm start,
// TGV2 solve under the constraint, and the luma codes. Chroma is not processed.
#pragma once

#include <vector>

#include "decoder_source.h"

namespace tgv {

struct RestoreOptions {
    int max_iterations = 300;   // SPEC default cap
    double eps = 1.0;           // forward-transform tolerance in codes (SPEC section 2)
};

struct RestoreStats {
    double delta_median = 0.0;  // median Delta over the category H transform blocks (codes)
    int h_blocks = 0, s_blocks = 0;
    int iterations = 0;
    double rms_change = 0.0;    // RMS change of u in the last iteration (codes)
    double mean_abs_change = 0.0;  // mean |restored - decoded| over the luma (codes)
    bool solved = false;        // false when there was no category H block (output = decoded luma)
};

// Restores the luma of the picture. pic.pk.resid must be filled (fill_residual). out receives width * height codes.
bool restore_luma(const DecodedPicture &pic, const RestoreOptions &opt, std::vector<float> &out, RestoreStats &st);

}  // namespace tgv
