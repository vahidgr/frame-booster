// fe_tvbox: spatial total-variation restoration inside a QP-dependent admissible band (per frame, luma only).
//
// Approximation of THEORY.md section 2, core A. The exact constraint is on transform coefficients (quantisation
// cells); libavcodec does not export the coefficient levels, so the band is applied in the pixel domain:
//   minimise  lambda * TV(x)   subject to   |x - y| <= tau(QP),   0 <= x <= 255,
// where y is the decoded luma and tau = kappa * Delta(QP), Delta(QP) = 0.625 * 2^(QP/6) (H.264 quantiser step).
// Solved with the Chambolle-Pock primal-dual method. The per-frame QP comes from the decoder side data.
//
// usage: fe_tvbox INPUT OUTPUT.mkv [--lambda L] [--kappa K] [--iters N]

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/pixdesc.h>
#include <libavutil/video_enc_params.h>
}

namespace {

struct Params {
    float lambda = 10.0f;  // TV weight
    float kappa = 0.5f;    // band half-width in units of the quantiser step
    int iters = 100;       // Chambolle-Pock iterations
};

// Chambolle-Pock for: min_x lambda TV(x) + indicator(x in [lo, hi]).
// x is w*h floats, lo/hi are per-pixel bounds. Forward differences with Neumann boundaries.
void tv_box(std::vector<float> &x, const std::vector<float> &lo, const std::vector<float> &hi, int w, int h,
            float lambda, int iters) {
    const size_t n = size_t(w) * h;
    std::vector<float> px(n, 0.0f), py(n, 0.0f), xbar = x, xold = x;
    const float tau = 0.7f / std::sqrt(8.0f), sigma = 0.7f / std::sqrt(8.0f);
    for (int it = 0; it < iters; ++it) {
        // dual step: p <- proj_{|p| <= lambda}(p + sigma * grad(xbar))
        for (int y = 0; y < h; ++y)
            for (int xq = 0; xq < w; ++xq) {
                const size_t i = size_t(y) * w + xq;
                const float gx = (xq + 1 < w) ? xbar[i + 1] - xbar[i] : 0.0f;
                const float gy = (y + 1 < h) ? xbar[i + w] - xbar[i] : 0.0f;
                float ux = px[i] + sigma * gx, uy = py[i] + sigma * gy;
                const float norm = std::sqrt(ux * ux + uy * uy);
                const float s = (norm > lambda) ? lambda / norm : 1.0f;
                px[i] = ux * s;
                py[i] = uy * s;
            }
        // primal step: x <- proj_B(x - tau * div^T p), with div the adjoint of the forward gradient.
        xold = x;
        for (int y = 0; y < h; ++y)
            for (int xq = 0; xq < w; ++xq) {
                const size_t i = size_t(y) * w + xq;
                float div = 0.0f;
                if (xq == 0) div += px[i];
                else if (xq == w - 1) div += -px[i - 1];
                else div += px[i] - px[i - 1];
                if (y == 0) div += py[i];
                else if (y == h - 1) div += -py[i - w];
                else div += py[i] - py[i - w];
                const float v = x[i] + tau * div;  // -div^T p is the gradient step; here we subtract the adjoint
                x[i] = std::clamp(v, lo[i], hi[i]);
            }
        for (size_t i = 0; i < n; ++i) xbar[i] = 2.0f * x[i] - xold[i];
    }
}

}  // namespace

