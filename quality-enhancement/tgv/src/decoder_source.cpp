#include "decoder_source.h"

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/dict.h>
#include <libavutil/frame.h>
#include <libavutil/pixfmt.h>
#include <libavutil/rational.h>
}

#include <cstring>

namespace tgv {

namespace {

// 16-bit little-endian samples of a plane into a vector of width * height.
void copy_plane16(const uint8_t *src, int linesize, int w, int h, std::vector<uint16_t> &dst)
{
    dst.resize(static_cast<size_t>(w) * h);
    for (int y = 0; y < h; y++) {
        const uint8_t *row = src + static_cast<size_t>(y) * linesize;
        for (int x = 0; x < w; x++)
            dst[static_cast<size_t>(y) * w + x] = static_cast<uint16_t>(row[2 * x] | (row[2 * x + 1] << 8));
    }
}

}  // namespace

DecoderSource::~DecoderSource()
{
    close();
}

void DecoderSource::close()
{
    av_frame_free(&frame_);
    av_packet_free(&pkt_);
    avcodec_free_context(&ctx_);
    avformat_close_input(&fmt_);
}

bool DecoderSource::open(const std::string &path, bool export_resid, std::string &err)
{
    close();
    if (avformat_open_input(&fmt_, path.c_str(), nullptr, nullptr) < 0 || avformat_find_stream_info(fmt_, nullptr) < 0) {
        err = "cannot open " + path;
        close();
        return false;
    }
    stream_ = av_find_best_stream(fmt_, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
    if (stream_ < 0) {
        err = "no video stream";
        close();
        return false;
    }
    AVStream *st = fmt_->streams[stream_];
    const AVCodec *codec = avcodec_find_decoder(st->codecpar->codec_id);
    if (!codec) {
        err = "no decoder for the video stream";
        close();
        return false;
    }
    ctx_ = avcodec_alloc_context3(codec);
    if (!ctx_ || avcodec_parameters_to_context(ctx_, st->codecpar) < 0) {
        err = "cannot set up the decoder";
        close();
        return false;
    }
    ctx_->thread_count = 1;   // the pre-loop-filter export requires single-threaded decoding
    ctx_->thread_type = 0;
    ctx_->export_side_data |= AV_CODEC_EXPORT_DATA_VIDEO_ENC_PARAMS;
    AVDictionary *opts = nullptr;
    av_dict_set(&opts, "export_pre_lf", "1", 0);
    av_dict_set(&opts, "export_resid", export_resid ? "1" : "0", 0);
    const int rc = avcodec_open2(ctx_, codec, &opts);
    av_dict_free(&opts);
    if (rc < 0) {
        err = "cannot open the decoder (is the patched libavcodec in use?)";
        close();
        return false;
    }
    width_ = ctx_->width;
    height_ = ctx_->height;
    bit_depth_ = ctx_->pix_fmt == AV_PIX_FMT_YUV420P10LE ? 10 : (ctx_->pix_fmt == AV_PIX_FMT_YUV420P ? 8 : 0);
    if (bit_depth_ != 10) {
        err = "the restoration takes 4:2:0 10-bit streams";
        close();
        return false;
    }
    const AVRational r = st->avg_frame_rate.num ? st->avg_frame_rate : st->r_frame_rate;
    frame_rate_ = std::to_string(r.num) + "/" + std::to_string(r.den);
    pkt_ = av_packet_alloc();
    frame_ = av_frame_alloc();
    if (!pkt_ || !frame_) {
        err = "out of memory";
        close();
        return false;
    }
    flushing_ = false;
    index_ = 0;
    return true;
}

bool DecoderSource::next(DecodedPicture &pic, std::string &err)
{
    for (;;) {
        const int r = avcodec_receive_frame(ctx_, frame_);
        if (r == 0) {
            if (frame_->format != AV_PIX_FMT_YUV420P10LE && frame_->format != AV_PIX_FMT_YUV420P) {
                err = "unexpected pixel format";
                av_frame_unref(frame_);
                return false;
            }
            const int w = frame_->width, h = frame_->height;
            if (!read_frame_packet(frame_, pic.pk)) {
                err = "missing pre-loop-filter side data (is export_pre_lf active?)";
                av_frame_unref(frame_);
                return false;
            }
            copy_plane16(frame_->data[0], frame_->linesize[0], w, h, pic.y_out);
            copy_plane16(frame_->data[1], frame_->linesize[1], w / 2, h / 2, pic.cb);
            copy_plane16(frame_->data[2], frame_->linesize[2], w / 2, h / 2, pic.cr);
            pic.index = index_++;
            av_frame_unref(frame_);
            return true;
        }
        if (r == AVERROR_EOF)
            return false;
        if (r != AVERROR(EAGAIN)) {
            err = "decoder error";
            return false;
        }
        if (flushing_) {
            err = "decoder returned no frame after the end of the stream";
            return false;
        }
        const int rr = av_read_frame(fmt_, pkt_);
        if (rr < 0) {
            if (rr != AVERROR_EOF) {
                err = "read error in the stream";
                return false;
            }
            flushing_ = true;
            if (avcodec_send_packet(ctx_, nullptr) < 0) {
                err = "decoder flush failed";
                return false;
            }
            continue;
        }
        if (pkt_->stream_index == stream_) {
            const int sr = avcodec_send_packet(ctx_, pkt_);
            if (sr < 0 && sr != AVERROR(EAGAIN)) {
                err = "decoder rejected a packet";
                av_packet_unref(pkt_);
                return false;
            }
        }
        av_packet_unref(pkt_);
    }
}

}  // namespace tgv
