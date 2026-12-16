// fe_fuse: non-recursive motion-compensated temporal fusion of 8-bit yuv420p video (luma fused, chroma copied).
//
// For frame t, the estimate is a Huber-weighted average of the input frames t-1, t, t+1 warped to t:
//   x_hat(p) = sum_n w_n(p) v_n(p) / sum_n w_n(p),   v_n(p) = frame_n(p + m_n(p)),
//   w_n(p)   = min(1, c sigma / |frame_t(p) - v_n(p)|),   c = 1.345 (Huber).
// Warps use a smooth motion field: the 8x8 block vectors are bilinearly interpolated at each pixel,
// so the vector changes gradually across block edges (this removes the block seams of the first prototype).
//
// Motion source:
//   own     : block matching in this tool (quarter-pixel, radius R)
//   decoder : the H.264 decoder's vectors (needs a P-only stream, so each vector points to the previous frame)
//
// usage: fe_fuse INPUT OUTPUT.mkv [--mv own|decoder] [--sigma S] [--radius R] [--mvsign +1|-1] [--off]
// Output: FFV1 Matroska. Frames are buffered in memory (prototype).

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
#include <libavutil/motion_vector.h>
#include <libavutil/pixdesc.h>
#include <libavutil/video_enc_params.h>
}

namespace {

constexpr int kBlock = 8;

struct Params {
    float sigma = 3.0f;     // noise standard deviation in grey levels (Huber scale)
    float huber = 1.345f;   // Huber constant
    int radius = 8;         // integer block-matching search radius
    bool decoder_mv = false;
    float mvsign = -1.0f;   // decoder vectors: convention check (+1 or -1)
    bool off = false;
};

// Block-level vector field, one (x, y) per 8x8 block.
struct Field {
    int bw = 0, bh = 0;
    std::vector<float> x, y;
    void resize(int nbw, int nbh) { bw = nbw; bh = nbh; x.assign(size_t(nbw) * nbh, 0.0f); y.assign(x.size(), 0.0f); }
};

// Bilinear sample of a w x h plane at (x, y), clamped to the frame.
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

// Smooth vector at pixel (x, y): bilinear interpolation of the block vectors at the block centres.
inline void smooth_vector(const Field &f, int x, int y, float &vx, float &vy) {
    const float u = std::clamp((x + 0.5f) / kBlock - 0.5f, 0.0f, float(f.bw - 1));
    const float v = std::clamp((y + 0.5f) / kBlock - 0.5f, 0.0f, float(f.bh - 1));
    const int i0 = int(u), j0 = int(v);
    const int i1 = std::min(i0 + 1, f.bw - 1), j1 = std::min(j0 + 1, f.bh - 1);
    const float fx = u - i0, fy = v - j0;
    auto at = [&](const std::vector<float> &a, int i, int j) { return a[size_t(j) * f.bw + i]; };
    vx = (at(f.x, i0, j0) * (1 - fx) + at(f.x, i1, j0) * fx) * (1 - fy) + (at(f.x, i0, j1) * (1 - fx) + at(f.x, i1, j1) * fx) * fy;
    vy = (at(f.y, i0, j0) * (1 - fx) + at(f.y, i1, j0) * fx) * (1 - fy) + (at(f.y, i0, j1) * (1 - fx) + at(f.y, i1, j1) * fx) * fy;
}

// Quarter-pixel block matching: cur(p) ~ ref(p + v), one vector per block.
Field block_match(const std::vector<float> &ref, const std::vector<float> &cur, int w, int h, int radius) {
    Field f;
    f.resize((w + kBlock - 1) / kBlock, (h + kBlock - 1) / kBlock);
    for (int by = 0; by < f.bh; ++by)
        for (int bx = 0; bx < f.bw; ++bx) {
            const int x0 = bx * kBlock, y0 = by * kBlock;
            const int x1 = std::min(x0 + kBlock, w), y1 = std::min(y0 + kBlock, h);
            auto cost = [&](float dx, float dy) {
                float sad = 0.0f;
                for (int y = y0; y < y1; ++y)
                    for (int x = x0; x < x1; ++x)
                        sad += std::fabs(cur[size_t(y) * w + x] - sample(ref.data(), w, h, x + dx, y + dy));
                return sad;
            };
            float best = cost(0.0f, 0.0f), bx_ = 0.0f, by_ = 0.0f;
            for (int dy = -radius; dy <= radius; ++dy)
                for (int dx = -radius; dx <= radius; ++dx) {
                    const float c = cost(float(dx), float(dy));
                    if (c < best) { best = c; bx_ = float(dx); by_ = float(dy); }
                }
            const float ix = bx_, iy = by_;
            for (int qy = -3; qy <= 3; ++qy)
                for (int qx = -3; qx <= 3; ++qx) {
                    const float cx = ix + qx * 0.25f, cy = iy + qy * 0.25f;
                    const float c = cost(cx, cy);
                    if (c < best) { best = c; bx_ = cx; by_ = cy; }
                }
            f.x[size_t(by) * f.bw + bx] = bx_;
            f.y[size_t(by) * f.bw + bx] = by_;
        }
    return f;
}

// Fuse frame t from its neighbours. fields[0]: vectors that map cur -> prev, fields[1]: cur -> next.
void window_fuse(const std::vector<float> &cur, const std::vector<float> &prev, const std::vector<float> &next,
                 const Field *fields[2], bool has_prev, bool has_next, int w, int h, const Params &p,
                 std::vector<float> &out) {
    const size_t n = size_t(w) * h;
    std::vector<float> num(cur), den(n, 1.0f);
    const float c = p.huber * p.sigma;
    for (int k = 0; k < 2; ++k) {
        if (k == 0 && !has_prev) continue;
        if (k == 1 && !has_next) continue;
        const std::vector<float> &nb = (k == 0) ? prev : next;
        const Field &f = *fields[k];
        for (int y = 0; y < h; ++y)
            for (int x = 0; x < w; ++x) {
                const size_t i = size_t(y) * w + x;
                float vx, vy;
                smooth_vector(f, x, y, vx, vy);
                const float v = sample(nb.data(), w, h, x + vx, y + vy);
                const float d = std::fabs(cur[i] - v);
                const float wt = (d <= c) ? 1.0f : c / d;
                num[i] += wt * v;
                den[i] += wt;
            }
    }
    out.resize(n);
    for (size_t i = 0; i < n; ++i) out[i] = num[i] / den[i];
}

// Per-frame data kept for the window.
struct Stored {
    std::vector<uint8_t> y, u, v;
    int qp = 0;
    Field mv_prev, mv_next;   // decoder vectors (pixels): cur -> prev (source -1), cur -> next (source +1)
    bool has_prev_mv = false, has_next_mv = false;
};

// Build block-level decoder vectors from exported AVMotionVector side data.
// Each vector is assigned to every 8x8 block whose top-left corner lies inside its destination rectangle.
void fill_decoder_fields(const AVFrame *f, int w, int h, Stored &s, int mvsign) {
    // Always allocate zero fields, so an intra frame (no vectors) falls back to zero motion instead of reading empty data.
    s.mv_prev.resize((w + kBlock - 1) / kBlock, (h + kBlock - 1) / kBlock);
    s.mv_next.resize(s.mv_prev.bw, s.mv_prev.bh);
    const AVFrameSideData *sd = av_frame_get_side_data(f, AV_FRAME_DATA_MOTION_VECTORS);
    if (!sd) return;
    const auto *mvs = reinterpret_cast<const AVMotionVector *>(sd->data);
    const size_t count = sd->size / sizeof(AVMotionVector);
    for (size_t k = 0; k < count; ++k) {
        const AVMotionVector &m = mvs[k];
        const float scale = m.motion_scale ? float(m.motion_scale) : 1.0f;
        const float dx = mvsign * m.motion_x / scale, dy = mvsign * m.motion_y / scale;
        Field &field = (m.source < 0) ? s.mv_prev : s.mv_next;
        if (m.source < 0) s.has_prev_mv = true; else s.has_next_mv = true;
        for (int by = 0; by < field.bh; ++by)
            for (int bx = 0; bx < field.bw; ++bx) {
                const int px = bx * kBlock, py = by * kBlock;
                if (px >= m.dst_x && px < m.dst_x + m.w && py >= m.dst_y && py < m.dst_y + m.h) {
                    field.x[size_t(by) * field.bw + bx] = dx;
                    field.y[size_t(by) * field.bw + bx] = dy;
                }
            }
    }
}

}  // namespace

