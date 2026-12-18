/*
 * hevc_coding_probe: decode a video with the patched libavcodec and summarise the HEVC coding info per frame
 * (AV_FRAME_DATA_HEVC_CODING_INFO). Research tool for third_party/ffmpeg steps 2 and 3.
 *
 * usage: hevc_coding_probe INPUT [MAX_FRAMES] [frame]   (third argument "frame": enable frame threading)
 * output: CSV, one line per output frame:
 *   index,type,qp_mean,qp_min,qp_max,skip_frac,bs_ver_frac,bs_hor_frac,tu_mean_log2,intra_pu_frac
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/frame.h>
#include <libavutil/hevc_coding_info.h>

static int summarise(const AVFrame *f, int index)
{
    const AVFrameSideData *sd = av_frame_get_side_data(f, AV_FRAME_DATA_HEVC_CODING_INFO);
    const AVHEVCCodingInfo *info;
    size_t n_cb, n_bs, n_pu, i;
    double qsum = 0, tusum = 0;
    int qmin = 127, qmax = -128;
    size_t nskip = 0, nv = 0, nh = 0, nintra = 0;
    const int8_t *qp;
    const uint8_t *skip, *bv, *bh, *tu;
    const AVHEVCPUMotion *mv;

    if (!sd)
        return 0;
    info = (const AVHEVCCodingInfo *)sd->data;
    n_cb = (size_t)info->min_cb_w * info->min_cb_h;
    n_bs = (size_t)info->bs_w * info->bs_h;
    n_pu = (size_t)info->min_pu_w * info->min_pu_h;
    if (!n_cb || !n_bs || !n_pu) {
        fprintf(stderr, "frame %d: empty coding info\n", index);
        return 0;
    }
    qp = av_hevc_coding_info_qp((AVHEVCCodingInfo *)info);
    skip = av_hevc_coding_info_skip((AVHEVCCodingInfo *)info);
    bv = av_hevc_coding_info_bs_ver((AVHEVCCodingInfo *)info);
    bh = av_hevc_coding_info_bs_hor((AVHEVCCodingInfo *)info);
    tu = av_hevc_coding_info_tu_log2((AVHEVCCodingInfo *)info);
    mv = av_hevc_coding_info_mv((AVHEVCCodingInfo *)info);
    for (i = 0; i < n_cb; i++) {
        qsum += qp[i];
        if (qp[i] < qmin) qmin = qp[i];
        if (qp[i] > qmax) qmax = qp[i];
        nskip += skip[i] ? 1 : 0;
    }
    for (i = 0; i < n_bs; i++) {
        nv += bv[i] ? 1 : 0;
        nh += bh[i] ? 1 : 0;
        tusum += tu[i];
    }
    for (i = 0; i < n_pu; i++)
        nintra += mv[i].pred_flag == 0 ? 1 : 0;
    printf("%d,%c,%.2f,%d,%d,%.4f,%.4f,%.4f,%.3f,%.4f\n", index,
           av_get_picture_type_char(f->pict_type), qsum / n_cb, qmin, qmax,
           (double)nskip / n_cb, (double)nv / n_bs, (double)nh / n_bs, tusum / n_bs, (double)nintra / n_pu);
    return 1;
}

int main(int argc, char **argv)
{
    AVFormatContext *fmt = NULL;
    AVCodecContext *ctx = NULL;
    AVPacket *pkt = NULL;
    AVFrame *frame = NULL;
    int vs, index = 0, with_info = 0, max_frames = 1000000;
    int frame_threads = argc > 3 && strcmp(argv[3], "frame") == 0;
    const AVCodec *codec;
    int ret = 1;

    if (argc < 2)
        return 2;
    if (argc > 2)
        max_frames = atoi(argv[2]);
    if (avformat_open_input(&fmt, argv[1], NULL, NULL) < 0 || avformat_find_stream_info(fmt, NULL) < 0)
        goto end;
    vs = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    if (vs < 0)
        goto end;
    codec = avcodec_find_decoder(fmt->streams[vs]->codecpar->codec_id);
    ctx = avcodec_alloc_context3(codec);
    if (!ctx || avcodec_parameters_to_context(ctx, fmt->streams[vs]->codecpar) < 0)
        goto end;
    ctx->export_side_data |= AV_CODEC_EXPORT_DATA_VIDEO_ENC_PARAMS;
    /* Default: one thread, so the result is deterministic. "frame" enables frame threading (see README). */
    ctx->thread_count = 1;
    if (frame_threads) {
        ctx->thread_type  = FF_THREAD_FRAME;
        ctx->thread_count = 4;
    }
    if (avcodec_open2(ctx, codec, NULL) < 0)
        goto end;
    pkt = av_packet_alloc();
    frame = av_frame_alloc();
    if (!pkt || !frame)
        goto end;

    printf("index,type,qp_mean,qp_min,qp_max,skip_frac,bs_ver_frac,bs_hor_frac,tu_mean_log2,intra_pu_frac\n");
    while (index < max_frames && av_read_frame(fmt, pkt) >= 0) {
        if (pkt->stream_index == vs && avcodec_send_packet(ctx, pkt) >= 0) {
            while (avcodec_receive_frame(ctx, frame) == 0 && index < max_frames) {
                with_info += summarise(frame, index);
                index++;
                av_frame_unref(frame);
            }
        }
        av_packet_unref(pkt);
    }
    if (avcodec_send_packet(ctx, NULL) >= 0)
        while (index < max_frames && avcodec_receive_frame(ctx, frame) == 0) {
            with_info += summarise(frame, index);
            index++;
            av_frame_unref(frame);
        }
    fprintf(stderr, "frames=%d with_coding_info=%d threads=%s\n", index, with_info, frame_threads ? "frame" : "single");
    ret = with_info == index ? 0 : 1;
end:
    av_frame_free(&frame);
    av_packet_free(&pkt);
    avcodec_free_context(&ctx);
    avformat_close_input(&fmt);
    return ret;
}