int main(int argc, char **argv) {
    if (argc < 3) {
        std::fprintf(stderr, "usage: %s INPUT OUTPUT.mkv [--lambda L] [--kappa K] [--iters N]\n", argv[0]);
        return 2;
    }
    Params p;
    for (int i = 3; i < argc; ++i) {
        const std::string a = argv[i];
        auto next = [&]() { return i + 1 < argc ? std::atof(argv[++i]) : 0.0; };
        if (a == "--lambda") p.lambda = float(next());
        else if (a == "--kappa") p.kappa = float(next());
        else if (a == "--iters") p.iters = int(next());
        else { std::fprintf(stderr, "unknown option %s\n", a.c_str()); return 2; }
    }

    AVFormatContext *fmt = nullptr;
    if (avformat_open_input(&fmt, argv[1], nullptr, nullptr) < 0 || avformat_find_stream_info(fmt, nullptr) < 0) return 1;
    const int vs = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
    if (vs < 0) return 1;
    AVCodecParameters *par = fmt->streams[vs]->codecpar;
    const AVCodec *codec = avcodec_find_decoder(par->codec_id);
    AVCodecContext *ctx = avcodec_alloc_context3(codec);
    avcodec_parameters_to_context(ctx, par);
    ctx->export_side_data |= AV_CODEC_EXPORT_DATA_VIDEO_ENC_PARAMS;
    if (avcodec_open2(ctx, codec, nullptr) < 0) return 1;
    if (ctx->pix_fmt != AV_PIX_FMT_YUV420P) {
        std::fprintf(stderr, "input must be 8-bit yuv420p\n");
        return 1;
    }
    const int w = ctx->width, h = ctx->height;
    const int cw = (w + 1) / 2, ch = (h + 1) / 2;
    const size_t n = size_t(w) * h;

    const std::string cmd = std::string("ffmpeg -v error -y -f rawvideo -pix_fmt yuv420p -s ") + std::to_string(w) + "x" +
                            std::to_string(h) + " -r 24000/1001 -i - -c:v ffv1 -pix_fmt yuv420p \"" + argv[2] + "\"";
    FILE *sink = popen(cmd.c_str(), "w");
    if (!sink) return 1;

    AVPacket *pkt = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    std::vector<float> x(n), lo(n), hi(n);
    std::vector<uint8_t> out(n);
    long frames = 0;

    auto handle = [&](AVFrame *f) {
        int qp = 0;
        if (const AVFrameSideData *sd = av_frame_get_side_data(f, AV_FRAME_DATA_VIDEO_ENC_PARAMS))
            qp = reinterpret_cast<AVVideoEncParams *>(sd->data)->qp;
        // H.264 quantiser step (8-bit): 0.625 * 2^(QP/6). The band half-width is kappa steps.
        const float tau = p.kappa * 0.625f * std::pow(2.0f, qp / 6.0f);
        for (int r = 0; r < h; ++r)
            for (int c = 0; c < w; ++c) {
                const size_t i = size_t(r) * w + c;
                const float y = f->data[0][size_t(r) * f->linesize[0] + c];
                x[i] = y;
                lo[i] = std::max(0.0f, y - tau);
                hi[i] = std::min(255.0f, y + tau);
            }
        tv_box(x, lo, hi, w, h, p.lambda, p.iters);
        for (size_t i = 0; i < n; ++i) out[i] = uint8_t(std::clamp(std::lround(x[i]), 0L, 255L));
        for (int r = 0; r < h; ++r) std::fwrite(out.data() + size_t(r) * w, 1, w, sink);
        for (int pl = 1; pl <= 2; ++pl)
            for (int r = 0; r < ch; ++r) std::fwrite(f->data[pl] + size_t(r) * f->linesize[pl], 1, cw, sink);
        ++frames;
    };

    while (av_read_frame(fmt, pkt) >= 0) {
        if (pkt->stream_index == vs) {
            avcodec_send_packet(ctx, pkt);
            while (avcodec_receive_frame(ctx, frame) == 0) { handle(frame); av_frame_unref(frame); }
        }
        av_packet_unref(pkt);
    }
    avcodec_send_packet(ctx, nullptr);
    while (avcodec_receive_frame(ctx, frame) == 0) { handle(frame); av_frame_unref(frame); }
    pclose(sink);
    std::fprintf(stderr, "frames=%ld lambda=%.2f kappa=%.2f iters=%d\n", frames, p.lambda, p.kappa, p.iters);
    av_packet_free(&pkt);
    av_frame_free(&frame);
    avcodec_free_context(&ctx);
    avformat_close_input(&fmt);
    return 0;
}
