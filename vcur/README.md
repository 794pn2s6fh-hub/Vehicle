# Vehicle

- Display name: `Vehicle`
- Bundle identifier: `com.ceoca.Vehicle`
- Deployment target: iOS 26.0 (intended for iOS 26–27)
- Accent: `#F00000`
- Initial tab: Home

## Included in this first transfer

- **Worse Query:** the Erosion Worse Query Swift wrapper, `worse_query`, DB1–DB4 `bad_query` compatibility path, path enumeration helper, C/Objective-C sources, and the original license/notice files.
- **Airlift:** the Erosion Airlift bridge, RPPairing controller, network authorization/status helpers, KeepAlive, PasscodeTheme dependency, FFI header, Grappa Objective-C bridge, and the Rust FFI source/vendor tree.
- **CVE-2026-112706 reader:** the Erosion CoreMedia bytestream/XPC virtual reader pair for `/usr/libexec`, `/Library/Ringtones`, and `/Library/RegionFeatures`, plus the minimal `FileItem` model they require. This retains the source reader's read-only, in-memory interface and path validation; no browser UI is added yet.
- **Logs UI:** App Manager's `LogView`, `HeaderLabel`, and PartyUI `TerminalPlatter` dependency. The initial text is Vehicle-specific and obtains the displayed WQ App Group from the process's effective signed entitlement.

The Home and Browser tabs intentionally contain no feature UI yet. This project is only the initial mechanism transfer requested.

## App Group resolution

`Vehicle.entitlements` declares `group.com.ceoca.Vehicle.WQ` as the project/default group. At startup, `WorseQuery.getAppGroup()` reads `com.apple.security.application-groups` from the running, signed process using `SecTaskCopyValueForEntitlement`, matching Erosion's runtime lookup. This allows a sideloader's rewritten entitlement to be used. The Logs line uses `appGroupLogValue()` and prints `unknown` when the running signature does not expose an App Group; it does not misrepresent the project fallback as a sideloader-provided value.

## Build Airlift FFI before the first Xcode build

The uploaded Erosion archive contains Git LFS pointer text files instead of the actual `libairlift_ffi.a` binaries inside `External/AirliftFFI.xcframework`. The Rust sources are included here, and `build-airlift-ffi.sh` has been adjusted to use `AirliftFFI/rust-core` and regenerate those libraries.

On macOS with Xcode, Rust, Cargo, and the Apple iOS Rust targets installed:

```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
./build-airlift-ffi.sh
```

Then open `Vehicle.xcodeproj`, allow Swift Package Manager to resolve `ZIPFoundation` and `PartyUI`, select your signing team, and build. The project has not been built on an Apple SDK in this environment because Xcode/iOS SDK and Cargo are unavailable here.

## Icon assets

No icon image files were present in the uploaded attachments, so the AppIcon set has intentionally not been fabricated or assigned. The AccentColor asset is configured to `#F00000`.

## Source notices

The Worse Query GPL-3.0 license and notice are retained under `Vehicle/Mechanisms/WorseQuery/`. The Airlift Rust source's MIT license is retained under `AirliftFFI/`. Original source-file copyright and attribution headers have been preserved. PartyUI and ZIPFoundation are resolved by Swift Package Manager from their declared upstream repositories.


## Build fixes (December 2026)

- Added the Airlift passcode support symbols required by `AirliftBridge.swift` and `PasscodeTheme.swift`.
- Added the Worse Query container resolver used by the Erosion-derived dialer prefix scanner.
- Added the POSIX identity resolver required by the CoreMedia `/usr/libexec` reader.
- Imported PartyUI in `RootTabView.swift`, where `TerminalPlatter` is applied.
- The placeholder static archives are not committed; `build-airlift-ffi.sh` generates the device and simulator `.a` files before Xcode builds.
