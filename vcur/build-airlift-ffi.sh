#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
RUST_ROOT="$ROOT/AirliftFFI/rust-core"
OUT="$ROOT/External/AirliftFFI.xcframework"

if ! command -v cargo >/dev/null 2>&1; then
  echo "cargo not found"
  exit 1
fi

cd "$RUST_ROOT"

# Keep native objects produced by build dependencies aligned with the app's
# minimum iOS deployment target. Without this, the Xcode 27.1 SDK may stamp
# C/assembly objects as requiring iOS 27.1 even though Vehicle targets iOS 26.0.
export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-26.0}"

echo "[*] Building AirliftFFI for physical iOS (deployment target ${IPHONEOS_DEPLOYMENT_TARGET})..."
cargo build --release --target aarch64-apple-ios

echo "[*] Building AirliftFFI for Apple-silicon simulator (deployment target ${IPHONEOS_DEPLOYMENT_TARGET})..."
cargo build --release --target aarch64-apple-ios-sim

mkdir -p "$OUT/ios-arm64/Headers" "$OUT/ios-arm64-simulator/Headers"

cp "target/aarch64-apple-ios/release/libairlift_ffi.a" \
   "$OUT/ios-arm64/libairlift_ffi.a"
cp "target/aarch64-apple-ios-sim/release/libairlift_ffi.a" \
   "$OUT/ios-arm64-simulator/libairlift_ffi.a"

# Make the linked XCFramework unambiguously newer than any stale Xcode build
# products. The Vehicle project links External/AirliftFFI.xcframework.
touch "$OUT/ios-arm64/libairlift_ffi.a" \
      "$OUT/ios-arm64-simulator/libairlift_ffi.a"

cp "$RUST_ROOT/include/airlift.h" "$OUT/ios-arm64/Headers/airlift.h"
cp "$RUST_ROOT/include/airlift.h" "$OUT/ios-arm64-simulator/Headers/airlift.h"

echo "[*] AirliftFFI rebuilt."
