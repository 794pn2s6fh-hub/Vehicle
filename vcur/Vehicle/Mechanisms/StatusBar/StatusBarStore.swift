// SPDX-License-Identifier: GPL-3.0-only
//
//  StatusBarStore.swift
//  Classic and iOS 27+ status-bar overrides via Hotd0g.

import Foundation
import Combine
import Darwin

nonisolated private enum StatusBarStoreError: LocalizedError {
    case io(String)

    var errorDescription: String? {
        switch self {
        case .io(let message): return message
        }
    }
}

/// The user-facing override set. Each `…On` flag gates its associated value.
nonisolated struct StatusBarConfig: Equatable, Codable, Sendable {
    var carrierOn = false
    var carrier = ""
    var cellularType = 10
    var secondaryCarrierOn = false
    var secondaryCarrier = ""
    var timeOn = false
    var time = ""
    var batteryOn = false
    var battery = 100
    var gsmOn = false
    var gsmBars = 4
    var secondaryGsmOn = false
    var secondaryGsmBars = 4
    var wifiOn = false
    var wifiBars = 3
    var breadcrumbOn = false
    var breadcrumb = ""
    var hideVPN = false
    var hideLocation = false
    var hideRotationLock = false
    var hideAlarm = false
    var hideRingerSilence = false
    var hideQuietMode = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        carrierOn = try c.decodeIfPresent(Bool.self, forKey: .carrierOn) ?? false
        carrier = try c.decodeIfPresent(String.self, forKey: .carrier) ?? ""
        cellularType = try c.decodeIfPresent(Int.self, forKey: .cellularType) ?? 10
        secondaryCarrierOn = try c.decodeIfPresent(Bool.self, forKey: .secondaryCarrierOn) ?? false
        secondaryCarrier = try c.decodeIfPresent(String.self, forKey: .secondaryCarrier) ?? ""
        timeOn = try c.decodeIfPresent(Bool.self, forKey: .timeOn) ?? false
        time = try c.decodeIfPresent(String.self, forKey: .time) ?? ""
        batteryOn = try c.decodeIfPresent(Bool.self, forKey: .batteryOn) ?? false
        battery = min(100, max(1, try c.decodeIfPresent(Int.self, forKey: .battery) ?? 100))
        gsmOn = try c.decodeIfPresent(Bool.self, forKey: .gsmOn) ?? false
        gsmBars = try c.decodeIfPresent(Int.self, forKey: .gsmBars) ?? 4
        secondaryGsmOn = try c.decodeIfPresent(Bool.self, forKey: .secondaryGsmOn) ?? false
        secondaryGsmBars = try c.decodeIfPresent(Int.self, forKey: .secondaryGsmBars) ?? 4
        wifiOn = try c.decodeIfPresent(Bool.self, forKey: .wifiOn) ?? false
        wifiBars = try c.decodeIfPresent(Int.self, forKey: .wifiBars) ?? 3
        breadcrumbOn = try c.decodeIfPresent(Bool.self, forKey: .breadcrumbOn) ?? false
        breadcrumb = try c.decodeIfPresent(String.self, forKey: .breadcrumb) ?? ""
        hideVPN = try c.decodeIfPresent(Bool.self, forKey: .hideVPN) ?? false
        hideLocation = try c.decodeIfPresent(Bool.self, forKey: .hideLocation) ?? false
        hideRotationLock = try c.decodeIfPresent(Bool.self, forKey: .hideRotationLock) ?? false
        hideAlarm = try c.decodeIfPresent(Bool.self, forKey: .hideAlarm) ?? false
        hideRingerSilence = try c.decodeIfPresent(Bool.self, forKey: .hideRingerSilence) ?? false
        hideQuietMode = try c.decodeIfPresent(Bool.self, forKey: .hideQuietMode) ?? false
    }

    var isEmpty: Bool { self == StatusBarConfig() }

    var hasHiddenIcons: Bool {
        hideVPN || hideLocation || hideRotationLock || hideAlarm || hideRingerSilence || hideQuietMode
    }

    var hasCarrierName: Bool {
        (carrierOn && !carrier.isEmpty) || (secondaryCarrierOn && !secondaryCarrier.isEmpty)
    }

    var hasAnyArchiveOverride: Bool {
        hasCarrierName
            || (timeOn && !time.isEmpty)
            || batteryOn
            || gsmOn
            || secondaryGsmOn
            || wifiOn
            || (breadcrumbOn && !breadcrumb.isEmpty)
            || hasHiddenIcons
    }

    /// Only undo an applied icon override. Incomplete text fields still go
    /// through normal validation instead of unexpectedly triggering restore.
    func restoresLastHiddenIcon(from previous: StatusBarConfig) -> Bool {
        previous.hasHiddenIcons && !hasAnyArchiveOverride
            && !carrierOn && !secondaryCarrierOn && !timeOn && !breadcrumbOn
    }

    func toNative() -> VehicleStatusBarConfig {
        var c = VehicleStatusBarConfig()
        c.overrideCarrier = carrierOn ? 1 : 0
        c.overrideSecondaryCarrier = secondaryCarrierOn ? 1 : 0
        c.overrideTime = timeOn ? 1 : 0
        c.overrideBattery = batteryOn ? 1 : 0
        c.batteryCapacity = Int32(battery)
        c.overrideGSMBars = gsmOn ? 1 : 0
        c.gsmBars = Int32(gsmBars)
        c.overrideSecondaryGSMBars = secondaryGsmOn ? 1 : 0
        c.secondaryGsmBars = Int32(secondaryGsmBars)
        c.overrideWiFiBars = wifiOn ? 1 : 0
        c.wifiBars = Int32(wifiBars)
        c.overrideBreadcrumb = breadcrumbOn ? 1 : 0
        setStatusBarCString(carrier, into: &c.carrier)
        setStatusBarCString(secondaryCarrier, into: &c.secondaryCarrier)
        setStatusBarCString(time, into: &c.timeText)
        setStatusBarCString(breadcrumb, into: &c.breadcrumb)
        return c
    }
}

