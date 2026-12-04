#!/bin/bash
#
# Downloads the official GPUPixel iOS framework into Vendor/.
#
# Pinned to v1.3.1 to match the Android implementation (main branch, CMake
# VERSION 1.3.0). Changing the version means re-verifying the API surface:
#   - SourceRawData::ProcessData / SetRotation
#   - SinkRawData::GetI420Buffer
#   - SinkView::Create(void*)
#   - Filter classes and their typed setters
#

set -euo pipefail

VERSION="${1:-v1.3.1}"
URL="https://github.com/pixpark/gpupixel/releases/download/${VERSION}/gpupixel_ios_arm64.zip"
ZIP="Vendor/gpupixel_ios_${VERSION}.zip"

mkdir -p Vendor

if [ -d "Vendor/gpupixel.framework" ]; then
  echo "Vendor/gpupixel.framework already exists, skipping download."
  exit 0
fi

echo "== Downloading $URL =="
curl -fL --retry 3 --retry-delay 5 -o "$ZIP" "$URL"

echo "== Verifying checksum =="
# Known hash for v1.3.1; update when bumping the version.
EXPECTED="98A648E4AC6F1B41CAF20B5F45426AADE7BF7F5A4384918A6AC0E8A4FE51A7E9"
if command -v shasum >/dev/null 2>&1; then
  ACTUAL=$(shasum -a 256 "$ZIP" | awk '{print toupper($1)}')
elif command -v sha256sum >/dev/null 2>&1; then
  ACTUAL=$(sha256sum "$ZIP" | awk '{print toupper($1)}')
else
  ACTUAL=""
  echo "NOTE: no shasum/sha256sum available, skipping verification"
fi
if [ -n "$ACTUAL" ] && [ "$VERSION" = "v1.3.1" ] && [ "$ACTUAL" != "$EXPECTED" ]; then
  echo "WARNING: checksum mismatch"
  echo "  expected: $EXPECTED"
  echo "  actual:   $ACTUAL"
fi

echo "== Extracting =="
unzip -q -o "$ZIP" -d Vendor
mv Vendor/lib/gpupixel.framework Vendor/gpupixel.framework
rmdir Vendor/lib 2>/dev/null || true

# The official framework ships without a Modules directory, which means Swift
# cannot import it. Add a module map so the ObjC facade can include its headers.
if [ ! -d "Vendor/gpupixel.framework/Modules" ]; then
  mkdir -p Vendor/gpupixel.framework/Modules
  cat > Vendor/gpupixel.framework/Modules/module.modulemap <<'MODMAP'
framework module gpupixel {
    umbrella header "gpupixel.h"
    export *
    module * { export * }
}
MODMAP
  echo "Added Modules/module.modulemap to gpupixel.framework"
fi

echo "== Done =="
lipo -info Vendor/gpupixel.framework/gpupixel
