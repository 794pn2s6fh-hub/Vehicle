# Build Vehicle IPA on macOS

1. Extract the Vehicle project archive.
2. Open Terminal and `cd` into the extracted project folder (the folder containing `Vehicle.xcodeproj`).
3. Run:

```bash
chmod +x ./build-ipa-mac.sh
./build-ipa-mac.sh
```

The script checks Xcode and the iOS SDK, rebuilds the Airlift FFI XCFramework with Rust if its static libraries are missing or are Git LFS pointer files, resolves Swift packages, builds the `Vehicle` Release target for a physical iOS device, and packages an unsigned IPA.

The output is:

```text
build/Vehicle.ipa
```

Requirements: macOS, Xcode with the iOS platform installed, and Rust/Cargo via rustup (needed only when the Airlift static libraries must be rebuilt). The IPA is unsigned because the build uses `CODE_SIGNING_ALLOWED=NO` and `CODE_SIGNING_REQUIRED=NO`.
