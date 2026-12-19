// Reads the decoder side data into FramePacket. Layouts: libavutil/hevc_pre_lf.h (version 1, 12 x uint32
// header, then y_pre, level, flags, and the residual when resid_present) and libavutil/hevc_coding_info.h.
#include "frame_packet.h"

#include <cstring>

extern "C" {
#include <libavutil/frame.h>
#include <libavutil/hevc_coding_info.h>
#include <libavutil/hevc_pre_lf.h>
}

namespace tgv {
namespace {

template <typename T>
void copy_plane(std::vector<T> &dst, const uint8_t *src, size_t count)
{
    dst.resize(count);
    std::memcpy(dst.data(), src, count * sizeof(T));  // memcpy: the planes may start at odd offsets
}

}  // namespace

bool read_frame_packet(const AVFrame *f, FramePacket &p)
{
    const AVFrameSideData *pl = av_frame_get_side_data(f, AV_FRAME_DATA_HEVC_PRE_LF);
    const AVFrameSideData *ci = av_frame_get_side_data(f, AV_FRAME_DATA_HEVC_CODING_INFO);
    if (!pl || !ci)
        return false;

    const AVHEVCPreLFHeader h = *reinterpret_cast<const AVHEVCPreLFHeader *>(pl->data);
    if (h.version != AV_HEVC_PRE_LF_VERSION)
        return false;
    const size_t n = static_cast<size_t>(h.width) * h.height;
    const size_t nb = static_cast<size_t>(h.bs_w) * h.bs_h;
    const size_t need = sizeof(AVHEVCPreLFHeader) + 4 * n + nb + (h.resid_present ? 2 * n : 0);
    if (pl->size < need)
        return false;
    p.width = static_cast<int>(h.width);
    p.height = static_cast<int>(h.height);
    p.bit_depth = static_cast<int>(h.bit_depth);
    p.slice_intra = h.slice_intra != 0;
    p.sign_hiding = h.sign_hiding != 0;
    p.has_resid = h.resid_present != 0;
    const uint8_t *base = pl->data + sizeof(AVHEVCPreLFHeader);
    copy_plane(p.y_pre, base, n);
    copy_plane(p.level, base + 2 * n, n);
    copy_plane(p.flags, base + 4 * n, nb);
    if (p.has_resid)
        copy_plane(p.resid, base + 4 * n + nb, n);
    else
        p.resid.assign(n, 0);

    // Coding info. The header and the planes follow libavutil/hevc_coding_info.h.
    const AVHEVCCodingInfo *c = reinterpret_cast<const AVHEVCCodingInfo *>(ci->data);
    p.log2_min_cb = c->log2_min_cb;
    p.min_cb_w = c->min_cb_w;
    p.min_cb_h = c->min_cb_h;
    p.min_pu_w = c->min_pu_w;
    p.min_pu_h = c->min_pu_h;
    p.bs_w = c->bs_w;
    p.bs_h = c->bs_h;
    const size_t n_pu = static_cast<size_t>(c->min_pu_w) * c->min_pu_h;
    const size_t n_cb = static_cast<size_t>(c->min_cb_w) * c->min_cb_h;
    const size_t n_bs = static_cast<size_t>(c->bs_w) * c->bs_h;
    const size_t ci_need = sizeof(AVHEVCCodingInfo) + 20 * n_pu + 2 * n_cb + 4 * n_bs;
    if (ci->size < ci_need)
        return false;
    const uint8_t *mv = ci->data + sizeof(AVHEVCCodingInfo);
    p.pred_flag.resize(n_pu);
    for (size_t i = 0; i < n_pu; i++)
        p.pred_flag[i] = static_cast<int8_t>(mv[20 * i + 10]);  // pred_flag at offset 10 of each 20-byte record
    const uint8_t *qp = mv + 20 * n_pu;
    copy_plane(p.qp, qp, n_cb);
    // After the qp plane: skip (n_cb), bs_ver (n_bs), bs_hor (n_bs), tu_log2 (n_bs), cbf_luma (n_bs).
    const uint8_t *tu = qp + 2 * n_cb + 2 * n_bs;
    copy_plane(p.tu_log2, tu, n_bs);
    copy_plane(p.cbf, tu + n_bs, n_bs);
    return true;
}

}  // namespace tgv
