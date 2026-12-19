// The residual r' of every luma transform block, computed from the decoded levels (production path, milestone 6).
//
// The decoder's debug residual plane (patch 0013, export_resid) is not needed in production: the residual is the bit-exact
// inverse transform of the scaled levels (8.6.2 with the flat list, 8.6.4), the same steps as test T0c, which matches the
// decoder's plane on every transform block.
#pragma once

#include "frame_packet.h"

namespace tgv {

// Fills pk.resid (width * height, raster) and sets pk.has_resid. Blocks without a coded residual get zeros.
// Always returns true (the bool is kept for the caller's error path; malformed blocks are skipped as uncoded).
bool fill_residual(FramePacket &pk);

}  // namespace tgv
