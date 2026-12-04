#!/bin/bash
#
# Builds GPXBeauty.framework for iOS device (arm64).
#
# Run on macOS (or a GitHub Actions macOS runner). Produces a framework that
# bundles:
#   - GPXBeauty binary   (ObjC facade, links against gpupixel.framework)
#   - res/ models/       (copied from gpupixel.framework so SetResourcePath works)
#   - gpupixel.framework (embedded, since it is a dynamic library)
#
# Usage:  ./build.sh <path-to-gpupixel.framework> <output-dir>
#

set -euo pipefail

GPU_FW="${1:-Vendor/gpupixel.framework}"
OUT_DIR="${2:-build}"
PRODUCT="GPXBeauty"
MIN_IOS="12.0"

if [ ! -d "$GPU_FW" ]; then
  echo "ERROR: gpupixel.framework not found at $GPU_FW"
  echo "Download it with: ./fetch_vendor.sh"
  exit 1
fi

if [ ! -f "$GPU_FW/Headers/gpupixel.h" ]; then
  echo "ERROR: $GPU_FW has no headers; is it the right build?"
  exit 1
fi

echo "== Using gpupixel.framework at: $GPU_FW =="
lipo -info "$GPU_FW/gpupixel" || true

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"

FW="$OUT_DIR/$PRODUCT.framework"
mkdir -p "$FW/Headers"

# GPUPixel's headers include each other as "gpupixel/xxx.h", but the shipped
# framework keeps them flat under Headers/. Build a staging tree that matches
# the expected layout: <staging>/gpupixel -> Headers.
STAGE="$OUT_DIR/_include_stage"
rm -rf "$STAGE"
mkdir -p "$STAGE"
ln -s "$(cd "$GPU_FW/Headers" && pwd)" "$STAGE/gpupixel"

echo "== Compiling $PRODUCT (arm64, iOS $MIN_IOS) =="

# -std=c++17 matches GPUPixel's own CMAKE_CXX_STANDARD.
# -fmodules lets framework module maps resolve; the -I staging dir handles the
# "gpupixel/xxx.h" include prefix.
xcrun --sdk iphoneos clang++ \
  -arch arm64 \
  -miphoneos-version-min="$MIN_IOS" \
  -std=c++17 \
  -fobjc-arc \
  -fmodules \
  -dynamiclib \
  -install_name "@rpath/$PRODUCT.framework/$PRODUCT" \
  -isysroot "$(xcrun --sdk iphoneos --show-sdk-path)" \
  -F "$(dirname "$GPU_FW")" \
  -I "$STAGE" \
  -I Sources \
  -framework gpupixel \
  -framework Foundation \
  -framework UIKit \
  -framework CoreVideo \
  -framework OpenGLES \
  -framework QuartzCore \
  -framework CoreGraphics \
  -framework AVFoundation \
  -framework CoreMedia \
  -framework Metal \
  -weak_framework CoreML \
  -Wl,-rpath,@loader_path/Frameworks \
  Sources/GPXBeauty.mm \
  -o "$FW/$PRODUCT"

echo "== Assembling bundle =="

cp Sources/GPXBeauty.h "$FW/Headers/"
# Keep gpupixel's headers alongside ours; consumers may reference them.
cp -R "$GPU_FW/Headers/." "$FW/Headers/"

# Resources: SetResourcePath looks for res/ and models/ next to the binary.
if [ -d "$GPU_FW/res" ]; then cp -R "$GPU_FW/res" "$FW/res"; fi
if [ -d "$GPU_FW/models" ]; then cp -R "$GPU_FW/models" "$FW/models"; fi

# Embed the dynamic gpupixel framework so the plugin bundle stays self-contained.
mkdir -p "$FW/Frameworks"
cp -R "$GPU_FW" "$FW/Frameworks/gpupixel.framework"

cat > "$FW/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>$PRODUCT</string>
    <key>CFBundleIdentifier</key>
    <string>com.qtgj.gpxbeauty</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$PRODUCT</string>
    <key>CFBundlePackageType</key>
    <string>FMWK</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1.0.0</string>
    <key>MinimumOSVersion</key>
    <string>$MIN_IOS</string>
</dict>
</plist>
PLIST

# Module map so Swift can `import GPXBeauty`.
mkdir -p "$FW/Modules"
cat > "$FW/Modules/module.modulemap" <<MODMAP
framework module $PRODUCT {
    umbrella header "GPXBeauty.h"
    export *
    module * { export * }
}
MODMAP

echo "== Signing (ad-hoc) =="
codesign --force --sign - --timestamp=none "$FW/Frameworks/gpupixel.framework" || true
codesign --force --sign - --timestamp=none "$FW" || true

echo ""
echo "== Done =="
echo "Framework: $FW"
echo "Size: $(du -sh "$FW" | cut -f1)"
echo ""
echo "Architectures:"
lipo -info "$FW/$PRODUCT" || true
echo ""
echo "Header check:"
ls "$FW/Headers" | head -10
