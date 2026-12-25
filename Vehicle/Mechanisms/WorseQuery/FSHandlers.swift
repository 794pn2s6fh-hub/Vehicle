import Foundation
import Darwin

nonisolated let fsHandlers = FSHandlers()

nonisolated final class FSHandlers: @unchecked Sendable {
    // Serialize explicit container lookups and foreground refreshes so two
    // user-triggered resolutions cannot overlap the same low-level mechanism.
    private let directoryEnumerationLock = NSRecursiveLock()

    /// Directory-path enumerator used by the container browser.
    /// It deliberately remains separate from single-container lookup in Vehicle.
    func getWorseQueryDirPaths(_ path: String, maxInode: Int64? = 7_500_000) -> [String] {
        directoryEnumerationLock.lock()
        defer { directoryEnumerationLock.unlock() }
        var pathLimit = UInt64(max(1, maxInode ?? 7_500_000))
        if maxInode == nil {
            let baselineURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(".vehicle-browser-baseline-\(UUID().uuidString)")
            do {
                try "thxforcequit".write(to: baselineURL, atomically: true, encoding: .utf8)
                var baselineInfo = stat()
                guard stat(baselineURL.path, &baselineInfo) == 0 else {
                    try? FileManager.default.removeItem(at: baselineURL)
                    return []
                }
                pathLimit = baselineInfo.st_ino
                try FileManager.default.removeItem(at: baselineURL)
            } catch {
                try? FileManager.default.removeItem(at: baselineURL)
                return []
            }
        }

        if isIOS27DB1ThroughDB4() {
            // Match the compatibility route on DB1-DB4.
            return getDirPaths(path, maxInode: Int64(pathLimit))
        }

        print("(fs) pathleaking \(path), max \(pathLimit)")
        let leakedPaths = pathleak(path, pathLimit) ?? []
        print("(fs) got \(leakedPaths.count) paths via pathleak")
        if leakedPaths.isEmpty {
            print("(fs) got no paths! something went wrong.")
        }
        return leakedPaths
    }

    /// The BadQuery-backed directory enumerator for DB1-DB4.
    func getDirPaths(_ path: String, maxInode: Int64 = 10_000_000) -> [String] {
        directoryEnumerationLock.lock()
        defer { directoryEnumerationLock.unlock() }
        var paths: [String] = []
        path.withCString { rawPath in
            guard let output = bad_query_list(UnsafeMutablePointer(mutating: rawPath), maxInode) else { return }
            defer { free(output) }
            paths = String(cString: output)
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map(String.init)
        }
        return paths
    }
    private let appContainers = URL(fileURLWithPath: "/var/mobile/Containers/Data/Application", isDirectory: true)

    func getContainerPathWithWorseQuery(
        at containerURL: URL? = nil,
        forMatch match: String,
        hashOnly: Bool = false,
        maxInode: UInt64? = nil,
        worseQueryOnly: Bool = false
    ) -> String {
        directoryEnumerationLock.lock()
        defer { directoryEnumerationLock.unlock() }
        let root = containerURL ?? appContainers
        if isIOS27DB1ThroughDB4() {
            let access = worseQueryOnly
                ? WorseQuery.grantAccessWorseQueryOnly(path: root.path)
                : VehicleContainerPathResolver.grantAccess(path: root.path)
            guard access.0, access.1 >= 0 else { return "" }
            defer { releaseSandboxAccess(access.1) }
            let limit = Int64(min(maxInode ?? 10_000_000, UInt64(Int64.max)))
            let paths = getBadQueryPaths(root.path, maxInode: limit)
            for path in paths {
                let url = URL(fileURLWithPath: path)
                if containerIdentifier(url) == match {
                    return hashOnly ? url.lastPathComponent : url.path
                }
            }
            return ""
        }

        let limit: UInt64
        if let maxInode {
            limit = max(1, maxInode)
        } else {
            let baselineURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(".vehicle-wq-baseline-\(UUID().uuidString)")
            var baselineInfo = stat()
            do {
                try "vehicle-baseline".write(to: baselineURL, atomically: true, encoding: .utf8)
                guard stat(baselineURL.path, &baselineInfo) == 0 else {
                    try? FileManager.default.removeItem(at: baselineURL)
                    return ""
                }
                try FileManager.default.removeItem(at: baselineURL)
                limit = UInt64(max(1, baselineInfo.st_ino))
            } catch {
                try? FileManager.default.removeItem(at: baselineURL)
                return ""
            }
        }

        // Grant the App/Data root once. The old implementation requested a new
        // Worse Query extension for every inode candidate, multiplying the cost
        // of pathleak's already expensive inode walk.
        let rootAccess = worseQueryOnly
            ? WorseQuery.grantAccessWorseQueryOnly(path: root.path)
            : VehicleContainerPathResolver.grantAccess(path: root.path)
        guard rootAccess.0, rootAccess.1 >= 0 else { return "" }
        defer { releaseSandboxAccess(rootAccess.1) }

        // pathleak_first_matching returns as soon as the matching bundle ID is
        // found; the finite cap prevents a missed match from scanning forever.
        let matchedPath = pathleak_first_matching(root.path, limit) { candidate in
            guard let candidate, !candidate.isEmpty else { return false }
            return self.containerIdentifier(URL(fileURLWithPath: candidate)) == match
        }
        guard let matchedPath, !matchedPath.isEmpty else { return "" }
        return hashOnly ? URL(fileURLWithPath: matchedPath).lastPathComponent : matchedPath
    }

    private func getBadQueryPaths(_ path: String, maxInode: Int64 = 10_000_000) -> [String] {
        var result: [String] = []
        path.withCString { rawPath in
            guard let output = bad_query_list(UnsafeMutablePointer(mutating: rawPath), maxInode) else {
                return
            }
            defer { free(output) }
            result = String(cString: output)
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map(String.init)
        }
        return result
    }

    private func containerIdentifier(_ url: URL) -> String? {
        vehicleContainerBundleIdentifier(at: url.path)
    }
}


