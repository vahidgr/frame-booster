#include <stdio.h>
#include <stdlib.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
int main(int c, char **v) {
    int export = atoi(v[2]);
    AVFormatContext *fmt = NULL; avformat_open_input(&fmt, v[1], NULL, NULL); avformat_find_stream_info(fmt, NULL);
    int vs = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    const AVCodec *codec = avcodec_find_decoder(fmt->streams[vs]->codecpar->codec_id);
    AVCodecContext *ctx = avcodec_alloc_context3(codec); avcodec_parameters_to_context(ctx, fmt->streams[vs]->codecpar);
    /* mode: s = single-threaded (default), f = frame threads, l = slice threads */
    if (v[3] && v[3][0]=='f') { ctx->thread_type = FF_THREAD_FRAME; ctx->thread_count = 4; }
    else if (v[3] && v[3][0]=='l') { ctx->thread_type = FF_THREAD_SLICE; ctx->thread_count = 4; }
    else { ctx->thread_count = 1; }
    if (export) ctx->export_side_data |= AV_CODEC_EXPORT_DATA_VIDEO_ENC_PARAMS;
    int open_ret = avcodec_open2(ctx, codec, NULL);
    if (open_ret < 0) { printf("export=%d open_error=%d\n", export, open_ret); return 0; }
    AVPacket *pkt = av_packet_alloc(); AVFrame *f = av_frame_alloc(); int n = 0;
    while (n < 240 && av_read_frame(fmt, pkt) >= 0) {
        if (pkt->stream_index == vs && avcodec_send_packet(ctx, pkt) >= 0)
            while (avcodec_receive_frame(ctx, f) == 0 && n < 240) { n++; av_frame_unref(f); }
        av_packet_unref(pkt);
    }
    avcodec_send_packet(ctx, NULL);
    while (n < 240 && avcodec_receive_frame(ctx, f) == 0) { n++; av_frame_unref(f); }
    printf("export=%d frames=%d\n", export, n); return 0; }
