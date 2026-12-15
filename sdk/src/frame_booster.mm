#import <Foundation/Foundation.h>
#import <CoreML/CoreML.h>
#import <Metal/Metal.h>

#include "frame_booster.hpp"
#include <algorithm>
#include <cctype>
#include <cerrno>
#include <chrono>
#include <cmath>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fcntl.h>
#include <mutex>
#include <poll.h>
#include <spawn.h>
#include <sstream>
#include <stdexcept>
#include <thread>
#include <unistd.h>
#include <sys/wait.h>
#include <utility>
#include <vector>

#ifndef FB_FFMPEG_PATH
#define FB_FFMPEG_PATH "ffmpeg"
#endif
#ifndef FB_FFPROBE_PATH
#define FB_FFPROBE_PATH "ffprobe"
#endif
#ifndef FB_RIFE_MODEL_PATH
#define FB_RIFE_MODEL_PATH ""
#endif
#ifndef FB_METALLIB_PATH
#define FB_METALLIB_PATH ""
#endif

extern char **environ;

namespace framebooster {
namespace {

// Layouts must match the structs in interpolate.metal.
struct ScaleParams { uint32_t inWidth, inHeight, outWidth, outHeight; };
struct ImageParams { uint32_t width, height; };
struct ResizeParams { uint32_t srcWidth, srcHeight, width, height; };
struct BlockFieldParams { uint32_t width, height, blocksX, blocksY, block; };
struct MotionParams { uint32_t width, height, blocksX, blocksY, block; int32_t radius; float penalty; uint32_t hasPrediction; };
struct BoxParams { uint32_t width, height; int32_t radius; uint32_t vertical; };
struct WarpParams { uint32_t width, height; float t, tau; uint32_t hold, compose, fusion; float s0; };
struct CancelledOperation {};

// Block size, in pixels, for the block search that seeds the dense flow at each level.
constexpr uint32_t kMotionBlock = 8;
// Matching cost added per pixel of displacement from the prediction, in 8-bit luma levels.
constexpr float kVectorPenalty = 0.2f;
// Half-size of the Lucas-Kanade window at each level (window is 2r+1 pixels square).
constexpr int32_t kLkRadius = 4;
// Block search radius, in blocks, around the propagated flow at each finer level.
constexpr int32_t kBlockRefineRadius = 3;
// Lucas-Kanade refinements per pyramid level and direction.
constexpr unsigned kLkIterations = 1;
// Pyramid levels stop once the shorter side would fall below this size.
constexpr uint32_t kMinPyramidSide = 32;
// Forward-backward disagreement, in pixels, at which a source is down-weighted
// in the intermediate frame.
constexpr float kConsistencyScale = 1.0f;
// Weight of the photometric term in the reliability measure (luma levels to pixels).
constexpr float kPhotometricWeight = 1.0f;
// Mean block error above which a pair is treated as a scene cut, and its
// intermediate frames repeat the nearer source frame instead of blending.
constexpr double kSceneCutError = 40.0;

std::recursive_mutex gpuWorkMutex;  // recursive: hybrid mode runs the classical pass inside a call

void checkCancellation(const CancellationToken* token) {
    if (token && token->is_cancelled()) throw CancelledOperation{};
}

template <typename T>
T envValue(const char* name, T fallback) {
    const char* text = std::getenv(name);
    if (!text || !*text) return fallback;
    return static_cast<T>(std::stod(text));
}

std::string quote(const std::string& value) {
    std::string quoted = "'";
    for (char character : value) quoted += character == '\'' ? "'\\''" : std::string(1, character);
    return quoted + "'";
}

std::string executable(const char* configured, const char* name) {
    std::vector<std::string> candidates;
    if (configured && *configured) candidates.emplace_back(configured);
    candidates.emplace_back(std::string("/opt/homebrew/bin/") + name);
    candidates.emplace_back(std::string("/usr/local/bin/") + name);
    if (const char* path = std::getenv("PATH")) {
        std::istringstream paths(path);
        std::string directory;
        while (std::getline(paths, directory, ':')) {
            if (!directory.empty()) candidates.push_back(directory + "/" + name);
        }
    }
    for (const auto& candidate : candidates) {
        if (access(candidate.c_str(), X_OK) == 0) return candidate;
    }
    throw std::runtime_error(std::string("Could not find ") + name + ". Install FFmpeg and make it available in /opt/homebrew/bin or /usr/local/bin.");
}

class ChildPipe {
public:
    ChildPipe() = default;
    ChildPipe(const ChildPipe&) = delete;
    ChildPipe& operator=(const ChildPipe&) = delete;
    ChildPipe(ChildPipe&& other) noexcept : pid_(other.pid_), stream_(other.stream_) {
        other.pid_ = -1;
        other.stream_ = nullptr;
    }
    ChildPipe& operator=(ChildPipe&& other) noexcept {
        if (this != &other) {
            terminate();
            pid_ = other.pid_;
            stream_ = other.stream_;
            other.pid_ = -1;
            other.stream_ = nullptr;
        }
        return *this;
    }
    ~ChildPipe() { terminate(); }

    static ChildPipe start(const std::string& command, const char* mode) {
        int descriptors[2];
        if (pipe(descriptors) != 0) throw std::runtime_error("Could not create an FFmpeg pipe");
        if (fcntl(descriptors[0], F_SETFD, FD_CLOEXEC) != 0 || fcntl(descriptors[1], F_SETFD, FD_CLOEXEC) != 0) {
            close(descriptors[0]);
            close(descriptors[1]);
            throw std::runtime_error("Could not configure an FFmpeg pipe");
        }

        posix_spawn_file_actions_t actions;
        int result = posix_spawn_file_actions_init(&actions);
        if (result != 0) {
            close(descriptors[0]);
            close(descriptors[1]);
            throw std::runtime_error("Could not initialize an FFmpeg process");
        }

        const bool reading = mode[0] == 'r';
        const int childDescriptor = reading ? descriptors[1] : descriptors[0];
        const int parentDescriptor = reading ? descriptors[0] : descriptors[1];
        const int standardDescriptor = reading ? STDOUT_FILENO : STDIN_FILENO;
        result = posix_spawn_file_actions_adddup2(&actions, childDescriptor, standardDescriptor);
        if (result == 0) result = posix_spawn_file_actions_addclose(&actions, descriptors[0]);
        if (result == 0) result = posix_spawn_file_actions_addclose(&actions, descriptors[1]);

        posix_spawnattr_t attributes{};
        bool attributesReady = false;
        if (result == 0) {
            result = posix_spawnattr_init(&attributes);
            attributesReady = result == 0;
        }
        if (result == 0) result = posix_spawnattr_setpgroup(&attributes, 0);
        if (result == 0) result = posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETPGROUP);
        if (result != 0) {
            if (attributesReady) posix_spawnattr_destroy(&attributes);
            posix_spawn_file_actions_destroy(&actions);
            close(descriptors[0]);
            close(descriptors[1]);
            throw std::runtime_error("Could not configure an FFmpeg process");
        }

        char shell[] = "/bin/sh";
        char flag[] = "-c";
        char* arguments[] = { shell, flag, const_cast<char*>(command.c_str()), nullptr };
        pid_t child = -1;
        result = posix_spawn(&child, shell, &actions, &attributes, arguments, environ);
        posix_spawnattr_destroy(&attributes);
        posix_spawn_file_actions_destroy(&actions);
        close(childDescriptor);
        if (result != 0) {
            close(parentDescriptor);
            throw std::runtime_error("Could not start FFmpeg");
        }

        if (!reading && fcntl(parentDescriptor, F_SETNOSIGPIPE, 1) != 0) {
            close(parentDescriptor);
            kill(-child, SIGTERM);
            waitpid(child, nullptr, 0);
            throw std::runtime_error("Could not configure the FFmpeg output pipe");
        }

        FILE* stream = fdopen(parentDescriptor, mode);
        if (!stream) {
            close(parentDescriptor);
            kill(-child, SIGTERM);
            waitpid(child, nullptr, 0);
            throw std::runtime_error("Could not open an FFmpeg pipe");
        }

        ChildPipe process;
        process.pid_ = child;
        process.stream_ = stream;
        return process;
    }

    FILE* stream() const noexcept { return stream_; }

    bool closeAndWait(const CancellationToken* cancellation) {
        bool streamClosed = true;
        if (stream_) {
            streamClosed = fclose(stream_) == 0;
            stream_ = nullptr;
        }
        if (pid_ <= 0) return streamClosed;

        int status = 0;
        while (true) {
            checkCancellation(cancellation);
            const pid_t waited = waitpid(pid_, &status, WNOHANG);
            if (waited == pid_) {
                pid_ = -1;
                return streamClosed && WIFEXITED(status) && WEXITSTATUS(status) == 0;
            }
            if (waited < 0 && errno != EINTR) {
                pid_ = -1;
                return false;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(20));
        }
    }

