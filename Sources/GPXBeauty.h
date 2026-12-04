//
//  GPXBeauty.h
//  GPXBeauty.framework
//
//  Pure Objective-C facade over GPUPixel's C++ API.
//
//  Why this framework exists:
//  DCloud's UTS compiler only collects `.swift` files from a plugin's app-ios
//  directory, and it does not generate a Swift bridging header. As a result,
//  Swift code inside the plugin cannot see ObjC headers, and Swift cannot call
//  C++ classes directly (that needs -cxx-interop, which DCloud does not enable).
//
//  So the C++ boundary is compiled here, on macOS, into a framework that
//  exposes only ObjC. The plugin then simply does `import GPXBeauty`.
//
//  Everything in this header is ObjC-safe: no C++ types may appear.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreVideo/CoreVideo.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, GPXInitResult) {
    GPXInitResultOK = 0,
    GPXInitResultResourcePathMissing = 1,
    GPXInitResultFailed = 2,
};

@interface GPXBeauty : NSObject

/// Shared instance. GPUPixel keeps a single global GL context.
+ (instancetype)shared;

/// Initializes GPUPixel and locates res/ + models/ inside this framework bundle.
- (GPXInitResult)setupWithError:(NSError * _Nullable * _Nullable)error;

- (BOOL)isReady;

/// Whether the face model files are present.
- (BOOL)isFaceDetectAvailable;

/// Creates the GPUPixel render target inside the given view.
- (BOOL)attachPreviewToView:(UIView *)view error:(NSError * _Nullable * _Nullable)error;

- (void)detachPreview;

/// Feeds one camera frame. BGRA is what AVCapture delivers by default.
- (BOOL)processBGRAData:(const void *)data
                  width:(int)width
                 height:(int)height
            bytesPerRow:(int)bytesPerRow;

// --- Beauty, all 0..1 ---
- (void)setSmooth:(float)smooth;
- (void)setWhiteness:(float)whiteness;
- (void)setThinFace:(float)thinFace;
- (void)setBigEye:(float)bigEye;
/// Must be 0 when disabled, never -1: the shader inverts lips on negative alpha.
- (void)setLipstick:(float)lipstick;
- (void)setBeautyEnabled:(BOOL)enabled;

/// 0 none / 1 natural / 2 warm / 3 cool / 4 mono / 5 fresh
- (void)setFilterStyle:(NSInteger)style;

/// Normalized landmarks. nil keeps the previous frame's result.
- (void)setFaceLandmarks:(nullable NSArray<NSNumber *> *)landmarks;

/// Current processed frame as I420, for the video encoder.
- (nullable NSData *)copyCurrentI420WithSize:(NSUInteger *)sizeOut;

/// Current processing size in pixels.
- (CGSize)inputSize;

/// Detects faces on the given BGRA buffer and pushes landmarks into the filters.
/// Runs synchronously on the calling thread; call once per frame before process.
- (void)detectAndApplyLandmarksForBGRAData:(const void *)data
                                     width:(int)width
                                    height:(int)height
                               bytesPerRow:(int)bytesPerRow;

- (void)teardown;

@end

NS_ASSUME_NONNULL_END
