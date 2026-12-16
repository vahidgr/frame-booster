// fe_fuse: QP-aware, motion-compensated recursive temporal fusion of luma (8-bit yuv420p input).
//
// Model (THEORY.md section 3, alpha = 0 in this version):
//   prediction  x^- = W x_hat_{t-1}          W: quarter-pixel block motion (own estimation, bilinear warp)
//   prior var   P^- = P_{t-1}^W + Q
//   noise var   R   = q(QP) + M_hat          q: quantiser noise from the frame QP, M_hat: warp error
//   innovation  d   = y_t - x^-
//   robust      z   = d / sqrt(P^- + R),  omega = min(1, c / |z|)  (zero when |z| > 4.685)
//   gain        K   = omega P^- / (omega P^- + R)
//   update      x_hat = x^- + K d,  P = (1 - K) P^-
//
// The motion is estimated here, not taken from the bitstream, so the same code serves HEVC.
// The frame QP is read from the H.264 decoder (exported side data).
//
// usage: fe_fuse INPUT OUTPUT.mkv [--q Q] [--qscale S] [--huber C] [--radius R] [--plain] [--off]
//   --plain : omega = 1 (no robust weighting)
//   --off   : output equals the input (baseline)
// Output: FFV1 Matroska with the fused luma and the input chroma.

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
    float Q = 4.0f;        // process noise variance per frame (8-bit units^2)
    float qscale = 1.0f;   // quantiser noise scale: q(QP) = qscale * 2^((QP - 12) / 3)
    float huber = 1.345f;  // Huber threshold on the standardised innovation
    int radius = 8;        // integer block-matching search radius (pixels)
    bool plain = false;
    bool off = false;
    bool predict = false;  // diagnostic: output the warped previous frame only
    bool window = false;   // non-recursive motion-compensated window (t-1, t, t+1) from input frames
    float sigma = 4.0f;    // window mode: noise standard deviation in grey levels (Huber scale)
};

constexpr int kBlock = 8;

struct Stats {
    long samples = 0;
    long rejected = 0;
};

float quant_noise(int qp, const Params &p) {
    return p.qscale * std::pow(2.0f, (qp - 12) / 3.0f);
}

// Bilinear sample of a w x h float plane at (x, y), clamped to the frame.
inline float sample(const float *plane, int w, int h, float x, float y) {
    x = std::clamp(x, 0.0f, float(w - 1));
    y = std::clamp(y, 0.0f, float(h - 1));
    const int x0 = int(x), y0 = int(y);
    const int x1 = std::min(x0 + 1, w - 1), y1 = std::min(y0 + 1, h - 1);
    const float fx = x - x0, fy = y - y0;
    const float a = plane[size_t(y0) * w + x0], b = plane[size_t(y0) * w + x1];
    const float c = plane[size_t(y1) * w + x0], d = plane[size_t(y1) * w + x1];
    return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy;
}

// Quarter-pixel block motion: cur(x, y) ~ prev(x + vx, y + vy), one vector per 8x8 block.
void block_motion(const std::vector<float> &prev, const std::vector<float> &cur, int w, int h, int radius,
                  std::vector<float> &vx, std::vector<float> &vy) {
    const int bw = (w + kBlock - 1) / kBlock, bh = (h + kBlock - 1) / kBlock;
    vx.assign(size_t(bw) * bh, 0.0f);
    vy.assign(size_t(bw) * bh, 0.0f);
    for (int by = 0; by < bh; ++by) {
        for (int bx = 0; bx < bw; ++bx) {
            const int x0 = bx * kBlock, y0 = by * kBlock;
            const int x1 = std::min(x0 + kBlock, w), y1 = std::min(y0 + kBlock, h);
            auto cost = [&](float dx, float dy) {
                float sad = 0.0f;
                for (int y = y0; y < y1; ++y)
                    for (int x = x0; x < x1; ++x)
                        sad += std::fabs(cur[size_t(y) * w + x] - sample(prev.data(), w, h, x + dx, y + dy));
                return sad;
            };
            // Integer full search. Ties go to the zero vector, so flat areas do not drift.
            float best = cost(0.0f, 0.0f), bx_ = 0.0f, by_ = 0.0f;
            for (int dy = -radius; dy <= radius; ++dy)
                for (int dx = -radius; dx <= radius; ++dx) {
                    const float c = cost(float(dx), float(dy));
                    if (c < best) { best = c; bx_ = float(dx); by_ = float(dy); }
                }
            // Quarter-pixel refinement around the integer winner.
            const float ix = bx_, iy = by_;
            for (int qy = -3; qy <= 3; ++qy)
                for (int qx = -3; qx <= 3; ++qx) {
                    const float cx = ix + qx * 0.25f, cy = iy + qy * 0.25f;
                    const float c = cost(cx, cy);
                    if (c < best) { best = c; bx_ = cx; by_ = cy; }
                }
            vx[size_t(by) * bw + bx] = bx_;
            vy[size_t(by) * bw + bx] = by_;
        }
    }
}

