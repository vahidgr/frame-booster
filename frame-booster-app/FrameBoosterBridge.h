#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^FBProgressHandler)(uint64_t framesProcessed, uint64_t estimatedTotalFrames);
typedef void (^FBCompletionHandler)(BOOL cancelled, NSString * _Nullable errorMessage);
// info is empty unless PSNR was computed. Then it has "meanInterpolated", "minInterpolated" and
// "meanAll" (NSNumber, dB).
typedef void (^FBScoredCompletionHandler)(BOOL cancelled, NSString * _Nullable errorMessage,
                                          NSDictionary<NSString *, NSNumber *> * _Nullable info);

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
