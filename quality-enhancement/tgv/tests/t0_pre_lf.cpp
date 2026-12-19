// T0a and T0b of quality-enhancement/tgv/SPEC.md section 4 (decoder export, research patch 0012).
//
//   t0_pre_lf INPUT.mkv MODE
//     MODE a: for every I picture, the exported pre-loop-filter luma (AV_FRAME_DATA_HEVC_PRE_LF) must equal
//             the luma of a second decode with the loop filters skipped (skip_loop_filter = all).
//     MODE b: on a stream encoded without deblocking and SAO, the exported pre-loop-filter luma must equal the
//             output luma of every picture.
//   Prints one line with the picture count, the mismatching luma samples and the verdict; exit 0 on pass.
//
// Build: see quality-enhancement/tgv/tests/build_t0.sh (the patched libavcodec in third_party/ffmpeg).

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/dict.h>
#include <libavutil/frame.h>
#include <libavutil/hevc_pre_lf.h>
#include <libavutil/opt.h>
}

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <vector>

namespace {

struct Picture {
    int width = 0;
    int height = 0;
    int pict_type = 0;
    bool has_pre_lf = false;
    std::vector<uint16_t> luma;      // output luma, decoder order
    std::vector<uint16_t> pre_lf_y;  // exported pre-loop-filter luma (MODE a and b)
};

// Reads the luma plane of a frame as 16-bit samples (the streams are 10-bit).
std::vector<uint16_t> read_luma(const AVFrame *f)
{
    std::vector<uint16_t> out((size_t)f->width * f->height);
    for (int y = 0; y < f->height; y++) {
        const uint8_t *row = f->data[0] + (ptrdiff_t)y * f->linesize[0];
        if (f->format == AV_PIX_FMT_YUV420P10LE || f->format == AV_PIX_FMT_YUV420P10) {
            std::memcpy(&out[(size_t)y * f->width], row, sizeof(uint16_t) * f->width);
        } else {
            for (int x = 0; x < f->width; x++)
                out[(size_t)y * f->width + x] = row[x];
        }
    }
    return out;
}

// Decodes the whole stream. export_pre_lf selects the research export; skip_filters skips the loop filters.
bool decode_all(const char *path, bool export_pre_lf, bool skip_filters, std::vector<Picture> &pics)
{
    AVFormatContext *fmt = nullptr;
    if (avformat_open_input(&fmt, path, nullptr, nullptr) < 0)
        return false;
    if (avformat_find_stream_info(fmt, nullptr) < 0) {
        avformat_close_input(&fmt);
        return false;
    }
    int vi = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
    if (vi < 0) {
        avformat_close_input(&fmt);
        return false;
    }
    const AVCodec *codec = avcodec_find_decoder(fmt->streams[vi]->codecpar->codec_id);
    AVCodecContext *ctx = avcodec_alloc_context3(codec);
    avcodec_parameters_to_context(ctx, fmt->streams[vi]->codecpar);
    ctx->thread_count = 1;
    ctx->thread_type = 0;
    ctx->skip_loop_filter = skip_filters ? AVDISCARD_ALL : AVDISCARD_DEFAULT;
    AVDictionary *opts = nullptr;
    if (export_pre_lf)
        av_dict_set(&opts, "export_pre_lf", "1", 0);
    if (avcodec_open2(ctx, codec, &opts) < 0) {
        av_dict_free(&opts);
        avcodec_free_context(&ctx);
        avformat_close_input(&fmt);
        return false;
    }
    av_dict_free(&opts);

    AVPacket *pkt = av_packet_alloc();
    AVFrame *frm = av_frame_alloc();
    bool ok = true;
    auto take = [&](AVFrame *f) {
        Picture p;
        p.width = f->width;
        p.height = f->height;
        p.pict_type = f->pict_type;
        p.luma = read_luma(f);
        const AVFrameSideData *sd = av_frame_get_side_data(f, AV_FRAME_DATA_HEVC_PRE_LF);
        if (sd) {
            const AVHEVCPreLFHeader *h = (const AVHEVCPreLFHeader *)sd->data;
            const size_t n = (size_t)h->width * h->height;
            if (h->version != AV_HEVC_PRE_LF_VERSION || sd->size < sizeof(*h) + 4 * n)
                ok = false;
            else {
                p.has_pre_lf = true;
                p.pre_lf_y.resize(n);
                std::memcpy(p.pre_lf_y.data(), sd->data + sizeof(*h), 2 * n);
            }
        }
        pics.push_back(std::move(p));
    };
    while (ok && av_read_frame(fmt, pkt) >= 0) {
        if (pkt->stream_index == vi) {
            if (avcodec_send_packet(ctx, pkt) < 0)
                ok = false;
            while (ok && avcodec_receive_frame(ctx, frm) == 0) {
                take(frm);
                av_frame_unref(frm);
            }
        }
        av_packet_unref(pkt);
    }
    if (ok) {
        avcodec_send_packet(ctx, nullptr);
        while (avcodec_receive_frame(ctx, frm) == 0) {
            take(frm);
            av_frame_unref(frm);
        }
    }
    av_frame_free(&frm);
    av_packet_free(&pkt);
    avcodec_free_context(&ctx);
    avformat_close_input(&fmt);
    return ok;
}

}  // namespace

