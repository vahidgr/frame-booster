// T1 and T2 of quality-enhancement/tgv/SPEC.md section 4: the constraint model against the encoder's source.
//
//   t1_model STREAM PRISTINE.yuv
//   PRISTINE.yuv is the encoder's input: raw yuv420p, 8 bit, same size and picture order as the decoded output.
//
// Alignment control: the decoded luma must match the pristine picture of the same index (offset 0) far better than
// the neighbouring ones; otherwise the source is not the encoder's input and the test is not meaningful.
//
// T1 (go/no-go): the encoder's quantiser on the forward model, c = M (x - p) M^T with p = y_pre - r' (decoder,
//   exact) and the integer forward transform of x265 4.3, must give the decoder's levels, with the group rules of
//   SPEC.md section 1 (sign hiding):
//   - outside the groups the encoder may have changed: 100% equal;
//   - flagged groups (decoder flag, sign hidden): at most one coefficient differs, by exactly 1;
//   - unflagged groups the encoder may have changed: at most one coefficient differs, by exactly 1, and it is a
//     candidate zero (decoded 0) that the model puts at +-1.
// T2: category H coefficients outside their boxes (must be 0); the share of zero-level coefficients widened by the
//   candidate rule (the cost of the rule).
// Exit status 0 when the alignment control, T1 and T2 pass.
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <vector>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/dict.h>
#include <libavutil/frame.h>
}

#include "../src/constraint.h"
#include "../src/frame_packet.h"
#include "../src/hevc_transform.h"

using namespace tgv;

