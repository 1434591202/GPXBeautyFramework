//
//  GPXBeauty.mm
//  GPXBeauty.framework
//
//  Objective-C++ implementation. All GPUPixel C++ usage lives here.
//
//  Swift interop notes (see GPXBeauty.h for the full rationale):
//  - No NSError** out-parameters: failures are reported via a status code plus
//    -lastErrorMessage, so the Swift signature stays predictable.
//  - No NS_ENUM: plain NSInteger codes avoid case-name rewriting by the importer.
//
//  Lessons carried over from the Android implementation:
//  1. HueFilter is never attached. Its default hueAdjustment is 90 degrees,
//     which rotates the whole picture and turns skin green.
//  2. Lipstick blend_level must be 0 when disabled, never -1: the shader does
//     fgColor *= intensity and a negative value flips alpha, inverting lips.
//  3. thin_face <= 0.0625 and big_eye <= 0.25 are the official upper bounds;
//     beyond that the face mesh deforms.
//  4. Every Filter::Create is null-checked. A missing filter must degrade, not
//     break the chain (which shows up as a black preview).
//  5. Face detection runs on the same frame that is rendered, or makeup lags.
//

#import "GPXBeauty.h"

#include <memory>
#include <vector>
#include <string>
#include <cstdlib>
#include <cstring>

#include "gpupixel/gpupixel.h"

using namespace gpupixel;

NSInteger const GPXSetupResultOK = 0;
NSInteger const GPXSetupResultResourcePathMissing = 1;
NSInteger const GPXSetupResultFailed = 2;

// C++ state kept in one struct; the ObjC object holds only a pointer to it.
struct GPXState {
    std::shared_ptr<SourceRawData> source;
    std::shared_ptr<LipstickFilter> lipstick;
    std::shared_ptr<BeautyFaceFilter> beauty;
    std::shared_ptr<FaceReshapeFilter> reshape;
    std::shared_ptr<ContrastFilter> contrast;
    std::shared_ptr<SaturationFilter> saturation;
    std::shared_ptr<ExposureFilter> exposure;
    std::shared_ptr<GrayscaleFilter> grayscale;
    std::shared_ptr<FaceDetector> faceDetector;
    std::shared_ptr<SinkView> preview;
    std::shared_ptr<SinkRawData> capture;
    std::shared_ptr<Source> tail;
    bool grayAttached = false;
};

@interface GPXBeauty () {
    GPXState *_state;
    BOOL _ready;
    BOOL _beautyEnabled;
    NSInteger _filterStyle;
    float _smooth;
    float _whiteness;
    float _thinFace;
    float _bigEye;
    float _lipstick;
    CGSize _inputSize;
    NSString *_lastError;
    // Scratch buffer for pixel-level rotation (see -rotateBGRA:...).
    void *_rotateBuffer;
    NSUInteger _rotateBufferSize;
}
@end

@implementation GPXBeauty

+ (instancetype)shared {
    static GPXBeauty *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[GPXBeauty alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _state = new GPXState();
        _ready = NO;
        _beautyEnabled = YES;
        _filterStyle = 0;
        _smooth = 0.5f;
        _whiteness = 0.5f;
        _thinFace = 0.3f;
        _bigEye = 0.2f;
        _lipstick = 0.0f;
        _inputSize = CGSizeZero;
        _lastError = nil;
        _rotateBuffer = NULL;
        _rotateBufferSize = 0;
    }
    return self;
}

- (void)dealloc {
    if (_rotateBuffer) {
        free(_rotateBuffer);
        _rotateBuffer = NULL;
        _rotateBufferSize = 0;
    }
    delete _state;
    _state = nullptr;
}

- (NSString *)lastErrorMessage {
    return _lastError;
}

- (void)setLastError:(NSString *)message {
    _lastError = [message copy];
}

#pragma mark - Setup

- (NSInteger)setup {
    if (_ready) {
        return GPXSetupResultOK;
    }

    // res/ and models/ are shipped inside this framework bundle by build.sh.
    NSBundle *bundle = [NSBundle bundleForClass:[GPXBeauty class]];
    NSString *root = [bundle bundlePath];
    NSString *resDir = [self resourceSubdirectory:@"res"];

    // If the resources were located through the main bundle fallback, derive
    // the root from that path instead of bundlePath.
    if (resDir.length > 0) {
        NSString *parent = [resDir stringByDeletingLastPathComponent];
        if (parent.length > 0) {
            root = parent;
        }
    }

    if (resDir.length == 0) {
        [self setLastError:@"res/ not found inside GPXBeauty.framework"];
        return GPXSetupResultResourcePathMissing;
    }

    // SetResourcePath expects the parent directory containing res/ and models/.
    GPUPixel::SetResourcePath(std::string([root UTF8String]));

    [self buildPipeline];
    if (!_state->source) {
        [self setLastError:@"SourceRawData creation failed; GPUPixel pipeline not built"];
        return GPXSetupResultFailed;
    }

    _ready = YES;
    return GPXSetupResultOK;
}