int main(int argc, char **argv)
{
    if (argc != 3) {
        std::fprintf(stderr, "usage: t0_pre_lf INPUT MODE(a|b)\n");
        return 2;
    }
    const char mode = argv[2][0];
    std::vector<Picture> exported, reference;
    if (!decode_all(argv[1], true, false, exported)) {
        std::fprintf(stderr, "decode with export failed\n");
        return 2;
    }
    if (mode == 'a') {
        if (!decode_all(argv[1], false, true, reference)) {
            std::fprintf(stderr, "decode without loop filters failed\n");
            return 2;
        }
    } else if (mode == 'b') {
        reference = exported;  // compared against each picture's own output luma
    } else {
        std::fprintf(stderr, "MODE must be a or b\n");
        return 2;
    }

    long pictures = 0, compared = 0, mismatches = 0, missing = 0;
    const bool same_count = exported.size() == reference.size();
    if (!same_count)
        mismatches++;  // different picture counts can never pass
    for (size_t i = 0; i < exported.size() && i < reference.size(); i++) {
        const Picture &e = exported[i];
        if (!e.has_pre_lf) {
            missing++;
            continue;
        }
        if (mode == 'a' && e.pict_type != AV_PICTURE_TYPE_I)
            continue;
        pictures++;
        const std::vector<uint16_t> &want = (mode == 'a') ? reference[i].luma : e.luma;
        if (want.size() != e.pre_lf_y.size()) {
            mismatches += (long)want.size();
            continue;
        }
        for (size_t k = 0; k < want.size(); k++) {
            compared++;
            if (want[k] != e.pre_lf_y[k])
                mismatches++;
        }
    }
    // Control: in mode a the filtered output must differ from the pre-filter picture somewhere,
    // otherwise the comparison could not fail for a wrong export.
    long filtered_differences = 0;
    if (mode == 'a') {
        for (size_t i = 0; i < exported.size() && i < reference.size(); i++) {
            if (!exported[i].has_pre_lf || exported[i].pict_type != AV_PICTURE_TYPE_I)
                continue;
            for (size_t k = 0; k < exported[i].luma.size(); k++)
                if (exported[i].luma[k] != exported[i].pre_lf_y[k])
                    filtered_differences++;
        }
    }
    const bool control_ok = (mode == 'a') ? filtered_differences > 0 : true;
    const bool pass = same_count && pictures > 0 && missing == 0 && mismatches == 0 && control_ok;
    std::printf("T0%c pictures=%ld luma_samples=%ld mismatches=%ld pictures_without_export=%ld "
                "control_filtered_vs_prefilter_differences=%ld %s\n",
                mode, pictures, compared, mismatches, missing, filtered_differences, pass ? "PASS" : "FAIL");
    return pass ? 0 : 1;
}
