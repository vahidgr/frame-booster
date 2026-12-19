// Decoder source of the restoration (SPEC.md section 3 item 1): the patched libavcodec with the pre-loop-filter export
// (patch 0012, option export_pre_lf) and the coding info. Single-threaded, as the export requires.
#pragma once

#include <cstdint>
#include <string>
#include <vector>

#include "frame_packet.h"

struct AVFormatContext;
struct AVCodecContext;
struct AVFrame;
struct AVPacket;

namespace tgv {

struct DecodedPicture {
    FramePacket pk;                 // side data (pre-loop-filter export and coding info); pk.resid filled by the caller
    std::vector<uint16_t> y_out;    // decoded luma after the loop filters, width * height, raster
    std::vector<uint16_t> cb, cr;   // chroma planes, (width / 2) * (height / 2), raster
    long index = 0;                 // output order, from 0
};

class DecoderSource {
public:
    DecoderSource() = default;
    ~DecoderSource();
    DecoderSource(const DecoderSource &) = delete;
    DecoderSource &operator=(const DecoderSource &) = delete;

    // Opens the first video stream. export_resid also exports the debug residual plane (tests only).
    bool open(const std::string &path, bool export_resid, std::string &err);

    // Next picture in output order. Returns false at the end of the stream or on error (err set on error).
    bool next(DecodedPicture &pic, std::string &err);

    int width() const { return width_; }
    int height() const { return height_; }
    int bit_depth() const { return bit_depth_; }
    // Frame rate as "num/den" (libavutil rational text), for the encoder.
    const std::string &frame_rate() const { return frame_rate_; }

private:
    void close();

    AVFormatContext *fmt_ = nullptr;
    AVCodecContext *ctx_ = nullptr;
    AVPacket *pkt_ = nullptr;
    AVFrame *frame_ = nullptr;
    int stream_ = -1;
    int width_ = 0, height_ = 0, bit_depth_ = 0;
    std::string frame_rate_;
    bool flushing_ = false;
    long index_ = 0;
};

}  // namespace tgv
