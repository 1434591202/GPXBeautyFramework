# GPXBeauty.framework

把 GPUPixel 的 C++ 接口封装成纯 Objective-C 的 iOS framework，供 uni-app UTS 插件里的 Swift 直接 `import GPXBeauty` 使用。

## 为什么需要这个工程

DCloud 的 UTS 编译器（`uni-uts-v1/dist/utils.js`）在 iOS 平台只收集 `.swift`：

```javascript
copyPlatformNativeLanguageFiles(..., ['.swift'], ...)
```

这意味着：

1. 插件里的 `.mm` / `.h` **不会参与编译**
2. DCloud **不生成 Swift bridging header**（源码里没有相关逻辑）
3. Swift 也无法直接调用 C++（需要 `-cxx-interop`，DCloud 未开启）

所以 C++ 边界必须在别处编译成本地二进制。本工程用 GitHub Actions 的 macOS runner 完成这件事，**开发者本人不需要 Mac**。

## 怎么用（三步）

### 1. 推到 GitHub

```bash
cd GPXBeautyFramework
git init
git add .
git commit -m "init"
git branch -M main
git remote add origin https://github.com/<你的用户名>/GPXBeautyFramework.git
git push -u origin main
```

### 2. 等 Actions 跑完

推送后自动触发。也可以到仓库的 **Actions** 页签手动点 **Run workflow**。

首次运行约 5–10 分钟（主要是下载 gpupixel.framework）。

### 3. 下载产物

Actions 运行结束后，页面底部 **Artifacts** 里有 `GPXBeauty.framework.zip`，下载解压得到 `GPXBeauty.framework`。

放到插件的 `utssdk/app-ios/Frameworks/` 下，Swift 里就能：

```swift
import GPXBeauty
```

## 产物内容

```
GPXBeauty.framework/
├── GPXBeauty                       # arm64 动态库
├── Headers/
│   ├── GPXBeauty.h                 # 对外 ObjC 接口
│   └── （gpupixel 的公开头）
├── Modules/module.modulemap        # Swift 靠它 import
├── res/                            # GPUPixel 贴图资源
├── models/                         # 人脸模型
├── Frameworks/gpupixel.framework/  # 内嵌，动态库依赖
└── Info.plist
```

`res/` 和 `models/` 必须和二进制同级：`GPXBeauty.setupWithError:` 用 `NSBundle` 定位它们，再交给 `GPUPixel::SetResourcePath`。

## 接口

```objc
+ (instancetype)shared;
- (GPXInitResult)setupWithError:(NSError **)error;
- (BOOL)isReady;
- (BOOL)isFaceDetectAvailable;
- (BOOL)attachPreviewToView:(UIView *)view error:(NSError **)error;
- (void)detachPreview;
- (BOOL)processBGRAData:(const void *)data width:(int)w height:(int)h bytesPerRow:(int)stride;
- (void)detectAndApplyLandmarksForBGRAData:(const void *)data width:(int)w height:(int)h bytesPerRow:(int)stride;
- (void)setSmooth:(float)v;      // 0..1
- (void)setWhiteness:(float)v;   // 0..1
- (void)setThinFace:(float)v;    // 0..1，内部 ×0.0625
- (void)setBigEye:(float)v;      // 0..1，内部 ×0.25
- (void)setLipstick:(float)v;    // 0..1，关闭时传 0
- (void)setBeautyEnabled:(BOOL)enabled;
- (void)setFilterStyle:(NSInteger)style;   // 0无 1自然 2暖阳 3冷调 4黑白 5清新
- (NSData *)copyCurrentI420WithSize:(NSUInteger *)sizeOut;
- (CGSize)inputSize;
- (void)teardown;
```

## 沿用 Android 的踩坑结论

`GPXBeauty.mm` 里这几条是从 Android 版本直接继承的，不要在 iOS 上重犯：

| 问题 | 处理 |
|---|---|
| `HueFilter` 默认 90°，整幅画面泛绿 | **不接入该滤镜** |
| 口红关闭时传 `-1`，shader 中 alpha 变负导致唇色反相 | 关闭时传 **0** |
| 瘦脸/大眼强度超上限，人脸网格变形 | `thin_face ≤ 0.0625`、`big_eye ≤ 0.25` |
| 滤镜未注册返回 null，链路断开变黑屏 | 每个 `Create` 判空，缺失只降级 |
| 异步人脸检测导致妆容滞后 | 同帧顺序：检测 → 下发 → 渲染 |

## 版本

GPUPixel v1.3.1（`gpupixel_ios_arm64.zip`），SHA-256 `98A648E4AC6F1B41CAF20B5F45426AADE7BF7F5A4384918A6AC0E8A4FE51A7E9`。

与 Android 侧（main 分支，CMake `VERSION 1.3.0`）同属 1.3.x，公开 API 已逐个对照过头文件。

## 本地构建（可选，需要 Mac）

```bash
./fetch_vendor.sh              # 下载 gpupixel.framework 到 Vendor/
./build.sh Vendor/gpupixel.framework build
```