nonisolated private func setStatusBarCString<T>(_ value: String, into destination: inout T) {
    withUnsafeMutableBytes(of: &destination) { raw in
        guard let base = raw.baseAddress, raw.count > 0 else { return }
        memset(base, 0, raw.count)
        let bytes = Array(value.utf8.prefix(raw.count - 1))
        bytes.withUnsafeBytes { source in
            if let sourceBase = source.baseAddress {
                memcpy(base, sourceBase, bytes.count)
            }
        }
    }
}

nonisolated final class StatusBarStore: @unchecked Sendable {
    static let shared = StatusBarStore()

    private let file = "/private/var/mobile/Library/SpringBoard/statusBarOverrides"
    private let archiveFile = StatusBarArchive.path
    private let fileManager = FileManager.default

    /// iOS 27+ reads StatusBarOverrides.archive instead of the classic struct.
    var usesArchive: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
        )
    }

    let accessMethod = "Hotd0g · AirBeep shim"

    private var backupURL: URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vehicle/StatusBarBackup/statusBarOverrides")
    }

    private var archiveBackupURL: URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vehicle/StatusBarBackup/StatusBarOverrides.archive")
    }

    var hasBackup: Bool {
        fileManager.fileExists(atPath: (usesArchive ? archiveBackupURL : backupURL).path)
    }

    /// Save the pre-existing file contents locally before the first write.
    private func backupOriginalIfNeeded(_ log: (String) -> Void) throws {
        try fileManager.createDirectory(
            at: backupURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        if !fileManager.fileExists(atPath: backupURL.path) {
            if let data = try StatusBarHotd0g.readOptional(file) {
                try data.write(to: backupURL, options: .atomic)
                log("backed up original statusBarOverrides (\(data.count)B)")
            } else {
                try Data().write(to: backupURL, options: .atomic)
                log("no original statusBarOverrides; recorded empty backup")
            }
        }

        if !fileManager.fileExists(atPath: archiveBackupURL.path) {
            if let data = try StatusBarHotd0g.readOptional(archiveFile) {
                try data.write(to: archiveBackupURL, options: .atomic)
                log("backed up original StatusBarOverrides.archive (\(data.count)B)")
            } else {
                try Data().write(to: archiveBackupURL, options: .atomic)
                log("no original StatusBarOverrides.archive; recorded empty backup")
            }
        }
    }

    func apply(_ config: StatusBarConfig, log: (String) -> Void) throws {
        try backupOriginalIfNeeded(log)

        if usesArchive {
            guard config.hasAnyArchiveOverride else {
                throw StatusBarStoreError.io("Enable at least one status bar override before applying.")
            }
            guard let data = StatusBarArchive.data(from: config) else {
                throw StatusBarStoreError.io("Could not build StatusBarOverrides.archive.")
            }
            try StatusBarHotd0g.writeCreating(archiveFile, data)
            guard try StatusBarHotd0g.readOptional(archiveFile) == data else {
                throw StatusBarStoreError.io("Verification failed: StatusBarOverrides.archive.")
            }
            log("wrote + verified StatusBarOverrides.archive (\(data.count)B)")
            return
        }

        let data = VehicleStatusBarOverrideData(config.toNative())
        try StatusBarHotd0g.writeCreating(file, data)
        guard try StatusBarHotd0g.readOptional(file) == data else {
            throw StatusBarStoreError.io("Verification failed: statusBarOverrides.")
        }
        log("wrote + verified statusBarOverrides (\(data.count)B)")
    }

    func restore(log: (String) -> Void) throws {
        // Stock iOS has neither override file. Removing both also avoids writing
        // a stale snapshot back after an app reinstall or bundle-ID change.
        try StatusBarHotd0g.remove(file)
        log("removed statusBarOverrides")
        try StatusBarHotd0g.remove(archiveFile)
        log("removed StatusBarOverrides.archive (reboot required; do not respring)")

        let activePath = usesArchive ? archiveFile : file
        guard try StatusBarHotd0g.readOptional(activePath) == nil else {
            let name = usesArchive ? "StatusBarOverrides.archive" : "statusBarOverrides"
            throw StatusBarStoreError.io("Verification failed: \(name).")
        }
        try? fileManager.removeItem(at: backupURL)
        try? fileManager.removeItem(at: archiveBackupURL)
    }

    /// Undo the active archive when the last hidden-icon override is turned off.
    func restoreIconArchive(log: (String) -> Void) throws {
        try StatusBarHotd0g.remove(archiveFile)
        guard try StatusBarHotd0g.readOptional(archiveFile) == nil else {
            throw StatusBarStoreError.io("Verification failed: StatusBarOverrides.archive.")
        }
        try? fileManager.removeItem(at: archiveBackupURL)
        log("removed and verified StatusBarOverrides.archive (reboot required)")
    }

    func diagnostics() -> String {
        var lines = ["access: Hotd0g · AirBeep shim"]
        lines.append("route: \(usesArchive ? "StatusBarOverrides.archive (iOS 27+)" : "classic struct")")

        do {
            let current = try StatusBarHotd0g.readOptional(file)
            lines.append("statusBarOverrides: \(current.map { "\($0.count)B" } ?? "absent") (struct \(VehicleStatusBarOverrideDataSize())B)")
        } catch {
            lines.append("statusBarOverrides: read failed (\(error.localizedDescription))")
        }

        do {
            let archive = try StatusBarHotd0g.readOptional(archiveFile)
            if let archive {
                let summary = StatusBarArchive.carrierNames(from: archive).map {
                    "carrier=\($0.primary ?? "-")/\($0.secondary ?? "-")"
                } ?? "carrier decode failed"
                lines.append("StatusBarOverrides.archive: \(archive.count)B \(summary)")
            } else {
                lines.append("StatusBarOverrides.archive: absent")
            }
        } catch {
            lines.append("StatusBarOverrides.archive: read failed (\(error.localizedDescription))")
        }

        lines.append("backup: \(hasBackup)")
        return lines.joined(separator: "\n")
    }
}