// Non-recursive motion-compensated window fusion (THEORY.md section 3, equation for weighted averages).
// cur is estimated from itself and its motion-compensated neighbours in the INPUT, so no sample is resampled twice.
// Each neighbour contributes with a Huber weight on its innovation: min(1, c sigma / |d|).
void window_fuse(const std::vector<float> &prev, const std::vector<float> &cur, const std::vector<float> &next,
                 bool has_prev, bool has_next, int w, int h, const Params &p, std::vector<float> &out) {
    const size_t n = size_t(w) * h;
    out = cur;
    std::vector<float> num(cur), den(n, 1.0f);
    const float c = p.huber * p.sigma;
    const int planes[2] = {has_prev ? 0 : -1, has_next ? 1 : -1};
    for (int k = 0; k < 2; ++k) {
        if (planes[k] < 0) continue;
        const std::vector<float> &nb = (planes[k] == 0) ? prev : next;
        std::vector<float> vx, vy;
        block_motion(nb, cur, w, h, p.radius, vx, vy);
        const int bw = (w + kBlock - 1) / kBlock;
        for (int y = 0; y < h; ++y)
            for (int x = 0; x < w; ++x) {
                const size_t i = size_t(y) * w + x;
                const int b = (y / kBlock) * bw + (x / kBlock);
                const float v = sample(nb.data(), w, h, x + vx[b], y + vy[b]);
                const float d = std::fabs(cur[i] - v);
                const float wt = (d <= c) ? 1.0f : c / d;
                num[i] += wt * v;
                den[i] += wt;
            }
    }
    for (size_t i = 0; i < n; ++i) out[i] = num[i] / den[i];
}

class Fuser {
public:
    Fuser(int w, int h, const Params &p) : w_(w), h_(h), p_(p) {}

