# ResSet27 source notice

The Screen Resolution feature in Vehicle is adapted from the resolution preference mechanism and device-identification approach in the user-provided `ResSet27-main 2.zip` source by Jond_ie.

- Resolution preference: `com.apple.iokit.IOMobileGraphicsFamily.plist`
- Resolution keys: `canvas_width` and `canvas_height`
- Device display catalog: `Vehicle/Displays.json`, sourced from ResSet27's `Displays.json`.
- ResSet27's README credits DeviceKit for model identifiers and iOS Resolution for display dimensions.

Vehicle now ports ResSet27's Hotd0gBridge access path for Screen Resolution: XPC connection verification, path normalization/scope checks, LocalStorage FID grants walking from the target through its ancestors to `/var/mobile/Library`, grant caching, post-grant `lstat`/`access` validation, Foundation file reads/writes/removals, and the POSIX `hd_status`/`hd_read` read fallback. It uses Vehicle's existing Hotd0gShim implementation for the underlying FID/Photos providers, avoiding a second XPC/shim instance. No ResSet27 presets, preview UI, ratio controls, or additional controls were added.

The supplied ResSet27 package does not clearly state a standalone license for its original resolution module and display catalog; this notice preserves the source attribution without asserting a license that was not declared in the supplied materials.