    void terminate() noexcept {
        if (pid_ <= 0) {
            if (stream_) {
                fclose(stream_);
                stream_ = nullptr;
            }
            return;
        }

        kill(-pid_, SIGTERM);
        if (stream_) {
            fclose(stream_);
            stream_ = nullptr;
        }

        int status = 0;
        bool leaderExited = false;
        for (unsigned attempt = 0; attempt < 50; ++attempt) {
            if (!leaderExited) {
                const pid_t waited = waitpid(pid_, &status, WNOHANG);
                leaderExited = waited == pid_ || (waited < 0 && errno == ECHILD);
            }
            errno = 0;
            const bool groupExists = kill(-pid_, 0) == 0 || errno != ESRCH;
            if (leaderExited && !groupExists) {
                pid_ = -1;
                return;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(20));
        }

        kill(-pid_, SIGKILL);
        if (!leaderExited) {
            while (waitpid(pid_, &status, 0) < 0 && errno == EINTR) { }
        }
        for (unsigned attempt = 0; attempt < 50; ++attempt) {
            errno = 0;
            if (kill(-pid_, 0) != 0 && errno == ESRCH) break;
            std::this_thread::sleep_for(std::chrono::milliseconds(20));
        }
        pid_ = -1;
    }

private:
    pid_t pid_ = -1;
    FILE* stream_ = nullptr;
};

std::string capture(const std::string& command, const CancellationToken* cancellation) {
    ChildPipe process = ChildPipe::start(command, "r");
    std::string output;
    char buffer[1024];
    pollfd ready{fileno(process.stream()), POLLIN | POLLHUP, 0};
    while (true) {
        checkCancellation(cancellation);
        const int pollResult = poll(&ready, 1, 100);
        if (pollResult < 0) {
            if (errno == EINTR) continue;
            throw std::runtime_error("Could not read ffprobe output");
        }
        if (pollResult == 0) continue;
        const ssize_t count = read(ready.fd, buffer, sizeof(buffer));
        if (count > 0) {
            output.append(buffer, static_cast<size_t>(count));
            continue;
        }
        if (count == 0) break;
        if (errno != EINTR) throw std::runtime_error("Could not read ffprobe output");
    }
    if (!process.closeAndWait(cancellation)) throw std::runtime_error("ffprobe failed: " + output);
    return output;
}

bool readFrame(FILE* stream, std::vector<uint8_t>& frame, const CancellationToken* cancellation) {
    size_t offset = 0;
    const int descriptor = fileno(stream);
    while (offset < frame.size()) {
        checkCancellation(cancellation);
        pollfd ready{descriptor, POLLIN | POLLHUP, 0};
        const int pollResult = poll(&ready, 1, 100);
        if (pollResult < 0) {
            if (errno == EINTR) continue;
            throw std::runtime_error("Could not read a decoded frame");
        }
        if (pollResult == 0) continue;
        const ssize_t count = read(descriptor, frame.data() + offset, frame.size() - offset);
        if (count > 0) {
            offset += static_cast<size_t>(count);
            continue;
        }
        if (count == 0) {
            if (offset == 0) return false;
            throw std::runtime_error("Truncated frame from ffmpeg");
        }
        if (errno != EINTR) throw std::runtime_error("Could not read a decoded frame");
    }
    return true;
}

std::string temporaryOutputPath(const std::string& output) {
    const std::filesystem::path destination(output);
    const std::string temporaryName = destination.stem().string() + ".framebooster-" +
                                      std::to_string(getpid()) + destination.extension().string();
    return (destination.parent_path() / temporaryName).string();
}

bool isMp4Path(const std::string& output) {
    std::string extension = std::filesystem::path(output).extension().string();
    std::transform(extension.begin(), extension.end(), extension.begin(), [](unsigned char character) {
        return static_cast<char>(std::tolower(character));
    });
    return extension == ".mp4" || extension == ".m4v";
}

bool isMp4Format(const std::string& format) {
    // ffprobe reports the MOV/MP4 family as a comma-separated format list.
    return format.find("mp4") != std::string::npos || format.find("mov") == 0;
}

void finishComputeBatch(id<MTLCommandBuffer> commandBuffer, id<MTLComputeCommandEncoder> encoder,
                        const CancellationToken* cancellation) {
    [encoder endEncoding];
    [commandBuffer commit];
    [commandBuffer waitUntilCompleted];
    if ([commandBuffer status] != MTLCommandBufferStatusCompleted) {
        NSString* message = [[commandBuffer error] localizedDescription];
        throw std::runtime_error(message ? [message UTF8String] : "Metal command failed");
    }
    checkCancellation(cancellation);
}

// Mean matching error across a motion field. Each entry is float4 (vx, vy, error, unused).
double meanMotionError(id<MTLBuffer> motion, size_t count) {
    if (count == 0) return 0;
    const auto* values = static_cast<const float*>([motion contents]);
    double total = 0;
    for (size_t i = 0; i < count; ++i) total += values[i * 4 + 2];
    return total / double(count);
}

void removeFile(const std::string& path) noexcept {
    if (path.empty()) return;
    std::error_code ignored;
    std::filesystem::remove(path, ignored);
}

// Streams a reference video alongside the output and scores each output frame
// against the reference frame with the same index. The per-frame metric is the
// one in sdk/tools/eval_rgb.py: 8-bit RGB, MSE over all three channels, PSNR =
// 10 log10(255^2 / MSE), and 99 dB when MSE is zero.
class ReferenceScorer {
public:
    // Leaves the scorer disabled (has_psnr stays false) when the reference does
    // not have the output's size. Throws if the reference cannot be probed.
    void start(const std::string& ffmpeg, const std::string& ffprobe, const std::string& reference,
               uint32_t width, uint32_t height, uint64_t spacing, const CancellationToken* cancellation) {
        const std::string probe = capture(
            quote(ffprobe) + " -v error -select_streams v:0 -show_entries stream=width,height -of default=noprint_wrappers=1 " + quote(reference),
            cancellation);
        uint64_t referenceWidth = 0;
        uint64_t referenceHeight = 0;
        std::istringstream lines(probe);
        std::string line;
        while (std::getline(lines, line)) {
            const auto separator = line.find('=');
            if (separator == std::string::npos) continue;
            const auto key = line.substr(0, separator);
            const auto value = line.substr(separator + 1);
            try {
                if (key == "width") referenceWidth = std::stoull(value);
                else if (key == "height") referenceHeight = std::stoull(value);
            } catch (...) { }
        }
        if (referenceWidth != width || referenceHeight != height) return;

        width_ = width;
        height_ = height;
        spacing_ = spacing;
        rgb_.assign(size_t(width) * height * 3, 0);
        decoder_ = ChildPipe::start(quote(ffmpeg) + " -v error -i " + quote(reference) +
                                    " -map 0:v:0 -fps_mode passthrough -f rawvideo -pix_fmt rgb24 -", "r");
        enabled_ = true;
    }

    bool enabled() const noexcept { return enabled_; }

    // Scores one output frame (tightly packed RGBA, output size) at output index
    // `index`. Any frame the reference runs out before disables the comparison.
    void add(const uint8_t* rgba, uint64_t index, const CancellationToken* cancellation) {
        if (!enabled_) return;
        if (!readFrame(decoder_.stream(), rgb_, cancellation)) {
            enabled_ = false;
            decoder_.terminate();
            return;
        }

        uint64_t squaredError = 0;
        for (uint32_t y = 0; y < height_; ++y) {
            const uint8_t* source = rgba + size_t(y) * width_ * 4;
            const uint8_t* reference = rgb_.data() + size_t(y) * width_ * 3;
            for (uint32_t x = 0; x < width_; ++x) {
                for (int c = 0; c < 3; ++c) {
                    const int difference = int(source[x * 4 + c]) - int(reference[x * 3 + c]);
                    squaredError += uint64_t(difference * difference);
                }
            }
        }
        const double samples = double(width_) * double(height_) * 3.0;
        const double psnr = squaredError == 0
            ? 99.0
            : 10.0 * std::log10(255.0 * 255.0 / (double(squaredError) / samples));

        sumAll_ += psnr;
        countAll_++;
        if (index % spacing_ != 0) {
            sumInterpolated_ += psnr;
            minInterpolated_ = countInterpolated_ == 0 ? psnr : std::min(minInterpolated_, psnr);
            countInterpolated_++;
        }
    }

