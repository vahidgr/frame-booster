#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^FBProgressHandler)(uint64_t framesProcessed, uint64_t estimatedTotalFrames);
typedef void (^FBCompletionHandler)(BOOL cancelled, NSString * _Nullable errorMessage);
// psnr is nil unless a reference was given and PSNR could be computed. Keys:
// "meanInterpolated", "minInterpolated" and "meanAll" (NSNumber, in dB).
typedef void (^FBScoredCompletionHandler)(BOOL cancelled, NSString * _Nullable errorMessage,
                                          NSDictionary<NSString *, NSNumber *> * _Nullable psnr);

@interface FrameBoosterRunner : NSObject
- (void)cancel;
- (void)processInputPath:(NSString *)inputPath
              outputPath:(NSString *)outputPath
                progress:(FBProgressHandler)progress
              completion:(FBCompletionHandler)completion;
- (void)processInputPath:(NSString *)inputPath
              outputPath:(NSString *)outputPath
           referencePath:(nullable NSString *)referencePath
                progress:(FBProgressHandler)progress
              completion:(FBScoredCompletionHandler)completion;
@end

NS_ASSUME_NONNULL_END