/// Resolves a system application data container without directory scans at launch.
/// Explicit lookup uses Worse Query; Hotd0g's LocalStorage FID route is the fallback.
nonisolated struct VehicleContainerPathResolution: Sendable {
    enum Source: String, Sendable {
        case worseQuery = "worse_query"
        case hotd0g = "hotd0g"
    }

    let path: String
    let source: Source
}

nonisolated enum VehicleContainerPathResolver {
    private static let appDataRoot = "/private/var/mobile/Containers/Data/Application"

    /// Validates a previously saved app-container path without enumerating
    /// Data/Application. Used when returning to a section or repeating an action.
    static func validatedCachedPath(
        _ path: String,
        bundleID: String
    ) -> VehicleContainerPathResolution? {
        guard !path.isEmpty,
              !bundleID.isEmpty,
              path.hasPrefix("/var/mobile/Containers/Data/Application/")
                || path.hasPrefix(appDataRoot + "/") else { return nil }

        let access = grantAccess(path: path)
        guard access.0 else { return nil }
        defer { if access.1 >= 0 { releaseSandboxAccess(access.1) } }
        guard vehicleContainerBundleIdentifier(at: path) == bundleID else { return nil }
        return VehicleContainerPathResolution(
            path: path,
            source: access.2 == "hotd0g" ? .hotd0g : .worseQuery
        )
    }

    static func resolve(
        bundleID: String,
        maxInode: UInt64? = nil,
        allowHotd0gFallback: Bool = true
    ) -> VehicleContainerPathResolution? {
        guard !bundleID.isEmpty else { return nil }

        // When the launch-time Hotd0g probe failed, PosterBoard resolution is
        // strictly Worse Query-only. Without its signed App Group, fail closed.
        guard WorseQuery.hasActiveAppGroup else {
            guard allowHotd0gFallback,
                  let hotd0gPath = resolveWithHotd0g(bundleID: bundleID) else { return nil }
            return VehicleContainerPathResolution(path: hotd0gPath, source: .hotd0g)
        }

        let worseQueryPath = fsHandlers.getContainerPathWithWorseQuery(
            forMatch: bundleID,
            maxInode: maxInode,
            worseQueryOnly: !allowHotd0gFallback
        )
        if !worseQueryPath.isEmpty {
            return VehicleContainerPathResolution(path: worseQueryPath, source: .worseQuery)
        }

        guard allowHotd0gFallback,
              let hotd0gPath = resolveWithHotd0g(bundleID: bundleID) else { return nil }
        return VehicleContainerPathResolution(path: hotd0gPath, source: .hotd0g)
    }

    /// Grants access using the previous Worse Query-first behavior by default.
    /// Apply paths may explicitly prefer a Hotd0g grant without changing how
    /// the container path itself is discovered.
    static func grantAccess(
        path: String,
        preferHotd0g: Bool = false,
        allowHotd0g: Bool = true
    ) -> (Bool, Int64, String) {
        let isContainerPath = path.contains("/var/mobile/Containers/")
            || path.hasPrefix("/private/var/mobile/Containers/")

        // Container paths used by Custom Keypads and PosterBoard must not go
        // through WorseQuerySwift's Photos/FileProvider fallback. Prefer the
        // exact LocalStorage FID grant; when unavailable, use the explicit
        // Worse Query-only path (which does not invoke Photos).
        if isContainerPath {
            if allowHotd0g {
                let localStorage = hotd0gGrant(path: path)
                if localStorage.0 { return localStorage }
                guard WorseQuery.hasActiveAppGroup else { return localStorage }
                let worseQuery = WorseQuery.grantAccessWorseQueryOnly(path: path)
                if worseQuery.0, worseQuery.1 >= 0 { return worseQuery }
                return (false, -1, worseQuery.2.isEmpty ? localStorage.2 : worseQuery.2)
            }
            return WorseQuery.grantAccessWorseQueryOnly(path: path)
        }

        if !allowHotd0g {
            return WorseQuery.grantAccessWorseQueryOnly(path: path)
        }
        if !WorseQuery.hasActiveAppGroup {
            return hotd0gGrant(path: path)
        }

        if preferHotd0g {
            let hotd0g = hotd0gGrant(path: path)
            if hotd0g.0 { return hotd0g }
            let worseQuery = WorseQuery.grantAccess(path: path)
            if worseQuery.0, worseQuery.1 >= 0 {
                return (true, worseQuery.1, "worse_query")
            }
            let detail = worseQuery.2.isEmpty ? hotd0g.2 : worseQuery.2
            return (false, -1, detail)
        }

        let worseQuery = WorseQuery.grantAccess(path: path)
        if worseQuery.0, worseQuery.1 >= 0 {
            return (true, worseQuery.1, "worse_query")
        }

        let hotd0g = hotd0gGrant(path: path)
        if hotd0g.0 { return hotd0g }
        let detail = hotd0g.2.isEmpty ? worseQuery.2 : hotd0g.2
        return (false, -1, detail)
    }

    private static func hotd0gGrant(path: String) -> (Bool, Int64, String) {
        let isContainerPath = path.contains("/var/mobile/Containers/")
            || path.hasPrefix("/private/var/mobile/Containers/")
        // For app containers prefer LocalStorage's exact fid lookup. Do not
        // route these paths through Photos' FileProvider carrier bookmark.
        let primary = dictionary(isContainerPath ? hd_fid_grant(path) : hd_grant_path(path))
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

    private static func resolveWithHotd0g(bundleID: String) -> String? {
        // Use the LocalStorage FID route for Containers. The Photos FileProvider
        // route depends on a carrier bookmark and can fall back to iCloud Drive,
        // which is not a reliable way to identify an installed app container.
        let rootGrant = dictionary(hd_fid_grant(appDataRoot))
        guard rootGrant["ok"] as? Bool == true else { return nil }
        let accessibleRoot = [rootGrant["resolved"] as? String, rootGrant["url"] as? String]
            .compactMap { $0 }
            .first(where: { !$0.isEmpty }) ?? appDataRoot

        let listing = dictionary(hd_list(accessibleRoot))
        guard listing["ok"] as? Bool == true,
              let entries = listing["entries"] as? [[AnyHashable: Any]] else { return nil }

        for entry in entries.sorted(by: {
            (($0["name"] as? String) ?? "").localizedStandardCompare(
                ($1["name"] as? String) ?? ""
            ) == .orderedAscending
        }) {
            guard let name = entry["name"] as? String,
                  !name.isEmpty, !name.hasPrefix("."),
                  (entry["isDir"] as? Bool == true || entry["linkIsDir"] as? Bool == true) else {
                continue
            }

            let candidate = (entry["path"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (accessibleRoot as NSString).appendingPathComponent(name)
            if vehicleContainerBundleIdentifier(at: candidate) == bundleID {
                return (appDataRoot as NSString).appendingPathComponent(name)
            }

            // Some providers return only the directory name from the parent
            // listing; acquire the exact child FID before reading its xattr.
            let childGrant = dictionary(hd_fid_grant(candidate))
            guard childGrant["ok"] as? Bool == true else { continue }
            let accessibleCandidate = [childGrant["resolved"] as? String, childGrant["url"] as? String]
                .compactMap { $0 }
                .first(where: { !$0.isEmpty }) ?? candidate
            guard vehicleContainerBundleIdentifier(at: accessibleCandidate) == bundleID else { continue }
            return (appDataRoot as NSString).appendingPathComponent(name)
        }
        return nil
    }

    private static func containerIdentifier(at path: String) -> String? {
        vehicleContainerBundleIdentifier(at: path)
    }

    private static func dictionary(_ value: Any?) -> [String: Any] {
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
}