    void finish(Result& result) noexcept {
        decoder_.terminate();
        if (!enabled_ || countInterpolated_ == 0) {
            enabled_ = false;
            return;
        }
        result.has_psnr = true;
        result.psnr_mean_interpolated = sumInterpolated_ / double(countInterpolated_);
        result.psnr_min_interpolated = minInterpolated_;
        result.psnr_mean_all = sumAll_ / double(countAll_);
    }

private:
    ChildPipe decoder_;
    std::vector<uint8_t> rgb_;
    uint32_t width_ = 0;
    uint32_t height_ = 0;
    // Output frames per source frame (inserts + 1). Index i is interpolated when i % spacing_ != 0.
    uint64_t spacing_ = 1;
    bool enabled_ = false;
    double sumAll_ = 0;
    double sumInterpolated_ = 0;
    double minInterpolated_ = 0;
    uint64_t countAll_ = 0;
    uint64_t countInterpolated_ = 0;
};

} // namespace

namespace {

// ---------------------------------------------------------------------------
// Hybrid mode: the classical pass is written next to the output and removed afterwards.
std::string hybridPartnerPath(const std::string& output) {
    const std::filesystem::path destination(output);
    return (destination.parent_path() / (destination.stem().string() + ".hybrid-classical.mkv")).string();
}

// The classical pass keeps the input container (MP4 or Matroska), so accept either extension.
std::string existingPartnerPath(const std::string& expected) {
    if (std::filesystem::exists(expected)) return expected;
    std::filesystem::path alternative(expected);
    alternative.replace_extension(".mp4");
    return alternative.string();
}

// Learned pipeline: RIFE v4 flows from a Core ML model, then Metal synthesis.
// ---------------------------------------------------------------------------

constexpr uint32_t kCanvasWidth = 2560;
double gProfile[4] = {0, 0, 0, 0};  // prepare, model, unpack, synthesis (seconds)
inline double nowSeconds() { return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count(); }
constexpr uint32_t kCanvasHeight = 1440;
// Strength of the acceleration correction. 0.5 was the best setting in the
// benchmark sweep (see sdk/README.md).
constexpr float kLearnedAccelScale = 0.5f;
// Warp disagreement, in 8-bit levels, above which a pixel is filled harmonically.
constexpr float kHarmonicThreshold = 40.0f;
constexpr unsigned kHarmonicIterations = 40;   // full-resolution refinement after the quarter-resolution solve
constexpr unsigned kLowHarmonicIterations = 120;  // quarter-resolution solve
constexpr uint32_t kLowWidth = kCanvasWidth / 4;
constexpr uint32_t kLowHeight = kCanvasHeight / 4;

struct LearnedParams { uint32_t width, height; float t, accelScale; uint32_t hasPrev, hasNext; };
struct HarmonicParams { uint32_t width, height; float threshold; };
struct HarmonicScale { uint32_t fullWidth, fullHeight, lowWidth, lowHeight; float threshold; };

MLModel* loadLearnedModel(const std::string& override) {
    const std::string configured = override.empty() ? std::string(FB_RIFE_MODEL_PATH) : override;
    if (configured.empty()) return nil;
    NSString* path = [NSString stringWithUTF8String:configured.c_str()];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) return nil;
    NSError* error = nil;
    // A compiled .mlmodelc loads directly; an .mlpackage is compiled first.
    NSURL* compiled = [path hasSuffix:@".mlmodelc"]
        ? [NSURL fileURLWithPath:path]
        : [MLModel compileModelAtURL:[NSURL fileURLWithPath:path] error:&error];
    if (!compiled) return nil;
    MLModelConfiguration* configuration = [[MLModelConfiguration alloc] init];
    // The GPU alone is about 2x faster than automatic placement for this model (measured; see sdk/README.md).
    configuration.computeUnits = MLComputeUnitsCPUAndGPU;
    if (const char* units = std::getenv("FB_COMPUTE_UNITS")) {  // benchmarking switch only
        const std::string choice = units;
        if (choice == "gpu") configuration.computeUnits = MLComputeUnitsCPUAndGPU;
        else if (choice == "cpu") configuration.computeUnits = MLComputeUnitsCPUOnly;
        else if (choice == "ane") configuration.computeUnits = MLComputeUnitsCPUAndNeuralEngine;
    }
    return [MLModel modelWithContentsOfURL:compiled configuration:configuration error:&error];
}

// Pads a decoded RGBA frame to the model canvas by repeating its edge pixels.
void padToCanvas(const uint8_t* source, uint32_t width, uint32_t height, uint8_t* canvas) {
    for (uint32_t y = 0; y < kCanvasHeight; ++y) {
        const uint32_t sy = std::min(y, height - 1);
        for (uint32_t x = 0; x < kCanvasWidth; ++x) {
            const uint32_t sx = std::min(x, width - 1);
            std::memcpy(canvas + (size_t(y) * kCanvasWidth + x) * 4,
                        source + (size_t(sy) * width + sx) * 4, 4);
        }
    }
}

// Planar float input (1, 3, H, W) in 0...1 from a canvas-sized RGBA frame.
MLMultiArray* makeModelInput(const uint8_t* canvas) {
    NSError* error = nil;
    MLMultiArray* array = [[MLMultiArray alloc] initWithShape:@[@1, @3, @(kCanvasHeight), @(kCanvasWidth)]
                                                     dataType:MLMultiArrayDataTypeFloat32 error:&error];
    if (!array) throw std::runtime_error("Could not allocate the model input");
    float* planes = static_cast<float*>(array.dataPointer);
    const size_t pixels = size_t(kCanvasWidth) * kCanvasHeight;
    for (size_t i = 0; i < pixels; ++i) {
        for (size_t c = 0; c < 3; ++c) planes[c * pixels + i] = canvas[i * 4 + c] / 255.0f;
    }
    return array;
}

// Reads a model output array into the flow buffer (float4 per pixel: F0.xy, F1.zw)
// and the mask buffer, honouring the array's strides and float16 output.
void unpackModelOutputs(MLMultiArray* flow, MLMultiArray* mask, float* flowOut, float* maskOut) {
    // Both outputs are planar with contiguous planes in the shipped model (C order). Read them through
    // typed pointers, converting float16 when needed, and interleave into per-pixel float4 for the GPU.
    const size_t pixels = size_t(kCanvasWidth) * kCanvasHeight;
    const NSInteger planeStride = flow.strides[1].integerValue;
    const bool flowHalf = flow.dataType == MLMultiArrayDataTypeFloat16;
    const bool maskHalf = mask.dataType == MLMultiArrayDataTypeFloat16;
    const bool contiguous = flow.strides[3].integerValue == 1 && flow.strides[2].integerValue == kCanvasWidth &&
                            planeStride == NSInteger(pixels) && mask.strides[3].integerValue == 1 &&
                            mask.strides[2].integerValue == kCanvasWidth;
    if (!contiguous) throw std::runtime_error("Unexpected model output layout");
    for (size_t c = 0; c < 4; ++c) {
        float* dst = flowOut + c;
        if (flowHalf) {
            const __fp16* src = static_cast<const __fp16*>(flow.dataPointer) + c * pixels;
            for (size_t i = 0; i < pixels; ++i) dst[i * 4] = float(src[i]);
        } else {
            const float* src = static_cast<const float*>(flow.dataPointer) + c * pixels;
            for (size_t i = 0; i < pixels; ++i) dst[i * 4] = src[i];
        }
    }
    if (maskHalf) {
        const __fp16* src = static_cast<const __fp16*>(mask.dataPointer);
        for (size_t i = 0; i < pixels; ++i) maskOut[i] = float(src[i]);
    } else {
        std::memcpy(maskOut, mask.dataPointer, pixels * sizeof(float));
    }
}

