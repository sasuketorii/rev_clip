#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
#if defined(__arm64__)
/// 推論結果は同期コールバックの間だけ参照できる。出力を別の巨大な配列に複製しない。
@interface RCOCRModel : NSObject
- (nullable instancetype)initWithRuntime:(NSURL *)runtime model:(NSData *)model;
- (BOOL)run:(float *)pixels count:(NSInteger)count width:(NSInteger)width height:(NSInteger)height
    classes:(NSInteger)classes
    consume:(void (NS_NOESCAPE ^)(const float *values, NSInteger count))consume;
@end
#endif
NS_ASSUME_NONNULL_END
