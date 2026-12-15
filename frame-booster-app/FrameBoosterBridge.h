#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^FBProgressHandler)(uint64_t framesProcessed, uint64_t estimatedTotalFrames);
typedef void (^FBCompletionHandler)(NSString * _Nullable errorMessage);

@interface FrameBoosterRunner : NSObject
- (void)processInputPath:(NSString *)inputPath
              outputPath:(NSString *)outputPath
                progress:(FBProgressHandler)progress
              completion:(FBCompletionHandler)completion;
@end

NS_ASSUME_NONNULL_END
