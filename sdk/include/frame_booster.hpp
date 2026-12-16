#pragma once

#include <atomic>
#include <cstdint>
#include <functional>
#include <string>

namespace framebooster {

// Learned: RIFE v4 (MIT) flows with Core ML, acceleration-corrected synthesis
// and harmonic occlusion fill. Supports inputs up to 3840x2160 (the sizes in
// Layout, frame_booster.mm); larger inputs use Classical. Classical: the Metal dense-flow pipeline.
// Ensemble: the learned and classical results plus AMT-S with flip and swap test-time variants, averaged
// per pixel. AMT-S is CC BY-NC 4.0 and its weights are not distributed with this project (see NOTICE.md).
// Falls back to Hybrid when no AMT model is configured.
enum class Method { Learned, Classical, Hybrid, Ensemble };  // Hybrid averages the learned and classical results

struct Options {
    Method method = Method::Ensemble;  // best measured method without the ground truth
    // Directory holding the Core ML models, named by layout (RIFE_<w>x<h>_s16 and AMT_S_<h>x<w>, as .mlmodelc
    // or .mlpackage). Empty uses the build-time default: the app folder frame-booster-app/.
    std::string model_dir;
    // Optional explicit RIFE model file for any layout (its input shape must match the layout). Empty uses model_dir.
    std::string model_path;
    // Optional explicit AMT-S model file for Method::Ensemble. Empty uses FB_AMT_MODEL, then model_dir.
    // When no AMT model loads, Ensemble runs as Hybrid.
    std::string amt_model_path;
    // Number of evenly spaced frames to insert between each source pair.
    unsigned inserts = 1;
    // Block search radius, in blocks, at the coarsest pyramid level. With the
    // default pyramid depth this covers 2^(levels - 1) times the radius in
    // full-resolution pixels; see sdk/README.md.
    int search_radius = 8;
    std::string encoder = "libx265";  // HEVC: about 0.5 dB better than x264 at equal size at 4K (sdk/README.md)
    std::string quality = "18";       // CRF, same scale for both encoders
    // x264 speed/efficiency preset (ultrafast ... veryslow). Ignored by hardware encoders.
    std::string preset = "medium";
    // Extra encoder parameters (x265-params for libx265, x264-params for libx264). Empty uses the memory-first
    // defaults for the chosen encoder (see performance_log.md); "none" passes no extra parameters. Lossless
    // output ignores this.
    std::string encoder_params;
    // Write FFV1 (lossless) Matroska instead of the encoder output. Use it to measure the synthesis alone:
    // H.264 at CRF 18 adds about 1 dB of error on top of it (see sdk/README.md).
    bool lossless = false;
    // Optional ground-truth video. When set, each output frame is compared with
    // the reference frame of the same index and PSNR is reported in Result.
    // Empty disables the comparison.
    std::string reference_path;
};

struct Result {
    std::uint32_t width = 0;
    std::uint32_t height = 0;
    double input_fps = 0;
    double output_fps = 0;
    std::uint64_t input_frames = 0;
    std::uint64_t output_frames = 0;
    bool cancelled = false;
    bool learned = false;  // true when the learned pipeline produced the output
    bool amt = false;      // true when the AMT layer was part of the output (Method::Ensemble)

    // Set only when a reference was given and it matched the output (same size,
    // at least as many frames) and had at least one interpolated frame to score.
    // RGB 8-bit PSNR per frame, PSNR = 10 log10(255^2 / MSE), capped at 99 dB
    // for identical frames. The mean and minimum are over the interpolated
    // frames, the mean over all compared frames is psnr_mean_all.
    bool has_psnr = false;
    double psnr_mean_interpolated = 0;
    double psnr_min_interpolated = 0;
    double psnr_mean_all = 0;
};

class CancellationToken {
public:
    void cancel() noexcept { cancelled_.store(true, std::memory_order_relaxed); }
    bool is_cancelled() const noexcept { return cancelled_.load(std::memory_order_relaxed); }

private:
    std::atomic<bool> cancelled_{false};
};

using ProgressCallback = std::function<void(std::uint64_t frames_processed,
                                            std::uint64_t estimated_total_frames)>;

// Set cancel() from another thread to stop the operation. A canceled result
// has cancelled=true; incomplete output is discarded.
// MP4/MOV inputs create MP4 output; Matroska inputs create MKV output. The
// destination filename's extension is adjusted to match the detected input
// container.
// Requires ffmpeg/ffprobe on PATH (or at the paths configured at build time).
// macOS only: frame interpolation and motion search run on an Apple Metal GPU.
Result interpolate_video(const std::string& input_path,
                         const std::string& output_path,
                         const Options& options = {},
                         const ProgressCallback& progress = {},
                         const CancellationToken* cancellation = nullptr);

} // namespace framebooster
