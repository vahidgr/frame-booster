/*
 * bench_export: time single-threaded HEVC decoding with and without the coding-info export.
 *
 * usage: bench_export INPUT MAX_FRAMES EXPORT(0|1) [REPEAT]
 *
 * Decodes the first MAX_FRAMES output frames, REPEAT times (default 1), and prints one line per run:
 *   run=<i> export=<e> frames=<n> seconds=<t> fps=<f>
 * The export is requested with AV_CODEC_EXPORT_DATA_VIDEO_ENC_PARAMS, as in hevc_coding_probe. Frame
 * side data is read and released for every frame when the export is on, so its cost is included.
 * Timing is wall clock with clock_gettime(CLOCK_MONOTONIC). Results depend on the machine: report them with
 * the machine and the library build, and compare export=0 and export=1 on the same machine in the same session.
 */
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/frame.h>
#include <libavutil/hevc_coding_info.h>

static double now(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec * 1e-9;
}

static int run_once(const char *input, int max_frames, int export, int run)
{
    AVFormatContext *fmt = NULL;
    const AVCodec *codec;
    AVCodecContext *ctx;
    AVPacket *pkt;
    AVFrame *f;
    int vs, n = 0, ret;
    double t0, t1;

    if (avformat_open_input(&fmt, input, NULL, NULL) < 0)
        return 1;
    if (avformat_find_stream_info(fmt, NULL) < 0)
        return 1;
    vs = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    if (vs < 0)
        return 1;
    codec = avcodec_find_decoder(fmt->streams[vs]->codecpar->codec_id);
    ctx = avcodec_alloc_context3(codec);
    avcodec_parameters_to_context(ctx, fmt->streams[vs]->codecpar);
    ctx->thread_count = 1;
    ctx->thread_type = 0;
    if (export)
        ctx->export_side_data |= AV_CODEC_EXPORT_DATA_VIDEO_ENC_PARAMS;
    ret = avcodec_open2(ctx, codec, NULL);
    if (ret < 0) {
        fprintf(stderr, "open failed: %d\n", ret);
        return 1;
    }

    pkt = av_packet_alloc();
    f = av_frame_alloc();
    t0 = now();
    while (n < max_frames && av_read_frame(fmt, pkt) >= 0) {
        if (pkt->stream_index == vs && avcodec_send_packet(ctx, pkt) >= 0) {
            while (n < max_frames && avcodec_receive_frame(ctx, f) == 0) {
                if (export) {
                    const AVFrameSideData *sd = av_frame_get_side_data(f, AV_FRAME_DATA_HEVC_CODING_INFO);
                    if (!sd) {
                        fprintf(stderr, "frame %d has no coding info\n", n);
                        return 2;
                    }
                }
                n++;
                av_frame_unref(f);
            }
        }
        av_packet_unref(pkt);
    }
    t1 = now();
    printf("run=%d export=%d frames=%d seconds=%.3f fps=%.1f\n", run, export, n, t1 - t0,
           (t1 - t0) > 0 ? n / (t1 - t0) : 0.0);

    av_frame_free(&f);
    av_packet_free(&pkt);
    avcodec_free_context(&ctx);
    avformat_close_input(&fmt);
    return n == max_frames ? 0 : 3;
}

int main(int argc, char **argv)
{
    int max_frames, export, repeat = 1;
    if (argc < 4) {
        fprintf(stderr, "usage: bench_export INPUT MAX_FRAMES EXPORT(0|1) [REPEAT]\n");
        return 1;
    }
    max_frames = atoi(argv[2]);
    export = atoi(argv[3]);
    if (argc > 4)
        repeat = atoi(argv[4]);
    for (int i = 0; i < repeat; i++) {
        int r = run_once(argv[1], max_frames, export, i);
        if (r)
            return r;
    }
    return 0;
}
