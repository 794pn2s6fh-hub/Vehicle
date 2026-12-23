//
//  WorseQuerySwift.swift
//  Erosion
//
//  Created by lunginspector on 8/14/26.
//  Made Worse by Skadz on 11/7/26.
//

import Foundation

let wq = WorseQuery()
var group = "group.com.ceoca.Vehicle.WQ"

class WorseQuery {
    // worse_query temporarily replaces the App Group's Library/Caches symlink.
    // Serialize that critical section across every caller so concurrent WQ
    // grants and file-browser metadata reads cannot race.
    nonisolated private static let accessLock = NSRecursiveLock()

    nonisolated static let fallbackGroupIdentifier = "group.com.ceoca.Vehicle.WQ"

    nonisolated static func resolvedAppGroupIdentifier() -> String? {
        guard let task = SecTaskCreateFromSelf(nil),
              let entitlement = SecTaskCopyValueForEntitlement(
                task,
                "com.apple.security.application-groups" as CFString,
                nil
              ) else { return nil }
        let groups = entitlement as? [String] ?? []
        // Like Erosion, resolve the App Group from the signed process entitlement.
        // Also require iOS to expose its shared container before treating it as active.
        return groups.first(where: { identifier in
            !identifier.isEmpty
                && FileManager.default.containerURL(
                    forSecurityApplicationGroupIdentifier: identifier
                ) != nil
        })
    }

    nonisolated static var hasActiveAppGroup: Bool {
        resolvedAppGroupIdentifier() != nil
    }

    nonisolated private static func dictionary(_ value: Any?) -> [String: Any] {
        if let value = value as? [String: Any] { return value }
        if let value = value as? NSDictionary {
            var result: [String: Any] = [:]
            for (key, item) in value {
                if let key = key as? String { result[key] = item }
            }
            return result
        }
        return [:]
    }

    nonisolated private static func hotd0gGrant(path: String) -> (Bool, Int64, String) {
        let isContainerPath = path.contains("/var/mobile/Containers/")
            || path.hasPrefix("/private/var/mobile/Containers/")
        let primary = dictionary(isContainerPath ? hd_photos_grant(path) : hd_grant_path(path))
        if primary["ok"] as? Bool == true { return (true, -1, "hotd0g") }
        if isContainerPath {
            let alternate = dictionary(hd_grant_path(path))
            if alternate["ok"] as? Bool == true { return (true, -1, "hotd0g") }
            return (false, -1, alternate["detail"] as? String
                ?? alternate["error"] as? String
                ?? primary["detail"] as? String
                ?? primary["error"] as? String
                ?? "Hotd0g could not grant the path")
        }
        return (false, -1, primary["detail"] as? String
            ?? primary["error"] as? String
            ?? "Hotd0g could not grant the path")
    }

    func getAppGroup() -> String {
        Self.resolvedAppGroupIdentifier() ?? Self.fallbackGroupIdentifier
    }

    /// A log-only representation. Do not claim the source project's fallback
    /// identifier was actually resolved from this installation's entitlements.
    func appGroupLogValue() -> String {
        Self.resolvedAppGroupIdentifier() ?? "unknown"
    }

    func grantAccess(path: String) -> (Bool, Int64, String) {
        Self.grantAccess(path: path, groupIdentifier: group)
    }

    /// Background-safe convenience entry point using this installation's
    /// effective App Group entitlement rather than a potentially stale global.
    nonisolated static func grantAccess(path: String) -> (Bool, Int64, String) {
        guard let identifier = Self.resolvedAppGroupIdentifier() else {
            return Self.hotd0gGrant(path: path)
        }
        return Self.grantAccess(path: path, groupIdentifier: identifier)
    }

    /// Explicit Worse Query-only path used when Hotd0g is unavailable. Unlike
    /// grantAccess(path:), this never falls back to a Hotd0g grant.
    nonisolated static func grantAccessWorseQueryOnly(path: String) -> (Bool, Int64, String) {
        guard let identifier = Self.resolvedAppGroupIdentifier(),
              Self.hasActiveAppGroup,
              Self.resolvedAppGroupIdentifier() == identifier else {
            return (false, -1, "Worse Query requires an active signed App Group entitlement")
        }
        return Self.performWorseQueryGrant(path: path, groupIdentifier: identifier)
    }

    /// Nonisolated entry point for background filesystem work. The caller passes
    /// the already-resolved group identifier, avoiding a hop to MainActor.
    nonisolated static func grantAccess(
        path: String,
        groupIdentifier: String
    ) -> (Bool, Int64, String) {
        guard Self.hasActiveAppGroup,
              Self.resolvedAppGroupIdentifier() == groupIdentifier else {
            return Self.hotd0gGrant(path: path)
        }
        return Self.performWorseQueryGrant(path: path, groupIdentifier: groupIdentifier)
    }

    nonisolated private static func performWorseQueryGrant(
        path: String,
        groupIdentifier: String
    ) -> (Bool, Int64, String) {
        if isIOS27DB1ThroughDB4() {
            // This matches the legacy BadQuery route from the supplied source.
            // DB1-DB4 use its SystemGroup query; newer builds retain WorseQuery.
            return BadQuery.grantAccessHandle(path: path)
        }

        accessLock.lock()
        defer { accessLock.unlock() }

        let usesAlternateFlags = path.contains("/var/mobile/Containers/Shared/AppGroup")
            && ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26
        let result = worse_query(path, groupIdentifier, usesAlternateFlags, false)

        guard result >= 0 else {
            let errorString: String
            switch result {
            case -1: errorString = "failed to access the selected App Group container"
            case -2: errorString = "failed to resolve container-manager / sandbox functions"
            case -3: errorString = "failed to create the container query"
            case -4: errorString = "failed to create the temporary App Group Caches symlink"
            case -5: errorString = "container-manager rejected the query"
            case -6: errorString = "kernel refused the sandbox extension"
            case -255: errorString = "target does not exist (Worse Query requires an existing target)"
            default: errorString = "Worse Query returned an error handle"
            }
            return (false, result, errorString)
        }

        return (true, result, "succeeded")
    }


}


/// Releases a sandbox extension returned by the selected compatibility backend.
/// DB1-DB4 grants come from bad_query; every other OS/build keeps WorseQuery.
nonisolated func releaseSandboxAccess(_ handle: Int64) {
    guard handle >= 0 else { return }
    if isIOS27DB1ThroughDB4() {
        bad_query_release(handle)
    } else {
        worse_query_release(handle)
    }
}