    // luma: input 8-bit Y plane (w*h). qp: frame QP. out: fused 8-bit Y.
    void step(const std::vector<uint8_t> &luma8, int qp, std::vector<uint8_t> &out, Stats &st) {
        const size_t n = size_t(w_) * h_;
        std::vector<float> cur(n);
        for (size_t i = 0; i < n; ++i) cur[i] = float(luma8[i]);
        const float q = quant_noise(qp, p_);

        if (!primed_) {
            xhat_ = cur;
            P_.assign(n, q);
            prev_in_ = cur;
            primed_ = true;
            emit(out);
            return;
        }

        block_motion(prev_in_, cur, w_, h_, p_.radius, vx_, vy_);
        const int bw = (w_ + kBlock - 1) / kBlock;

        std::vector<float> xnew(n), Pnew(n);
        for (int y = 0; y < h_; ++y) {
            for (int x = 0; x < w_; ++x) {
                const size_t i = size_t(y) * w_ + x;
                const int b = (y / kBlock) * bw + (x / kBlock);
                const float xw = sample(xhat_.data(), w_, h_, x + vx_[b], y + vy_[b]);
                const float Pm = std::max(0.0f, P_[size_t(std::clamp(int(std::lround(y + vy_[b])), 0, h_ - 1)) * w_ +
                                                  std::clamp(int(std::lround(x + vx_[b])), 0, w_ - 1)]) + p_.Q;
                const float d = cur[i] - xw;

                // Local warp-error estimate: mean squared innovation over a 3x3 window, minus the quantiser noise.
                float M = 0.0f;
                for (int oy = -1; oy <= 1; ++oy)
                    for (int ox = -1; ox <= 1; ++ox) {
                        const int yy = std::clamp(y + oy, 0, h_ - 1), xx = std::clamp(x + ox, 0, w_ - 1);
                        const int bk = (yy / kBlock) * bw + (xx / kBlock);
                        const float dk = cur[size_t(yy) * w_ + xx] -
                                         sample(xhat_.data(), w_, h_, xx + vx_[bk], yy + vy_[bk]);
                        M += dk * dk;
                    }
                M = std::max(0.0f, M / 9.0f - q);
                const float R = q + M + 1e-3f;

                float omega = 1.0f;
                if (!p_.plain) {
                    const float z = std::fabs(d) / std::sqrt(Pm + R);
                    if (z > 4.685f) omega = 0.0f;
                    else if (z > p_.huber) omega = p_.huber / z;
                    st.rejected += (omega < 1.0f) ? 1 : 0;
                }
                st.samples++;

                const float K = p_.predict ? 0.0f : omega * Pm / (omega * Pm + R);
                xnew[i] = xw + K * d;
                Pnew[i] = std::max((1.0f - K) * Pm, 1e-3f);
            }
        }
        xhat_.swap(xnew);
        P_.swap(Pnew);
        prev_in_ = cur;
        emit(out);
    }

private:
    void emit(std::vector<uint8_t> &out) const {
        const size_t n = size_t(w_) * h_;
        out.resize(n);
        for (size_t i = 0; i < n; ++i) out[i] = uint8_t(std::clamp(std::lround(xhat_[i]), 0L, 255L));
    }

    int w_, h_;
    Params p_;
    bool primed_ = false;
    std::vector<float> xhat_, P_, prev_in_;
    std::vector<float> vx_, vy_;
};

}  // namespace

