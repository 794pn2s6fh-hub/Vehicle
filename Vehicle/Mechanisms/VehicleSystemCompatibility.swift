import Foundation
import Darwin

nonisolated let vehicleSystemVersion = ProcessInfo.processInfo.operatingSystemVersion

nonisolated func vehicleBuildNumber() -> String {
    var value = [CChar](repeating: 0, count: 32)
    var length = size_t(value.count - 1)
    guard sysctlbyname("kern.osversion", &value, &length, nil, 0) == 0,
          let build = String(validatingUTF8: value) else { return "Unknown" }
    return build
}

// Preserved from Erosion's DeviceInfoHelpers compatibility checks.
nonisolated func raveSupported() -> Bool {
    ["24A5355q", "24A5370h", "24A5380h", "24A5390f", "24A5380l"].contains(vehicleBuildNumber())
}

nonisolated func isAirliftCompatibilityMode() -> Bool {
    vehicleSystemVersion.majorVersion == 27 && !raveSupported()
}

nonisolated func isIOS27DB1ThroughDB4() -> Bool {
    guard vehicleSystemVersion.majorVersion == 27 else { return false }
    return ["24A5355q", "24A5370h", "24A5380h", "24A5390f"].contains(vehicleBuildNumber())
}

nonisolated func airliftUIAccessRequired() -> Bool {
    guard vehicleSystemVersion.majorVersion == 27 else { return false }
    return isAirliftCompatibilityMode()
}


// Erosion's platform gates, kept build-aware rather than relying only on the
// marketing version string.
nonisolated func vehicleIsIOS26() -> Bool {
    vehicleSystemVersion.majorVersion == 26
}

nonisolated func vehicleIsIOS27OrLater() -> Bool {
    vehicleSystemVersion.majorVersion >= 27
}

nonisolated func vehicleIsIOS272OrLater() -> Bool {
    if vehicleSystemVersion.majorVersion > 27 { return true }
    if vehicleSystemVersion.majorVersion < 27 { return false }
    return vehicleSystemVersion.minorVersion >= 2
}

/// iOS 27.3 Developer Beta 1 and later builds start at 24C5037i.
/// Compare the kernel build instead of relying on the marketing version so
/// prerelease builds are handled consistently.
nonisolated func vehicleIsIOS273DB1OrLater() -> Bool {
    guard vehicleSystemVersion.majorVersion >= 27 else { return false }
    let build = vehicleBuildNumber()
    guard build != "Unknown" else { return false }
    return build.compare("24C5037i", options: [.numeric, .caseInsensitive]) != .orderedAscending
}

/// iOS 27.3 beta 2 starts at build 24C5049d. The shorter 24C65/24C69
/// release-candidate and public-release builds are later than the beta train.
nonisolated func vehicleIsIOS273DB2OrLater() -> Bool {
    if vehicleSystemVersion.majorVersion > 27 { return true }
    if vehicleSystemVersion.majorVersion < 27 { return false }
    if vehicleSystemVersion.minorVersion > 3 { return true }
    if vehicleSystemVersion.minorVersion < 3 { return false }

    let build = vehicleBuildNumber()
    guard build != "Unknown" else { return false }
    if build.hasPrefix("24C") {
        let suffix = String(build.dropFirst(3)).prefix(while: { $0.isNumber })
        if suffix.count <= 3, let releaseBuild = Int(suffix), releaseBuild >= 60 {
            return true
        }
    }
    return build.compare("24C5049d", options: [.numeric, .caseInsensitive]) != .orderedAscending
}
