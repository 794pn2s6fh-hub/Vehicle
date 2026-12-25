import Foundation
import Darwin

nonisolated struct VehicleConfigSnapshot: Sendable {
    let footnote: String
    let supervised: Bool
    let organizationName: String
}

nonisolated enum VehicleConfigStoreError: LocalizedError {
    case access(String)
    case read(String, String)
    case write(String, String)
    case invalidPlist(String)

    var errorDescription: String? {
        switch self {
        case .access(let detail): return "Could not access ConfigurationProfiles: \(detail)"
        case .read(let file, let detail): return "Could not read \(file): \(detail)"
        case .write(let file, let detail): return "Could not write \(file): \(detail)"
        case .invalidPlist(let file): return "Could not decode \(file)."
        }
    }
}

/// Configuration profile file access ported from Samae's ProfileStore.
/// Hotd0g is used on iOS 26 and iOS 27.3 beta 2+; other supported builds keep
/// Vehicle's explicit Worse Query-only route.
nonisolated enum VehicleConfigStore {
    private static let backupDirectory = FileManager.default.urls(
        for: .documentDirectory, in: .userDomainMask
    )[0].appendingPathComponent("Vehicle/ConfigBackups", isDirectory: true)

    private static var usesHotd0g: Bool {
        vehicleIsIOS26() || vehicleIsIOS273DB2OrLater()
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

    /// Hotd0g's hd_read_file/hd_write_file acquire the parent-directory grant
    /// themselves. On the legacy route retain the Worse Query extension until
    /// all Foundation reads and writes have completed.
    private static func acquireProfilesAccess() throws -> Int64? {
        guard !usesHotd0g else { return nil }
        let result = WorseQuery.grantAccessWorseQueryOnly(path: VehicleConfigPaths.profiles.path)
        guard result.0 else {
            throw VehicleConfigStoreError.access(result.2)
        }
        return result.1
    }

    private static func readOptionalData(at path: String) throws -> Data? {
        if usesHotd0g {
            let result = dictionary(hd_read_file(path))
            if result["ok"] as? Bool == true { return result["data"] as? Data ?? Data() }
            if (result["errnoValue"] as? NSNumber)?.int32Value == ENOENT { return nil }
            throw VehicleConfigStoreError.read(
                (path as NSString).lastPathComponent,
                result["detail"] as? String ?? "Hotd0g read failed"
            )
        }

        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        do { return try Data(contentsOf: url) }
        catch { throw VehicleConfigStoreError.read(url.lastPathComponent, error.localizedDescription) }
    }

    private static func readDictionary(at path: String) throws -> [String: Any] {
        guard let data = try readOptionalData(at: path) else { return [:] }
        guard let value = try PropertyListSerialization.propertyList(
            from: data, options: [], format: nil
        ) as? [String: Any] else {
            throw VehicleConfigStoreError.invalidPlist((path as NSString).lastPathComponent)
        }
        return value
    }

    private static func write(_ data: Data, to path: String) throws {
        let name = (path as NSString).lastPathComponent
        if usesHotd0g {
            let existing = try readOptionalData(at: path)
            let result = dictionary(existing == nil
                ? hd_create_file_exclusive(path, data)
                : hd_write_file(path, data))
            guard result["ok"] as? Bool == true else {
                throw VehicleConfigStoreError.write(
                    name,
                    result["detail"] as? String ?? result["error"] as? String ?? "Hotd0g write failed"
                )
            }
            guard try readOptionalData(at: path) == data else {
                throw VehicleConfigStoreError.write(name, "read-back verification failed")
            }
            return
        }

        do {
            // Keep the same direct Foundation write path used by the previous
            // Worse Query implementation after its directory grant.
            try data.write(to: URL(fileURLWithPath: path))
            guard try readOptionalData(at: path) == data else {
                throw VehicleConfigStoreError.write(name, "read-back verification failed")
            }
        } catch let error as VehicleConfigStoreError {
            throw error
        } catch {
            throw VehicleConfigStoreError.write(name, error.localizedDescription)
        }
    }

    private static func backupOnce(_ path: String, data: Data?) throws {
        let name = (path as NSString).lastPathComponent
        let backup = backupDirectory.appendingPathComponent(name)
        let absent = backupDirectory.appendingPathComponent(name + ".was-absent")
        guard !FileManager.default.fileExists(atPath: backup.path),
              !FileManager.default.fileExists(atPath: absent.path) else { return }
        try FileManager.default.createDirectory(
            at: backupDirectory, withIntermediateDirectories: true
        )
        if let data {
            try data.write(to: backup, options: .atomic)
        } else {
            try Data().write(to: absent, options: .atomic)
        }
    }

    static func load() throws -> VehicleConfigSnapshot {
        let handle = try acquireProfilesAccess()
        defer { if let handle { releaseSandboxAccess(handle) } }

        let footnote = try readDictionary(at: VehicleConfigPaths.sharedDeviceConfiguration.path)
        let cloud = try readDictionary(at: VehicleConfigPaths.cloudConfiguration.path)
        return VehicleConfigSnapshot(
            footnote: footnote["LockScreenFootnote"] as? String ?? "",
            supervised: cloud["IsSupervised"] as? Bool ?? false,
            organizationName: cloud["OrganizationName"] as? String ?? ""
        )
    }

    static func apply(footnote: String, supervised: Bool, organizationName: String) throws {
        let handle = try acquireProfilesAccess()
        defer { if let handle { releaseSandboxAccess(handle) } }

        let footnotePath = VehicleConfigPaths.sharedDeviceConfiguration.path
        let cloudPath = VehicleConfigPaths.cloudConfiguration.path
        let footnoteOriginal = try readOptionalData(at: footnotePath)
        let cloudOriginal = try readOptionalData(at: cloudPath)
        try backupOnce(footnotePath, data: footnoteOriginal)
        try backupOnce(cloudPath, data: cloudOriginal)

        var footnoteDictionary: [String: Any] = [:]
        if let footnoteOriginal {
            guard let parsed = try PropertyListSerialization.propertyList(
                from: footnoteOriginal, options: [], format: nil
            ) as? [String: Any] else {
                throw VehicleConfigStoreError.invalidPlist("SharedDeviceConfiguration.plist")
            }
            footnoteDictionary = parsed
        }
        let trimmedFootnote = footnote.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedFootnote.isEmpty {
            footnoteDictionary.removeValue(forKey: "LockScreenFootnote")
        } else {
            footnoteDictionary["LockScreenFootnote"] = trimmedFootnote
        }

        var cloudDictionary: [String: Any] = [:]
        if let cloudOriginal {
            guard let parsed = try PropertyListSerialization.propertyList(
                from: cloudOriginal, options: [], format: nil
            ) as? [String: Any] else {
                throw VehicleConfigStoreError.invalidPlist("CloudConfigurationDetails.plist")
            }
            cloudDictionary = parsed
        }
        cloudDictionary["IsSupervised"] = supervised
        let trimmedOrganization = organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedOrganization.isEmpty {
            cloudDictionary.removeValue(forKey: "OrganizationName")
        } else {
            cloudDictionary["OrganizationName"] = trimmedOrganization
        }

        let footnoteData = try PropertyListSerialization.data(
            fromPropertyList: footnoteDictionary, format: .binary, options: 0
        )
        let cloudData = try PropertyListSerialization.data(
            fromPropertyList: cloudDictionary, format: .binary, options: 0
        )
        try write(footnoteData, to: footnotePath)
        try write(cloudData, to: cloudPath)
    }
}