namespace {

// Integer forward transform as x265 4.3 computes it (dct4_c, dst4_c and the larger DCTs): the first stage runs along
// each row with rounding by shift1 = log2N + B - 9, then down the columns with rounding by shift2 = log2N + 6.
void forward_int(const int32_t *t, int n, int log2n, int bit_depth, const std::vector<int32_t> &x, std::vector<int64_t> &c)
{
    const int s1 = log2n + bit_depth - 9, s2 = log2n + 6;
    std::vector<int64_t> a(static_cast<size_t>(n) * n, 0);
    c.assign(static_cast<size_t>(n) * n, 0);
    for (int y = 0; y < n; y++)
        for (int l = 0; l < n; l++) {
            int64_t acc = 0;
            for (int k = 0; k < n; k++)
                acc += static_cast<int64_t>(t[l * n + k]) * x[y * n + k];
            a[y * n + l] = (acc + (int64_t{1} << (s1 - 1))) >> s1;
        }
    for (int k = 0; k < n; k++)
        for (int l = 0; l < n; l++) {
            int64_t acc = 0;
            for (int y = 0; y < n; y++)
                acc += static_cast<int64_t>(t[k * n + y]) * a[y * n + l];
            c[k * n + l] = (acc + (int64_t{1} << (s2 - 1))) >> s2;
        }
}

// The encoder's dead-zone quantiser (x265 4.3 quant, non-RDOQ path): level = sign * ((|c| * scale + add) >> qbits),
// with qbits = 14 + qp/6 + 15 - B - log2N and add = (171 or 85) << (qbits - 9). qP = QpY for the 8-bit stream.
int32_t quantise_int(int64_t c, int qp, int log2n, int bit_depth, bool intra_slice)
{
    static const int64_t qscale[6] = {26214, 23302, 20560, 18396, 16384, 14564};
    const int qbits = 14 + qp / 6 + 15 - bit_depth - log2n;
    const int64_t add = (intra_slice ? 171 : 85) * (int64_t{1} << (qbits - 9));
    const int64_t mag = (std::llabs(c) * qscale[qp % 6] + add) >> qbits;
    return static_cast<int32_t>(c < 0 ? -mag : mag);
}

struct Stats {
    long h_blocks = 0, h_coeffs = 0;
    long outside_groups = 0;                 // mismatches outside the groups the encoder may have changed
    long flagged_groups = 0, flagged_bad = 0;
    long modifiable_groups = 0, modifiable_bad = 0;
    long h_outside_box = 0;
    long zero_coeffs = 0, zero_candidates = 0;
    long align_n = 0;
    double align_mse[3] = {0, 0, 0};         // offsets -1, 0, +1
};

void check_picture(const FramePacket &pk, const std::vector<float> &x, Stats &st)
{
    const ConstraintModel m = build_model(pk, 1.0f);
    for (const TransformBlock &b : m.blocks) {
        if (b.category != Category::H)
            continue;
        const int N = 1 << b.log2;
        st.h_blocks++;
        std::vector<int32_t> xi(static_cast<size_t>(N) * N);
        for (int v = 0; v < N; v++)
            for (int u = 0; u < N; u++) {
                const size_t i = static_cast<size_t>(b.y0 + v) * pk.width + (b.x0 + u);
                xi[v * N + u] = static_cast<int32_t>(std::lround(x[i] - m.p[i]));  // source minus prediction
            }
        std::vector<int64_t> ci;
        forward_int(b.dst ? dst_matrix4() : dct_matrix(N), N, b.log2, pk.bit_depth, xi, ci);
        // Box membership in the analysis domain: the float forward model c = M (x - p) M^T against [lo, hi].
        const std::vector<float> M = analysis_matrix(N, b.dst);
        std::vector<float> xf(static_cast<size_t>(N) * N), tmp(static_cast<size_t>(N) * N, 0.0f), cf(static_cast<size_t>(N) * N, 0.0f);
        for (int v = 0; v < N; v++)
            for (int u = 0; u < N; u++)
                xf[v * N + u] = x[static_cast<size_t>(b.y0 + v) * pk.width + (b.x0 + u)] - m.p[static_cast<size_t>(b.y0 + v) * pk.width + (b.x0 + u)];
        for (int k = 0; k < N; k++)
            for (int j = 0; j < N; j++) {
                float acc = 0.0f;
                for (int i = 0; i < N; i++)
                    acc += M[k * N + i] * xf[i * N + j];
                tmp[k * N + j] = acc;
            }
        for (int k = 0; k < N; k++)
            for (int l = 0; l < N; l++) {
                float acc = 0.0f;
                for (int j = 0; j < N; j++)
                    acc += tmp[k * N + j] * M[l * N + j];
                cf[k * N + l] = acc;
            }

        for (int gv = 0; gv < N; gv += 4)
            for (int gu = 0; gu < N; gu += 4) {
                const size_t g0 = static_cast<size_t>(b.y0 + gv) * pk.width + (b.x0 + gu);
                const bool mg = m.mg[g0] != 0;
                const bool flagged = pk.sign_hiding &&
                    (pk.flags[static_cast<size_t>((b.y0 + gv) >> 2) * pk.bs_w + ((b.x0 + gu) >> 2)] & 1);
                int bad = 0, bad_cand = 0;
                for (int v = gv; v < gv + 4; v++)
                    for (int u = gu; u < gu + 4; u++) {
                        const size_t i = static_cast<size_t>(b.y0 + v) * pk.width + (b.x0 + u);
                        const int chk = quantise_int(ci[v * N + u], b.qp, b.log2, pk.bit_depth, pk.slice_intra);
                        const int lev = pk.level[i];
                        st.h_coeffs++;
                        if (chk != lev) {
                            bad++;
                            if (m.cand[i] && lev == 0 && std::abs(chk) == 1)
                                bad_cand++;
                        }
                        if (lev == 0) {
                            st.zero_coeffs++;
                            if (m.cand[i])
                                st.zero_candidates++;
                        }
                        const float cv = cf[v * N + u];
                        if (cv < m.lo[i] || cv > m.hi[i])
                            st.h_outside_box++;
                    }
                // one change of exactly 1 is allowed in a group that may have been changed
                if (!mg) {
                    st.outside_groups += bad;
                } else if (flagged) {
                    st.flagged_groups++;
                    int mag1 = 0;  // every mismatch must be a magnitude-1 change
                    for (int v = gv; v < gv + 4; v++)
                        for (int u = gu; u < gu + 4; u++) {
                            const size_t i = static_cast<size_t>(b.y0 + v) * pk.width + (b.x0 + u);
                            const int chk = quantise_int(ci[v * N + u], b.qp, b.log2, pk.bit_depth, pk.slice_intra);
                            mag1 += std::abs(chk - pk.level[i]) == 1;
                        }
                    if (bad > 1 || mag1 != bad)
                        st.flagged_bad++;
                } else {
                    st.modifiable_groups++;
                    if (bad > 1 || bad_cand != bad)
                        st.modifiable_bad++;
                }
            }
    }
}

}  // namespace

