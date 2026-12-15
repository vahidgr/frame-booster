#import "FrameBoosterBridge.h"
#include "frame_booster.hpp"
#include <exception>
#include "../sdk/src/frame_booster.mm"

@implementation FrameBoosterRunner

- (void)processInputPath:(NSString *)inputPath
              outputPath:(NSString *)outputPath
                progress:(FBProgressHandler)progress
              completion:(FBCompletionHandler)completion {
    NSString *input = [inputPath copy];
    NSString *output = [outputPath copy];
    FBProgressHandler progressHandler = [progress copy];
    FBCompletionHandler completionHandler = [completion copy];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        try {
            framebooster::ProgressCallback callback = [progressHandler](uint64_t processed, uint64_t total) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    progressHandler(processed, total);
                });
            };
            framebooster::interpolate_video(input.UTF8String, output.UTF8String, {}, callback);
            dispatch_async(dispatch_get_main_queue(), ^{
                completionHandler(nil);
            });
        } catch (const std::exception& exception) {
            NSString *message = [NSString stringWithUTF8String:exception.what()];
            dispatch_async(dispatch_get_main_queue(), ^{
                completionHandler(message ?: @"The export failed.");
            });
        } catch (...) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completionHandler(@"The export failed for an unknown reason.");
            });
        }
    });
}

@end
