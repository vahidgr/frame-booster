#import <Foundation/Foundation.h>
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
#include <fstream>
#include <fcntl.h>
#include <future>
#include <memory>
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
struct HypothesisParams { uint32_t width, height; float t; uint32_t compose; float s0; float invTemperature;
                          float truncation2; float radius; uint32_t hold; uint32_t useBilateral; uint32_t useTemporal;
                          uint32_t fusion; float noiseVar; };
static_assert(sizeof(HypothesisParams) == 52, "HypothesisParams must match the Metal layout");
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
constexpr uint32_t kMinPyramidSide = 16;  // six-clip sweep: 16 beats 32 (lossless, +0.02 dB)
// Forward-backward disagreement, in pixels, at which a source is down-weighted
// in the intermediate frame.
constexpr float kConsistencyScale = 1.0f;
// Weight of the photometric term in the reliability measure (luma levels to pixels).
constexpr float kPhotometricWeight = 1.0f;
// Mean block error above which a pair is treated as a scene cut, and its
// intermediate frames repeat the nearer source frame instead of blending.
constexpr double kSceneCutError = 40.0;
// Posterior-mean synthesis (FB_SYNTH=1): half-size of the hypothesis offsets (half a block, as in OBMC).
constexpr float kHypothesisRadius = 4.0f;
// Posterior temperature scale kappa (env FB_KAPPA).
constexpr float kTemperatureScale = 2.0f;
// Truncation of the bilateral residual, in noise standard deviations.
constexpr float kTruncationSigmas = 3.0f;
// Lower bound of the noise standard deviation, in luma levels.
constexpr float kMinNoiseSigma = 1.0f;

std::recursive_mutex gpuWorkMutex;  // serialises GPU work across concurrent SDK calls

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

bool isMp4Format(const std::string& format) {
    // ffprobe reports the MOV/MP4 family as a comma-separated format list.
    return format.find("mp4") != std::string::npos || format.find("mov") == 0;
}

// GPU time of all compute command buffers (seconds) and their count; reported with FB_PROFILE.
double gGpuSeconds = 0;
unsigned long gGpuBatches = 0;
size_t gAllocatedBytes = 0;