- (void)buildPipeline {
    _state->source = SourceRawData::Create();
    _state->lipstick = LipstickFilter::Create();
    _state->beauty = BeautyFaceFilter::Create();
    _state->reshape = FaceReshapeFilter::Create();
    _state->contrast = ContrastFilter::Create();
    _state->saturation = SaturationFilter::Create();
    _state->exposure = ExposureFilter::Create();
    _state->grayscale = GrayscaleFilter::Create();
    _state->capture = SinkRawData::Create();

    if (!_state->source) {
        return;
    }

    // Same chain order as Android:
    // camera -> lipstick -> beauty -> reshape -> colour -> sinks
    std::shared_ptr<Source> tail = _state->source;

    auto append = [&tail](std::shared_ptr<Filter> f) {
        if (!f) {
            return;
        }
        tail->AddSink(f);
        tail = f;
    };

    append(_state->lipstick);
    append(_state->beauty);
    append(_state->reshape);
    append(_state->contrast);
    append(_state->saturation);
    append(_state->exposure);

    if (_state->capture) {
        tail->AddSink(_state->capture);
    }
    _state->tail = tail;

    [self applyBeautyValues];
    [self applyFilterStyle];
}

#pragma mark - Preview

- (BOOL)attachPreviewToView:(UIView *)view {
    if (!view || !_state->tail) {
        [self setLastError:@"pipeline not ready"];
        return NO;
    }
    if (_state->preview) {
        [self detachPreview];
    }
    // SinkView creates its own CAEAGLLayer subview inside the supplied UIView.
    _state->preview = SinkView::Create((__bridge void *)view);
    if (!_state->preview) {
        [self setLastError:@"SinkView creation failed"];
        return NO;
    }

    // SinkView 内部会往 view 上加一个 ObjcView 子视图，这才是真正的渲染层。
    // ObjcView 有 -setFillMode: 但没有通过 SinkView 暴露，
    // 而它默认是 PreserveAspectRatio（会留黑边、铺不满取景框），
    // 所以这里直接对最后一个子视图发消息，改成 PreserveAspectRatioAndFill。
    // 枚举取值来自 gpupixel::SinkRender::FillMode：Stretch=0, Preserve=1, Fill=2。
    UIView *renderView = view.subviews.lastObject;
    if (renderView != nil) {
        SEL sel = NSSelectorFromString(@"setFillMode:");
        if ([renderView respondsToSelector:sel]) {
            using SetFillModeFn = void (*)(id, SEL, int);
            SetFillModeFn fn = (SetFillModeFn)[renderView methodForSelector:sel];
            if (fn) {
                fn(renderView, sel, 2);  // PreserveAspectRatioAndFill
            }
        }
    }

    _state->tail->AddSink(_state->preview);
    return YES;
}

- (void)detachPreview {
    if (!_state->preview) {
        return;
    }
    if (_state->tail) {
        _state->tail->RemoveSink(_state->preview);
    }
    _state->preview.reset();
}

#pragma mark - Frames

