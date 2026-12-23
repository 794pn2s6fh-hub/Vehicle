// SPDX-License-Identifier: GPL-3.0-only
//
//  StatusBarHotd0g.swift
//  File-access adapter for Vehicle's existing AirBeep Hotd0g shim.
//
//  Status-bar writes use the same Hotd0g file primitives as Cards Override.
//  This adapter intentionally does not use Airlift or a pairing file.

import Foundation
import Darwin

nonisolated private enum StatusBarHotd0gError: LocalizedError {
    case failed(stage: String, detail: String)

    var errorDescription: String? {
        switch self {
        case .failed(let stage, let detail):
            return "Hotd0g \(stage): \(detail)"
        }
    }
}

nonisolated enum StatusBarHotd0g {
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
            let stage = result["stage"] as? String ?? "unknown"
            let detail = result["detail"] as? String
                ?? result["error"] as? String
                ?? "operation failed"
            throw StatusBarHotd0gError.failed(stage: stage, detail: detail)
        }
    }

    /// Reads a complete file, returning nil only when the leaf does not exist.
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

    /// Replaces an existing file, or creates a missing leaf without overwriting
    /// a file that appeared between the write and create attempts.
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

    /// Removes a leaf using the same granted file-access route as Apply.
    static func remove(_ path: String) throws {
        try check(dictionary(hd_remove_file(path)))
    }
}