// Learned interpolation. Pairs are processed with a three-frame window: the
// flow for pair q is computed when frame q+1 arrives, and pair q-1 is
// synthesised then, because its acceleration needs the flows on both sides.
Result runLearned(MLModel* model, const std::string& input, const std::string& output,
                  uint32_t width, uint32_t height, double fps, const std::string& outputRate,
                  uint64_t estimatedFrames, bool mp4Output, const std::string& ffmpeg,
                  const Options& opt, const ProgressCallback& progress, const CancellationToken* cancellation,
                  ReferenceScorer& scorer, const std::string& partner) {
    Result result{width, height, fps, fps * (opt.inserts + 1), 0, 0, false, true};
    std::string temporaryOutput = temporaryOutputPath(output);
    ChildPipe decoder, encoder, partnerDecoder;
    try {
        removeFile(temporaryOutput);
        const std::string decodeCommand = quote(ffmpeg) + " -v error -i " + quote(input) +
            " -map 0:v:0 -fps_mode passthrough -f rawvideo -pix_fmt rgba -";
        std::string encodeCommand = quote(ffmpeg) + " -y -v error -f rawvideo -pixel_format rgba -video_size " +
            std::to_string(width) + "x" + std::to_string(height) + " -framerate " + outputRate +
            " -i - -i " + quote(input) + " -map 0:v:0 -map '1:a?' ";
        if (mp4Output) {
            encodeCommand += "-c:a aac -b:a 192k -c:v " + quote(opt.encoder) + " -preset medium -crf " +
                quote(opt.quality) + " -pix_fmt yuv420p -movflags +faststart -f mp4 ";
        } else {
            encodeCommand += "-map '1:s?' -c:a copy -c:s copy -c:v " + quote(opt.encoder) +
                " -preset medium -crf " + quote(opt.quality) + " -pix_fmt yuv420p -f matroska ";
        }
        encodeCommand += quote(temporaryOutput);
        decoder = ChildPipe::start(decodeCommand, "r");
        encoder = ChildPipe::start(encodeCommand, "w");
        std::vector<uint8_t> partnerBuffer(size_t(width) * height * 4);
        if (!partner.empty()) {
            partnerDecoder = ChildPipe::start(quote(ffmpeg) + " -v error -i " + quote(partner) +
                " -map 0:v:0 -f rawvideo -pix_fmt rgba -", "r");
        }
        auto readPartner = [&]() {
            if (!readFrame(partnerDecoder.stream(), partnerBuffer, cancellation)) {
                throw std::runtime_error("The classical pass ended before the learned pass");
            }
        };

        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) throw std::runtime_error("No Metal GPU is available");
        NSError* error = nil;
        NSString* libraryPath = [[NSBundle mainBundle] pathForResource:@"default" ofType:@"metallib"];
        if (!libraryPath && std::strlen(FB_METALLIB_PATH)) libraryPath = [NSString stringWithUTF8String:FB_METALLIB_PATH];
        if (!libraryPath) throw std::runtime_error("Could not find the Metal shader library in the app bundle");
        id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:libraryPath] error:&error];
        if (!library) throw std::runtime_error("Could not load Metal library");
        auto pipeline = [&](NSString* name) {
            id<MTLFunction> function = [library newFunctionWithName:name];
            if (!function) throw std::runtime_error(std::string("Metal shader function is missing: ") + [name UTF8String]);
            id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:function error:&error];
            if (!state) throw std::runtime_error(std::string("Could not create Metal pipeline: ") + [name UTF8String]);
            return state;
        };
        id<MTLComputePipelineState> synthesisPipeline = pipeline(@"learned_synthesis");
        id<MTLComputePipelineState> harmonicPipeline = pipeline(@"harmonic_step");
        id<MTLComputePipelineState> rgbaPipeline = pipeline(@"to_rgba");
        id<MTLComputePipelineState> harmonicDownPipeline = pipeline(@"harmonic_downsample");
        id<MTLComputePipelineState> harmonicUpPipeline = pipeline(@"harmonic_upsample");
        id<MTLCommandQueue> queue = [device newCommandQueue];

        const size_t canvasBytes = size_t(kCanvasWidth) * kCanvasHeight * 4;
        const size_t canvasPixels = size_t(kCanvasWidth) * kCanvasHeight;
        auto makeBuffer = [&](size_t length) {
            return [device newBufferWithLength:length options:MTLResourceStorageModeShared];
        };
        id<MTLBuffer> frameA = makeBuffer(canvasBytes), frameB = makeBuffer(canvasBytes);
        id<MTLBuffer> synthesised = makeBuffer(canvasPixels * 16);
        id<MTLBuffer> harmonicEven = makeBuffer(canvasPixels * 16), harmonicOdd = makeBuffer(canvasPixels * 16);
        const size_t lowPixels = size_t(kLowWidth) * kLowHeight;
        id<MTLBuffer> lowFixed = makeBuffer(lowPixels * 16), lowEven = makeBuffer(lowPixels * 16), lowOdd = makeBuffer(lowPixels * 16);
        std::vector<id<MTLBuffer>> flows, masks, outputs;
        for (int slot = 0; slot < 3; ++slot) {
            flows.push_back(makeBuffer(canvasPixels * 16));
            masks.push_back(makeBuffer(canvasPixels * 4));
        }
        for (unsigned index = 0; index < opt.inserts; ++index) outputs.push_back(makeBuffer(canvasBytes));

        // Three-frame window of canvas RGBA frames and their model inputs.
        std::vector<std::vector<uint8_t>> window(3);  // canvas RGBA frames, three-slot ring
        std::vector<uint8_t> decoded(size_t(width) * height * 4);
        auto readInto = [&](size_t index) -> bool {
            if (!readFrame(decoder.stream(), decoded, cancellation)) return false;
            const double t0 = nowSeconds();
            window[index % 3].resize(canvasBytes);
            padToCanvas(decoded.data(), width, height, window[index % 3].data());
            gProfile[0] += nowSeconds() - t0;
            return true;
        };
        std::vector<uint8_t> cropped(size_t(width) * height * 4);
        // blend: average with the classical frame at this position (inserted frames only).
        // Original frames pass through unchanged, but the partner stream is still advanced.
        auto writeCanvasFrame = [&](id<MTLBuffer> buffer, bool blend) {
            const uint8_t* source = static_cast<const uint8_t*>([buffer contents]);
            for (uint32_t y = 0; y < height; ++y) {
                std::memcpy(cropped.data() + size_t(y) * width * 4, source + size_t(y) * kCanvasWidth * 4, size_t(width) * 4);
            }
            if (!partner.empty()) {
                readPartner();
                if (blend) {
                    for (size_t i = 0; i < cropped.size(); ++i) {
                        cropped[i] = static_cast<uint8_t>((int(cropped[i]) + int(partnerBuffer[i]) + 1) / 2);
                    }
                }
            }
            if (fwrite(cropped.data(), 1, cropped.size(), encoder.stream()) != cropped.size() || fflush(encoder.stream()) != 0) {
                throw std::runtime_error("Failed writing encoded frame");
            }
            scorer.add(cropped.data(), result.output_frames, cancellation);
            result.output_frames++;
        };
        auto writeWindowFrame = [&](size_t index) {
            std::memcpy([frameA contents], window[index % 3].data(), canvasBytes);
            writeCanvasFrame(frameA, false);
        };

        // Flow of pair q from frames q and q+1.
        auto computeFlow = [&](size_t q) {
            @autoreleasepool {
                const double t0model = nowSeconds();
                // Planar inputs are rebuilt per pair rather than cached, which saves about 130 MB of RAM.
                MLMultiArray* img0 = makeModelInput(window[q % 3].data());
                MLMultiArray* img1 = makeModelInput(window[(q + 1) % 3].data());
                NSDictionary* features = @{@"img0": img0, @"img1": img1};
                NSError* error = nil;
                MLDictionaryFeatureProvider* provider = [[MLDictionaryFeatureProvider alloc] initWithDictionary:features error:&error];
                id<MLFeatureProvider> prediction = [model predictionFromFeatures:provider error:&error];
                if (!prediction) throw std::runtime_error("The learned model failed to run");
                MLMultiArray* flow = [prediction featureValueForName:@"flow"].multiArrayValue;
                MLMultiArray* mask = [prediction featureValueForName:@"mask"].multiArrayValue;
                const double t1 = nowSeconds();
                gProfile[1] += t1 - t0model;
                unpackModelOutputs(flow, mask, static_cast<float*>([flows[q % 3] contents]),
                                   static_cast<float*>([masks[q % 3] contents]));
                gProfile[2] += nowSeconds() - t1;
            }
        };

        // Synthesises the inserted frames of pair p. flowCount is the number of
        // flows computed so far, so flow p+1 exists when p + 2 <= flowCount.
        auto synthesisePair = [&](size_t p, size_t flowCount) {
            writeWindowFrame(p);
            const bool hasPrev = p >= 1;
            const bool hasNext = p + 2 <= flowCount;
            std::memcpy([frameA contents], window[p % 3].data(), canvasBytes);
            std::memcpy([frameB contents], window[(p + 1) % 3].data(), canvasBytes);
            id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
            id<MTLComputeCommandEncoder> encoder = [commandBuffer computeCommandEncoder];
            if (!commandBuffer || !encoder) throw std::runtime_error("Could not create a Metal command encoder");
            const MTLSize grid = MTLSizeMake(kCanvasWidth, kCanvasHeight, 1);
            const MTLSize tile = MTLSizeMake(8, 8, 1);
            auto dispatch = [&](id<MTLComputePipelineState> state, MTLSize size, const auto& bind) {
                [encoder setComputePipelineState:state];
                bind();
                [encoder dispatchThreads:size threadsPerThreadgroup:tile];
                [encoder memoryBarrierWithScope:MTLBarrierScopeBuffers];
            };
            const size_t current = p % 3, previous = (p + 2) % 3, next = (p + 1) % 3;
            for (unsigned index = 0; index < opt.inserts; ++index) {
                const float t = float(index + 1) / float(opt.inserts + 1);
                const LearnedParams params{kCanvasWidth, kCanvasHeight, t, kLearnedAccelScale,
                                           hasPrev ? 1u : 0u, hasNext ? 1u : 0u};
                dispatch(synthesisPipeline, grid, [&] {
                    [encoder setBuffer:frameA offset:0 atIndex:0];
                    [encoder setBuffer:frameB offset:0 atIndex:1];
                    [encoder setBuffer:flows[current] offset:0 atIndex:2];
                    [encoder setBuffer:flows[hasPrev ? previous : current] offset:0 atIndex:3];
                    [encoder setBuffer:flows[hasNext ? next : current] offset:0 atIndex:4];
                    [encoder setBuffer:masks[current] offset:0 atIndex:5];
                    [encoder setBuffer:synthesised offset:0 atIndex:6];
                    [encoder setBytes:&params length:sizeof(params) atIndex:7];
                });
                // Harmonic fill: quarter-resolution solve, nearest upsampling, full-resolution refinement.
                const HarmonicScale scale{kCanvasWidth, kCanvasHeight, kLowWidth, kLowHeight, kHarmonicThreshold};
                const MTLSize lowGrid = MTLSizeMake(kLowWidth, kLowHeight, 1);
                const HarmonicParams lowParams{kLowWidth, kLowHeight, kHarmonicThreshold};
                dispatch(harmonicDownPipeline, lowGrid, [&] {
                    [encoder setBuffer:synthesised offset:0 atIndex:0];
                    [encoder setBuffer:lowFixed offset:0 atIndex:1];
                    [encoder setBytes:&scale length:sizeof(scale) atIndex:2];
                });
                id<MTLBuffer> lowSource = lowFixed;
                for (unsigned iteration = 0; iteration < kLowHarmonicIterations; ++iteration) {
                    id<MTLBuffer> target = (iteration % 2 == 0) ? lowEven : lowOdd;
                    dispatch(harmonicPipeline, lowGrid, [&] {
                        [encoder setBuffer:lowFixed offset:0 atIndex:0];
                        [encoder setBuffer:lowSource offset:0 atIndex:1];
                        [encoder setBuffer:target offset:0 atIndex:2];
                        [encoder setBytes:&lowParams length:sizeof(lowParams) atIndex:3];
                    });
                    lowSource = target;
                }
                dispatch(harmonicUpPipeline, grid, [&] {
                    [encoder setBuffer:lowSource offset:0 atIndex:0];
                    [encoder setBuffer:synthesised offset:0 atIndex:1];
                    [encoder setBuffer:harmonicEven offset:0 atIndex:2];
                    [encoder setBytes:&scale length:sizeof(scale) atIndex:3];
                });
                const HarmonicParams harmonic{kCanvasWidth, kCanvasHeight, kHarmonicThreshold};
                id<MTLBuffer> source = harmonicEven;
                for (unsigned iteration = 0; iteration < kHarmonicIterations; ++iteration) {
                    id<MTLBuffer> target = (iteration % 2 == 0) ? harmonicOdd : harmonicEven;
                    dispatch(harmonicPipeline, grid, [&] {
                        [encoder setBuffer:synthesised offset:0 atIndex:0];
                        [encoder setBuffer:source offset:0 atIndex:1];
                        [encoder setBuffer:target offset:0 atIndex:2];
                        [encoder setBytes:&harmonic length:sizeof(harmonic) atIndex:3];
                    });
                    source = target;
                }
                dispatch(rgbaPipeline, grid, [&] {
                    [encoder setBuffer:source offset:0 atIndex:0];
                    [encoder setBuffer:outputs[index] offset:0 atIndex:1];
                    const ImageParams image{kCanvasWidth, kCanvasHeight};
                    [encoder setBytes:&image length:sizeof(image) atIndex:2];
                });
            }
            const double tSynth = nowSeconds();
            finishComputeBatch(commandBuffer, encoder, cancellation);
            gProfile[3] += nowSeconds() - tSynth;
            for (unsigned index = 0; index < opt.inserts; ++index) writeCanvasFrame(outputs[index], true);
        };

        // Frame 0 and the streaming loop.
        checkCancellation(cancellation);
        if (!readInto(0)) throw std::runtime_error("Input video contains no frames");
        result.input_frames = 1;
        if (progress) progress(1, estimatedFrames);
        size_t last = 0;
        while (true) {
            // Drain Objective-C temporaries (Core ML and Metal objects) every frame; without this
            // pool they accumulate for the whole video and memory grows with its length.
            @autoreleasepool {
                checkCancellation(cancellation);
                if (!readInto(last + 1)) break;
                last++;
                result.input_frames++;
                if (progress) progress(result.input_frames, estimatedFrames);
                computeFlow(last - 1);
                if (last >= 2) synthesisePair(last - 2, last);
            }
        }
        if (last == 0) {
            writeWindowFrame(0);
        } else {
            synthesisePair(last - 1, last);
            writeWindowFrame(last);
        }

        if (!decoder.closeAndWait(cancellation)) throw std::runtime_error("ffmpeg video decoding failed");
        if (!encoder.closeAndWait(cancellation)) throw std::runtime_error("ffmpeg video encoding failed");
        checkCancellation(cancellation);
        if (std::getenv("FB_PROFILE")) std::fprintf(stderr, "profile: prepare %.2fs model %.2fs unpack %.2fs synthesis %.2fs\n", gProfile[0], gProfile[1], gProfile[2], gProfile[3]);
        std::error_code renameError;
        std::filesystem::rename(temporaryOutput, output, renameError);
        if (renameError) throw std::runtime_error("Could not save output video: " + renameError.message());
        scorer.finish(result);
        return result;
    } catch (const CancelledOperation&) {
        decoder.terminate();
        encoder.terminate();
        removeFile(temporaryOutput);
        result.cancelled = true;
        return result;
    } catch (...) {
        decoder.terminate();
        encoder.terminate();
        removeFile(temporaryOutput);
        throw;
    }
}

} // namespace

