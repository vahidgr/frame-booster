#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^FBProgressHandler)(uint64_t framesProcessed, uint64_t estimatedTotalFrames);
typedef void (^FBCompletionHandler)(BOOL cancelled, NSString * _Nullable errorMessage);
// info always has "learned" (NSNumber BOOL: true when the learned pipeline ran). It also has
// "meanInterpolated", "minInterpolated" and "meanAll" (NSNumber, dB) when PSNR was computed.
typedef void (^FBScoredCompletionHandler)(BOOL cancelled, NSString * _Nullable errorMessage,
                                          NSDictionary<NSString *, NSNumber *> * _Nullable info);

@interface FrameBoosterRunner : NSObject
- (void)cancel;
- (void)processInputPath:(NSString *)inputPath
              outputPath:(NSString *)outputPath
                progress:(FBProgressHandler)progress
              completion:(FBCompletionHandler)completion;
// method: 0 = learned, 1 = classical, 2 = hybrid (learned and classical averaged).
- (void)processInputPath:(NSString *)inputPath
              outputPath:(NSString *)outputPath
           referencePath:(nullable NSString *)referencePath
                  method:(NSInteger)method
                progress:(FBProgressHandler)progress
              completion:(FBScoredCompletionHandler)completion;
@end

NS_ASSUME_NONNULL_END