int main(int argc, char **argv) {
    if (argc < 3) {
        std::fprintf(stderr, "usage: %s INPUT OUTPUT.mkv [--q Q] [--qscale S] [--huber C] [--radius R] [--plain] [--off]\n", argv[0]);
        return 2;
    }
    Params p;
    for (int i = 3; i < argc; ++i) {
        const std::string a = argv[i];
        auto next = [&]() { return i + 1 < argc ? std::atof(argv[++i]) : 0.0; };
        if (a == "--q") p.Q = float(next());
        else if (a == "--qscale") p.qscale = float(next());
        else if (a == "--huber") p.huber = float(next());
        else if (a == "--radius") p.radius = int(next());
        else if (a == "--plain") p.plain = true;
        else if (a == "--off") p.off = true;
        else if (a == "--predict") p.predict = true;
        else if (a == "--window") p.window = true;
        else if (a == "--sigma") p.sigma = float(next());
        else { std::fprintf(stderr, "unknown option %s\n", a.c_str()); return 2; }
    }

    AVFormatContext *fmt = nullptr;
    if (avformat_open_input(&fmt, argv[1], nullptr, nullptr) < 0 || avformat_find_stream_info(fmt, nullptr) < 0) {
        std::fprintf(stderr, "cannot open %s\n", argv[1]);
        return 1;
    }
    const int vs = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
    if (vs < 0) return 1;
    AVCodecParameters *par = fmt->streams[vs]->codecpar;
    const AVCodec *codec = avcodec_find_decoder(par->codec_id);
    AVCodecContext *ctx = avcodec_alloc_context3(codec);
    avcodec_parameters_to_context(ctx, par);
    ctx->export_side_data |= AV_CODEC_EXPORT_DATA_VIDEO_ENC_PARAMS;
    if (avcodec_open2(ctx, codec, nullptr) < 0) return 1;
    if (ctx->pix_fmt != AV_PIX_FMT_YUV420P) {
        std::fprintf(stderr, "input must be 8-bit yuv420p (got %s)\n", av_get_pix_fmt_name(ctx->pix_fmt));
        return 1;
    }
    const int w = ctx->width, h = ctx->height;
    const int cw = (w + 1) / 2, ch = (h + 1) / 2;

    const std::string cmd = std::string("ffmpeg -v error -y -f rawvideo -pix_fmt yuv420p -s ") + std::to_string(w) + "x" +
                            std::to_string(h) + " -r 24000/1001 -i - -c:v ffv1 -pix_fmt yuv420p \"" + argv[2] + "\"";
    FILE *sink = popen(cmd.c_str(), "w");
    if (!sink) return 1;

    Fuser fuser(w, h, p);
    Stats st;
    std::vector<uint8_t> luma(size_t(w) * h), fused;
    AVPacket *pkt = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    long frames = 0;
    double qp_sum = 0.0;

    // Window mode buffers every frame (prototype: O(frames) memory; a sliding window comes later).
    struct Stored { std::vector<uint8_t> y, u, v; int qp; };
    std::vector<Stored> store;
    auto write_planes = [&](const std::vector<uint8_t> &yy, const std::vector<uint8_t> &uu, const std::vector<uint8_t> &vv) {
        std::fwrite(yy.data(), 1, yy.size(), sink);
        std::fwrite(uu.data(), 1, uu.size(), sink);
        std::fwrite(vv.data(), 1, vv.size(), sink);
    };

    auto handle = [&](AVFrame *f) {
        for (int r = 0; r < h; ++r) std::memcpy(luma.data() + size_t(r) * w, f->data[0] + size_t(r) * f->linesize[0], w);
        int qp = 0;
        if (const AVFrameSideData *sd = av_frame_get_side_data(f, AV_FRAME_DATA_VIDEO_ENC_PARAMS))
            qp = reinterpret_cast<AVVideoEncParams *>(sd->data)->qp;
        qp_sum += qp;
        if (p.window) {
            Stored st_;
            st_.y = luma;
            st_.qp = qp;
            st_.u.resize(size_t(cw) * ch);
            st_.v.resize(size_t(cw) * ch);
            for (int r = 0; r < ch; ++r) {
                std::memcpy(st_.u.data() + size_t(r) * cw, f->data[1] + size_t(r) * f->linesize[1], cw);
                std::memcpy(st_.v.data() + size_t(r) * cw, f->data[2] + size_t(r) * f->linesize[2], cw);
            }
            store.push_back(std::move(st_));
            ++frames;
            return;
        }
        if (p.off) fused = luma;
        else fuser.step(luma, qp, fused, st);
        for (int r = 0; r < h; ++r) std::fwrite(fused.data() + size_t(r) * w, 1, w, sink);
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

    if (p.window) {
        const size_t n = size_t(w) * h;
        std::vector<float> prevf(n), curf(n), nextf(n), outf(n);
        for (size_t t = 0; t < store.size(); ++t) {
            const bool hp = t > 0, hn = t + 1 < store.size();
            auto to_float = [&](const std::vector<uint8_t> &src, std::vector<float> &dst) {
                for (size_t i = 0; i < n; ++i) dst[i] = float(src[i]);
            };
            if (hp) to_float(store[t - 1].y, prevf);
            to_float(store[t].y, curf);
            if (hn) to_float(store[t + 1].y, nextf);
            window_fuse(prevf, curf, nextf, hp, hn, w, h, p, outf);
            std::vector<uint8_t> yo(n);
            for (size_t i = 0; i < n; ++i) yo[i] = uint8_t(std::clamp(std::lround(outf[i]), 0L, 255L));
            write_planes(yo, store[t].u, store[t].v);
        }
    }

    pclose(sink);
    std::fprintf(stderr, "frames=%ld  mean_qp=%.2f  rejected=%.4f  mode=%s\n", frames,
                 frames ? qp_sum / frames : 0.0, st.samples ? double(st.rejected) / st.samples : 0.0,
                 p.window ? "window" : (p.off ? "off" : (p.plain ? "plain" : "robust")));
    av_packet_free(&pkt);
    av_frame_free(&frame);
    avcodec_free_context(&ctx);
    avformat_close_input(&fmt);
    return 0;
}
