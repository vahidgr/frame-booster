// The HEVC quantisation constraint of SPEC.md section 2 (milestone 3): transform blocks, prediction p = y_pre - r',
// the per-coefficient boxes of category H (lopsided, dead zone f by slice type, sign-hidden groups widened), and the
// projection P_Q onto the boxes, per transform block.
#pragma once

#include <cstdint>
#include <vector>

#include "frame_packet.h"

namespace tgv {

enum class Category : uint8_t {
    None,  // no constraint: CUs or blocks outside the model (category S is measured separately)
    H,     // hard box per coefficient (cbf = 1 transform blocks, and intra cbf = 0 blocks, in CUs with certain QP)
    S      // measured box only (inter blocks without residual, uncoded CUs, clipped samples)
};

struct TransformBlock {
    int x0 = 0, y0 = 0, log2 = 2;  // luma position and log2 size
    int qp = 0;                    // QpY
    bool intra = false;            // intra CU
    bool dst = false;              // DST-VII (intra 4x4 luma)
    bool coded = false;            // the CU has a coded residual (QP certain)
    bool cbf = false;              // luma coded block flag of the transform block
    Category category = Category::None;
};

struct ConstraintModel {
    int width = 0, height = 0, bit_depth = 8;
    float f = 0.0f;                    // dead-zone rounding offset: 171/512 in I slices, 85/512 otherwise
    std::vector<TransformBlock> blocks;
    std::vector<float> p;              // prediction, width * height: y_pre - r'
    std::vector<float> lo, hi;         // coefficient boxes, TU-aligned like the levels (valid for category H)
    std::vector<float> delta_map;      // delta per coefficient position (TU-aligned), 0 where none
    // Group rules (SPEC.md section 1, sign hiding): mg = the position's 4x4 coefficient group may have been changed
    // by the encoder (flagged by the decoder, or unflagged with candidate positions); cand = the position is a candidate
    // zero that the encoder may have set from +-1 to 0 (its box is widened to (1 + 1/256) Delta).
    std::vector<uint8_t> mg, cand;
};

// Quantiser step Delta in codes (exact dequantisation step, 8.6.2 with the flat list).
float quant_step(int qp, int bit_depth);

// Transform blocks of the picture (luma), in the order of the coding info. Used by the residual and the model.
void enumerate_blocks(const FramePacket &pk, std::vector<TransformBlock> &out);

// kappa_S of SPEC.md section 2 (category S: |c| <= kappa_S * Delta on 32 x 32 tiles). Unverified; T2 measures it.
constexpr float kKappaS = 1.0f;

// Builds the model for one picture. eps is the forward-transform tolerance in codes (1.0 in SPEC.md).
ConstraintModel build_model(const FramePacket &pk, float eps);

// Projection P_Q: for every category H block, u <- p + M^-1 clamp(M (u - p) M^T, lo, hi) M^-T; for every category S
// block, the same on 32 x 32 tiles with the symmetric box |c| <= kappa_S * Delta (Delta from the block QP). Other
// samples unchanged. u and out are width * height floats (out may alias nothing).
void project(const ConstraintModel &m, const std::vector<float> &u, std::vector<float> &out);

}  // namespace tgv