nonisolated private final class StatusBarLogCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func add(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }

    var snapshot: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }
}

nonisolated enum StatusBarOperationResult: Sendable {
    case applied
    case restored
    case failed
}

@MainActor
final class StatusBarModel: ObservableObject {
    @Published var config = StatusBarConfig()
    @Published var busy = false
    @Published var busyTitle = ""
    @Published var log: [String] = []
    @Published var alertMessage: String?
    @Published var diagnostics = ""
    @Published var offerRespring = false

    private var applied = StatusBarConfig()

    private var configURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vehicle/statusBar-config.json")
    }

    private func loadConfig() -> StatusBarConfig? {
        guard let data = try? Data(contentsOf: configURL) else { return nil }
        return try? JSONDecoder().decode(StatusBarConfig.self, from: data)
    }

    private func saveConfig(_ config: StatusBarConfig) {
        try? FileManager.default.createDirectory(
            at: configURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        guard let data = try? JSONEncoder().encode(config) else { return }
        try? data.write(to: configURL, options: .atomic)
    }

    var usesArchive: Bool { StatusBarStore.shared.usesArchive }
    var hasBackup: Bool { StatusBarStore.shared.hasBackup }
    var canApply: Bool {
        config != applied || (usesArchive && config.hasCarrierName)
    }

    init() {
        if let saved = loadConfig() {
            config = saved
            applied = saved
        }
    }

    func apply() async -> StatusBarOperationResult? {
        guard !busy else { return nil }
        let desired = config
        let restoringIcons = usesArchive && desired.restoresLastHiddenIcon(from: applied)

        busy = true
        log = []
        let collector = StatusBarLogCollector()

        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                if restoringIcons {
                    try StatusBarStore.shared.restoreIconArchive(log: { collector.add($0) })
                } else {
                    try StatusBarStore.shared.apply(desired, log: { collector.add($0) })
                }
                return .success(())
            } catch {
                collector.add("❌ \(error.localizedDescription)")
                return .failure(error)
            }
        }.value

        busy = false
        log = collector.snapshot
        for line in collector.snapshot {
            AirliftBridge.shared.appendFeatureLog("statusbar", line)
        }

        switch result {
        case .success:
            applied = desired
            saveConfig(desired)
            return restoringIcons ? .restored : .applied
        case .failure:
            return .failed
        }
    }

    func restoreOriginal() async -> StatusBarOperationResult? {
        guard !busy else { return nil }
        busy = true
        log = []
        let collector = StatusBarLogCollector()

        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                try StatusBarStore.shared.restore(log: { collector.add($0) })
                return .success(())
            } catch {
                collector.add("❌ \(error.localizedDescription)")
                return .failure(error)
            }
        }.value

        busy = false
        log = collector.snapshot
        for line in collector.snapshot {
            AirliftBridge.shared.appendFeatureLog("statusbar", line)
        }

        switch result {
        case .success:
            config = StatusBarConfig()
            applied = config
            try? FileManager.default.removeItem(at: configURL)
            return .restored
        case .failure:
            return .failed
        }
    }

    func runDiagnostics() async {
        guard !busy else { return }
        busy = true
        busyTitle = "Running diagnostics…"
        diagnostics = await Task.detached { StatusBarStore.shared.diagnostics() }.value
        busy = false
    }
}
