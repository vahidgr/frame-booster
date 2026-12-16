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
    FBCompletionHandler completionHandler = [completion copy];
    [self processInputPath:inputPath
                outputPath:outputPath
             referencePath:nil
                    method:3
                  progress:progress
                completion:^(BOOL cancelled, NSString *errorMessage, NSDictionary<NSString *, NSNumber *> *info) {
                    completionHandler(cancelled, errorMessage);
                }];
}

- (void)processInputPath:(NSString *)inputPath
              outputPath:(NSString *)outputPath
           referencePath:(NSString *)referencePath
                  method:(NSInteger)method
                progress:(FBProgressHandler)progress
              completion:(FBScoredCompletionHandler)completion {
    NSString *input = [inputPath copy];
    NSString *output = [outputPath copy];
    const std::string reference = referencePath.length > 0 ? std::string(referencePath.UTF8String) : std::string();
    // The model ships in the app bundle. Xcode compiles .mlpackage into .mlmodelc; either form is accepted.
    NSString *modelPath = [[NSBundle mainBundle] pathForResource:@"RIFE_2560x1440" ofType:@"mlmodelc"]
        ?: [[NSBundle mainBundle] pathForResource:@"RIFE_2560x1440" ofType:@"mlpackage"];
    const std::string model = modelPath ? std::string(modelPath.UTF8String) : std::string();
    // The AMT-S model is not distributed with the app (non-commercial weights). It is used only when the
    // bundle contains it; otherwise the ensemble falls back to the hybrid.
    NSString *amtPath = [[NSBundle mainBundle] pathForResource:@"AMT_S_1472x2560" ofType:@"mlmodelc"]
        ?: [[NSBundle mainBundle] pathForResource:@"AMT_S_1472x2560" ofType:@"mlpackage"];
    const std::string amtModel = amtPath ? std::string(amtPath.UTF8String) : std::string();
    FBProgressHandler progressHandler = [progress copy];
    FBScoredCompletionHandler completionHandler = [completion copy];
    const auto cancellationToken = _cancellationToken;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        try {
            framebooster::ProgressCallback callback = [progressHandler](uint64_t processed, uint64_t total) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    progressHandler(processed, total);
                });
            };
            framebooster::Options options;
            options.reference_path = reference;
            switch (method) {
                case 0: options.method = framebooster::Method::Learned; break;
                case 1: options.method = framebooster::Method::Classical; break;
                case 2: options.method = framebooster::Method::Hybrid; break;
                default: options.method = framebooster::Method::Ensemble; break;
            }
            options.model_path = model;
            options.amt_model_path = amtModel;
            const auto result = framebooster::interpolate_video(input.UTF8String, output.UTF8String, options, callback, cancellationToken.get());
            NSMutableDictionary<NSString *, NSNumber *> *info = [NSMutableDictionary dictionary];
            info[@"learned"] = @(result.learned);
            info[@"amt"] = @(result.amt);
            if (result.has_psnr) {
                info[@"meanInterpolated"] = @(result.psnr_mean_interpolated);
                info[@"minInterpolated"] = @(result.psnr_min_interpolated);
                info[@"meanAll"] = @(result.psnr_mean_all);
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                completionHandler(result.cancelled, nil, info);
            });
        } catch (const std::exception& exception) {
            NSString *message = [NSString stringWithUTF8String:exception.what()];
            dispatch_async(dispatch_get_main_queue(), ^{
                completionHandler(NO, message ?: @"The export failed.", nil);
            });
        } catch (...) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completionHandler(NO, @"The export failed for an unknown reason.", nil);
            });
        }
    });
}

@end
