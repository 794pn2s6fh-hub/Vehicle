import Foundation
import Darwin

let fsHandlers = FSHandlers()

final class FSHandlers {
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
        hashOnly: Bool = false
    ) -> String {
        let root = containerURL ?? appContainers
        if isIOS27DB1ThroughDB4() {
            let paths = getBadQueryPaths(root.path)
            for path in paths {
                let url = URL(fileURLWithPath: path)
                if containerIdentifier(url) == match {
                    return hashOnly ? url.lastPathComponent : url.path
                }
            }
            return ""
        }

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
        } catch {
            try? FileManager.default.removeItem(at: baselineURL)
            return ""
        }

        // Do not materialize every App Data container path first. pathleak()
        // brute-forces the complete inode range and only then returns its array;
        // PosterBoard needs one result, so stop as soon as its identifier matches.
        let matchedPath = pathleak_first_matching(root.path, UInt64(baselineInfo.st_ino)) { candidate in
            guard let candidate, !candidate.isEmpty else { return false }
            return self.containerIdentifier(URL(fileURLWithPath: candidate)) == match
        }
        guard let matchedPath, !matchedPath.isEmpty else { return "" }
        return hashOnly ? URL(fileURLWithPath: matchedPath).lastPathComponent : matchedPath
    }

    private func getBadQueryPaths(_ path: String) -> [String] {
        var result: [String] = []
        path.withCString { rawPath in
            guard let output = bad_query_list(UnsafeMutablePointer(mutating: rawPath), 10_000_000) else {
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
        let access = wq.grantAccess(path: url.path)
        guard access.0, access.1 >= 0 else { return nil }
        defer { releaseSandboxAccess(access.1) }

        var buffer = [CChar](repeating: 0, count: 512)
        let length = buffer.withUnsafeMutableBufferPointer { pointer in
            getxattr(url.path, "com.apple.containermanager.identifier", pointer.baseAddress, 511, 0, 0)
        }
        guard length > 0 else { return nil }
        let identifier = String(cString: buffer)
        return identifier.isEmpty ? nil : identifier
    }
}
