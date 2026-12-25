// Resolution file-access bridge ported from the user-supplied ResSet27 Hotd0gBridge.
// Uses Vehicle's existing Hotd0gShim and the same LocalStorage FID grant flow.

import Foundation
import Darwin

nonisolated private enum VehicleResSet27Hotd0gBridgeError: LocalizedError {
    case notConnected(String)
    case outsideHotd0gScope(String)
    case grantFailed(String, String)
    case ioFailed(String, String)
    case invalidPlist(String)

    var errorDescription: String? {
        switch self {
        case .notConnected(let detail):
            return "VoiceShortcuts XPC not connected: \(detail)"
        case .outsideHotd0gScope(let path):
            return "Path '\(path)' is outside Hotd0g's /var/mobile/{Library,Media,Containers} scope."
        case .grantFailed(let path, let reason):
            return "Hotd0g grant failed for '\(path)': \(reason)"
        case .ioFailed(let path, let reason):
            return "I/O failed for '\(path)': \(reason)"
        case .invalidPlist(let path):
            return "Could not decode property list at '\(path)'."
        }
    }
}

nonisolated private final class VehicleResSet27GrantState: @unchecked Sendable {
    let lock = NSLock()
    var grantedPaths = Set<String>()
}

/// ResSet27's path-access strategy, kept separate from Vehicle's AirBeep writer.
/// The important behavior is the ancestor walk using hd_fid_grant, followed by
/// a real lstat/access check on the requested path.
nonisolated enum VehicleResSet27Hotd0gBridge {
    private static let state = VehicleResSet27GrantState()
    private static let fileManager = FileManager.default

    static func normalize(_ path: String) -> String {
        let standardized = (path as NSString).standardizingPath
        if standardized == "/var" || standardized.hasPrefix("/var/") {
            return "/private" + standardized
        }
        return standardized
    }

    static func isWithinHotd0gScope(_ path: String) -> Bool {
        let normalized = normalize(path)
        let roots = [
            "/private/var/mobile/Library",
            "/private/var/mobile/Media",
            "/private/var/mobile/Containers"
        ]
        return roots.contains { normalized == $0 || normalized.hasPrefix($0 + "/") }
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

    private static func ensureConnected() throws {
        let result = dictionary(hd_connect())
        guard result["ok"] as? Bool == true else {
            throw VehicleResSet27Hotd0gBridgeError.notConnected(
                result["error"] as? String ?? result["control"] as? String ?? "unknown connection error"
            )
        }
    }

    private static func checkAccess(_ path: String, requireWritable: Bool) -> Bool {
        var info = stat()
        if lstat(path, &info) == 0 {
            let readable = access(path, R_OK) == 0
            let writable = !requireWritable || access(path, W_OK) == 0
            return readable && writable
        }

        // For a not-yet-created leaf, check the nearest existing ancestor.
        var current = (path as NSString).deletingLastPathComponent
        while current.count > 1 {
            if lstat(current, &info) == 0 {
                let readable = access(current, R_OK) == 0
                let writable = !requireWritable || access(current, W_OK) == 0
                return readable && writable
            }
            current = (current as NSString).deletingLastPathComponent
        }
        return false
    }

    private static func alreadyGranted(_ path: String) -> Bool {
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.grantedPaths.contains(path)
    }

    private static func recordGrant(_ path: String) {
        state.lock.lock()
        state.grantedPaths.insert(path)
        state.lock.unlock()
    }

    /// Hotd0g's file-read path grants the containing directory, not an individual
    /// preference plist. Directories remain their own grant target; files and
    /// not-yet-created leaves use their parent directory.
    private static func grantDirectory(for path: String) -> String {
        var info = stat()
        if lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR {
            return path
        }
        let parent = (path as NSString).deletingLastPathComponent
        return parent.isEmpty ? path : parent
    }

    static func ensureAccess(to rawPath: String, requireWritable: Bool = false) throws {
        let path = normalize(rawPath)

        // App container and temporary directory remain directly accessible.
        if path.hasPrefix(normalize(NSHomeDirectory())) ||
            path.hasPrefix(normalize(NSTemporaryDirectory())) {
            return
        }

        guard isWithinHotd0gScope(path) else {
            throw VehicleResSet27Hotd0gBridgeError.outsideHotd0gScope(rawPath)
        }

        if checkAccess(path, requireWritable: requireWritable) { return }
        try ensureConnected()

        let grantPath = grantDirectory(for: path)
        if grantPath.hasPrefix("/private/var/mobile/Media") ||
            grantPath.hasPrefix("/private/var/mobile/Containers") {
            try grantPhotosRoute(for: grantPath, requireWritable: requireWritable)
        } else {
            try grantFidRoute(for: grantPath, requireWritable: requireWritable)
        }

        // The granted parent must expose the originally requested item too.
        guard checkAccess(path, requireWritable: requireWritable) else {
            throw VehicleResSet27Hotd0gBridgeError.grantFailed(path, "parent directory was granted but the requested path remains inaccessible")
        }
    }

    /// Exact ResSet27 LocalStorage route: grant the requested item first, then
    /// walk toward /var/mobile/Library until the requested path becomes usable.
    private static func grantFidRoute(
        for path: String,
        requireWritable: Bool,
        priorError: String? = nil
    ) throws {
        var candidates: [String] = []
        var current = path
        while current.hasPrefix("/private/var/mobile/") {
            candidates.append(current)
            if current == "/private/var/mobile/Library" ||
                current == "/private/var/mobile/Media" ||
                current == "/private/var/mobile/Containers" {
                break
            }
            let parent = (current as NSString).deletingLastPathComponent
            if parent == current { break }
            current = parent
        }

        var lastError = priorError ?? "no matching inode"
        for candidate in candidates {
            if alreadyGranted(candidate) && checkAccess(path, requireWritable: requireWritable) {
                return
            }

            let result = dictionary(hd_fid_grant(candidate))
            if result["ok"] as? Bool == true {
                recordGrant(candidate)
                if checkAccess(path, requireWritable: requireWritable) {
                    return
                }
            } else {
                let detail = result["detail"] as? String
                let stage = result["stage"] as? String
                if let detail, !detail.isEmpty {
                    lastError = detail
                } else if let stage, !stage.isEmpty {
                    lastError = stage
                }
            }
        }

        if checkAccess(path, requireWritable: requireWritable) { return }
        throw VehicleResSet27Hotd0gBridgeError.grantFailed(path, lastError)
    }

    /// ResSet27 also tries PhotosFileProvider for Media/Containers and falls back
    /// to the LocalStorage FID route. Included here for parity with its bridge.
    private static func grantPhotosRoute(for path: String, requireWritable: Bool) throws {
        let target: String
        if path == "/private/var/mobile/Containers" {
            target = "/private/var/mobile/Containers/Data/Application"
        } else {
            target = path
        }

        var candidate = target
        var lastDetail = "unknown error"
        while candidate == "/private/var/mobile/Media" ||
            candidate.hasPrefix("/private/var/mobile/Media/") ||
            candidate.hasPrefix("/private/var/mobile/Containers/") {
            if alreadyGranted(candidate) && checkAccess(path, requireWritable: requireWritable) {
                return
            }

            let result = dictionary(hd_photos_grant(candidate))
            if result["ok"] as? Bool == true {
                recordGrant(candidate)
                if checkAccess(path, requireWritable: requireWritable) { return }
            }
            lastDetail = result["error"] as? String ?? result["detail"] as? String ?? "refused"

            if candidate == "/private/var/mobile/Media" ||
                candidate == "/private/var/mobile/Containers/Data/Application" {
                break
            }
            let parent = (candidate as NSString).deletingLastPathComponent
            if parent == "/private/var/mobile/Containers" { break }
            candidate = parent
        }

        try grantFidRoute(for: path, requireWritable: requireWritable, priorError: lastDetail)
    }

    static func fileExists(at rawPath: String) -> Bool {
        let path = normalize(rawPath)
        try? ensureAccess(to: path, requireWritable: false)
        return fileManager.fileExists(atPath: path)
    }

    private static func readGrantedData(at path: String) throws -> Data {
        do {
            return try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            // Same ResSet27 fallback to the shim's POSIX status/read primitives.
            let status = dictionary(hd_status(path))
            let size = (status["size"] as? NSNumber)?.uint64Value ?? 0
            if size > 0 {
                let readResult = dictionary(hd_read(path, 0, size))
                if readResult["ok"] as? Bool == true,
                   let data = readResult["data"] as? Data {
                    return data
                }
            }
            throw VehicleResSet27Hotd0gBridgeError.ioFailed(path, error.localizedDescription)
        }
    }

    static func readData(at rawPath: String) throws -> Data {
        let path = normalize(rawPath)
        try ensureAccess(to: path, requireWritable: false)
        return try readGrantedData(at: path)
    }

    static func readOptionalData(at rawPath: String) throws -> Data? {
        let path = normalize(rawPath)
        try ensureAccess(to: path, requireWritable: false)
        guard fileManager.fileExists(atPath: path) else { return nil }
        // Access was already granted above. Do not trigger a second FID walk
        // through readData() for the same optional preference read.
        return try readGrantedData(at: path)
    }

    static func writeData(_ data: Data, to rawPath: String) throws {
        let path = normalize(rawPath)
        let parent = (path as NSString).deletingLastPathComponent

        if !parent.isEmpty {
            try ensureAccess(to: parent, requireWritable: true)
            if !fileManager.fileExists(atPath: parent) {
                try createDirectory(at: parent)
            }
        }

        try ensureAccess(to: path, requireWritable: true)
        do {
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            do {
                try data.write(to: URL(fileURLWithPath: path), options: [])
            } catch let fallbackError {
                throw VehicleResSet27Hotd0gBridgeError.ioFailed(path, fallbackError.localizedDescription)
            }
        }
    }

    static func removeItem(at rawPath: String) throws {
        let path = normalize(rawPath)
        try ensureAccess(to: path, requireWritable: true)
        guard fileManager.fileExists(atPath: path) else { return }
        do {
            try fileManager.removeItem(atPath: path)
        } catch {
            throw VehicleResSet27Hotd0gBridgeError.ioFailed(path, error.localizedDescription)
        }
    }

    static func createDirectory(at rawPath: String) throws {
        let path = normalize(rawPath)
        try ensureAccess(to: path, requireWritable: true)
        do {
            try fileManager.createDirectory(atPath: path, withIntermediateDirectories: true)
        } catch {
            throw VehicleResSet27Hotd0gBridgeError.ioFailed(path, error.localizedDescription)
        }
    }

    static func readPlist(at path: String) throws -> [String: Any] {
        let data = try readData(at: path)
        guard let object = try PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        ) as? [String: Any] else {
            throw VehicleResSet27Hotd0gBridgeError.invalidPlist(path)
        }
        return object
    }

    static func writePlist(
        _ dictionary: [String: Any],
        to path: String,
        format: PropertyListSerialization.PropertyListFormat = .binary
    ) throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: dictionary,
            format: format,
            options: 0
        )
        try writeData(data, to: path)
    }
}
