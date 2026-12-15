#pragma once

#include <cstdint>
#include <functional>
#include <string>

namespace framebooster {

struct Options {
    // Number of evenly spaced frames to insert between each source pair.
    unsigned inserts = 1;
    int search_radius = 12;
    std::string encoder = "libx264";
    std::string quality = "18";
};

struct Result {
    std::uint32_t width = 0;
    std::uint32_t height = 0;
    double input_fps = 0;
    double output_fps = 0;
    std::uint64_t input_frames = 0;
    std::uint64_t output_frames = 0;
};

using ProgressCallback = std::function<void(std::uint64_t frames_processed,
                                            std::uint64_t estimated_total_frames)>;

// Requires ffmpeg/ffprobe on PATH (or at the paths configured at build time).
// macOS only: frame interpolation and motion search run on an Apple Metal GPU.
Result interpolate_video(const std::string& input_path,
                         const std::string& output_path,
                         const Options& options = {},
                         const ProgressCallback& progress = {});

} // namespace framebooster
