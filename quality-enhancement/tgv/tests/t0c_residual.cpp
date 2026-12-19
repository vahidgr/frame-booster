// T0c of quality-enhancement/tgv/SPEC.md section 4: the C++ inverse residual of every luma transform block with a
// coded residual equals the decoder's residual plane (patch 0013, export_resid); transform blocks without a coded
// residual have zero levels and zero residual (T0d, checked here too).
//
//   t0c_residual INPUT.mkv
// Prints the counts and PASS or FAIL; exit 0 on pass.
#include "../src/hevc_transform.h"

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/dict.h>
#include <libavutil/frame.h>
#include <libavutil/hevc_coding_info.h>
#include <libavutil/hevc_pre_lf.h>
}

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <vector>

using namespace tgv;

namespace {

struct Counts {
    long frames = 0, tus = 0, coded_tus = 0, samples = 0, mismatches = 0, uncoded_nonzero = 0, bad_tu = 0;
    long dst_tus = 0, inter_tus = 0;
};

// int16 sample i of a byte buffer (the plane may start at an odd offset).
int16_t resid_at(const uint8_t *bytes, size_t i)
{
    int16_t v;
    std::memcpy(&v, bytes + 2 * i, sizeof v);
    return v;
}

// Walks one frame. Returns false when the side data is missing or malformed.
bool check_frame(const AVFrame *f, Counts &c)
{
    const AVFrameSideData *pl = av_frame_get_side_data(f, AV_FRAME_DATA_HEVC_PRE_LF);
    const AVFrameSideData *sd = av_frame_get_side_data(f, AV_FRAME_DATA_HEVC_CODING_INFO);
    if (!pl || !sd)
        return false;
    const AVHEVCPreLFHeader *h = (const AVHEVCPreLFHeader *)pl->data;
    if (h->version != AV_HEVC_PRE_LF_VERSION || !h->resid_present)
        return false;
    const int W = (int)h->width, H = (int)h->height, B = (int)h->bit_depth;
    const size_t n = (size_t)W * H;
    const size_t nb = (size_t)h->bs_w * h->bs_h;
    if (pl->size < sizeof(*h) + 4 * n + nb + 2 * n)
        return false;
    const uint8_t *base = pl->data + sizeof(*h);
    const int16_t *level = (const int16_t *)(base + 2 * n);
    const uint8_t *flags = base + 4 * n;
    const uint8_t *resid_bytes = flags + nb;  // int16 samples at an odd offset: read with memcpy

    AVHEVCCodingInfo *ci = (AVHEVCCodingInfo *)sd->data;
    const AVHEVCPUMotion *mv = (const AVHEVCPUMotion *)(ci + 1);
    const int8_t *qp = (const int8_t *)(mv + (size_t)ci->min_pu_w * ci->min_pu_h);
    const uint8_t *tu_log2 = (const uint8_t *)(qp + (size_t)ci->min_cb_w * ci->min_cb_h
                                               + (size_t)ci->min_cb_w * ci->min_cb_h   // skip plane
                                               + 2 * (size_t)ci->bs_w * ci->bs_h);     // bs_ver, bs_hor
    const uint8_t *cbf = tu_log2 + (size_t)ci->bs_w * ci->bs_h;
    const int cells_w = W >> 2, cells_h = H >> 2;
    std::vector<uint8_t> covered((size_t)ci->bs_w * ci->bs_h, 0);

    for (int y4 = 0; y4 < cells_h; y4++)
        for (int x4 = 0; x4 < cells_w; x4++) {
            const size_t cell = (size_t)y4 * ci->bs_w + x4;
            if (covered[cell])
                continue;
            const int log2 = tu_log2[cell];
            // Coding units without a transform tree record their size (up to 64); they carry no residual.
            // A coded transform block is at most 32.
            if (log2 < 2 || log2 > 6) {
                c.bad_tu++;
                covered[cell] = 1;
                continue;
            }
            const int N = 1 << log2;
            const int x0 = x4 * 4, y0 = y4 * 4;
            if (x0 % N || y0 % N) {          // transform blocks are aligned to their size
                c.bad_tu++;
                covered[cell] = 1;
                continue;
            }
            for (int by = 0; by < N / 4; by++)
                for (int bx = 0; bx < N / 4; bx++) {
                    const int yy = y4 + by, xx = x4 + bx;
                    if (yy < cells_h && xx < cells_w)
                        covered[(size_t)yy * ci->bs_w + xx] = 1;
                }
            c.tus++;
            const bool coded = cbf[cell] != 0;
            const AVHEVCPUMotion *m = &mv[(size_t)(y0 >> 2) * ci->min_pu_w + (x0 >> 2)];
            const bool intra = m->pred_flag == 0;
            if (!intra)
                c.inter_tus++;
            if (!coded) {
                for (int v = 0; v < N; v++)
                    for (int u = 0; u < N; u++) {
                        const size_t i = (size_t)(y0 + v) * W + (x0 + u);
                        if (level[i] != 0 || resid_at(resid_bytes, i) != 0)
                            c.uncoded_nonzero++;
                    }
                continue;
            }
            if (cbf[cell] && log2 > 5) {
                c.bad_tu++;
                continue;
            }
            c.coded_tus++;
            if (intra && N == 4)
                c.dst_tus++;
            const int qp_idx = (y0 >> ci->log2_min_cb) * ci->min_cb_w + (x0 >> ci->log2_min_cb);
            const int qp_prime = qp[qp_idx] + 6 * (B - 8);
            std::vector<int32_t> d((size_t)N * N), r((size_t)N * N);
            for (int v = 0; v < N; v++)
                for (int u = 0; u < N; u++)
                    d[(size_t)v * N + u] = scale_coefficient(level[(size_t)(y0 + v) * W + (x0 + u)], qp_prime, log2, B);
            inverse_transform(d.data(), N, intra && N == 4, B, r.data());
            for (int v = 0; v < N; v++)
                for (int u = 0; u < N; u++) {
                    const size_t i = (size_t)(y0 + v) * W + (x0 + u);
                    c.samples++;
                    if (r[(size_t)v * N + u] != resid_at(resid_bytes, i))
                        c.mismatches++;
                }
        }
    c.frames++;
    return true;
}

}  // namespace