void finishComputeBatch(id<MTLCommandBuffer> commandBuffer, id<MTLComputeCommandEncoder> encoder,
                        const CancellationToken* cancellation) {
    [encoder endEncoding];
    [commandBuffer commit];
    [commandBuffer waitUntilCompleted];
    gGpuSeconds += [commandBuffer GPUEndTime] - [commandBuffer GPUStartTime];
    ++gGpuBatches;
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
// ---------------------------------------------------------------------------
// Classical pair engine. It holds the GPU state for one frame size and processes
// one pair per advance() call, so the frame loop stays simple and no intermediate file is needed.
// ---------------------------------------------------------------------------
struct PyramidLevel { uint32_t width, height, blocksX, blocksY; };

struct ClassicalTuning {
    uint32_t minSide, compose, fusion;
    unsigned lkIters;
    float photometric, s0;
    int32_t searchRadius;
    unsigned synth;   // 0 = make_middle, 1 = synthesize_hypotheses (default)
    float kappa;      // posterior temperature scale, used when synth == 1
    unsigned temporal;  // 1 = (default) constant-acceleration hypothesis from the previous pair (Step 4), used when synth == 1
};

class ClassicalEngine {
public:
    ClassicalEngine(id<MTLDevice> device, id<MTLLibrary> library, id<MTLCommandQueue> queue,
                    uint32_t width, uint32_t height, unsigned inserts, const ClassicalTuning& tuning) {
        queue_ = queue;
        width_ = width;
        height_ = height;
        inserts_ = inserts;
        tuning_ = tuning;
        bytes_ = size_t(width) * height * 4;
        pixels_ = size_t(width) * height;
        NSError* error = nil;
        auto pipeline = [&](NSString* name) {
            id<MTLFunction> function = [library newFunctionWithName:name];
            if (!function) throw std::runtime_error(std::string("Metal shader function is missing: ") + [name UTF8String]);
            id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:function error:&error];
            if (!state) throw std::runtime_error(std::string("Could not create Metal pipeline: ") + [name UTF8String]);
            return state;
        };
        lumaPipeline_ = pipeline(@"luma_from_rgba");
        downsamplePipeline_ = pipeline(@"downsample_luma");
        gradientPipeline_ = pipeline(@"luma_gradient");
        blockMotionPipeline_ = pipeline(@"estimate_block_motion");
        blocksToFlowPipeline_ = pipeline(@"blocks_to_flow");
        upsamplePipeline_ = pipeline(@"upsample_flow");
        productsPipeline_ = pipeline(@"lk_products");
        boxPipeline_ = pipeline(@"box_filter");
        solvePipeline_ = pipeline(@"lk_solve");
        consistencyPipeline_ = pipeline(@"flow_consistency");
        warpPipeline_ = pipeline(@"make_middle");
        hypothesisPipeline_ = pipeline(@"synthesize_hypotheses");

        // Coarse-to-fine pyramid: levels halve until the shorter side would drop below minSide.
        const uint32_t shortSide = std::min(width, height);
        size_t count = 1;
        while (count < 6 && (shortSide >> count) >= tuning.minSide) ++count;
        levels_.resize(count);
        for (size_t l = 0; l < count; ++l) {
            levels_[l].width = l == 0 ? width : (levels_[l - 1].width + 1) / 2;
            levels_[l].height = l == 0 ? height : (levels_[l - 1].height + 1) / 2;
            levels_[l].blocksX = (levels_[l].width + kMotionBlock - 1) / kMotionBlock;
            levels_[l].blocksY = (levels_[l].height + kMotionBlock - 1) / kMotionBlock;
        }
        coarse_ = count - 1;
        coarseBlocks_ = size_t(levels_[coarse_].blocksX) * levels_[coarse_].blocksY;

        auto make = [&](size_t length) {
            gAllocatedBytes += length;  // profiling: total Metal buffer bytes made by the engine
            return [device newBufferWithLength:length options:MTLResourceStorageModeShared];
        };
        frameA_ = make(bytes_);
        frameB_ = make(bytes_);
        errorForward_ = make(pixels_ * sizeof(float));
        errorBackward_ = make(pixels_ * sizeof(float));
        prevBackward_ = make(pixels_ * sizeof(float) * 2);
        for (int slot = 0; slot < 2; ++slot) {
            for (unsigned k = 0; k < inserts; ++k) outputs_[slot].push_back(make(bytes_));
        }
        for (const PyramidLevel& level : levels_) {
            const size_t levelPixels = size_t(level.width) * level.height;
            const size_t levelBlocks = size_t(level.blocksX) * level.blocksY;
            lumaA_.push_back(make(levelPixels * sizeof(float)));
            lumaB_.push_back(make(levelPixels * sizeof(float)));
            gradA_.push_back(make(levelPixels * sizeof(float) * 2));
            gradB_.push_back(make(levelPixels * sizeof(float) * 2));
            flowF_.push_back(make(levelPixels * sizeof(float) * 2));
            flowG_.push_back(make(levelPixels * sizeof(float) * 2));
            // The refinement buffers are only used while one level is refined, and the levels run one after another
            // in the same encoder, so every level shares the finest level's buffers (see refineLevel).
            if (products_.empty()) {
                products_.push_back(make(levelPixels * sizeof(float) * 4));
                productsY_.push_back(make(levelPixels * sizeof(float)));
                scratch_.push_back(make(levelPixels * sizeof(float) * 4));
                scratchY_.push_back(make(levelPixels * sizeof(float)));
            }
            blockForward_.push_back(make(levelBlocks * sizeof(float) * 4));
            blockBackward_.push_back(make(levelBlocks * sizeof(float) * 4));
        }
    }

    // First frame: uploads it and builds its pyramid.
    void start(const uint8_t* rgba, const CancellationToken* cancellation) {
        std::memcpy([frameA_ contents], rgba, bytes_);
        submit(cancellation, [&](id<MTLComputeCommandEncoder> enc) { encodePyramid(enc, frameA_, lumaA_, gradA_); });
        hasPrevFlow_ = false;
    }

    // Next frame. Afterwards output(pairs() - 1, k) holds the k-th inserted frame between
    // the previous frame and this one.
    void advance(const uint8_t* rgba, const CancellationToken* cancellation) {
        std::memcpy([frameB_ contents], rgba, bytes_);
        submit(cancellation, [&](id<MTLComputeCommandEncoder> enc) { encodeAnalysis(enc); });
        // Noise scale for the posterior: the mean absolute luma difference at the finest block search, scaled to a
        // Gaussian standard deviation (E|d| = sigma * sqrt(2/pi)).
        const size_t fineBlocks = size_t(levels_[0].blocksX) * levels_[0].blocksY;
        const double mad = 0.5 * (meanMotionError(blockForward_[0], fineBlocks) + meanMotionError(blockBackward_[0], fineBlocks));
        const double sigma = std::max(double(kMinNoiseSigma), mad * std::sqrt(M_PI / 2.0));
        noiseVar_ = float(sigma * sigma);
        const double matchError = 0.5 * (meanMotionError(blockForward_[coarse_], coarseBlocks_) +
                                         meanMotionError(blockBackward_[coarse_], coarseBlocks_));
        const bool hold = matchError > kSceneCutError;
        const size_t slot = pairs_ % 2;
        submit(cancellation, [&](id<MTLComputeCommandEncoder> enc) { encodeWarps(enc, slot, hold); });
        holds_[slot] = hold;
        // The warps above are already encoded, so this pair's backward flow can move to prevBackward_. The next
        // analysis overwrites flowG_[0] in full, and the next synthesis reads this flow through prevBackward_.
        std::swap(flowG_[0], prevBackward_);
        hasPrevFlow_ = !hold;
        std::swap(frameA_, frameB_);
        std::swap(lumaA_, lumaB_);
        std::swap(gradA_, gradB_);
        ++pairs_;
    }

    // Valid for the two most recent pairs.
    id<MTLBuffer> output(size_t pair, unsigned k) const { return outputs_[pair % 2][k]; }
    bool hold(size_t pair) const { return holds_[pair % 2]; }
    size_t pairs() const { return pairs_; }

private:
    template <typename Record>
    void submit(const CancellationToken* cancellation, Record record) {
        id<MTLCommandBuffer> commandBuffer = [queue_ commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [commandBuffer computeCommandEncoder];
        if (!commandBuffer || !encoder) throw std::runtime_error("Could not create a Metal command encoder");
        record(encoder);
        finishComputeBatch(commandBuffer, encoder, cancellation);
    }

    template <typename Bind>
    static void dispatch(id<MTLComputeCommandEncoder> enc, id<MTLComputePipelineState> state, MTLSize grid,
                         MTLSize group, Bind bind) {
        [enc setComputePipelineState:state];
        bind();
        [enc dispatchThreads:grid threadsPerThreadgroup:group];
        [enc memoryBarrierWithScope:MTLBarrierScopeBuffers];
    }

    void encodePyramid(id<MTLComputeCommandEncoder> enc, id<MTLBuffer> source,
                       const std::vector<id<MTLBuffer>>& luma, const std::vector<id<MTLBuffer>>& gradient) {
        const ScaleParams toLuma{width_, height_, levels_[0].width, levels_[0].height};
        dispatch(enc, lumaPipeline_, MTLSizeMake(levels_[0].width, levels_[0].height, 1), MTLSizeMake(8, 8, 1), [&] {
            [enc setBuffer:source offset:0 atIndex:0];
            [enc setBuffer:luma[0] offset:0 atIndex:1];
            [enc setBytes:&toLuma length:sizeof(toLuma) atIndex:2];
        });
        for (size_t l = 1; l < levels_.size(); ++l) {
            const ScaleParams halve{levels_[l - 1].width, levels_[l - 1].height, levels_[l].width, levels_[l].height};
            dispatch(enc, downsamplePipeline_, MTLSizeMake(levels_[l].width, levels_[l].height, 1), MTLSizeMake(8, 8, 1), [&] {
                [enc setBuffer:luma[l - 1] offset:0 atIndex:0];
                [enc setBuffer:luma[l] offset:0 atIndex:1];
                [enc setBytes:&halve length:sizeof(halve) atIndex:2];
            });
        }
        for (size_t l = 0; l < levels_.size(); ++l) {
            const ImageParams image{levels_[l].width, levels_[l].height};
            dispatch(enc, gradientPipeline_, MTLSizeMake(levels_[l].width, levels_[l].height, 1), MTLSizeMake(8, 8, 1), [&] {
                [enc setBuffer:luma[l] offset:0 atIndex:0];
                [enc setBuffer:gradient[l] offset:0 atIndex:1];
                [enc setBytes:&image length:sizeof(image) atIndex:2];
            });
        }
    }

    // Lucas-Kanade refinement of one level: normal-equation terms, a box window, then a solve.
    void refineLevel(id<MTLComputeCommandEncoder> enc, size_t l, id<MTLBuffer> source, id<MTLBuffer> target,
                     id<MTLBuffer> sourceGradient, id<MTLBuffer> targetGradient, id<MTLBuffer> flow, unsigned iterations) {
        const PyramidLevel& level = levels_[l];
        const MTLSize grid = MTLSizeMake(level.width, level.height, 1);
        const MTLSize group = MTLSizeMake(8, 8, 1);
        const ImageParams image{level.width, level.height};
        const BoxParams horizontal{level.width, level.height, kLkRadius, 0};
        const BoxParams vertical{level.width, level.height, kLkRadius, 1};
        for (unsigned iteration = 0; iteration < iterations; ++iteration) {
            dispatch(enc, productsPipeline_, grid, group, [&] {
                [enc setBuffer:source offset:0 atIndex:0];
                [enc setBuffer:target offset:0 atIndex:1];
                [enc setBuffer:sourceGradient offset:0 atIndex:2];
                [enc setBuffer:targetGradient offset:0 atIndex:3];
                [enc setBuffer:flow offset:0 atIndex:4];
                [enc setBuffer:products_[0] offset:0 atIndex:5];
                [enc setBuffer:productsY_[0] offset:0 atIndex:6];
                [enc setBytes:&image length:sizeof(image) atIndex:7];
            });
            dispatch(enc, boxPipeline_, grid, group, [&] {
                [enc setBuffer:products_[0] offset:0 atIndex:0];
                [enc setBuffer:productsY_[0] offset:0 atIndex:1];
                [enc setBuffer:scratch_[0] offset:0 atIndex:2];
                [enc setBuffer:scratchY_[0] offset:0 atIndex:3];
                [enc setBytes:&horizontal length:sizeof(horizontal) atIndex:4];
            });
            dispatch(enc, boxPipeline_, grid, group, [&] {
                [enc setBuffer:scratch_[0] offset:0 atIndex:0];
                [enc setBuffer:scratchY_[0] offset:0 atIndex:1];
                [enc setBuffer:products_[0] offset:0 atIndex:2];
                [enc setBuffer:productsY_[0] offset:0 atIndex:3];
                [enc setBytes:&vertical length:sizeof(vertical) atIndex:4];
            });
            dispatch(enc, solvePipeline_, grid, group, [&] {
                [enc setBuffer:products_[0] offset:0 atIndex:0];
                [enc setBuffer:productsY_[0] offset:0 atIndex:1];
                [enc setBuffer:flow offset:0 atIndex:2];
                [enc setBytes:&image length:sizeof(image) atIndex:3];
            });
        }
    }

    void upsampleFlow(id<MTLComputeCommandEncoder> enc, id<MTLBuffer> source, size_t from,
                      id<MTLBuffer> destination, size_t to) {
        const ResizeParams resize{levels_[from].width, levels_[from].height, levels_[to].width, levels_[to].height};
        dispatch(enc, upsamplePipeline_, MTLSizeMake(levels_[to].width, levels_[to].height, 1), MTLSizeMake(8, 8, 1), [&] {
            [enc setBuffer:source offset:0 atIndex:0];
            [enc setBuffer:destination offset:0 atIndex:1];
            [enc setBytes:&resize length:sizeof(resize) atIndex:2];
        });
    }

    // Pyramids, coarse-to-fine block search and flow refinement, then the consistency maps.
    void encodeAnalysis(id<MTLComputeCommandEncoder> enc) {
        encodePyramid(enc, frameB_, lumaB_, gradB_);
        for (size_t l = levels_.size(); l-- > 0;) {
            const PyramidLevel& level = levels_[l];
            if (l < coarse_) {
                upsampleFlow(enc, flowF_[l + 1], l + 1, flowF_[l], l);
                upsampleFlow(enc, flowG_[l + 1], l + 1, flowG_[l], l);
            }
            const bool predicted = l < coarse_;
            const MotionParams search{level.width, level.height, level.blocksX, level.blocksY, kMotionBlock,
                                      predicted ? kBlockRefineRadius : tuning_.searchRadius, kVectorPenalty,
                                      predicted ? 1u : 0u};
            const MTLSize blockGrid = MTLSizeMake(level.blocksX, level.blocksY, 1);
            dispatch(enc, blockMotionPipeline_, blockGrid, MTLSizeMake(8, 8, 1), [&] {
                [enc setBuffer:lumaA_[l] offset:0 atIndex:0];
                [enc setBuffer:lumaB_[l] offset:0 atIndex:1];
                [enc setBuffer:flowF_[l] offset:0 atIndex:2];
                [enc setBuffer:blockForward_[l] offset:0 atIndex:3];
                [enc setBytes:&search length:sizeof(search) atIndex:4];
            });
            dispatch(enc, blockMotionPipeline_, blockGrid, MTLSizeMake(8, 8, 1), [&] {
                [enc setBuffer:lumaB_[l] offset:0 atIndex:0];
                [enc setBuffer:lumaA_[l] offset:0 atIndex:1];
                [enc setBuffer:flowG_[l] offset:0 atIndex:2];
                [enc setBuffer:blockBackward_[l] offset:0 atIndex:3];
                [enc setBytes:&search length:sizeof(search) atIndex:4];
            });
            const BlockFieldParams field{level.width, level.height, level.blocksX, level.blocksY, kMotionBlock};
            dispatch(enc, blocksToFlowPipeline_, MTLSizeMake(level.width, level.height, 1), MTLSizeMake(8, 8, 1), [&] {
                [enc setBuffer:blockForward_[l] offset:0 atIndex:0];
                [enc setBuffer:flowF_[l] offset:0 atIndex:1];
                [enc setBytes:&field length:sizeof(field) atIndex:2];
            });
            dispatch(enc, blocksToFlowPipeline_, MTLSizeMake(level.width, level.height, 1), MTLSizeMake(8, 8, 1), [&] {
                [enc setBuffer:blockBackward_[l] offset:0 atIndex:0];
                [enc setBuffer:flowG_[l] offset:0 atIndex:1];
                [enc setBytes:&field length:sizeof(field) atIndex:2];
            });
            refineLevel(enc, l, lumaA_[l], lumaB_[l], gradA_[l], gradB_[l], flowF_[l], tuning_.lkIters);
            refineLevel(enc, l, lumaB_[l], lumaA_[l], gradB_[l], gradA_[l], flowG_[l], tuning_.lkIters);
        }
        const MTLSize fineGrid = MTLSizeMake(width_, height_, 1);
        const ImageParams image{width_, height_};
        dispatch(enc, consistencyPipeline_, fineGrid, MTLSizeMake(8, 8, 1), [&] {
            [enc setBuffer:flowF_[0] offset:0 atIndex:0];
            [enc setBuffer:flowG_[0] offset:0 atIndex:1];
            [enc setBuffer:lumaA_[0] offset:0 atIndex:2];
            [enc setBuffer:lumaB_[0] offset:0 atIndex:3];
            [enc setBuffer:errorForward_ offset:0 atIndex:4];
            [enc setBytes:&image length:sizeof(image) atIndex:5];
            [enc setBytes:&tuning_.photometric length:sizeof(float) atIndex:6];
        });
        dispatch(enc, consistencyPipeline_, fineGrid, MTLSizeMake(8, 8, 1), [&] {
            [enc setBuffer:flowG_[0] offset:0 atIndex:0];
            [enc setBuffer:flowF_[0] offset:0 atIndex:1];
            [enc setBuffer:lumaB_[0] offset:0 atIndex:2];
            [enc setBuffer:lumaA_[0] offset:0 atIndex:3];
            [enc setBuffer:errorBackward_ offset:0 atIndex:4];
            [enc setBytes:&image length:sizeof(image) atIndex:5];
            [enc setBytes:&tuning_.photometric length:sizeof(float) atIndex:6];
        });
    }

    // Synthesises the inserted frames of the current pair from the previous and current frames.
    void encodeWarps(id<MTLComputeCommandEncoder> enc, size_t slot, bool hold) {
        for (unsigned index = 0; index < inserts_; ++index) {
            const float time = float(index + 1) / float(inserts_ + 1);
            if (tuning_.synth == 0) {
                const WarpParams warp{width_, height_, time, kConsistencyScale, hold ? 1u : 0u,
                                      tuning_.compose, tuning_.fusion, tuning_.s0};
                dispatch(enc, warpPipeline_, MTLSizeMake(width_, height_, 1), MTLSizeMake(16, 16, 1), [&] {
                    [enc setBuffer:frameA_ offset:0 atIndex:0];
                    [enc setBuffer:frameB_ offset:0 atIndex:1];
                    [enc setBuffer:flowF_[0] offset:0 atIndex:2];
                    [enc setBuffer:flowG_[0] offset:0 atIndex:3];
                    [enc setBuffer:errorForward_ offset:0 atIndex:4];
                    [enc setBuffer:errorBackward_ offset:0 atIndex:5];
                    [enc setBuffer:outputs_[slot][index] offset:0 atIndex:6];
                    [enc setBytes:&warp length:sizeof(warp) atIndex:7];
                });
            } else {
                const bool useTemporal = tuning_.temporal != 0 && hasPrevFlow_ && !hold;
                const HypothesisParams hypotheses{width_, height_, time, tuning_.compose, tuning_.s0,
                                                  1.0f / (2.0f * tuning_.kappa * noiseVar_),
                                                  kTruncationSigmas * kTruncationSigmas * noiseVar_,
                                                  kHypothesisRadius, hold ? 1u : 0u, 0u, useTemporal ? 1u : 0u, 1u,
                                                  noiseVar_};
                dispatch(enc, hypothesisPipeline_, MTLSizeMake(width_, height_, 1), MTLSizeMake(16, 16, 1), [&] {
                    [enc setBuffer:frameA_ offset:0 atIndex:0];
                    [enc setBuffer:frameB_ offset:0 atIndex:1];
                    [enc setBuffer:flowF_[0] offset:0 atIndex:2];
                    [enc setBuffer:flowG_[0] offset:0 atIndex:3];
                    [enc setBuffer:errorForward_ offset:0 atIndex:4];
                    [enc setBuffer:errorBackward_ offset:0 atIndex:5];
                    [enc setBuffer:lumaA_[0] offset:0 atIndex:6];
                    [enc setBuffer:lumaB_[0] offset:0 atIndex:7];
                    [enc setBuffer:outputs_[slot][index] offset:0 atIndex:8];
                    [enc setBytes:&hypotheses length:sizeof(hypotheses) atIndex:9];
                    [enc setBuffer:flowF_[0] offset:0 atIndex:10];  // placeholder for flowM (Step 2)
                    [enc setBuffer:prevBackward_ offset:0 atIndex:11];  // previous pair's backward flow (Step 4)
                });
            }
        }
    }

    id<MTLCommandQueue> queue_;
    id<MTLComputePipelineState> lumaPipeline_, downsamplePipeline_, gradientPipeline_, blockMotionPipeline_,
        blocksToFlowPipeline_, upsamplePipeline_, productsPipeline_, boxPipeline_, solvePipeline_,
        consistencyPipeline_, warpPipeline_, hypothesisPipeline_;
    uint32_t width_ = 0, height_ = 0;
    float noiseVar_ = 16.0f;   // squared noise scale of the current pair (Step 1)
    bool hasPrevFlow_ = false; // prevBackward_ holds the flow of the previous pair, and that pair was not a cut (Step 4)
    unsigned inserts_ = 0;
    ClassicalTuning tuning_{};
    size_t bytes_ = 0, pixels_ = 0, coarse_ = 0, coarseBlocks_ = 0, pairs_ = 0;
    std::vector<PyramidLevel> levels_;
    id<MTLBuffer> frameA_, frameB_, errorForward_, errorBackward_, prevBackward_;
    std::vector<id<MTLBuffer>> outputs_[2];
    bool holds_[2] = {false, false};
    std::vector<id<MTLBuffer>> lumaA_, lumaB_, gradA_, gradB_, flowF_, flowG_, products_, productsY_,
        scratch_, scratchY_, blockForward_, blockBackward_;
};

// Classical settings from the sweep, overridable through FB_* for experiments.
ClassicalTuning classicalTuning(const Options& opt) {
    return ClassicalTuning{envValue("FB_MINSIDE", kMinPyramidSide), envValue("FB_COMPOSE", 2u),
                           envValue("FB_FUSION", 1u), envValue("FB_LKITERS", kLkIterations),
                           envValue("FB_PHOTO", kPhotometricWeight), envValue("FB_S0", 4.0f),
                           envValue("FB_RADIUS", opt.search_radius), envValue("FB_SYNTH", 1u),
                           envValue("FB_KAPPA", kTemperatureScale), envValue("FB_TEMPORAL", 1u)};
}

// Output encoding arguments. Lossless mode writes FFV1 Matroska (exact frames, for measuring synthesis);
// otherwise the encoder in opt is used, as MP4 or Matroska.
std::string videoEncodeArgs(const Options& opt, bool mp4Output) {
    // Memory-first defaults (measured at 4K, see benchmarks/performance_log.md).
    const bool x265 = opt.encoder.find("x265") != std::string::npos;
    const bool x264 = opt.encoder.find("x264") != std::string::npos;
    std::string params = opt.encoder_params;
    if (params.empty()) params = x265 ? "rc-lookahead=10:frame-threads=2" : x264 ? "rc-lookahead=20:threads=4" : "";
    if (params == "none") params.clear();
    std::string paramsArg;
    if (!params.empty() && x265) paramsArg = " -x265-params " + quote(params);
    else if (!params.empty() && x264) paramsArg = " -x264-params " + quote(params);
    // HEVC in MP4 needs the hvc1 tag for Apple players.
    const std::string tagArg = (mp4Output && x265) ? " -tag:v hvc1" : "";
    if (opt.lossless) {
        return "-map '1:s?' -c:a copy -c:s copy -c:v ffv1 -level 3 -pix_fmt rgb24 -f matroska ";
    }
    if (mp4Output) {
        return "-c:a aac -b:a 192k -c:v " + quote(opt.encoder) + " -preset " + quote(opt.preset) + " -crf " +
               quote(opt.quality) + paramsArg + tagArg + " -pix_fmt yuv420p -movflags +faststart -f mp4 ";
    }
    return "-map '1:s?' -c:a copy -c:s copy -c:v " + quote(opt.encoder) +
           " -preset " + quote(opt.preset) + " -crf " + quote(opt.quality) + paramsArg + " -pix_fmt yuv420p -f matroska ";
}

} // namespace

