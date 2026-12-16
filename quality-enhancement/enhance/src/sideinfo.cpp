// fe_sideinfo: decode a video and print, per frame, the side information the enhancement
// needs from the bitstream: picture type, frame QP, per-block QP offsets, and motion vectors.
//
// usage: fe_sideinfo INPUT
// output: CSV on stdout, one line per decoded frame.
//
// Source of the data: libavcodec exports it when the decoder is opened with
// AV_CODEC_EXPORT_DATA_VIDEO_ENC_PARAMS and AV_CODEC_EXPORT_DATA_MVS.
// Not every decoder exports both; the probe reports what is actually present.

#include <cmath>
#include <cstdio>
#include <cstdlib>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/motion_vector.h>
#include <libavutil/video_enc_params.h>
}

namespace {

struct FrameInfo {
    int index = 0;
    char picture_type = '?';
    int width = 0, height = 0;
    bool has_qp = false;
    int qp = 0;
    unsigned blocks = 0;
    double mean_block_delta_qp = 0.0;
    int mvs = 0;
    double mean_abs_mv = 0.0;
};

FrameInfo describe(const AVFrame *frame, int index) {
    FrameInfo info;
    info.index = index;
    info.width = frame->width;
    info.height = frame->height;
    info.picture_type = av_get_picture_type_char(frame->pict_type);

    if (const AVFrameSideData *sd = av_frame_get_side_data(frame, AV_FRAME_DATA_VIDEO_ENC_PARAMS)) {
        auto *params = reinterpret_cast<AVVideoEncParams *>(sd->data);
        info.has_qp = true;
        info.qp = params->qp;
        info.blocks = params->nb_blocks;
        double sum = 0.0;
        for (unsigned i = 0; i < params->nb_blocks; ++i) {
            AVVideoBlockParams *b = av_video_enc_params_block(params, i);
            sum += b->delta_qp;
        }
        info.mean_block_delta_qp = params->nb_blocks ? sum / params->nb_blocks : 0.0;
    }

    if (const AVFrameSideData *sd = av_frame_get_side_data(frame, AV_FRAME_DATA_MOTION_VECTORS)) {
        const size_t count = sd->size / sizeof(AVMotionVector);
        const auto *mvs = reinterpret_cast<const AVMotionVector *>(sd->data);
        double sum = 0.0;
        for (size_t i = 0; i < count; ++i) {
            const double dx = mvs[i].motion_x / static_cast<double>(mvs[i].motion_scale ? mvs[i].motion_scale : 1);
            const double dy = mvs[i].motion_y / static_cast<double>(mvs[i].motion_scale ? mvs[i].motion_scale : 1);
            sum += std::abs(dx) + std::abs(dy);
        }
        info.mvs = static_cast<int>(count);
        info.mean_abs_mv = count ? sum / count : 0.0;
    }
    return info;
}

void print_row(const FrameInfo &f) {
    std::printf("%d,%c,%dx%d,%d,%d,%u,%.3f,%d,%.3f\n", f.index, f.picture_type, f.width, f.height,
                f.has_qp ? 1 : 0, f.qp, f.blocks, f.mean_block_delta_qp, f.mvs, f.mean_abs_mv);
}

}  // namespace

int main(int argc, char **argv) {
    if (argc != 2) {
        std::fprintf(stderr, "usage: %s INPUT\n", argv[0]);
        return 2;
    }

    AVFormatContext *fmt = nullptr;
    if (avformat_open_input(&fmt, argv[1], nullptr, nullptr) < 0) {
        std::fprintf(stderr, "cannot open %s\n", argv[1]);
        return 1;
    }
    if (avformat_find_stream_info(fmt, nullptr) < 0) {
        std::fprintf(stderr, "cannot read stream info\n");
        return 1;
    }

    const int stream = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
    if (stream < 0) {
        std::fprintf(stderr, "no video stream\n");
        return 1;
    }
    AVCodecParameters *par = fmt->streams[stream]->codecpar;
    const AVCodec *codec = avcodec_find_decoder(par->codec_id);
    AVCodecContext *ctx = avcodec_alloc_context3(codec);
    avcodec_parameters_to_context(ctx, par);
    ctx->export_side_data |= AV_CODEC_EXPORT_DATA_VIDEO_ENC_PARAMS | AV_CODEC_EXPORT_DATA_MVS;
    if (avcodec_open2(ctx, codec, nullptr) < 0) {
        std::fprintf(stderr, "cannot open decoder\n");
        return 1;
    }

    std::printf("index,type,size,has_qp,qp,blocks,mean_block_delta_qp,mvs,mean_abs_mv\n");
    AVPacket *pkt = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    int index = 0;
    bool any_qp = false, any_mv = false;

    auto drain = [&]() {
        while (avcodec_receive_frame(ctx, frame) == 0) {
            FrameInfo info = describe(frame, index++);
            any_qp = any_qp || info.has_qp;
            any_mv = any_mv || info.mvs > 0;
            print_row(info);
            av_frame_unref(frame);
        }
    };

    while (av_read_frame(fmt, pkt) >= 0) {
        if (pkt->stream_index == stream) {
            avcodec_send_packet(ctx, pkt);
            drain();
        }
        av_packet_unref(pkt);
    }
    avcodec_send_packet(ctx, nullptr);
    drain();

    std::fprintf(stderr, "frames=%d  qp_exported=%s  mvs_exported=%s\n", index,
                 any_qp ? "yes" : "no", any_mv ? "yes" : "no");

    av_packet_free(&pkt);
    av_frame_free(&frame);
    avcodec_free_context(&ctx);
    avformat_close_input(&fmt);
    return 0;
}
