// SPDX-License-Identifier: GPL-3.0-only
// Hotd0g-backed Passcode TelephonyUI access, based on hotd0g-wallet's
// PasscodeThemeInstaller target discovery and file naming.

import Foundation
import UIKit
import Darwin

nonisolated struct VehicleHotd0gPasscodeScan: Sendable {
    let directory: String
    let dataByDigit: [String: Data]
    let fileCount: Int
}

nonisolated struct VehicleHotd0gPasscodeApplyResult: Sendable {
    let written: Int
    let targetDirectoryCount: Int
}

nonisolated struct VehicleHotd0gPasscodeResetResult: Sendable {
    let removed: Int
    let failed: Int
    let targetDirectoryCount: Int
}

nonisolated private enum VehicleHotd0gPasscodeError: LocalizedError {
    case operation(String)

    var errorDescription: String? {
        switch self {
        case .operation(let message): return message
        }
    }
}

nonisolated enum VehicleHotd0gPasscodeStore {
    private static let digitSuffixes: [Int: String] = [
        0: "0---", 1: "1---", 2: "2-A B C--", 3: "3-D E F--", 4: "4-G H I--",
        5: "5-J K L--", 6: "6-M N O--", 7: "7-P Q R S--", 8: "8-T U V--", 9: "9-W X Y Z--"
    ]
    // Match the previous Passcode target list: write only the currently selected
    // prefix (detected or manually entered), not the pre-generated locale matrix.
    private static var locales: [String] { [DialerPasscodePrefix.currentCode] }
    private static let variants = ["white.png", "white-bold.png"]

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

    private static func isDirectory(_ entry: [AnyHashable: Any]) -> Bool {
        (entry["isDir"] as? Bool == true) || (entry["linkIsDir"] as? Bool == true)
    }

    private static func grantSystemTelephonyUI() -> String? {
        let attempts: [(String, String)] = [
            ("/private/var/mobile/Library/Caches/TelephonyUI-10", ""),
            ("/private/var/mobile/Library/Caches", "/TelephonyUI-10"),
            ("/private/var/mobile/Library", "/Caches/TelephonyUI-10")
        ]

        for (grantPath, suffix) in attempts {
            let grant = dictionary(hd_fid_grant(grantPath))
            let resolved = grant["resolved"] as? String ?? ""
            guard grant["ok"] as? Bool == true, !resolved.isEmpty else { continue }

            let target = resolved + suffix
            _ = hd_mkdir(target)
            let status = dictionary(hd_status(target))
            if status["writable"] as? Bool == true { return target }
        }
        return nil
    }

    /// Samae-style discovery: grant the Data/Application directory, enumerate its
    /// containers, and inspect their TelephonyUI cache directories directly. This
    /// replaces the old 1.2-million-inode search with bounded inode lookup plus
    /// parent-directory traversal in Hotd0gShim.
    private static func appContainerTelephonyUIDirectories() -> [String] {
        let rootPath = "/private/var/mobile/Containers/Data/Application"
        let rootGrant = dictionary(hd_fid_grant(rootPath))
        guard rootGrant["ok"] as? Bool == true else { return [] }
        let rootURL = rootGrant["resolved"] as? String ?? rootPath
        let rootListing = dictionary(hd_list(rootURL))
        guard rootListing["ok"] as? Bool == true,
              let containers = rootListing["entries"] as? [[AnyHashable: Any]] else { return [] }

        var found: [String] = []
        var seen = Set<String>()
        var phoneContainerURL: String?
        let orderedContainers = containers.sorted {
            (($0["name"] as? String) ?? "").localizedStandardCompare(($1["name"] as? String) ?? "") == .orderedAscending
        }

        for entry in orderedContainers {
            guard let name = entry["name"] as? String, !name.hasPrefix("."), isDirectory(entry) else { continue }
            let containerPath = entry["path"] as? String ?? rootURL + "/" + name
            let containerGrant = dictionary(hd_fid_grant(containerPath))
            guard containerGrant["ok"] as? Bool == true else { continue }
            let containerURL = containerGrant["resolved"] as? String ?? containerPath

            // Samae's fallback selects the container whose metadata identifies
            // the Phone app when no populated TelephonyUI cache exists.
            let metadataPath = containerURL + "/.com.apple.mobile_container_manager.metadata.plist"
            let metadataResult = dictionary(hd_read(metadataPath, 0, 131_072))
            if let metadata = metadataResult["data"] as? Data,
               let object = try? PropertyListSerialization.propertyList(from: metadata, options: [], format: nil),
               let values = object as? [String: Any],
               values["MCMMetadataIdentifier"] as? String == "com.apple.mobilephone" {
                phoneContainerURL = containerURL
            }

            let cachesPath = containerURL + "/Library/Caches"
            let cachesGrant = dictionary(hd_fid_grant(cachesPath))
            guard cachesGrant["ok"] as? Bool == true else { continue }
            let cachesURL = cachesGrant["resolved"] as? String ?? cachesPath
            let cachesListing = dictionary(hd_list(cachesURL))
            guard cachesListing["ok"] as? Bool == true,
                  let cacheEntries = cachesListing["entries"] as? [[AnyHashable: Any]] else { continue }

            // Samae checks the current and two previous cache layouts. Keep any
            // matching version so Apply/Reset still cover every discovered cache.
            let matchingCaches = cacheEntries.filter { cache in
                guard let cacheName = cache["name"] as? String else { return false }
                return ["TelephonyUI-10", "TelephonyUI-9", "TelephonyUI-8"].contains(cacheName)
                    && isDirectory(cache)
            }.sorted {
                let order = ["TelephonyUI-10": 0, "TelephonyUI-9": 1, "TelephonyUI-8": 2]
                return (order[$0["name"] as? String ?? ""] ?? 99) < (order[$1["name"] as? String ?? ""] ?? 99)
            }

            for cache in matchingCaches {
                guard let cacheName = cache["name"] as? String else { continue }
                let cachePath = cache["path"] as? String ?? cachesURL + "/" + cacheName
                let cacheGrant = dictionary(hd_fid_grant(cachePath))
                guard cacheGrant["ok"] as? Bool == true else { continue }
                let resolvedCache = cacheGrant["resolved"] as? String ?? cachePath
                let listing = dictionary(hd_list(resolvedCache))
                let files = listing["entries"] as? [[AnyHashable: Any]] ?? []
                let hasDialerImages = files.contains { file in
                    guard !isDirectory(file), let filename = file["name"] as? String else { return false }
                    let lower = filename.lowercased()
                    return lower.hasSuffix(".png") && (lower.contains("-mask") || lower.contains("-white"))
                }
                if hasDialerImages && seen.insert(resolvedCache).inserted {
                    found.append(resolvedCache)
                }
            }
        }

        if !found.isEmpty { return found }

        // No populated cache: mirror Samae and prepare TelephonyUI-10 inside
        // the actual Phone app container, rather than treating an empty cache
        // from an unrelated app as the active dialer cache.
        if let phoneContainerURL {
            let library = phoneContainerURL + "/Library"
            _ = hd_mkdir(library)
            let libraryGrant = dictionary(hd_fid_grant(library))
            let grantedLibrary = libraryGrant["resolved"] as? String ?? library
            let caches = grantedLibrary + "/Caches"
            _ = hd_mkdir(caches)
            let cachesGrant = dictionary(hd_fid_grant(caches))
            let grantedCaches = cachesGrant["resolved"] as? String ?? caches
            let target = grantedCaches + "/TelephonyUI-10"
            _ = hd_mkdir(target)
            let targetGrant = dictionary(hd_fid_grant(target))
            if targetGrant["ok"] as? Bool == true {
                return [targetGrant["resolved"] as? String ?? target]
            }
        }
        return []
    }

    /// Populated Phone/app-container caches are preferred; the legacy system
    /// cache path remains a final fallback for devices without a visible app cache.
    private static func collectTargetDirectories() throws -> [String] {
        var directories = appContainerTelephonyUIDirectories()
        if directories.isEmpty, let systemDirectory = grantSystemTelephonyUI() {
            directories.append(systemDirectory)
        }

        guard !directories.isEmpty else {
            throw VehicleHotd0gPasscodeError.operation("Could not obtain access to a TelephonyUI-10 directory.")
        }
        return directories
    }

    // MARK: - Get Current Keys

    static func readCurrentKeys(preferredLanguage: String, preferWhite: Bool) throws -> VehicleHotd0gPasscodeScan {
        let directories = try collectTargetDirectories()
        guard let primary = directories.first else {
            throw VehicleHotd0gPasscodeError.operation("No readable TelephonyUI cache directory was found.")
        }
        let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic"]
        var candidates: [(name: String, path: String)] = []
        var pendingDirectories = directories
        var visitedDirectories = Set<String>()

        // Match Vehicle's previous Airlift folder importer: inspect the complete
        // TelephonyUI-10 tree, not only the top-level directory.
        while let directory = pendingDirectories.popLast() {
            guard visitedDirectories.insert(directory).inserted else { continue }
            let directoryListing = dictionary(hd_list(directory))
            guard directoryListing["ok"] as? Bool == true,
                  let directoryEntries = directoryListing["entries"] as? [[AnyHashable: Any]] else {
                if directory == primary && directories.count == 1 {
                    throw VehicleHotd0gPasscodeError.operation("Hotd0g could not list the TelephonyUI-10 directory.")
                }
                continue
            }

            for entry in directoryEntries {
                guard let name = entry["name"] as? String else { continue }
                let path = entry["path"] as? String ?? directory + "/" + name
                if isDirectory(entry) {
                    pendingDirectories.append(path)
                } else {
                    let lowerPath = path.lowercased()
                    guard !name.hasPrefix("."), !lowerPath.contains("__macosx"),
                          imageExtensions.contains((name as NSString).pathExtension.lowercased()) else { continue }
                    candidates.append((name, path))
                }
            }
        }

        func digit(for name: String) -> String? {
            let stem = (name as NSString).deletingPathExtension
            guard let regex = try? NSRegularExpression(pattern: #"^(?:[a-zA-Z]+-)?([0-9])(?:-|$)"#) else {
                return nil
            }
            let ns = stem as NSString
            guard let match = regex.firstMatch(in: stem, range: NSRange(location: 0, length: ns.length)),
                  match.numberOfRanges > 1 else { return nil }
            return ns.substring(with: match.range(at: 1))
        }

        func score(_ name: String) -> Int {
            let filename = name.lowercased()
            let prefix = filename.split(separator: "-", omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let languageRank = prefix == preferredLanguage ? 0 : (prefix == "other" ? 1 : (prefix == "en" ? 2 : 3))
            let hasWhite = filename.contains("white")
            let hasMask = filename.contains("mask")
            let appearanceRank = preferWhite
                ? (hasWhite ? 0 : (hasMask ? 1 : 2))
                : (hasMask ? 0 : (hasWhite ? 1 : 2))
            let boldRank = filename.contains("-bold.") ? 1 : 0
            let labeledRank = filename.range(of: #"^[a-zA-Z]+-[0-9]+-[^-].*"#, options: .regularExpression) != nil ? 1 : 0
            return languageRank * 100 + appearanceRank * 10 + boldRank * 2 + labeledRank
        }

        var dataByDigit: [String: Data] = [:]
        for digitValue in ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"] {
            let matching = candidates.filter { digit(for: $0.name) == digitValue }.sorted {
                score($0.name) < score($1.name)
            }
            for candidate in matching {
                let result = dictionary(hd_read(candidate.path, 0, 5_000_000))
                guard result["ok"] as? Bool == true,
                      let data = result["data"] as? Data,
                      !data.isEmpty else { continue }
                dataByDigit[digitValue] = data
                break
            }
        }

        guard !dataByDigit.isEmpty else {
            throw VehicleHotd0gPasscodeError.operation("No usable Passcode key images were found in TelephonyUI-10.")
        }
        return VehicleHotd0gPasscodeScan(
            directory: primary,
            dataByDigit: dataByDigit,
            fileCount: candidates.count
        )
    }

    // MARK: - Apply

    private static func backupDirectory() -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let directory = documents.appendingPathComponent("passcode_backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Uses the wallet project's target discovery, backup behavior, filename
    /// two variants (white/white-bold) for the currently selected prefix, and hd_write primitive.
    /// Input data is already processed using Vehicle's existing Key Size setting.
    static func apply(_ imageDataByDigit: [Int: Data]) throws -> VehicleHotd0gPasscodeApplyResult {
        let targetDirectories = try collectTargetDirectories()
        let backupDirectory = backupDirectory()
        var totalWritten = 0

        for directory in targetDirectories {
            let listing = dictionary(hd_list(directory))
            guard let entries = listing["entries"] as? [[AnyHashable: Any]] else { continue }

            // Preserve the wallet source's one-time backup of existing PNG leaves.
            for entry in entries where !isDirectory(entry) {
                guard let name = entry["name"] as? String,
                      name.lowercased().hasSuffix(".png") else { continue }
                let backupURL = backupDirectory.appendingPathComponent(name)
                guard !FileManager.default.fileExists(atPath: backupURL.path) else { continue }
                let readResult = dictionary(hd_read(directory + "/" + name, 0, 5_000_000))
                if let original = readResult["data"] as? Data, !original.isEmpty {
                    try? original.write(to: backupURL, options: .atomic)
                }
            }

            for (digit, data) in imageDataByDigit.sorted(by: { $0.key < $1.key }) {
                guard let suffix = digitSuffixes[digit], !data.isEmpty else { continue }
                for locale in locales {
                    for variant in variants {
                        let filename = "\(locale)-\(suffix)\(variant)"
                        let result = dictionary(hd_write(directory + "/" + filename, data))
                        if result["ok"] as? Bool == true { totalWritten += 1 }
                    }
                }
            }
        }

        guard totalWritten > 0 else {
            throw VehicleHotd0gPasscodeError.operation("Hotd0g could not write any Passcode key images.")
        }
        return VehicleHotd0gPasscodeApplyResult(written: totalWritten, targetDirectoryCount: targetDirectories.count)
    }

    // MARK: - Reset

    /// Mirrors wallet's reset: remove every non-directory child from each
    /// discovered TelephonyUI target using hd_remove, leaving the directories.
    static func reset() throws -> VehicleHotd0gPasscodeResetResult {
        let targetDirectories = try collectTargetDirectories()
        var removed = 0
        var failed = 0

        for directory in targetDirectories {
            let listing = dictionary(hd_list(directory))
            guard let entries = listing["entries"] as? [[AnyHashable: Any]] else {
                failed += 1
                continue
            }
            for entry in entries where !isDirectory(entry) {
                guard let name = entry["name"] as? String else { continue }
                let result = dictionary(hd_remove(directory + "/" + name))
                if result["ok"] as? Bool == true {
                    removed += 1
                } else {
                    failed += 1
                }
            }
        }

        return VehicleHotd0gPasscodeResetResult(
            removed: removed,
            failed: failed,
            targetDirectoryCount: targetDirectories.count
        )
    }
}
