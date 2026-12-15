#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include "frame_booster.hpp"
#include <algorithm>
#include <cctype>
#include <cerrno>
#include <chrono>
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

struct SearchParams { uint32_t width, height; int32_t radius; uint32_t block, baseX, baseY; };
struct WarpParams { uint32_t width, height, block, blocksX, baseX, baseY; float t; };
struct CancelledOperation {};

std::mutex gpuWorkMutex;

void checkCancellation(const CancellationToken* token) {
    if (token && token->is_cancelled()) throw CancelledOperation{};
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

void removeFile(const std::string& path) noexcept {
    if (path.empty()) return;
    std::error_code ignored;
    std::filesystem::remove(path, ignored);
}

} // namespace

Result interpolate_video(const std::string& input, const std::string& output, const Options& opt,
                         const ProgressCallback& progress, const CancellationToken* cancellation) {
    if (opt.inserts < 1 || opt.inserts > 8) throw std::invalid_argument("inserts must be between 1 and 8");
    if (opt.search_radius < 1 || opt.search_radius > 64) throw std::invalid_argument("search_radius must be between 1 and 64");
    checkCancellation(cancellation);

    std::unique_lock<std::mutex> gpuWorkLock(gpuWorkMutex, std::defer_lock);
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
        const double fps = slash == std::string::npos
            ? std::stod(frameRate)
            : std::stod(frameRate.substr(0, slash)) / std::stod(frameRate.substr(slash + 1));
        if (fps <= 0) throw std::runtime_error("Invalid source frame rate");
        const uint64_t estimatedFrames = duration > 0 ? uint64_t(duration * fps + 0.5) : 0;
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
        id<MTLFunction> flowFunction = [library newFunctionWithName:@"estimate_flow"];
        id<MTLFunction> middleFunction = [library newFunctionWithName:@"make_middle"];
        id<MTLComputePipelineState> flowPipeline = [device newComputePipelineStateWithFunction:flowFunction error:&error];
        id<MTLComputePipelineState> middlePipeline = [device newComputePipelineStateWithFunction:middleFunction error:&error];
        if (!flowPipeline || !middlePipeline) throw std::runtime_error("Could not create Metal pipelines");
        id<MTLCommandQueue> queue = [device newCommandQueue];

        const size_t bytes = size_t(width) * height * 4;
        // Estimate one motion vector per pixel for the finest available flow field.
        constexpr uint32_t block = 1;
        const uint32_t blocksX = (width + block - 1) / block;
        const uint32_t blocksY = (height + block - 1) / block;
        const size_t flowBytes = size_t(blocksX) * blocksY * sizeof(float) * 2;
        id<MTLBuffer> frameA = [device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
        id<MTLBuffer> frameB = [device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
        id<MTLBuffer> middle = [device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
        id<MTLBuffer> flowForward = [device newBufferWithLength:flowBytes options:MTLResourceStorageModeShared];
        id<MTLBuffer> flowBackward = [device newBufferWithLength:flowBytes options:MTLResourceStorageModeShared];

        temporaryOutput = temporaryOutputPath(actualOutput);
        removeFile(temporaryOutput);
        const bool mp4Output = isMp4Format(inputFormat) || (!inputFormat.empty() && isMp4Path(input));
        const std::string decodeCommand = quote(ffmpeg) + " -v error -i " + quote(input) +
            " -map 0:v:0 -fps_mode passthrough -f rawvideo -pix_fmt rgba -";
        std::string encodeCommand = quote(ffmpeg) + " -y -v error -f rawvideo -pixel_format rgba -video_size " +
            std::to_string(width) + "x" + std::to_string(height) + " -framerate " +
            std::to_string(fps * (opt.inserts + 1)) + " -i - -i " + quote(input) + " -map 0:v:0 -map '1:a?' ";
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
            result.output_frames++;
        };

        // A bounded batch lets cancellation interrupt long frame dispatches.
        auto search = [&](id<MTLBuffer> source, id<MTLBuffer> destination, id<MTLBuffer> flow) {
            SearchParams params{width, height, opt.search_radius, block, 0, 0};
            id<MTLCommandBuffer> commandBuffer = nil;
            id<MTLComputeCommandEncoder> commandEncoder = nil;
            unsigned dispatches = 0;
            auto beginBatch = [&] {
                commandBuffer = [queue commandBuffer];
                commandEncoder = [commandBuffer computeCommandEncoder];
                if (!commandBuffer || !commandEncoder) throw std::runtime_error("Could not create a Metal command encoder");
                [commandEncoder setComputePipelineState:flowPipeline];
                [commandEncoder setBuffer:source offset:0 atIndex:0];
                [commandEncoder setBuffer:destination offset:0 atIndex:1];
                [commandEncoder setBuffer:flow offset:0 atIndex:2];
                dispatches = 0;
            };
            auto finishBatch = [&] {
                finishComputeBatch(commandBuffer, commandEncoder, cancellation);
                commandBuffer = nil;
                commandEncoder = nil;
                dispatches = 0;
            };
            constexpr uint32_t tileSize = 64;
            for (uint32_t y = 0; y < blocksY; y += tileSize) {
                for (uint32_t x = 0; x < blocksX; x += tileSize) {
                    checkCancellation(cancellation);
                    if (!dispatches) beginBatch();
                    params.baseX = x;
                    params.baseY = y;
                    [commandEncoder setBytes:&params length:sizeof(params) atIndex:3];
                    const MTLSize grid = MTLSizeMake(std::min(tileSize, blocksX - x), std::min(tileSize, blocksY - y), 1);
                    [commandEncoder dispatchThreads:grid threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
                    if (++dispatches == 64) finishBatch();
                }
            }
            if (dispatches) finishBatch();
        };

        auto makeMiddleFrames = [&](float time) {
            WarpParams params{width, height, block, blocksX, 0, 0, time};
            id<MTLCommandBuffer> commandBuffer = nil;
            id<MTLComputeCommandEncoder> commandEncoder = nil;
            unsigned dispatches = 0;
            auto beginBatch = [&] {
                commandBuffer = [queue commandBuffer];
                commandEncoder = [commandBuffer computeCommandEncoder];
                if (!commandBuffer || !commandEncoder) throw std::runtime_error("Could not create a Metal command encoder");
                [commandEncoder setComputePipelineState:middlePipeline];
                [commandEncoder setBuffer:frameA offset:0 atIndex:0];
                [commandEncoder setBuffer:frameB offset:0 atIndex:1];
                [commandEncoder setBuffer:flowForward offset:0 atIndex:2];
                [commandEncoder setBuffer:flowBackward offset:0 atIndex:3];
                [commandEncoder setBuffer:middle offset:0 atIndex:4];
                dispatches = 0;
            };
            auto finishBatch = [&] {
                finishComputeBatch(commandBuffer, commandEncoder, cancellation);
                commandBuffer = nil;
                commandEncoder = nil;
                dispatches = 0;
            };
            for (uint32_t y = 0; y < height; y += 16) {
                for (uint32_t x = 0; x < width; x += 16) {
                    checkCancellation(cancellation);
                    if (!dispatches) beginBatch();
                    params.baseX = x;
                    params.baseY = y;
                    [commandEncoder setBytes:&params length:sizeof(params) atIndex:5];
                    const MTLSize grid = MTLSizeMake(std::min(16u, width - x), std::min(16u, height - y), 1);
                    [commandEncoder dispatchThreads:grid threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
                    if (++dispatches == 64) finishBatch();
                }
            }
            if (dispatches) finishBatch();
        };

        checkCancellation(cancellation);
        if (!readFrame(decoder.stream(), frame, cancellation)) throw std::runtime_error("Input video contains no frames");
        memcpy([frameA contents], frame.data(), bytes);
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
                search(frameA, frameB, flowForward);
                search(frameB, frameA, flowBackward);

                for (unsigned index = 1; index <= opt.inserts; ++index) {
                    checkCancellation(cancellation);
                    const float time = float(index) / float(opt.inserts + 1);
                    makeMiddleFrames(time);
                    writeFrame([middle contents]);
                }
                writeFrame([frameB contents]);
                memcpy([frameA contents], [frameB contents], bytes);
            }
        }

        checkCancellation(cancellation);
        if (!decoder.closeAndWait(cancellation)) throw std::runtime_error("ffmpeg video decoding failed");
        if (!encoder.closeAndWait(cancellation)) throw std::runtime_error("ffmpeg video encoding failed");
        checkCancellation(cancellation);

        std::error_code renameError;
        std::filesystem::rename(temporaryOutput, actualOutput, renameError);
        if (renameError) throw std::runtime_error("Could not save output video: " + renameError.message());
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