namespace {

// M3U playlists list media files (one per line, relative to the playlist). FFmpeg cannot open them, so they are
// joined into one temporary Matroska copy with stream copy, and that copy is processed. The copy and the
// concat list are removed when the run ends.
bool isPlaylist(const std::string& path) {
    std::string extension = std::filesystem::path(path).extension().string();
    std::transform(extension.begin(), extension.end(), extension.begin(), [](unsigned char c) {
        return static_cast<char>(std::tolower(c));
    });
    return extension == ".m3u";
}

struct TemporaryFiles {
    std::vector<std::string> paths;
    ~TemporaryFiles() {
        for (const auto& path : paths) removeFile(path);
    }
};

std::string joinPlaylist(const std::string& playlist, const std::string& outputDirectory, TemporaryFiles& temporaries,
                         const CancellationToken* cancellation) {
    namespace fs = std::filesystem;
    const fs::path base = fs::path(playlist).parent_path();
    const std::string tag = std::to_string(getpid());
    const std::string list = (fs::path(outputDirectory) / (".framebooster-playlist-" + tag + ".txt")).string();
    const std::string joined = (fs::path(outputDirectory) / (".framebooster-playlist-" + tag + ".mkv")).string();
    temporaries.paths.push_back(list);
    temporaries.paths.push_back(joined);

    std::ifstream in(playlist);
    if (!in) throw std::runtime_error("Cannot read playlist " + playlist);
    std::ofstream out(list);
    std::string line;
    int entries = 0;
    while (std::getline(in, line)) {
        while (!line.empty() && (line.back() == '\r' || line.back() == ' ')) line.pop_back();
        if (line.empty() || line[0] == '#') continue;
        fs::path entry = fs::path(line);
        if (entry.is_relative()) entry = base / entry;
        std::string escaped;
        for (char c : entry.string()) {
            if (c == '\'') escaped += "'\\''";
            else escaped += c;
        }
        out << "file '" << escaped << "'\n";
        ++entries;
    }
    out.close();
    if (entries == 0) throw std::runtime_error("Playlist " + playlist + " lists no files");
    const std::string ffmpeg = executable(FB_FFMPEG_PATH, "ffmpeg");
    capture(quote(ffmpeg) + " -v error -y -f concat -safe 0 -i " + quote(list) + " -map 0 -c copy " + quote(joined), cancellation);
    return joined;
}

}  // namespace