int main(int argc, char **argv) {
    if (argc < 3) {
        std::fprintf(stderr, "usage: %s INPUT OUTPUT.mkv [--mv own|decoder] [--sigma S] [--radius R] [--mvsign +1|-1] [--off]\n", argv[0]);
        return 2;
    }
    Params p;
    for (int i = 3; i < argc; ++i) {
        const std::string a = argv[i];
        auto next = [&]() { return i + 1 < argc ? std::atof(argv[++i]) : 0.0; };
        if (a == "--sigma") p.sigma = float(next());
        else if (a == "--radius") p.radius = int(next());
        else if (a == "--mvsign") p.mvsign = float(next());
        else if (a == "--mv") { const std::string m = i + 1 < argc ? argv[++i] : ""; p.decoder_mv = (m == "decoder"); }
        else if (a == "--off") p.off = true;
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
    ctx->export_side_data |= AV_CODEC_EXPORT_DATA_VIDEO_ENC_PARAMS | AV_CODEC_EXPORT_DATA_MVS;
    if (avcodec_open2(ctx, codec, nullptr) < 0) return 1;
    if (ctx->pix_fmt != AV_PIX_FMT_YUV420P) {
        std::fprintf(stderr, "input must be 8-bit yuv420p (got %s)\n", av_get_pix_fmt_name(ctx->pix_fmt));
        return 1;
    }
    const int w = ctx->width, h = ctx->height;
    const int cw = (w + 1) / 2, ch = (h + 1) / 2;
    const size_t n = size_t(w) * h;

    std::vector<Stored> store;
    AVPacket *pkt = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    double qp_sum = 0.0;

    auto keep = [&](AVFrame *f) {
        Stored s;
        s.y.resize(n);
        for (int r = 0; r < h; ++r) std::memcpy(s.y.data() + size_t(r) * w, f->data[0] + size_t(r) * f->linesize[0], w);
        s.u.resize(size_t(cw) * ch);
        s.v.resize(size_t(cw) * ch);
        for (int r = 0; r < ch; ++r) {
            std::memcpy(s.u.data() + size_t(r) * cw, f->data[1] + size_t(r) * f->linesize[1], cw);
            std::memcpy(s.v.data() + size_t(r) * cw, f->data[2] + size_t(r) * f->linesize[2], cw);
        }
        if (const AVFrameSideData *sd = av_frame_get_side_data(f, AV_FRAME_DATA_VIDEO_ENC_PARAMS))
            s.qp = reinterpret_cast<AVVideoEncParams *>(sd->data)->qp;
        qp_sum += s.qp;
        if (p.decoder_mv) fill_decoder_fields(f, w, h, s, int(p.mvsign));
        store.push_back(std::move(s));
    };

    while (av_read_frame(fmt, pkt) >= 0) {
        if (pkt->stream_index == vs) {
            avcodec_send_packet(ctx, pkt);
            while (avcodec_receive_frame(ctx, frame) == 0) { keep(frame); av_frame_unref(frame); }
        }
        av_packet_unref(pkt);
    }
    avcodec_send_packet(ctx, nullptr);
    while (avcodec_receive_frame(ctx, frame) == 0) { keep(frame); av_frame_unref(frame); }

    const std::string cmd = std::string("ffmpeg -v error -y -f rawvideo -pix_fmt yuv420p -s ") + std::to_string(w) + "x" +
                            std::to_string(h) + " -r 24000/1001 -i - -c:v ffv1 -pix_fmt yuv420p \"" + argv[2] + "\"";
    FILE *sink = popen(cmd.c_str(), "w");
    if (!sink) return 1;

    std::vector<float> prevf(n), curf(n), nextf(n), outf;
    std::vector<uint8_t> yo(n);
    long missing_mv = 0;
    for (size_t t = 0; t < store.size(); ++t) {
        const bool hp = t > 0, hn = t + 1 < store.size();
        auto to_float = [&](const std::vector<uint8_t> &src, std::vector<float> &dst) {
            for (size_t i = 0; i < n; ++i) dst[i] = float(src[i]);
        };
        to_float(store[t].y, curf);
        if (hp) to_float(store[t - 1].y, prevf);
        if (hn) to_float(store[t + 1].y, nextf);

        Field own_prev, own_next;
        const Field *fields[2];
        if (p.off) {
            outf = curf;
        } else {
            Field neg_next;
            if (p.decoder_mv) {
                if (hp && !store[t].has_prev_mv) ++missing_mv;
                fields[0] = &store[t].mv_prev;
                // Forward neighbour: the next frame's vectors point back to this frame; negate them.
                if (hn) {
                    neg_next = store[t + 1].mv_prev;
                    for (auto &v : neg_next.x) v = -v;
                    for (auto &v : neg_next.y) v = -v;
                }
                fields[1] = &neg_next;
            } else {
                if (hp) own_prev = block_match(prevf, curf, w, h, p.radius);
                if (hn) own_next = block_match(nextf, curf, w, h, p.radius);
                fields[0] = &own_prev;
                fields[1] = &own_next;
            }
            window_fuse(curf, prevf, nextf, fields, hp, hn, w, h, p, outf);
        }
        for (size_t i = 0; i < n; ++i) yo[i] = uint8_t(std::clamp(std::lround(outf[i]), 0L, 255L));
        std::fwrite(yo.data(), 1, n, sink);
        std::fwrite(store[t].u.data(), 1, store[t].u.size(), sink);
        std::fwrite(store[t].v.data(), 1, store[t].v.size(), sink);
    }
    pclose(sink);
    std::fprintf(stderr, "frames=%zu  mean_qp=%.2f  mode=%s  missing_prev_mv=%ld\n", store.size(),
                 store.empty() ? 0.0 : qp_sum / store.size(), p.off ? "off" : (p.decoder_mv ? "decoder" : "own"),
                 missing_mv);
    av_packet_free(&pkt);
    av_frame_free(&frame);
    avcodec_free_context(&ctx);
    avformat_close_input(&fmt);
    return 0;
}