int main(int argc, char **argv)
{
    if (argc != 2) {
        std::fprintf(stderr, "usage: t0c_residual INPUT\n");
        return 2;
    }
    AVFormatContext *fmt = nullptr;
    if (avformat_open_input(&fmt, argv[1], nullptr, nullptr) < 0 || avformat_find_stream_info(fmt, nullptr) < 0)
        return 2;
    const int vi = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
    if (vi < 0)
        return 2;
    const AVCodec *codec = avcodec_find_decoder(fmt->streams[vi]->codecpar->codec_id);
    AVCodecContext *ctx = avcodec_alloc_context3(codec);
    avcodec_parameters_to_context(ctx, fmt->streams[vi]->codecpar);
    ctx->thread_count = 1;
    ctx->thread_type = 0;
    ctx->export_side_data |= AV_CODEC_EXPORT_DATA_VIDEO_ENC_PARAMS;
    AVDictionary *opts = nullptr;
    av_dict_set(&opts, "export_pre_lf", "1", 0);
    av_dict_set(&opts, "export_resid", "1", 0);
    if (avcodec_open2(ctx, codec, &opts) < 0)
        return 2;
    av_dict_free(&opts);

    Counts c;
    long without_side_data = 0;
    AVPacket *pkt = av_packet_alloc();
    AVFrame *frm = av_frame_alloc();
    auto take = [&](AVFrame *f) {
        if (!check_frame(f, c))
            without_side_data++;
    };
    while (av_read_frame(fmt, pkt) >= 0) {
        if (pkt->stream_index == vi && avcodec_send_packet(ctx, pkt) == 0)
            while (avcodec_receive_frame(ctx, frm) == 0) {
                take(frm);
                av_frame_unref(frm);
            }
        av_packet_unref(pkt);
    }
    avcodec_send_packet(ctx, nullptr);
    while (avcodec_receive_frame(ctx, frm) == 0) {
        take(frm);
        av_frame_unref(frm);
    }
    av_frame_free(&frm);
    av_packet_free(&pkt);
    avcodec_free_context(&ctx);
    avformat_close_input(&fmt);

    const bool pass = c.frames > 0 && without_side_data == 0 && c.bad_tu == 0 && c.mismatches == 0 &&
                      c.uncoded_nonzero == 0 && c.coded_tus > 0;
    std::printf("T0c frames=%ld transform_blocks=%ld coded_blocks=%ld dst_4x4=%ld inter_blocks=%ld "
                "samples=%ld mismatches=%ld uncoded_nonzero=%ld frames_without_side_data=%ld bad_blocks=%ld %s\n",
                c.frames, c.tus, c.coded_tus, c.dst_tus, c.inter_tus, c.samples, c.mismatches, c.uncoded_nonzero,
                without_side_data, c.bad_tu, pass ? "PASS" : "FAIL");
    return pass ? 0 : 1;
}
