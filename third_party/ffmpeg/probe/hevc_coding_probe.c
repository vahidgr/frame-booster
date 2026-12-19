/*
 * hevc_coding_probe: decode a video with the patched libavcodec and summarise the HEVC coding info per frame
 * (AV_FRAME_DATA_HEVC_CODING_INFO). Research tool for third_party/ffmpeg steps 2 and 3.
 *
 * usage: hevc_coding_probe INPUT [MAX_FRAMES] [frame|single] [DUMP_DIR]
 *   DUMP_DIR: write each frame's payload to DUMP_DIR/frame_NNNNN.bin (output order)
 * output: CSV, one line per output frame:
 *   index,type,qp_mean,qp_min,qp_max,skip_frac,bs_ver_frac,bs_hor_frac,tu_mean_log2,intra_pu_frac
 * exit status: 0 only if every frame carried a well-formed payload and no decode error occurred.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/frame.h>
#include <libavutil/hevc_coding_info.h>


static const char *dump_dir = NULL;

static void dump_payload(const AVFrameSideData *sd, int index)
{
    char path[1024];
    FILE *fp;
    if (!dump_dir)
        return;
    snprintf(path, sizeof(path), "%s/frame_%05d.bin", dump_dir, index);
    fp = fopen(path, "wb");
    if (!fp) {
        fprintf(stderr, "cannot write %s (does the dump directory exist?)\n", path);
        exit(2);
    }
    if (fwrite(sd->data, 1, sd->size, fp) != sd->size || fclose(fp) != 0) {
        fprintf(stderr, "write failed for %s\n", path);
        exit(2);
    }
}

/* Returns 1 when the frame had a well-formed payload that was printed, 0 when it had none, -1 when malformed. */
static int summarise(const AVFrame *f, int index)
{
    const AVFrameSideData *sd = av_frame_get_side_data(f, AV_FRAME_DATA_HEVC_CODING_INFO);
    AVHEVCCodingInfo *info;
    size_t n_cb, n_bs, n_pu, expected, i;
    double qsum = 0, tusum = 0;
    int qmin = 127, qmax = -128;
    size_t nskip = 0, nv = 0, nh = 0, nintra = 0;
    const int8_t *qp;
    const uint8_t *skip, *bv, *bh, *tu;
    const AVHEVCPUMotion *mv;

    if (!sd)
        return 0;
    if (sd->size < sizeof(AVHEVCCodingInfo)) {
        fprintf(stderr, "frame %d: payload smaller than its header\n", index);
        return -1;
    }
    info = (AVHEVCCodingInfo *)sd->data;
    n_cb = (size_t)info->min_cb_w * info->min_cb_h;
    n_bs = (size_t)info->bs_w * info->bs_h;
    n_pu = (size_t)info->min_pu_w * info->min_pu_h;
    expected = sizeof(AVHEVCCodingInfo) + n_pu * sizeof(AVHEVCPUMotion) + 2 * n_cb + 4 * n_bs;
    if (!n_cb || !n_bs || !n_pu || sd->size != expected) {
        fprintf(stderr, "frame %d: payload size %zu, expected %zu\n", index, (size_t)sd->size, expected);
        return -1;
    }
    qp = av_hevc_coding_info_qp(info);
    skip = av_hevc_coding_info_skip(info);
    bv = av_hevc_coding_info_bs_ver(info);
    bh = av_hevc_coding_info_bs_hor(info);
    tu = av_hevc_coding_info_tu_log2(info);
    mv = av_hevc_coding_info_mv(info);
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
    dump_payload(sd, index);
    printf("%d,%c,%.2f,%d,%d,%.4f,%.4f,%.4f,%.3f,%.4f\n", index,
           av_get_picture_type_char(f->pict_type), qsum / n_cb, qmin, qmax,
           (double)nskip / n_cb, (double)nv / n_bs, (double)nh / n_bs, tusum / n_bs, (double)nintra / n_pu);
    return 1;
}

/* Receive every frame available now. EAGAIN and EOF end the loop normally; any other error is counted. */
static void drain(AVCodecContext *ctx, AVFrame *frame, int *index, int max_frames, int *with_info, int *malformed,
                  int *errors)
{
    while (*index < max_frames) {
        int r = avcodec_receive_frame(ctx, frame);
        if (r == AVERROR(EAGAIN) || r == AVERROR_EOF)
            break;
        if (r < 0) {
            (*errors)++;
            break;
        }
        {
            int got = summarise(frame, *index);
            if (got > 0) (*with_info)++;
            if (got < 0) (*malformed)++;
        }
        (*index)++;
        av_frame_unref(frame);
    }
}

int main(int argc, char **argv)
{
    AVFormatContext *fmt = NULL;
    AVCodecContext *ctx = NULL;
    AVPacket *pkt = NULL;
    AVFrame *frame = NULL;
    int vs, index = 0, with_info = 0, max_frames = 1000000, malformed = 0, errors = 0, aborted = 0;
    int frame_threads = argc > 3 && strcmp(argv[3], "frame") == 0;
    const AVCodec *codec;
    int ret = 1;

    if (argc < 2)
        return 2;
    if (argc > 2)
        max_frames = atoi(argv[2]);
    if (argc > 4)
        dump_dir = argv[4];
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
    ctx->thread_count = 1;   /* default: deterministic single-threaded decoding */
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

#define DRAIN() drain(ctx, frame, &index, max_frames, &with_info, &malformed, &errors)

    printf("index,type,qp_mean,qp_min,qp_max,skip_frac,bs_ver_frac,bs_hor_frac,tu_mean_log2,intra_pu_frac\n");
    while (index < max_frames && av_read_frame(fmt, pkt) >= 0) {
        if (pkt->stream_index == vs) {
            int r = avcodec_send_packet(ctx, pkt);
            int stuck = 0;
            while (r == AVERROR(EAGAIN) && index < max_frames) {   /* output full: drain, resend the packet */
                int before = index, errors_before = errors;
                DRAIN();
                if (index == before) {                              /* nothing drained: the decoder is stuck */
                    if (errors == errors_before) {                  /* count here only if DRAIN did not count it */
                        fprintf(stderr, "no progress while resending a packet\n");
                        errors++;
                    }
                    stuck = 1;
                    break;
                }
                r = avcodec_send_packet(ctx, pkt);
            }
            if (stuck) {
                aborted = 1;                                        /* no flush after a stuck decoder */
                break;
            }
            if (r == AVERROR(EAGAIN))                               /* the frame limit was reached: clean stop */
                break;
            if (r < 0)
                errors++;
            DRAIN();
        }
        av_packet_unref(pkt);
    }
    if (!aborted) {
        if (index < max_frames && avcodec_send_packet(ctx, NULL) < 0)
            errors++;
        DRAIN();
    }
    fprintf(stderr, "frames=%d with_coding_info=%d malformed=%d decode_errors=%d threads=%s\n", index, with_info,
            malformed, errors, frame_threads ? "frame" : "single");
    ret = (index > 0 && with_info == index && malformed == 0 && errors == 0) ? 0 : 1;
end:
    av_frame_free(&frame);
    av_packet_free(&pkt);
    avcodec_free_context(&ctx);
    avformat_close_input(&fmt);
    return ret;
}
