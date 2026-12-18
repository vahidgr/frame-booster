/*
 * hevc_coding_probe: decode a video with the patched libavcodec and summarise the HEVC coding info per frame
 * (AV_FRAME_DATA_HEVC_CODING_INFO). Research tool for third_party/ffmpeg step 2 and 3.
 *
 * usage: hevc_coding_probe INPUT [MAX_FRAMES]
 * output: one CSV line per frame: index,type,qp_mean,qp_min,qp_max,skip_frac,bs_ver_frac,bs_hor_frac
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/frame.h>
#include <libavutil/hevc_coding_info.h>

int main(int argc, char **argv)
{
    AVFormatContext *fmt = NULL;
    AVCodecContext *ctx = NULL;
    AVPacket *pkt = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    int vs, index = 0, max_frames = argc > 2 ? atoi(argv[2]) : 1000000;
    int with_info = 0;

    if (argc < 2 || avformat_open_input(&fmt, argv[1], NULL, NULL) < 0 || avformat_find_stream_info(fmt, NULL) < 0)
        return 1;
    vs = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    if (vs < 0)
        return 1;
    {
        const AVCodec *codec = avcodec_find_decoder(fmt->streams[vs]->codecpar->codec_id);
        ctx = avcodec_alloc_context3(codec);
        avcodec_parameters_to_context(ctx, fmt->streams[vs]->codecpar);
        ctx->export_side_data |= AV_CODEC_EXPORT_DATA_VIDEO_ENC_PARAMS;
        if (avcodec_open2(ctx, codec, NULL) < 0)
            return 1;
    }
    printf("index,type,qp_mean,qp_min,qp_max,skip_frac,bs_ver_frac,bs_hor_frac\n");

#define EMIT(f) do { \
    AVFrameSideData *sd = av_frame_get_side_data((f), AV_FRAME_DATA_HEVC_CODING_INFO); \
    if (sd) { \
        AVHEVCCodingInfo *info = (AVHEVCCodingInfo *)sd->data; \
        size_t n_cb = (size_t)info->min_cb_w * info->min_cb_h, n_bs = (size_t)info->bs_w * info->bs_h; \
        int8_t *qp = av_hevc_coding_info_qp(info); uint8_t *skip = av_hevc_coding_info_skip(info); \
        uint8_t *bv = av_hevc_coding_info_bs_ver(info), *bh = av_hevc_coding_info_bs_hor(info); \
        double qsum = 0; int qmin = 127, qmax = -128; size_t nskip = 0, nv = 0, nh = 0; size_t i; \
        for (i = 0; i < n_cb; i++) { qsum += qp[i]; if (qp[i] < qmin) qmin = qp[i]; if (qp[i] > qmax) qmax = qp[i]; nskip += skip[i] ? 1 : 0; } \
        for (i = 0; i < n_bs; i++) { nv += bv[i] ? 1 : 0; nh += bh[i] ? 1 : 0; } \
        printf("%d,%c,%.2f,%d,%d,%.4f,%.4f,%.4f\n", index, av_get_picture_type_char((f)->pict_type), \
               qsum / n_cb, qmin, qmax, (double)nskip / n_cb, (double)nv / n_bs, (double)nh / n_bs); \
        with_info++; \
    } \
    index++; \
} while (0)

    while (av_read_frame(fmt, pkt) >= 0 && index < max_frames) {
        if (pkt->stream_index == vs && avcodec_send_packet(ctx, pkt) == 0) {
            while (avcodec_receive_frame(ctx, frame) == 0) {
                EMIT(frame);
                av_frame_unref(frame);
            }
        }
        av_packet_unref(pkt);
    }
    avcodec_send_packet(ctx, NULL);
    while (avcodec_receive_frame(ctx, frame) == 0 && index < max_frames) {
        EMIT(frame);
        av_frame_unref(frame);
    }
    fprintf(stderr, "frames=%d with_coding_info=%d\n", index, with_info);
    av_frame_free(&frame);
    av_packet_free(&pkt);
    avcodec_free_context(&ctx);
    avformat_close_input(&fmt);
    return 0;
}
