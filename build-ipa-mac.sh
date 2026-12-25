#!/usr/bin/env bash
set -Eeuo pipefail

# Build an unsigned iOS IPA locally on macOS.
# Keep this script in the same directory as Vehicle.xcodeproj.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT="$ROOT/Vehicle.xcodeproj"
SCHEME="${SCHEME:-Vehicle}"
CONFIGURATION="${CONFIGURATION:-Release}"
BUILD_DIR="$ROOT/build"
DERIVED_DATA="$BUILD_DIR/DerivedData"
SOURCE_PACKAGES="$BUILD_DIR/SourcePackages"
APP_PATH="$DERIVED_DATA/Build/Products/${CONFIGURATION}-iphoneos/Vehicle.app"
IPA_PATH="$BUILD_DIR/Vehicle.ipa"

fail() {
    printf '\n[ERROR] %s\n' "$*" >&2
    exit 1
}

trap 'status=$?; printf "\n[ERROR] Build stopped (exit code %s). See the log above.\n" "$status" >&2; exit "$status"' ERR

[[ "$(uname -s)" == "Darwin" ]] || fail "This script must be run on macOS."
command -v xcodebuild >/dev/null 2>&1 || fail "xcodebuild not found. Install Xcode and select it with xcode-select."
[[ -d "$PROJECT" ]] || fail "Vehicle.xcodeproj not found next to this script: $PROJECT"
[[ -f "$ROOT/build-airlift-ffi.sh" ]] || fail "build-airlift-ffi.sh is missing from the project root."

printf '%s\n' '========================================' ' Vehicle — local unsigned IPA build' '========================================'
printf '\n[*] Xcode version:\n'
xcodebuild -version

xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1 \
    || fail "The iOS SDK is unavailable. Install the iOS platform in Xcode."

DEVICE_LIBRARY="$ROOT/External/AirliftFFI.xcframework/ios-arm64/libairlift_ffi.a"
SIMULATOR_LIBRARY="$ROOT/External/AirliftFFI.xcframework/ios-arm64-simulator/libairlift_ffi.a"

needs_airlift_build=0
for library in "$DEVICE_LIBRARY" "$SIMULATOR_LIBRARY"; do
    if [[ ! -s "$library" ]] || grep -aq 'git-lfs.github.com/spec/v1' "$library" 2>/dev/null; then
        needs_airlift_build=1
    fi
done

if [[ "$needs_airlift_build" -eq 1 ]]; then
    printf '\n[*] Airlift FFI libraries are missing or are Git LFS pointer files. Rebuilding them...\n'
    command -v cargo >/dev/null 2>&1 \
        || fail "Rust/Cargo is required to build Airlift FFI. Install Rust with: https://rustup.rs"
    command -v rustup >/dev/null 2>&1 \
        || fail "rustup is required to install the iOS Rust targets. Install Rust with: https://rustup.rs"

    rustup target add aarch64-apple-ios aarch64-apple-ios-sim
    chmod +x "$ROOT/build-airlift-ffi.sh"
    IPHONEOS_DEPLOYMENT_TARGET=26.0 "$ROOT/build-airlift-ffi.sh"
fi

for library in "$DEVICE_LIBRARY" "$SIMULATOR_LIBRARY"; do
    [[ -s "$library" ]] || fail "Required Airlift library was not produced: $library"
    if grep -aq 'git-lfs.github.com/spec/v1' "$library"; then
        fail "Airlift library is still a Git LFS pointer instead of a compiled archive: $library"
    fi
done

mkdir -p "$BUILD_DIR"
rm -f "$IPA_PATH"

printf '\n[*] Resolving Swift package dependencies...\n'
xcodebuild \
    -resolvePackageDependencies \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -clonedSourcePackagesDirPath "$SOURCE_PACKAGES"

printf '\n[*] Building Vehicle for a physical iOS device...\n'
BUILD_LOG="$BUILD_DIR/Vehicle-build.log"
set +e
xcodebuild \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration "$CONFIGURATION" \
    -sdk iphoneos \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "$DERIVED_DATA" \
    -clonedSourcePackagesDirPath "$SOURCE_PACKAGES" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    build 2>&1 | tee "$BUILD_LOG"
BUILD_STATUS=${PIPESTATUS[0]}
set -e

if [[ "$BUILD_STATUS" -ne 0 ]]; then
    printf '\n[ERROR] Xcode build failed. Compiler diagnostics from %s:\n' "$BUILD_LOG" >&2
    if ! grep -n -B 3 -A 6 -E 'error:|fatal error:|Swift Compiler Error|CompileSwift failed' "$BUILD_LOG" >&2; then
        printf '\n[INFO] No explicit compiler diagnostic found. Last 100 log lines:\n' >&2
        tail -n 100 "$BUILD_LOG" >&2
    fi
    exit "$BUILD_STATUS"
fi

[[ -d "$APP_PATH" ]] || fail "Build finished without producing Vehicle.app: $APP_PATH"
[[ -f "$APP_PATH/Info.plist" ]] || fail "Vehicle.app is missing Info.plist."

printf '\n[*] Packaging unsigned IPA...\n'
IPA_ROOT="$BUILD_DIR/IPA-Root"
rm -rf "$IPA_ROOT"
mkdir -p "$IPA_ROOT/Payload"
ditto "$APP_PATH" "$IPA_ROOT/Payload/Vehicle.app"
(
    cd "$IPA_ROOT"
    /usr/bin/zip -qry -X "$IPA_PATH" Payload
)

[[ -s "$IPA_PATH" ]] || fail "Vehicle.ipa was not created."

printf '\n[OK] IPA created:\n%s\n' "$IPA_PATH"
printf '[INFO] This IPA is unsigned because code signing was disabled.\n'
printf '[INFO] Build products and logs are under:\n%s\n' "$BUILD_DIR"
