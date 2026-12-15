#import "FrameBoosterBridge.h"
#include "frame_booster.hpp"
#include <exception>
#include <memory>
#include "../sdk/src/frame_booster.mm"

@interface FrameBoosterRunner () {
    std::shared_ptr<framebooster::CancellationToken> _cancellationToken;
}
@end

@implementation FrameBoosterRunner

- (instancetype)init {
    self = [super init];
    if (self) _cancellationToken = std::make_shared<framebooster::CancellationToken>();
    return self;
}

- (void)cancel {
    _cancellationToken->cancel();
}

- (void)processInputPath:(NSString *)inputPath
              outputPath:(NSString *)outputPath
                progress:(FBProgressHandler)progress
              completion:(FBCompletionHandler)completion {
    NSString *input = [inputPath copy];
    NSString *output = [outputPath copy];
    FBProgressHandler progressHandler = [progress copy];
    FBCompletionHandler completionHandler = [completion copy];
    const auto cancellationToken = _cancellationToken;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        try {
            framebooster::ProgressCallback callback = [progressHandler](uint64_t processed, uint64_t total) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    progressHandler(processed, total);
                });
            };
            const auto result = framebooster::interpolate_video(input.UTF8String, output.UTF8String, {}, callback, cancellationToken.get());
            dispatch_async(dispatch_get_main_queue(), ^{
                completionHandler(result.cancelled, nil);
            });
        } catch (const std::exception& exception) {
            NSString *message = [NSString stringWithUTF8String:exception.what()];
            dispatch_async(dispatch_get_main_queue(), ^{
                completionHandler(NO, message ?: @"The export failed.");
            });
        } catch (...) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completionHandler(NO, @"The export failed for an unknown reason.");
            });
        }
    });
}

@end