/// Rotates a BGRA buffer by 90-degree steps into a destination buffer.
///
/// Why this exists instead of SourceRawData::SetRotation:
/// that flag only changes the texture sampling coordinates used when drawing
/// into the source framebuffer; the framebuffer itself keeps the original
/// (landscape) dimensions. Downstream the preview Sink computes its aspect
/// ratio from those dimensions, so a portrait feed looked hugely magnified.
/// Rotating the pixels before they enter the pipeline keeps every stage
/// consistent — same approach as the Android implementation, which calls
/// GPUPixel.rotateRgbaImage at the same point.
///
/// rotation: 0 none, 1 left(270 CCW), 2 right(90 CW), 7 180.
/// dst must be at least width*height*4 bytes; for 90/270 the output is
/// height x width.
- (void)rotateBGRA:(const void *)src
             width:(int)width
            height:(int)height
       bytesPerRow:(int)bytesPerRow
         rotation:(NSInteger)rotation
               dst:(void *)dst {
    if (!src || !dst || width <= 0 || height <= 0) {
        return;
    }
    const uint8_t *s = (const uint8_t *)src;
    uint8_t *d = (uint8_t *)dst;

    if (rotation == 0) {
        for (int y = 0; y < height; y++) {
            memcpy(d + y * width * 4, s + y * bytesPerRow, (size_t)width * 4);
        }
        return;
    }

    if (rotation == 180 || rotation == 7) {
        for (int y = 0; y < height; y++) {
            const uint8_t *srcRow = s + y * bytesPerRow;
            uint8_t *dstRow = d + (height - 1 - y) * width * 4;
            for (int x = 0; x < width; x++) {
                const uint8_t *p = srcRow + x * 4;
                uint8_t *q = dstRow + (width - 1 - x) * 4;
                q[0] = p[0]; q[1] = p[1]; q[2] = p[2]; q[3] = p[3];
            }
        }
        return;
    }

    // 90 CW (rotation == 2) or 270 CCW (rotation == 1).
    // Output is height x width.
    for (int y = 0; y < height; y++) {
        const uint8_t *srcRow = s + y * bytesPerRow;
        for (int x = 0; x < width; x++) {
            const uint8_t *p = srcRow + x * 4;
            int dx, dy, outW;
            if (rotation == 2) {
                outW = height;
                dx = height - 1 - y;
                dy = x;
            } else {
                outW = height;
                dx = y;
                dy = width - 1 - x;
            }
            uint8_t *q = d + ((size_t)dy * outW + dx) * 4;
            q[0] = p[0]; q[1] = p[1]; q[2] = p[2]; q[3] = p[3];
        }
    }
}

/// Returns a pointer to an internal buffer holding the frame rotated upright.
///
/// The buffer is reused between frames and overwritten on the next call, so the
/// caller must consume it (detect, process) before requesting another frame.
/// Returns NULL on failure. Use -uprightSizeForWidth:height:rotation: to learn
/// the output dimensions.
- (const void *)uprightBGRA:(const void *)data
                      width:(int)width
                     height:(int)height
                bytesPerRow:(int)bytesPerRow
                   rotation:(NSInteger)rotation {
    if (!data || width <= 0 || height <= 0) {
        return NULL;
    }
    bool swap = (rotation == 1 || rotation == 2);
    int outW = swap ? height : width;
    int outH = swap ? width : height;
    NSUInteger size = (NSUInteger)outW * outH * 4;
    if (_rotateBufferSize < size) {
        free(_rotateBuffer);
        _rotateBuffer = malloc(size);
        _rotateBufferSize = _rotateBuffer ? size : 0;
        if (!_rotateBuffer) {
            [self setLastError:@"rotate buffer allocation failed"];
            return NULL;
        }
    }
    [self rotateBGRA:data width:width height:height bytesPerRow:bytesPerRow
            rotation:rotation dst:_rotateBuffer];
    return _rotateBuffer;
}

/// Rotate, run face detection and feed the pipeline, all in one call.
///
/// Doing detection here (rather than exposing the upright buffer to Swift)
/// keeps the pointer lifetime inside this file and guarantees detection and
/// rendering see the same pixels.
- (BOOL)processBGRADetecting:(const void *)data
                       width:(int)width
                      height:(int)height
                 bytesPerRow:(int)bytesPerRow
                    rotation:(NSInteger)rotation {
    if (!_ready || !_state->source) {
        return NO;
    }
    const void *upright = data;
    int w = width;
    int h = height;
    int stride = bytesPerRow;
    if (rotation != 0) {
        upright = [self uprightBGRA:data width:width height:height
                        bytesPerRow:bytesPerRow rotation:rotation];
        if (upright == NULL) {
            return NO;
        }
        bool swap = (rotation == 1 || rotation == 2);
        w = swap ? height : width;
        h = swap ? width : height;
        stride = w * 4;
    }

    // Landmarks first so the same frame is used for detection and rendering.
    [self detectAndApplyLandmarksBGRAData:upright width:w height:h bytesPerRow:stride];
    return [self processBGRAData:upright width:w height:h bytesPerRow:stride];
}

