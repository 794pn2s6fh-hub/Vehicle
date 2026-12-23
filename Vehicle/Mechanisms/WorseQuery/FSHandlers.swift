import Foundation
import Darwin

nonisolated let fsHandlers = FSHandlers()

nonisolated final class FSHandlers: @unchecked Sendable {
    // Serialize path enumeration so launch prefetch and foreground refreshes
    // cannot overlap the same low-level discovery mechanism.
    private let directoryEnumerationLock = NSRecursiveLock()

    /// Erosion's original directory-path enumerator used by its container browser.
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
            // Match Erosion's compatibility route on DB1-DB4.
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

    /// The BadQuery-backed directory enumerator retained by Erosion for DB1-DB4.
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
        maxInode: UInt64? = 2_000_000,
        worseQueryOnly: Bool = false
    ) -> String {
        directoryEnumerationLock.lock()
        defer { directoryEnumerationLock.unlock() }
        let root = containerURL ?? appContainers
        if isIOS27DB1ThroughDB4() {
            let access = worseQueryOnly
                ? WorseQuery.grantAccessWorseQueryOnly(path: root.path)
                : WorseQuery.grantAccess(path: root.path)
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
            : WorseQuery.grantAccess(path: root.path)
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
        var buffer = [CChar](repeating: 0, count: 512)
        let length = buffer.withUnsafeMutableBufferPointer { pointer in
            getxattr(url.path, "com.apple.containermanager.identifier", pointer.baseAddress, 511, 0, 0)
        }
        guard length > 0 else { return nil }
        let identifier = String(cString: buffer)
        return identifier.isEmpty ? nil : identifier
    }
}


/// Resolves a system application data container without MobileInstallationProxy.
/// Worse Query is tried first; Hotd0g's Photos FileProvider traversal is the silent fallback.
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

    static func resolve(
        bundleID: String,
        maxInode: UInt64 = 2_000_000,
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
        if !allowHotd0g {
            return WorseQuery.grantAccessWorseQueryOnly(path: path)
        }
        if !WorseQuery.hasActiveAppGroup {
            return hotd0gGrant(path: path)
        }

        if preferHotd0g {
            let hotd0g = dictionary(hd_photos_grant(path))
            if hotd0g["ok"] as? Bool == true {
                return (true, -1, "hotd0g")
            }
            let worseQuery = WorseQuery.grantAccess(path: path)
            if worseQuery.0, worseQuery.1 >= 0 {
                return (true, worseQuery.1, "worse_query")
            }
            let detail = worseQuery.2.isEmpty
                ? (hotd0g["error"] as? String ?? hotd0g["detail"] as? String ?? "access failed")
                : worseQuery.2
            return (false, -1, detail)
        }

        let worseQuery = WorseQuery.grantAccess(path: path)
        if worseQuery.0, worseQuery.1 >= 0 {
            return (true, worseQuery.1, "worse_query")
        }

        let hotd0g = dictionary(hd_photos_grant(path))
        if hotd0g["ok"] as? Bool == true {
            return (true, -1, "hotd0g")
        }
        let detail = hotd0g["error"] as? String
            ?? hotd0g["detail"] as? String
            ?? worseQuery.2
        return (false, -1, detail)
    }

    private static func hotd0gGrant(path: String) -> (Bool, Int64, String) {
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

    private static func resolveWithHotd0g(bundleID: String) -> String? {
        let rootGrant = dictionary(hd_photos_grant(appDataRoot))
        guard rootGrant["ok"] as? Bool == true else { return nil }
        let accessibleRoot = rootGrant["url"] as? String ?? appDataRoot
        guard let identifiers = try? FileManager.default.contentsOfDirectory(atPath: accessibleRoot) else {
            return nil
        }

        for identifier in identifiers.sorted() {
            let candidate = appDataRoot + "/" + identifier
            let candidateThroughRoot = (accessibleRoot as NSString).appendingPathComponent(identifier)
            if containerIdentifier(at: candidateThroughRoot) == bundleID {
                return candidate
            }
            // A parent grant is normally sufficient, but the child-level grant
            // covers providers that issue non-recursive access for this root.
            let grant = dictionary(hd_photos_grant(candidate))
            guard grant["ok"] as? Bool == true else { continue }
            let accessibleCandidate = grant["url"] as? String ?? candidate
            guard containerIdentifier(at: accessibleCandidate) == bundleID else { continue }
            return candidate
        }
        return nil
    }

    private static func containerIdentifier(at path: String) -> String? {
        var length = getxattr(path, "com.apple.containermanager.identifier", nil, 0, 0, 0)
        if length <= 0 || length > 4096 { return nil }
        var bytes = [UInt8](repeating: 0, count: Int(length))
        length = bytes.withUnsafeMutableBytes { buffer in
            getxattr(path, "com.apple.containermanager.identifier", buffer.baseAddress, buffer.count, 0, 0)
        }
        guard length > 0 else { return nil }
        let data = Data(bytes.prefix(Int(length)))
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters)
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