Result interpolate_video(const std::string& input, const std::string& output, const Options& opt,
                         const ProgressCallback& progress, const CancellationToken* cancellation) {
    if (opt.inserts < 1 || opt.inserts > 8) throw std::invalid_argument("inserts must be between 1 and 8");
    if (opt.search_radius < 1 || opt.search_radius > 64) throw std::invalid_argument("search_radius must be between 1 and 64");
    checkCancellation(cancellation);

    std::unique_lock<std::recursive_mutex> gpuWorkLock(gpuWorkMutex, std::defer_lock);
    while (!gpuWorkLock.try_lock()) {
        checkCancellation(cancellation);
        std::this_thread::sleep_for(std::chrono::milliseconds(25));
    }

    Result result{};
    ChildPipe decoder;
    ChildPipe encoder;
    std::string temporaryOutput;
    std::string actualOutput = output;

    try {
        checkCancellation(cancellation);
        const std::string ffmpeg = executable(FB_FFMPEG_PATH, "ffmpeg");
        const std::string ffprobe = executable(FB_FFPROBE_PATH, "ffprobe");
        const std::string probe = capture(
            quote(ffprobe) + " -v error -select_streams v:0 -show_entries stream=width,height,r_frame_rate,duration:format=duration,format_name -of default=noprint_wrappers=1 " + quote(input),
            cancellation);

        unsigned width = 0;
        unsigned height = 0;
        std::string frameRate;
        std::string inputFormat;
        double duration = 0;
        std::istringstream lines(probe);
        std::string line;
        while (std::getline(lines, line)) {
            const auto separator = line.find('=');
            if (separator == std::string::npos) continue;
            const auto key = line.substr(0, separator);
            const auto value = line.substr(separator + 1);
            if (key == "width") width = static_cast<unsigned>(std::stoul(value));
            else if (key == "height") height = static_cast<unsigned>(std::stoul(value));
            else if (key == "r_frame_rate") frameRate = value;
            else if (key == "format_name") inputFormat = value;
            else if (key == "duration" && value != "N/A") {
                try { duration = std::stod(value); } catch (...) { }
            }
        }
        if (!width || !height) throw std::runtime_error("Input has no readable video stream");

        // Keep the destination name aligned with the source container. The SDK
        // callers may still pass a generic or mismatched extension.
        if (inputFormat.find("matroska") != std::string::npos) {
            actualOutput = (std::filesystem::path(output).parent_path() /
                (std::filesystem::path(output).stem().string() + ".mkv")).string();
        } else if (isMp4Format(inputFormat)) {
            actualOutput = (std::filesystem::path(output).parent_path() /
                (std::filesystem::path(output).stem().string() + ".mp4")).string();
        }

        const auto slash = frameRate.find('/');
        const std::string rateNumerator = slash == std::string::npos ? frameRate : frameRate.substr(0, slash);
        const std::string rateDenominator = slash == std::string::npos ? "1" : frameRate.substr(slash + 1);
        const double fps = std::stod(rateNumerator) / std::stod(rateDenominator);
        if (fps <= 0) throw std::runtime_error("Invalid source frame rate");
        // Keep the rate as an exact rational (for example 30000/1001) so the
        // output timebase does not drift over long videos.
        const long long outputNumerator = std::stoll(rateNumerator) * (opt.inserts + 1);
        const std::string outputRate = std::to_string(outputNumerator) + "/" + rateDenominator;
        const uint64_t estimatedFrames = duration > 0 ? uint64_t(duration * fps + 0.5) : 0;
        const bool mp4Output = isMp4Format(inputFormat) || (!inputFormat.empty() && isMp4Path(input));
        ReferenceScorer scorer;
        if (!opt.reference_path.empty()) {
            scorer.start(ffmpeg, ffprobe, opt.reference_path, width, height, uint64_t(opt.inserts) + 1, cancellation);
        }
        if ((opt.method == Method::Learned || opt.method == Method::Hybrid) && width <= kCanvasWidth && height <= kCanvasHeight) {
            if (MLModel* model = loadLearnedModel(opt.model_path)) {
                std::string partner;
                if (opt.method == Method::Hybrid) {
                    // Classical pass to a temporary file on disk, read back in step by the learned pass.
                    partner = hybridPartnerPath(actualOutput);
                    Options classical = opt;
                    classical.method = Method::Classical;
                    classical.reference_path.clear();
                    classical.encoder = "libx264";
                    classical.quality = "8";
                    const Result classicalResult = interpolate_video(input, partner, classical, {}, cancellation);
                    if (classicalResult.cancelled) {
                        removeFile(partner);
                        result = classicalResult;
                        return result;
                    }
                    partner = existingPartnerPath(partner);
                }
                Result learnedResult;
                try {
                    learnedResult = runLearned(model, input, actualOutput, width, height, fps, outputRate, estimatedFrames,
                                               mp4Output, ffmpeg, opt, progress, cancellation, scorer, partner);
                } catch (...) {
                    removeFile(partner);
                    throw;
                }
                removeFile(partner);
                return learnedResult;
            }
        }
        result = {width, height, fps, fps * (opt.inserts + 1), 0, 0, false};
        checkCancellation(cancellation);

        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) throw std::runtime_error("No Metal GPU is available");
        NSError* error = nil;
        NSString* libraryPath = [[NSBundle mainBundle] pathForResource:@"default" ofType:@"metallib"];
        if (!libraryPath && std::strlen(FB_METALLIB_PATH)) libraryPath = [NSString stringWithUTF8String:FB_METALLIB_PATH];
        if (!libraryPath) throw std::runtime_error("Could not find the Metal shader library in the app bundle");
        id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:libraryPath] error:&error];
        if (!library) throw std::runtime_error(std::string("Could not load Metal library: ") + [[error localizedDescription] UTF8String]);

        auto pipeline = [&](NSString* name) {
            id<MTLFunction> function = [library newFunctionWithName:name];
            if (!function) throw std::runtime_error(std::string("Metal shader function is missing: ") + [name UTF8String]);
            id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:function error:&error];
            if (!state) throw std::runtime_error(std::string("Could not create Metal pipeline: ") + [name UTF8String]);
            return state;
        };
        id<MTLComputePipelineState> lumaPipeline = pipeline(@"luma_from_rgba");
        id<MTLComputePipelineState> downsamplePipeline = pipeline(@"downsample_luma");
        id<MTLComputePipelineState> gradientPipeline = pipeline(@"luma_gradient");
        id<MTLComputePipelineState> blockMotionPipeline = pipeline(@"estimate_block_motion");
        id<MTLComputePipelineState> blocksToFlowPipeline = pipeline(@"blocks_to_flow");
        id<MTLComputePipelineState> upsamplePipeline = pipeline(@"upsample_flow");
        id<MTLComputePipelineState> productsPipeline = pipeline(@"lk_products");
        id<MTLComputePipelineState> boxPipeline = pipeline(@"box_filter");
        id<MTLComputePipelineState> solvePipeline = pipeline(@"lk_solve");
        id<MTLComputePipelineState> consistencyPipeline = pipeline(@"flow_consistency");
        id<MTLComputePipelineState> warpPipeline = pipeline(@"make_middle");
        id<MTLCommandQueue> queue = [device newCommandQueue];

        const size_t bytes = size_t(width) * height * 4;
        constexpr uint32_t block = kMotionBlock;

        // Coarse-to-fine pyramid. Each level halves the resolution until the
        // shorter side would drop below kMinPyramidSide. The block search at the
        // coarsest level seeds a dense Lucas-Kanade flow that is refined level by
        // level down to full resolution, so large motion is handled cheaply.
        struct Level { uint32_t width, height, blocksX, blocksY; };
        // Classical tuning. Defaults are the settings chosen by the sweep; the FB_* variables
        // exist so the sweep can vary them without rebuilding.
        const uint32_t minSide = envValue("FB_MINSIDE", kMinPyramidSide);
        const unsigned lkIters = envValue("FB_LKITERS", kLkIterations);
        const float photometric = envValue("FB_PHOTO", kPhotometricWeight);
        const uint32_t compose = envValue("FB_COMPOSE", 2u);
        const uint32_t fusion = envValue("FB_FUSION", 1u);
        const float s0 = envValue("FB_S0", 4.0f);
        const uint32_t shortSide = std::min(width, height);
        size_t levelCount = 1;
        while (levelCount < 6 && (shortSide >> levelCount) >= minSide) ++levelCount;
        std::vector<Level> levels(levelCount);
        for (size_t l = 0; l < levelCount; ++l) {
            levels[l].width = l == 0 ? width : (levels[l - 1].width + 1) / 2;
            levels[l].height = l == 0 ? height : (levels[l - 1].height + 1) / 2;
            levels[l].blocksX = (levels[l].width + block - 1) / block;
            levels[l].blocksY = (levels[l].height + block - 1) / block;
        }
        const size_t coarse = levelCount - 1;
        const Level& coarsest = levels[coarse];
        const size_t coarseBlocks = size_t(coarsest.blocksX) * coarsest.blocksY;

        id<MTLBuffer> frameA = [device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
        id<MTLBuffer> frameB = [device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
        std::vector<id<MTLBuffer>> middles;
        for (unsigned index = 0; index < opt.inserts; ++index) {
            middles.push_back([device newBufferWithLength:bytes options:MTLResourceStorageModeShared]);
        }

        // Per-level buffers. Flow and products are float2/float4 per pixel; the
        // coarse block fields are float4 per block (vector x, vector y, error, unused).
        auto makeBuffer = [&](size_t length) {
            return [device newBufferWithLength:length options:MTLResourceStorageModeShared];
        };
        std::vector<id<MTLBuffer>> lumaA, lumaB, gradA, gradB, flowF, flowG;
        std::vector<id<MTLBuffer>> products, productsY, scratch, scratchY;
        std::vector<id<MTLBuffer>> blockForward, blockBackward;
        for (const Level& level : levels) {
            const size_t pixels = size_t(level.width) * level.height;
            lumaA.push_back(makeBuffer(pixels * sizeof(float)));
            lumaB.push_back(makeBuffer(pixels * sizeof(float)));
            gradA.push_back(makeBuffer(pixels * sizeof(float) * 2));
            gradB.push_back(makeBuffer(pixels * sizeof(float) * 2));
            flowF.push_back(makeBuffer(pixels * sizeof(float) * 2));
            flowG.push_back(makeBuffer(pixels * sizeof(float) * 2));
            products.push_back(makeBuffer(pixels * sizeof(float) * 4));
            productsY.push_back(makeBuffer(pixels * sizeof(float)));
            scratch.push_back(makeBuffer(pixels * sizeof(float) * 4));
            scratchY.push_back(makeBuffer(pixels * sizeof(float)));
            const size_t levelBlocks = size_t(level.blocksX) * level.blocksY;
            blockForward.push_back(makeBuffer(levelBlocks * sizeof(float) * 4));
            blockBackward.push_back(makeBuffer(levelBlocks * sizeof(float) * 4));
        }
        const size_t finePixels = size_t(width) * height;
        id<MTLBuffer> errorForward = makeBuffer(finePixels * sizeof(float));
        id<MTLBuffer> errorBackward = makeBuffer(finePixels * sizeof(float));

        temporaryOutput = temporaryOutputPath(actualOutput);
        removeFile(temporaryOutput);
        const std::string decodeCommand = quote(ffmpeg) + " -v error -i " + quote(input) +
            " -map 0:v:0 -fps_mode passthrough -f rawvideo -pix_fmt rgba -";
        std::string encodeCommand = quote(ffmpeg) + " -y -v error -f rawvideo -pixel_format rgba -video_size " +
            std::to_string(width) + "x" + std::to_string(height) + " -framerate " +
            outputRate + " -i - -i " + quote(input) + " -map 0:v:0 -map '1:a?' ";
        if (mp4Output) {
            encodeCommand += "-c:a aac -b:a 192k -c:v " + quote(opt.encoder) + " -preset medium -crf " +
                quote(opt.quality) + " -pix_fmt yuv420p -movflags +faststart -f mp4 ";
        } else {
            encodeCommand += "-map '1:s?' -c:a copy -c:s copy -c:v " + quote(opt.encoder) +
                " -preset medium -crf " + quote(opt.quality) + " -pix_fmt yuv420p -f matroska ";
        }
        encodeCommand += quote(temporaryOutput);

        decoder = ChildPipe::start(decodeCommand, "r");
        encoder = ChildPipe::start(encodeCommand, "w");
        std::vector<uint8_t> frame(bytes);
        auto writeFrame = [&](const void* data) {
            if (fwrite(data, 1, bytes, encoder.stream()) != bytes || fflush(encoder.stream()) != 0) {
                throw std::runtime_error("Failed writing encoded frame");
            }
            scorer.add(static_cast<const uint8_t*>(data), result.output_frames, cancellation);
            result.output_frames++;
        };

        // Each frame pair is encoded into one command buffer per phase, so the
        // GPU is synchronised twice per pair rather than once per kernel.
        id<MTLCommandBuffer> commandBuffer = nil;
        id<MTLComputeCommandEncoder> commandEncoder = nil;
        auto beginCommands = [&] {
            commandBuffer = [queue commandBuffer];
            commandEncoder = [commandBuffer computeCommandEncoder];
            if (!commandBuffer || !commandEncoder) throw std::runtime_error("Could not create a Metal command encoder");
        };
        auto submitCommands = [&] {
            finishComputeBatch(commandBuffer, commandEncoder, cancellation);
            commandBuffer = nil;
            commandEncoder = nil;
        };
        // Encodes one dispatch. The bind callback sets buffers and parameters.
        auto dispatch = [&](id<MTLComputePipelineState> state, MTLSize grid, MTLSize group, const auto& bind) {
            [commandEncoder setComputePipelineState:state];
            bind();
            [commandEncoder dispatchThreads:grid threadsPerThreadgroup:group];
            [commandEncoder memoryBarrierWithScope:MTLBarrierScopeBuffers];
        };
        const MTLSize tile = MTLSizeMake(8, 8, 1);

        auto encodePyramid = [&](id<MTLBuffer> source, const std::vector<id<MTLBuffer>>& luma,
                                 const std::vector<id<MTLBuffer>>& gradient) {
            const ScaleParams toLuma{width, height, levels[0].width, levels[0].height};
            dispatch(lumaPipeline, MTLSizeMake(levels[0].width, levels[0].height, 1), tile, [&] {
                [commandEncoder setBuffer:source offset:0 atIndex:0];
                [commandEncoder setBuffer:luma[0] offset:0 atIndex:1];
                [commandEncoder setBytes:&toLuma length:sizeof(toLuma) atIndex:2];
            });
            for (size_t l = 1; l < levels.size(); ++l) {
                const ScaleParams halve{levels[l - 1].width, levels[l - 1].height, levels[l].width, levels[l].height};
                dispatch(downsamplePipeline, MTLSizeMake(levels[l].width, levels[l].height, 1), tile, [&] {
                    [commandEncoder setBuffer:luma[l - 1] offset:0 atIndex:0];
                    [commandEncoder setBuffer:luma[l] offset:0 atIndex:1];
                    [commandEncoder setBytes:&halve length:sizeof(halve) atIndex:2];
                });
            }
            for (size_t l = 0; l < levels.size(); ++l) {
                const ImageParams image{levels[l].width, levels[l].height};
                dispatch(gradientPipeline, MTLSizeMake(levels[l].width, levels[l].height, 1), tile, [&] {
                    [commandEncoder setBuffer:luma[l] offset:0 atIndex:0];
                    [commandEncoder setBuffer:gradient[l] offset:0 atIndex:1];
                    [commandEncoder setBytes:&image length:sizeof(image) atIndex:2];
                });
            }
        };

        // Refines the dense flow of one level with Lucas-Kanade: builds the
        // normal-equation terms, sums them over a window, and solves for an update.
        auto refineLevel = [&](size_t l, id<MTLBuffer> source, id<MTLBuffer> target,
                               id<MTLBuffer> sourceGradient, id<MTLBuffer> targetGradient, id<MTLBuffer> flow, unsigned iterations) {
            const Level& level = levels[l];
            const MTLSize grid = MTLSizeMake(level.width, level.height, 1);
            const ImageParams image{level.width, level.height};
            const BoxParams horizontal{level.width, level.height, kLkRadius, 0};
            const BoxParams vertical{level.width, level.height, kLkRadius, 1};
            for (unsigned iteration = 0; iteration < iterations; ++iteration) {
                dispatch(productsPipeline, grid, tile, [&] {
                    [commandEncoder setBuffer:source offset:0 atIndex:0];
                    [commandEncoder setBuffer:target offset:0 atIndex:1];
                    [commandEncoder setBuffer:sourceGradient offset:0 atIndex:2];
                    [commandEncoder setBuffer:targetGradient offset:0 atIndex:3];
                    [commandEncoder setBuffer:flow offset:0 atIndex:4];
                    [commandEncoder setBuffer:products[l] offset:0 atIndex:5];
                    [commandEncoder setBuffer:productsY[l] offset:0 atIndex:6];
                    [commandEncoder setBytes:&image length:sizeof(image) atIndex:7];
                });
                dispatch(boxPipeline, grid, tile, [&] {
                    [commandEncoder setBuffer:products[l] offset:0 atIndex:0];
                    [commandEncoder setBuffer:productsY[l] offset:0 atIndex:1];
                    [commandEncoder setBuffer:scratch[l] offset:0 atIndex:2];
                    [commandEncoder setBuffer:scratchY[l] offset:0 atIndex:3];
                    [commandEncoder setBytes:&horizontal length:sizeof(horizontal) atIndex:4];
                });
                dispatch(boxPipeline, grid, tile, [&] {
                    [commandEncoder setBuffer:scratch[l] offset:0 atIndex:0];
                    [commandEncoder setBuffer:scratchY[l] offset:0 atIndex:1];
                    [commandEncoder setBuffer:products[l] offset:0 atIndex:2];
                    [commandEncoder setBuffer:productsY[l] offset:0 atIndex:3];
                    [commandEncoder setBytes:&vertical length:sizeof(vertical) atIndex:4];
                });
                dispatch(solvePipeline, grid, tile, [&] {
                    [commandEncoder setBuffer:products[l] offset:0 atIndex:0];
                    [commandEncoder setBuffer:productsY[l] offset:0 atIndex:1];
                    [commandEncoder setBuffer:flow offset:0 atIndex:2];
                    [commandEncoder setBytes:&image length:sizeof(image) atIndex:3];
                });
            }
        };

        // Moves a flow field from a coarser level to the next finer one.
        auto upsampleFlow = [&](id<MTLBuffer> source, size_t from, id<MTLBuffer> destination, size_t to) {
            const ResizeParams resize{levels[from].width, levels[from].height, levels[to].width, levels[to].height};
            dispatch(upsamplePipeline, MTLSizeMake(levels[to].width, levels[to].height, 1), tile, [&] {
                [commandEncoder setBuffer:source offset:0 atIndex:0];
                [commandEncoder setBuffer:destination offset:0 atIndex:1];
                [commandEncoder setBytes:&resize length:sizeof(resize) atIndex:2];
            });
        };

        // Phase 1 of a pair: pyramids, coarse-to-fine motion and consistency maps.
        // At each level the flow inherited from the coarser level seeds a block
        // search, which is then refined per pixel by Lucas-Kanade. The coarsest
        // level searches the full radius because it has no prediction.
        auto encodeAnalysis = [&] {
            encodePyramid(frameB, lumaB, gradB);
            for (size_t l = levels.size(); l-- > 0;) {
                const Level& level = levels[l];
                if (l < coarse) {
                    upsampleFlow(flowF[l + 1], l + 1, flowF[l], l);
                    upsampleFlow(flowG[l + 1], l + 1, flowG[l], l);
                }
                const bool predicted = l < coarse;
                const MotionParams search{level.width, level.height, level.blocksX, level.blocksY, block,
                                          predicted ? kBlockRefineRadius : opt.search_radius, kVectorPenalty,
                                          predicted ? 1u : 0u};
                const MTLSize blockGrid = MTLSizeMake(level.blocksX, level.blocksY, 1);
                dispatch(blockMotionPipeline, blockGrid, tile, [&] {
                    [commandEncoder setBuffer:lumaA[l] offset:0 atIndex:0];
                    [commandEncoder setBuffer:lumaB[l] offset:0 atIndex:1];
                    [commandEncoder setBuffer:flowF[l] offset:0 atIndex:2];
                    [commandEncoder setBuffer:blockForward[l] offset:0 atIndex:3];
                    [commandEncoder setBytes:&search length:sizeof(search) atIndex:4];
                });
                dispatch(blockMotionPipeline, blockGrid, tile, [&] {
                    [commandEncoder setBuffer:lumaB[l] offset:0 atIndex:0];
                    [commandEncoder setBuffer:lumaA[l] offset:0 atIndex:1];
                    [commandEncoder setBuffer:flowG[l] offset:0 atIndex:2];
                    [commandEncoder setBuffer:blockBackward[l] offset:0 atIndex:3];
                    [commandEncoder setBytes:&search length:sizeof(search) atIndex:4];
                });
                const BlockFieldParams field{level.width, level.height, level.blocksX, level.blocksY, block};
                dispatch(blocksToFlowPipeline, MTLSizeMake(level.width, level.height, 1), tile, [&] {
                    [commandEncoder setBuffer:blockForward[l] offset:0 atIndex:0];
                    [commandEncoder setBuffer:flowF[l] offset:0 atIndex:1];
                    [commandEncoder setBytes:&field length:sizeof(field) atIndex:2];
                });
                dispatch(blocksToFlowPipeline, MTLSizeMake(level.width, level.height, 1), tile, [&] {
                    [commandEncoder setBuffer:blockBackward[l] offset:0 atIndex:0];
                    [commandEncoder setBuffer:flowG[l] offset:0 atIndex:1];
                    [commandEncoder setBytes:&field length:sizeof(field) atIndex:2];
                });
                refineLevel(l, lumaA[l], lumaB[l], gradA[l], gradB[l], flowF[l], lkIters);
                refineLevel(l, lumaB[l], lumaA[l], gradB[l], gradA[l], flowG[l], lkIters);
            }
            const MTLSize fineGrid = MTLSizeMake(width, height, 1);
            const ImageParams image{width, height};
            dispatch(consistencyPipeline, fineGrid, tile, [&] {
                [commandEncoder setBuffer:flowF[0] offset:0 atIndex:0];
                [commandEncoder setBuffer:flowG[0] offset:0 atIndex:1];
                [commandEncoder setBuffer:lumaA[0] offset:0 atIndex:2];
                [commandEncoder setBuffer:lumaB[0] offset:0 atIndex:3];
                [commandEncoder setBuffer:errorForward offset:0 atIndex:4];
                [commandEncoder setBytes:&image length:sizeof(image) atIndex:5];
                [commandEncoder setBytes:&photometric length:sizeof(photometric) atIndex:6];
            });
            dispatch(consistencyPipeline, fineGrid, tile, [&] {
                [commandEncoder setBuffer:flowG[0] offset:0 atIndex:0];
                [commandEncoder setBuffer:flowF[0] offset:0 atIndex:1];
                [commandEncoder setBuffer:lumaB[0] offset:0 atIndex:2];
                [commandEncoder setBuffer:lumaA[0] offset:0 atIndex:3];
                [commandEncoder setBuffer:errorBackward offset:0 atIndex:4];
                [commandEncoder setBytes:&image length:sizeof(image) atIndex:5];
                [commandEncoder setBytes:&photometric length:sizeof(photometric) atIndex:6];
            });
        };

        // Phase 2 of a pair: synthesise each intermediate frame.
        auto encodeWarps = [&](bool hold) {
            for (unsigned index = 1; index <= opt.inserts; ++index) {
                const float time = float(index) / float(opt.inserts + 1);
                const WarpParams warp{width, height, time, kConsistencyScale, hold ? 1u : 0u, compose, fusion, s0};
                id<MTLBuffer> out = middles[index - 1];
                dispatch(warpPipeline, MTLSizeMake(width, height, 1), MTLSizeMake(16, 16, 1), [&] {
                    [commandEncoder setBuffer:frameA offset:0 atIndex:0];
                    [commandEncoder setBuffer:frameB offset:0 atIndex:1];
                    [commandEncoder setBuffer:flowF[0] offset:0 atIndex:2];
                    [commandEncoder setBuffer:flowG[0] offset:0 atIndex:3];
                    [commandEncoder setBuffer:errorForward offset:0 atIndex:4];
                    [commandEncoder setBuffer:errorBackward offset:0 atIndex:5];
                    [commandEncoder setBuffer:out offset:0 atIndex:6];
                    [commandEncoder setBytes:&warp length:sizeof(warp) atIndex:7];
                });
            }
        };

        // Frame 0 is written unchanged; its pyramid seeds the first pair.
        checkCancellation(cancellation);
        if (!readFrame(decoder.stream(), frame, cancellation)) throw std::runtime_error("Input video contains no frames");
        memcpy([frameA contents], frame.data(), bytes);
        beginCommands();
        encodePyramid(frameA, lumaA, gradA);
        submitCommands();
        result.input_frames++;
        writeFrame([frameA contents]);
        if (progress) progress(result.input_frames, estimatedFrames);

        while (true) {
            // This loop can run for hours on long videos. Metal's Objective-C
            // APIs may return autoreleased command objects, so drain those
            // temporaries after each source-frame pair instead of retaining
            // them until the worker thread's outer autorelease pool drains.
            @autoreleasepool {
                checkCancellation(cancellation);
                if (!readFrame(decoder.stream(), frame, cancellation)) break;
                checkCancellation(cancellation);
                memcpy([frameB contents], frame.data(), bytes);
                result.input_frames++;
                if (progress) progress(result.input_frames, estimatedFrames);

                beginCommands();
                encodeAnalysis();
                submitCommands();

                // A pair that matches poorly at the coarsest level in both
                // directions is a scene cut: blending unrelated images only
                // produces ghosts, so the nearer frame is repeated instead.
                const double matchError = 0.5 * (meanMotionError(blockForward[coarse], coarseBlocks) +
                                                 meanMotionError(blockBackward[coarse], coarseBlocks));
                checkCancellation(cancellation);
                beginCommands();
                encodeWarps(matchError > kSceneCutError);
                submitCommands();

                for (unsigned index = 0; index < opt.inserts; ++index) {
                    checkCancellation(cancellation);
                    writeFrame([middles[index] contents]);
                }
                writeFrame([frameB contents]);
                memcpy([frameA contents], [frameB contents], bytes);
                // The pyramids and gradients just built for frame B serve as frame A's next pair.
                std::swap(lumaA, lumaB);
                std::swap(gradA, gradB);
            }
        }

        checkCancellation(cancellation);
        if (!decoder.closeAndWait(cancellation)) throw std::runtime_error("ffmpeg video decoding failed");
        if (!encoder.closeAndWait(cancellation)) throw std::runtime_error("ffmpeg video encoding failed");
        checkCancellation(cancellation);

        std::error_code renameError;
        std::filesystem::rename(temporaryOutput, actualOutput, renameError);
        if (renameError) throw std::runtime_error("Could not save output video: " + renameError.message());
        scorer.finish(result);
        return result;
    } catch (const CancelledOperation&) {
        decoder.terminate();
        encoder.terminate();
        removeFile(temporaryOutput);
        result.cancelled = true;
        return result;
    } catch (...) {
        decoder.terminate();
        encoder.terminate();
        removeFile(temporaryOutput);
        throw;
    }
}

} // namespace framebooster