/// Convenience: rotate then feed the pipeline in one call.
- (BOOL)processBGRA:(const void *)data
              width:(int)width
             height:(int)height
        bytesPerRow:(int)bytesPerRow
           rotation:(NSInteger)rotation {
    if (!_ready || !_state->source) {
        return NO;
    }
    if (rotation == 0) {
        return [self processBGRAData:data width:width height:height bytesPerRow:bytesPerRow];
    }
    const void *upright = [self uprightBGRA:data width:width height:height
                                bytesPerRow:bytesPerRow rotation:rotation];
    if (upright == NULL) {
        return NO;
    }
    bool swap = (rotation == 1 || rotation == 2);
    int outW = swap ? height : width;
    int outH = swap ? width : height;
    return [self processBGRAData:upright width:outW height:outH
                     bytesPerRow:outW * 4];
}

- (BOOL)processBGRAData:(const void *)data
                  width:(int)width
                 height:(int)height
            bytesPerRow:(int)bytesPerRow {
    if (!_ready || !_state->source || !data || width <= 0 || height <= 0) {
        return NO;
    }
    _inputSize = CGSizeMake(width, height);
    _state->source->ProcessData((const uint8_t *)data, width, height, bytesPerRow,
                                GPUPIXEL_FRAME_TYPE_BGRA);
    return YES;
}

- (void)detectAndApplyLandmarksBGRAData:(const void *)data
                                  width:(int)width
                                 height:(int)height
                            bytesPerRow:(int)bytesPerRow {
    if (!data || width <= 0 || height <= 0) {
        return;
    }
    if (!_state->faceDetector) {
        _state->faceDetector = FaceDetector::Create();
        if (!_state->faceDetector) {
            return;
        }
    }
    std::vector<float> landmarks = _state->faceDetector->Detect(
        (const uint8_t *)data, width, height, bytesPerRow,
        GPUPIXEL_MODE_FMT_VIDEO, GPUPIXEL_FRAME_TYPE_BGRA);
    if (landmarks.empty()) {
        return;  // no face this frame: keep the previous landmarks
    }
    if (_state->reshape) {
        _state->reshape->SetFaceLandmarks(landmarks);
    }
    if (_state->lipstick) {
        _state->lipstick->SetFaceLandmarks(landmarks);
    }
}

#pragma mark - Beauty

- (void)setSmooth:(float)smooth { _smooth = smooth; [self applyBeautyValues]; }
- (void)setWhiteness:(float)whiteness { _whiteness = whiteness; [self applyBeautyValues]; }
- (void)setThinFace:(float)thinFace { _thinFace = thinFace; [self applyBeautyValues]; }
- (void)setBigEye:(float)bigEye { _bigEye = bigEye; [self applyBeautyValues]; }
- (void)setLipstick:(float)lipstick { _lipstick = lipstick; [self applyBeautyValues]; }

- (void)setBeautyEnabled:(BOOL)enabled {
    _beautyEnabled = enabled;
    [self applyBeautyValues];
}

- (void)applyBeautyValues {
    if (!_state) {
        return;
    }
    BOOL on = _beautyEnabled;

    if (_state->beauty) {
        float smooth = on ? (_smooth - 0.25f) * 1.4f : -1.0f;
        float white = on ? (_whiteness - 0.25f) * 1.4f : 0.0f;
        _state->beauty->SetBlurAlpha(smooth);
        _state->beauty->SetWhite(white);
    }
    if (_state->reshape) {
        _state->reshape->SetFaceSlimLevel(on ? _thinFace * 0.0625f : 0.0f);
        _state->reshape->SetEyeZoomLevel(on ? _bigEye * 0.25f : 0.0f);
    }
    if (_state->lipstick) {
        _state->lipstick->SetBlendLevel(on ? _lipstick : 0.0f);
    }
}

#pragma mark - Filter style

- (void)setFilterStyle:(NSInteger)style {
    _filterStyle = style;
    [self applyFilterStyle];
}

- (void)applyFilterStyle {
    if (!_state) {
        return;
    }
    float contrast = 1.0f;
    float saturation = 1.0f;
    float exposure = 0.0f;
    BOOL wantGray = NO;

    switch (_filterStyle) {
        case 1: contrast = 1.04f; saturation = 1.10f; exposure = 0.10f; break;
        case 2: contrast = 0.94f; saturation = 1.18f; exposure = 0.16f; break;
        case 3: contrast = 1.10f; saturation = 0.88f; exposure = -0.04f; break;
        case 4: contrast = 1.12f; saturation = 1.00f; exposure = 0.05f; wantGray = YES; break;
        case 5: contrast = 1.02f; saturation = 1.28f; exposure = 0.14f; break;
        default: break;
    }

    if (_state->contrast) { _state->contrast->setContrast(contrast); }
    if (_state->saturation) { _state->saturation->setSaturation(wantGray ? 1.0f : saturation); }
    if (_state->exposure) { _state->exposure->SetExposure(exposure); }

    [self setGrayAttached:wantGray];
}

