// SPDX-License-Identifier: GPL-3.0-only
// Shared file access adapter for Vehicle's AirBeep Hotd0g shim.

import Foundation
import Darwin

nonisolated private enum VehicleHotd0gFileAccessError: LocalizedError {
    case failed(stage: String, detail: String)

    var errorDescription: String? {
        switch self {
        case .failed(let stage, let detail):
            return "Hotd0g \(stage): \(detail)"
        }
    }
}

nonisolated enum VehicleHotd0gFileAccess {
    private static let containersRoot = "/private/var/mobile/Containers"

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

    private static func check(_ result: [String: Any]) throws {
        guard result["ok"] as? Bool == true else {
            throw VehicleHotd0gFileAccessError.failed(
                stage: result["stage"] as? String ?? "file operation",
                detail: result["detail"] as? String
                    ?? result["error"] as? String
                    ?? "operation failed"
            )
        }
    }

    /// Reuse an already-consumed parent scope before asking Hotd0g to grant
    /// the same directory again. Container paths use Hotd0g's Photos route;
    /// Library paths keep the LocalStorage FID route.
    static func ensureDirectoryAccess(_ path: String, requireWritable: Bool = false) -> [String: Any] {
        let mode = R_OK | X_OK | (requireWritable ? W_OK : 0)
        let accessible = path.withCString { access($0, mode) == 0 }
        if accessible {
            return ["ok": true, "stage": "done", "resolved": path, "detail": "already accessible"]
        }

        let canonical = (path as NSString).standardizingPath
        let isContainerPath = canonical == containersRoot
            || canonical.hasPrefix(containersRoot + "/")
        let result: [String: Any]
        if isContainerPath {
            let photos = dictionary(hd_photos_grant(canonical))
            if photos["ok"] as? Bool == true {
                result = photos
            } else {
                // Preserve the existing bookmark grant as a fallback for builds
                // where the Photos provider route is unavailable.
                result = dictionary(hd_grant_path(canonical))
            }
        } else {
            result = dictionary(hd_grant_path(canonical))
        }

        guard result["ok"] as? Bool == true else { return result }
        let resolved = result["resolved"] as? String ?? canonical
        let verifyMode = R_OK | X_OK | (requireWritable ? W_OK : 0)
        guard resolved.withCString({ access($0, verifyMode) == 0 }) else {
            return [
                "ok": false,
                "stage": "access",
                "detail": requireWritable
                    ? "Hotd0g returned a grant but the directory is not writable"
                    : "Hotd0g returned a grant but the directory is not readable"
            ]
        }
        return result
    }

    static func read(_ path: String) throws -> Data {
        let result = dictionary(hd_read_file(path))
        try check(result)
        guard let data = result["data"] as? Data else {
            throw VehicleHotd0gFileAccessError.failed(stage: "read", detail: "Hotd0g returned no file data")
        }
        return data
    }

    static func readOptional(_ path: String) throws -> Data? {
        let result = dictionary(hd_read_file(path))
        if result["ok"] as? Bool == true {
            return result["data"] as? Data ?? Data()
        }
        if (result["errnoValue"] as? NSNumber)?.int32Value == ENOENT {
            return nil
        }
        try check(result)
        return nil
    }

    static func remove(_ path: String) throws {
        try check(dictionary(hd_remove_file(path)))
    }

    static func writeCreating(_ path: String, _ data: Data) throws {
        let writeResult = dictionary(hd_write_file(path, data))
        if writeResult["ok"] as? Bool == true { return }

        let stage = writeResult["stage"] as? String ?? "unknown"
        let errnoValue = (writeResult["errnoValue"] as? NSNumber)?.int32Value
        if stage == "open", errnoValue == ENOENT {
            try check(dictionary(hd_create_file_exclusive(path, data)))
            return
        }
        try check(writeResult)
    }
}
