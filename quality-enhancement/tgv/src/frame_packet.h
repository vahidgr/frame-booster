// The decoder data of one picture, read from the frame side data of the patched libavcodec:
// AV_FRAME_DATA_HEVC_PRE_LF (patch 0012, with the residual of patch 0013) and AV_FRAME_DATA_HEVC_CODING_INFO.
#pragma once

#include <cstdint>
#include <vector>

struct AVFrame;

namespace tgv {

struct FramePacket {
    int width = 0, height = 0, bit_depth = 8;
    bool slice_intra = false;   // every slice of the picture is an I slice (sets the dead-zone offset f)
    bool sign_hiding = false;   // PPS sign data hiding
    bool has_resid = false;     // the residual plane was exported (patch 0013)

    // Luma planes, width * height, raster order.
    std::vector<uint16_t> y_pre;   // before deblocking and SAO
    std::vector<int16_t> level;    // signed levels, TU-aligned: coefficient (u, v) of the TU at (x0, y0) at (x0+u, y0+v)
    std::vector<int16_t> resid;    // residual r' per transform block (only when has_resid)
    std::vector<uint8_t> flags;    // per 4x4 block, bs grid: bit 0 sign hidden, bit 1 coded coding unit

    // Coding info (bs grid is bs_w x bs_h; the minimum grids are min_cb_w x min_cb_h and min_pu_w x min_pu_h).
    int log2_min_cb = 3, min_cb_w = 0, min_cb_h = 0, min_pu_w = 0, min_pu_h = 0, bs_w = 0, bs_h = 0;
    std::vector<int8_t> qp;         // QpY per minimum coding block
    std::vector<uint8_t> tu_log2;   // log2 transform size per 4x4 block (CU size for CUs without a transform tree)
    std::vector<uint8_t> cbf;       // luma coded block flag per 4x4 block
    std::vector<int8_t> pred_flag;  // per minimum prediction block (4x4): 0 for intra
};

// Reads both side data types of a frame. Returns false if either is missing or malformed.
bool read_frame_packet(const AVFrame *f, FramePacket &p);

}  // namespace tgv