/// GrayscaleFilter has no adjustable strength: attached means fully gray, so the
/// only way to toggle it is by rewriting the graph.
- (void)setGrayAttached:(BOOL)attach {
    if (!_state->grayscale || attach == _state->grayAttached || !_state->tail) {
        return;
    }
    _state->grayAttached = attach;
    auto gray = _state->grayscale;

    if (attach) {
        _state->tail->RemoveSink(_state->preview);
        _state->tail->RemoveSink(_state->capture);
        _state->tail->AddSink(gray);
        if (_state->preview) { gray->AddSink(_state->preview); }
        if (_state->capture) { gray->AddSink(_state->capture); }
    } else {
        _state->tail->RemoveSink(gray);
        gray->RemoveAllSinks();
        if (_state->preview) { _state->tail->AddSink(_state->preview); }
        if (_state->capture) { _state->tail->AddSink(_state->capture); }
    }
}

- (void)setFaceLandmarks:(NSArray<NSNumber *> *)landmarks {
    if (!_state || landmarks == nil || landmarks.count == 0) {
        return;
    }
    std::vector<float> pts;
    pts.reserve(landmarks.count);
    for (NSNumber *n in landmarks) {
        pts.push_back(n.floatValue);
    }
    if (_state->reshape) { _state->reshape->SetFaceLandmarks(pts); }
    if (_state->lipstick) { _state->lipstick->SetFaceLandmarks(pts); }
}

#pragma mark - Output

- (NSData *)copyCurrentI420 {
    if (!_state->capture) {
        return nil;
    }
    const uint8_t *buf = _state->capture->GetI420Buffer();
    int w = _state->capture->GetWidth();
    int h = _state->capture->GetHeight();
    if (!buf || w <= 0 || h <= 0) {
        return nil;
    }
    NSUInteger size = (NSUInteger)(w * h * 3 / 2);
    return [NSData dataWithBytes:buf length:size];
}

- (NSInteger)outputWidth {
    return _state->capture ? _state->capture->GetWidth() : 0;
}

- (NSInteger)outputHeight {
    return _state->capture ? _state->capture->GetHeight() : 0;
}

- (CGSize)inputSize { return _inputSize; }
- (BOOL)isReady { return _ready; }

- (BOOL)isFaceDetectAvailable {
    return [self modelsDirectory].length > 0;
}

/// Locates models/ and res/ inside this framework's own bundle.
///
/// bundleForClass: normally resolves to GPXBeauty.framework, but when the
/// framework is embedded the bundle path can also be derived from the main
/// bundle's Frameworks folder. Both are checked so resource lookup does not
/// silently fail and disable face detection.
- (NSString *)resourceSubdirectory:(NSString *)name {
    NSBundle *bundle = [NSBundle bundleForClass:[GPXBeauty class]];
    NSString *path = [bundle pathForResource:name ofType:nil];
    if (path.length > 0) {
        return path;
    }
    NSString *exe = [NSBundle mainBundle].executablePath;
    NSString *frameworks = [exe stringByDeletingLastPathComponent];
    NSArray<NSString *> *candidates = @[
        [frameworks stringByAppendingPathComponent:@"Frameworks/GPXBeauty.framework"],
        [frameworks stringByAppendingPathComponent:@"GPXBeauty.framework"],
    ];
    for (NSString *fw in candidates) {
        NSString *candidate = [fw stringByAppendingPathComponent:name];
        if ([[NSFileManager defaultManager] fileExistsAtPath:candidate]) {
            return candidate;
        }
    }
    return @"";
}

- (NSString *)modelsDirectory {
    return [self resourceSubdirectory:@"models"];
}

- (void)teardown {
    [self detachPreview];
    if (_state) {
        _state->source.reset();
        _state->beauty.reset();
        _state->reshape.reset();
        _state->lipstick.reset();
        _state->contrast.reset();
        _state->saturation.reset();
        _state->exposure.reset();
        _state->grayscale.reset();
        _state->faceDetector.reset();
        _state->capture.reset();
        _state->tail.reset();
        _state->grayAttached = false;
    }
    _ready = NO;
}

@end
