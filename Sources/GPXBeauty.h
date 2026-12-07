//
//  GPXBeauty.h
//  GPXBeauty.framework
//
//  Pure Objective-C facade over GPUPixel's C++ API.
//
//  Why this framework exists:
//  DCloud's UTS compiler only collects `.swift` files from a plugin's app-ios
//  directory (utils.js -> copyPlatformNativeLanguageFiles(..., ['.swift'])),
//  and it does not generate a Swift bridging header. Swift also cannot call
//  C++ classes without -cxx-interop, which DCloud does not enable. So the C++
//  boundary is compiled here, on macOS, into a framework that exposes only
//  Objective-C. The plugin then does `import GPXBeauty`.
//
//  Swift interop rules obeyed by this header:
//  - No NSError** out-parameters. Swift rewrites such methods into throwing
//    ones and renames them, which makes the call site unpredictable. Errors are
//    reported through a status code plus -lastErrorMessage instead.
//  - No NS_ENUM. Swift strips the type prefix from the case names, and whether
//    a given name survives is easy to get wrong. Plain NSInteger codes are used.
//  - Every method carries an explicit NS_SWIFT_NAME so the Swift signature is
//    fixed here rather than inferred by the importer.
//
//  Nothing C++ may appear in this header (no std::shared_ptr etc.).
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreVideo/CoreVideo.h>

NS_ASSUME_NONNULL_BEGIN

/// Status codes returned by -setup. 0 means success.
/// 1 = resource path missing, 2 = pipeline/initialisation failed.
FOUNDATION_EXPORT NSInteger const GPXSetupResultOK;
FOUNDATION_EXPORT NSInteger const GPXSetupResultResourcePathMissing;
FOUNDATION_EXPORT NSInteger const GPXSetupResultFailed;

@interface GPXBeauty : NSObject

/// Shared instance. GPUPixel keeps a single global GL context, so this must be
/// a singleton.
+ (instancetype)shared NS_SWIFT_NAME(shared());

/// Initializes GPUPixel and locates res/ + models/ inside this framework
/// bundle. Returns 0 on success; see -lastErrorMessage on failure.
- (NSInteger)setup NS_SWIFT_NAME(setup());

- (BOOL)isReady NS_SWIFT_NAME(isReady());

/// Whether the face model files shipped with the framework are present.
- (BOOL)isFaceDetectAvailable NS_SWIFT_NAME(isFaceDetectAvailable());

/// Human readable description of the last failure, or nil.
- (nullable NSString *)lastErrorMessage NS_SWIFT_NAME(lastErrorMessage());

/// Creates the GPUPixel render target inside the given view. Returns YES on
/// success. iOS uses SinkView (Android uses SinkSurface); GPUPixel adds its own
/// CAEAGLLayer subview.
- (BOOL)attachPreviewToView:(UIView *)view NS_SWIFT_NAME(attachPreview(to:));

- (void)detachPreview NS_SWIFT_NAME(detachPreview());

/// Rotate the frame and feed the pipeline in one call.
///
/// Rotation happens on the pixels here rather than via
/// SourceRawData::SetRotation: that flag only rewrites texture coordinates
/// while the source framebuffer keeps its original (landscape) size, so the
/// preview Sink computed a wrong aspect ratio and the image looked hugely
/// magnified. Rotating up-front keeps every stage consistent, matching what
/// the Android implementation does with GPUPixel.rotateRgbaImage.
///
/// rotation: 0 none, 1 left, 2 right, 7 180.
/// Pointer to an internal buffer holding the frame rotated upright.
/// Reused between frames, so consume it before requesting another.
/// Returns NULL on failure.
- (const void * _Nullable)uprightBGRA:(const void *)data
                                width:(int)width
                               height:(int)height
                          bytesPerRow:(int)bytesPerRow
                             rotation:(NSInteger)rotation
    NS_SWIFT_NAME(uprightBGRA(_:width:height:bytesPerRow:rotation:));

/// Rotate, detect landmarks and feed the pipeline in one call.
/// Detection and rendering therefore always see the same pixels.
- (BOOL)processBGRADetecting:(const void *)data
                       width:(int)width
                      height:(int)height
                 bytesPerRow:(int)bytesPerRow
                    rotation:(NSInteger)rotation
    NS_SWIFT_NAME(processBGRADetecting(_:width:height:bytesPerRow:rotation:));

- (BOOL)processBGRA:(const void *)data
              width:(int)width
             height:(int)height
        bytesPerRow:(int)bytesPerRow
           rotation:(NSInteger)rotation
    NS_SWIFT_NAME(processBGRA(_:width:height:bytesPerRow:rotation:));

/// Feeds one camera frame as BGRA, which is what AVCapture delivers by default.
- (BOOL)processBGRAData:(const void *)data
                  width:(int)width
                 height:(int)height
            bytesPerRow:(int)bytesPerRow
    NS_SWIFT_NAME(processBGRAData(_:width:height:bytesPerRow:));

/// Runs face detection on this frame and pushes landmarks into the filters.
/// Call before -processBGRAData for the same frame, otherwise makeup lags.
- (void)detectAndApplyLandmarksBGRAData:(const void *)data
                                  width:(int)width
                                 height:(int)height
                            bytesPerRow:(int)bytesPerRow
    NS_SWIFT_NAME(detectAndApplyLandmarks(_:width:height:bytesPerRow:));

// --- Beauty parameters, all 0..1 ---

- (void)setSmooth:(float)smooth NS_SWIFT_NAME(setSmooth(_:));
- (void)setWhiteness:(float)whiteness NS_SWIFT_NAME(setWhiteness(_:));
/// Input 0..1; scaled internally to the official 0.0625 upper bound.
- (void)setThinFace:(float)thinFace NS_SWIFT_NAME(setThinFace(_:));
/// Input 0..1; scaled internally to the official 0.25 upper bound.
- (void)setBigEye:(float)bigEye NS_SWIFT_NAME(setBigEye(_:));
/// Must be 0 when disabled, never -1: the shader flips alpha and inverts lips.
- (void)setLipstick:(float)lipstick NS_SWIFT_NAME(setLipstick(_:));
- (void)setBeautyEnabled:(BOOL)enabled NS_SWIFT_NAME(setBeautyEnabled(_:));

/// Style filter: 0 none / 1 natural / 2 warm / 3 cool / 4 mono / 5 fresh
- (void)setFilterStyle:(NSInteger)style NS_SWIFT_NAME(setFilterStyle(_:));

/// Normalized landmarks. nil keeps the previous frame's result.
- (void)setFaceLandmarks:(nullable NSArray<NSNumber *> *)landmarks
    NS_SWIFT_NAME(setFaceLandmarks(_:));

/// Current processed frame as I420, for the video encoder.
- (nullable NSData *)copyCurrentI420 NS_SWIFT_NAME(copyCurrentI420());

/// Size of the last processed frame in pixels.
- (NSInteger)outputWidth NS_SWIFT_NAME(outputWidth());
- (NSInteger)outputHeight NS_SWIFT_NAME(outputHeight());

/// Current processing size in points, for display purposes.
- (CGSize)inputSize NS_SWIFT_NAME(inputSize());

/// Releases all filters and the pipeline.
- (void)teardown NS_SWIFT_NAME(teardown());

@end

NS_ASSUME_NONNULL_END