int main(int argc, char **argv)
{
    if (argc != 3) {
        std::fprintf(stderr, "usage: t1_model STREAM PRISTINE.yuv\n");
        return 2;
    }
    FILE *pristine = std::fopen(argv[2], "rb");
    if (!pristine)
        return 2;
    // The whole pristine luma in memory: picture i of the decoder output is pristine picture i (output order).
    const size_t luma = 720 * 1280;
    std::vector<uint8_t> pl;
    {
        std::vector<uint8_t> buf(luma * 3 / 2);
        while (std::fread(buf.data(), 1, buf.size(), pristine) == buf.size())
            pl.insert(pl.end(), buf.begin(), buf.begin() + static_cast<long>(luma));
    }
    std::fclose(pristine);
    const long pictures_in_source = static_cast<long>(pl.size() / luma);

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

    Stats st;
    long frames = 0, unusable = 0, pic = 0;
    std::vector<float> x(luma);
    auto take = [&](AVFrame *f) {
        const long this_picture = pic++;
        if (f->width * f->height != static_cast<int>(luma) || this_picture >= pictures_in_source) {
            unusable++;
            return;
        }
        for (int o = -1; o <= 1; o++) {
            const long at = this_picture + o;
            if (at < 0 || at >= pictures_in_source)
                continue;
            double acc = 0;
            for (int yy = 0; yy < f->height; yy++)
                for (int xx = 0; xx < f->width; xx++) {
                    const double d = f->data[0][static_cast<size_t>(yy) * f->linesize[0] + xx] -
                                     pl[static_cast<size_t>(at) * luma + static_cast<size_t>(yy) * 1280 + xx];
                    acc += d * d;
                }
            st.align_mse[o + 1] += acc / static_cast<double>(luma);
        }
        st.align_n++;
        FramePacket pk;
        if (!read_frame_packet(f, pk) || !pk.has_resid) {
            unusable++;
            return;
        }
        for (size_t i = 0; i < luma; i++)
            x[i] = static_cast<float>(pl[static_cast<size_t>(this_picture) * luma + i]);
        frames++;
        check_picture(pk, x, st);
    };
    AVPacket *pkt = av_packet_alloc();
    AVFrame *frm = av_frame_alloc();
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

    const double mm = st.align_n ? st.align_mse[0] / st.align_n : 0.0;
    const double m0 = st.align_n ? st.align_mse[1] / st.align_n : 0.0;
    const double mp = st.align_n ? st.align_mse[2] / st.align_n : 0.0;
    const bool aligned = st.align_n > 0 && m0 < mm && m0 < mp && m0 < 10.0;
    std::printf("ALIGN mean squared error at offsets -1, 0, +1: %.2f %.2f %.2f over %ld pictures %s\n", mm, m0, mp,
                st.align_n, aligned ? "PASS" : "FAIL");
    const bool t1 = frames > 0 && unusable == 0 && st.outside_groups == 0 && st.flagged_bad == 0 && st.modifiable_bad == 0;
    std::printf("T1 frames=%ld h_blocks=%ld h_coefficients=%ld mismatches_outside_groups=%ld "
                "flagged_groups=%ld flagged_failing=%ld modifiable_unflagged_groups=%ld failing=%ld %s\n",
                frames, st.h_blocks, st.h_coeffs, st.outside_groups, st.flagged_groups, st.flagged_bad,
                st.modifiable_groups, st.modifiable_bad, t1 ? "PASS" : "FAIL");
    const bool t2 = st.h_outside_box == 0;
    std::printf("T2 category_H_coefficients_outside_box=%ld %s\n", st.h_outside_box, t2 ? "PASS" : "FAIL");
    std::printf("COST zero-level coefficients in category H: %ld, candidate zeros with widened boxes: %ld (%.2f%%)\n",
                st.zero_coeffs, st.zero_candidates, st.zero_coeffs ? 100.0 * st.zero_candidates / st.zero_coeffs : 0.0);
    return (aligned && t1 && t2) ? 0 : 1;
}