Result interpolate_video_file(const std::string& input, const std::string& output, const Options& opt,
                              const ProgressCallback& progress, const CancellationToken* cancellation);

Result interpolate_video(const std::string& input, const std::string& output, const Options& opt,
                         const ProgressCallback& progress, const CancellationToken* cancellation) {
    gGpuSeconds = 0;
    gGpuBatches = 0;
    Result result;
    if (!isPlaylist(input)) {
        result = interpolate_video_file(input, output, opt, progress, cancellation);
    } else {
        TemporaryFiles temporaries;
        const std::string directory = std::filesystem::path(output).parent_path().string();
        const std::string joined = joinPlaylist(input, directory.empty() ? "." : directory, temporaries, cancellation);
        result = interpolate_video_file(joined, output, opt, progress, cancellation);
    }
    if (std::getenv("FB_PROFILE")) {
        std::fprintf(stderr, "gpu: %.2fs in %lu command buffers; engine buffers %.0f MB\n", gGpuSeconds, gGpuBatches, gAllocatedBytes / 1e6);
    }
    return result;
}

Result interpolate_video_file(const std::string& input, const std::string& output, const Options& opt,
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

        // One rule for the container, and the file name always matches it. MP4-family inputs (mp4, mov, m4v,
        // 3gp) give MP4; every other input (Matroska, WebM, AVI, MPEG-TS, FLV, HLS, ...) gives Matroska, which
        // holds any codec the copied audio and subtitles use. Lossless output is always Matroska.
        const bool mp4Container = !opt.lossless && isMp4Format(inputFormat);
        actualOutput = (std::filesystem::path(output).parent_path() /
            (std::filesystem::path(output).stem().string() + (mp4Container ? ".mp4" : ".mkv"))).string();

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
        const bool mp4Output = mp4Container;
        ReferenceScorer scorer;
        if (!opt.reference_path.empty()) {
            scorer.start(ffmpeg, ffprobe, opt.reference_path, width, height, uint64_t(opt.inserts) + 1, cancellation);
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
        id<MTLCommandQueue> queue = [device newCommandQueue];
        ClassicalEngine engine(device, library, queue, width, height, opt.inserts, classicalTuning(opt));

        const size_t bytes = size_t(width) * height * 4;
        temporaryOutput = temporaryOutputPath(actualOutput);
        removeFile(temporaryOutput);
        const std::string decodeCommand = quote(ffmpeg) + " -v error -i " + quote(input) +
            " -map 0:v:0 -fps_mode passthrough -f rawvideo -pix_fmt rgba -";
        std::string encodeCommand = quote(ffmpeg) + " -y -v error -f rawvideo -pixel_format rgba -video_size " +
            std::to_string(width) + "x" + std::to_string(height) + " -framerate " +
            outputRate + " -i - -i " + quote(input) + " -map 0:v:0 -map '1:a?' ";
        encodeCommand += videoEncodeArgs(opt, mp4Output);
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

        checkCancellation(cancellation);
        if (!readFrame(decoder.stream(), frame, cancellation)) throw std::runtime_error("Input video contains no frames");
        engine.start(frame.data(), cancellation);
        result.input_frames++;
        writeFrame(frame.data());
        if (progress) progress(result.input_frames, estimatedFrames);
        while (true) {
            @autoreleasepool {
                checkCancellation(cancellation);
                if (!readFrame(decoder.stream(), frame, cancellation)) break;
                checkCancellation(cancellation);
                result.input_frames++;
                if (progress) progress(result.input_frames, estimatedFrames);
                engine.advance(frame.data(), cancellation);
                const size_t pair = engine.pairs() - 1;
                for (unsigned index = 0; index < opt.inserts; ++index) {
                    checkCancellation(cancellation);
                    writeFrame([engine.output(pair, index) contents]);
                }
                writeFrame(frame.data());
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
