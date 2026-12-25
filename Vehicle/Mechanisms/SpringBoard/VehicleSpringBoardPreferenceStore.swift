// SPDX-License-Identifier: GPL-3.0-only
// Direct, verified preference edits adapted from Facet's PlistStore.
// Vehicle's existing ResSet27 Hotd0g bridge performs all privileged file access.

import Foundation
import Darwin

nonisolated enum VehicleSpringBoardPreferenceDomain: String, Hashable {
    case globalPreferences = ".GlobalPreferences"
    case springboard = "com.apple.springboard"
    case sharingd = "com.apple.sharingd"
    case nanoRegistry = "com.apple.NanoRegistry"
    case safari = "com.apple.mobilesafari"
    case backboardd = "com.apple.backboardd"
    case tapToRadar = "com.apple.TapToRadar"
    case wifiApp = "com.apple.wifi.app"
    case chronod = "com.apple.chronod"

    var fileName: String { rawValue + ".plist" }
    var path: String { "/private/var/mobile/Library/Preferences/" + fileName }
}

nonisolated enum VehicleSpringBoardPreferenceStore {
    private static let backupDefaultsKey = "vehicle.springboard.preferenceOriginals.v1"
    private static let preferencesRoot = "/private/var/mobile/Library/Preferences"
    private static let ioLock = NSRecursiveLock()

    private typealias CFPreferencesFlushFn = @convention(c) (CFString, CFString) -> Void
    private static let cfPrefsFlushFn: CFPreferencesFlushFn? = {
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        guard let symbol = dlsym(handle, "_CFPreferencesFlushCachesForIdentifier") else { return nil }
        return unsafeBitCast(symbol, to: CFPreferencesFlushFn.self)
    }()

    static var springboardDomainWritable: Bool {
        let fd = open("/private/var/mobile", O_RDONLY | O_DIRECTORY)
        if fd >= 0 {
            close(fd)
            return true
        }
        return !ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
        )
    }

    static func dictionary(for domain: VehicleSpringBoardPreferenceDomain) throws -> [String: Any] {
        ioLock.lock()
        defer { ioLock.unlock() }
        try VehicleResSet27Hotd0gBridge.ensureAccess(to: preferencesRoot, requireWritable: false)
        guard let data = try VehicleResSet27Hotd0gBridge.readOptionalData(at: domain.path) else { return [:] }
        guard let value = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: URL(fileURLWithPath: domain.path)])
        }
        return value
    }

    /// Write only changed keys. Original values (including absent keys) are
    /// captured once before the first write, matching Facet's per-key snapshot model.
    static func write(
        _ domain: VehicleSpringBoardPreferenceDomain,
        changes: [String: Any?]
    ) throws {
        ioLock.lock()
        defer { ioLock.unlock() }
        guard !changes.isEmpty else { return }
        // Read access is enough for the bridge preflight. The actual write below
        // goes through Hotd0g's fd-based writer, which performs its own grant/retry.
        try VehicleResSet27Hotd0gBridge.ensureAccess(to: preferencesRoot, requireWritable: false)
        let previousData = try VehicleResSet27Hotd0gBridge.readOptionalData(at: domain.path)
        var current: [String: Any] = [:]
        if let previousData {
            guard let parsed = try PropertyListSerialization.propertyList(from: previousData, options: [], format: nil) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: URL(fileURLWithPath: domain.path)])
            }
            current = parsed
        }

        captureOriginals(domain: domain, keys: Array(changes.keys), current: current)
        for (key, value) in changes {
            if let value {
                current[key] = value
            } else {
                current.removeValue(forKey: key)
            }
        }
        let bytes = try PropertyListSerialization.data(fromPropertyList: current, format: .binary, options: 0)
        do {
            flushPreferencesDaemon(for: domain)
            try VehicleHotd0gFileAccess.writeCreating(domain.path, bytes)
            let readBack = try VehicleResSet27Hotd0gBridge.readData(at: domain.path)
            guard readBack == bytes else {
                throw NSError(domain: "Vehicle.SpringBoardPreferences", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Preference readback did not match the written data."])
            }
            flushPreferencesDaemon(for: domain)
            postDarwinNotifications(for: domain)
            if domain == .globalPreferences { flushPreferencesDaemon(for: .springboard) }
        } catch {
            if let previousData { try? VehicleHotd0gFileAccess.writeCreating(domain.path, previousData) }
            throw error
        }
    }

    static var hasOriginals: Bool {
        ioLock.lock()
        defer { ioLock.unlock() }
        let all = UserDefaults.standard.dictionary(forKey: backupDefaultsKey) as? [String: Data] ?? [:]
        return all.values.contains { !$0.isEmpty }
    }

    static func hasOriginals(
        for requested: [VehicleSpringBoardPreferenceDomain: Set<String>]
    ) -> Bool {
        ioLock.lock()
        defer { ioLock.unlock() }
        let all = UserDefaults.standard.dictionary(forKey: backupDefaultsKey) as? [String: Data] ?? [:]
        for (domain, keys) in requested {
            guard let data = all[domain.rawValue],
                  let saved = try? PropertyListSerialization.propertyList(
                    from: data, options: [], format: nil
                  ) as? [String: Any],
                  !Set(saved.keys).isDisjoint(with: keys) else { continue }
            return true
        }
        return false
    }

    /// Restores only values previously captured by Vehicle. When `domains` is
    /// supplied, only the listed keys are restored and unrelated snapshots stay
    /// available for their own Reset buttons (for example Status Bar Icon Size).
    @discardableResult
    static func restoreOriginals(
        for domains: [VehicleSpringBoardPreferenceDomain: Set<String>]? = nil
    ) throws -> Set<String> {
        ioLock.lock()
        defer { ioLock.unlock() }
        var stored = UserDefaults.standard.dictionary(forKey: backupDefaultsKey) as? [String: Data] ?? [:]
        var restored = Set<String>()

        for (domainName, data) in stored.sorted(by: { $0.key < $1.key }) {
            guard let domain = VehicleSpringBoardPreferenceDomain(rawValue: domainName) else { continue }
            if let domains, domains[domain] == nil { continue }
            guard let originals = try PropertyListSerialization.propertyList(
                from: data, options: [], format: nil
            ) as? [String: [String: Any]] else {
                throw CocoaError(.fileReadCorruptFile)
            }

            let selectedKeys = domains?[domain]
            var changes: [String: Any?] = [:]
            for (key, entry) in originals where selectedKeys == nil || selectedKeys!.contains(key) {
                if entry["present"] as? Bool == true {
                    guard let originalValue = entry["value"] else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    changes.updateValue(originalValue, forKey: key)
                } else {
                    changes.updateValue(nil, forKey: key)
                }
            }
            guard !changes.isEmpty else { continue }

            try write(domain, changes: changes)
            for key in changes.keys {
                restored.insert(domain.rawValue + "|" + key)
            }

            var remaining = originals
            for key in changes.keys { remaining.removeValue(forKey: key) }
            if remaining.isEmpty {
                stored.removeValue(forKey: domainName)
            } else {
                stored[domainName] = try PropertyListSerialization.data(
                    fromPropertyList: remaining, format: .binary, options: 0
                )
            }
        }

        if stored.isEmpty {
            UserDefaults.standard.removeObject(forKey: backupDefaultsKey)
        } else {
            UserDefaults.standard.set(stored, forKey: backupDefaultsKey)
        }
        return restored
    }

    /// Drops only the requested saved originals. Used when a feature's Reset
    /// intentionally forces a known disabled state instead of restoring a prior value.
    static func discardOriginals(
        for domains: [VehicleSpringBoardPreferenceDomain: Set<String>]
    ) throws {
        ioLock.lock()
        defer { ioLock.unlock() }
        var stored = UserDefaults.standard.dictionary(forKey: backupDefaultsKey) as? [String: Data] ?? [:]

        for (domain, keys) in domains {
            guard let data = stored[domain.rawValue] else { continue }
            guard var saved = try PropertyListSerialization.propertyList(
                from: data, options: [], format: nil
            ) as? [String: [String: Any]] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            for key in keys { saved.removeValue(forKey: key) }
            if saved.isEmpty {
                stored.removeValue(forKey: domain.rawValue)
            } else {
                stored[domain.rawValue] = try PropertyListSerialization.data(
                    fromPropertyList: saved, format: .binary, options: 0
                )
            }
        }

        if stored.isEmpty {
            UserDefaults.standard.removeObject(forKey: backupDefaultsKey)
        } else {
            UserDefaults.standard.set(stored, forKey: backupDefaultsKey)
        }
    }

    private static func captureOriginals(
        domain: VehicleSpringBoardPreferenceDomain,
        keys: [String],
        current: [String: Any]
    ) {
        var all = UserDefaults.standard.dictionary(forKey: backupDefaultsKey) as? [String: Data] ?? [:]
        var values: [String: Any] = [:]
        if let saved = all[domain.rawValue],
           let decoded = try? PropertyListSerialization.propertyList(from: saved, options: [], format: nil) as? [String: Any] {
            values = decoded
        }
        for key in keys where values[key] == nil {
            if let value = current[key] {
                values[key] = ["present": true, "value": value]
            } else {
                values[key] = ["present": false]
            }
        }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0) else { return }
        all[domain.rawValue] = data
        UserDefaults.standard.set(all, forKey: backupDefaultsKey)
    }

    private static func flushPreferencesDaemon(for domain: VehicleSpringBoardPreferenceDomain) {
        guard let flush = cfPrefsFlushFn else { return }
        if domain == .globalPreferences {
            flush(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser)
        } else {
            flush(domain.rawValue as CFString, kCFPreferencesCurrentUser)
        }
    }

    private static func postDarwinNotifications(for domain: VehicleSpringBoardPreferenceDomain) {
        guard domain == .sharingd else { return }
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName("com.apple.Sharing.prefsChanged" as CFString),
            nil, nil, true
        )
    }
}
