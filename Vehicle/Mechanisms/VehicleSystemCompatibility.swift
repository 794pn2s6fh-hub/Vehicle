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

// Device information compatibility checks.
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


// Platform gates are build-aware rather than relying only on the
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

/// ContainerManager changed its bundle-identifier xattr on iOS 27.2.
/// Keep all app-container lookups on the same version-aware metadata reader.
nonisolated func vehicleUsesContainerIdentityXattr() -> Bool {
    vehicleSystemVersion.majorVersion > 27
        || (vehicleSystemVersion.majorVersion == 27 && vehicleSystemVersion.minorVersion >= 2)
}

nonisolated func vehicleContainerBundleIdentifier(at path: String) -> String? {
    let usesIdentity = vehicleUsesContainerIdentityXattr()
    let attribute = usesIdentity
        ? "com.apple.containermanager.identity"
        : "com.apple.containermanager.identifier"

    let required = path.withCString { pathPointer in
        attribute.withCString { attributePointer in
            getxattr(pathPointer, attributePointer, nil, 0, 0, 0)
        }
    }
    guard required > 0, required <= 4096 else { return nil }

    var bytes = [UInt8](repeating: 0, count: Int(required))
    let copied = path.withCString { pathPointer in
        attribute.withCString { attributePointer in
            bytes.withUnsafeMutableBytes { buffer in
                getxattr(pathPointer, attributePointer, buffer.baseAddress, buffer.count, 0, 0)
            }
        }
    }
    guard copied > 0 else { return nil }

    let raw = String(decoding: bytes.prefix(Int(copied)), as: UTF8.self)
        .trimmingCharacters(in: .controlCharacters.union(.whitespacesAndNewlines))
    guard !raw.isEmpty else { return nil }
    guard usesIdentity else { return raw }

    // identity is a newline-delimited descriptor; the bundle identifier is
    // stored on the line marked "identifier:" (normally its final line).
    let lines = raw.split(whereSeparator: \.isNewline)
    let identifierLine = lines.reversed().first(where: {
        $0.localizedCaseInsensitiveContains("identifier:")
    }) ?? lines.last
    guard let identifierLine else { return nil }

    let line = String(identifierLine).trimmingCharacters(in: .whitespacesAndNewlines)
    if let marker = line.range(of: "identifier:", options: .caseInsensitive) {
        let identifier = String(line[marker.upperBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return identifier.isEmpty ? nil : identifier
    }
    return line.isEmpty ? nil : line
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
