import Foundation
import Darwin

let vehicleSystemVersion = ProcessInfo.processInfo.operatingSystemVersion

func vehicleBuildNumber() -> String {
    var value = [CChar](repeating: 0, count: 32)
    var length = size_t(value.count - 1)
    guard sysctlbyname("kern.osversion", &value, &length, nil, 0) == 0,
          let build = String(validatingUTF8: value) else { return "Unknown" }
    return build
}

// Preserved from Erosion's DeviceInfoHelpers compatibility checks.
func raveSupported() -> Bool {
    ["24A5355q", "24A5370h", "24A5380h", "24A5390f", "24A5380l"].contains(vehicleBuildNumber())
}

func isAirliftCompatibilityMode() -> Bool {
    vehicleSystemVersion.majorVersion == 27 && !raveSupported()
}

func isIOS27DB1ThroughDB4() -> Bool {
    guard vehicleSystemVersion.majorVersion == 27 else { return false }
    return ["24A5355q", "24A5370h", "24A5380h", "24A5390f"].contains(vehicleBuildNumber())
}

func airliftUIAccessRequired() -> Bool {
    guard vehicleSystemVersion.majorVersion == 27 else { return false }
    return isAirliftCompatibilityMode()
}


// Erosion's platform gates, kept build-aware rather than relying only on the
// marketing version string.
func vehicleIsIOS26() -> Bool {
    vehicleSystemVersion.majorVersion == 26
}

func vehicleIsIOS27OrLater() -> Bool {
    vehicleSystemVersion.majorVersion >= 27
}

func vehicleIsIOS272OrLater() -> Bool {
    if vehicleSystemVersion.majorVersion > 27 { return true }
    if vehicleSystemVersion.majorVersion < 27 { return false }
    return vehicleSystemVersion.minorVersion >= 2
}

/// Mirrors Erosion's unsupported-build gate (DeviceInfoHelpers.swift).
/// Builds newer than 24C5049f are blocked at launch.
func vehicleIsUnsupportedBuild() -> Bool {
    let build = vehicleBuildNumber()
    guard build != "Unknown" else { return false }
    return build.compare("24C5049f", options: [.numeric, .caseInsensitive]) == .orderedDescending
}
