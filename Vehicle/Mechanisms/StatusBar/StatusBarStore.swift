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
    var batteryDetailOn = false
    var batteryDetailText = ""
    var gsmOn = false
    var gsmBars = 4
    var secondaryGsmOn = false
    var secondaryGsmBars = 4
    var wifiOn = false
    var wifiBars = 3
    var showWifiStrength = false
    var breadcrumbOn = false
    var breadcrumb = ""
    var hideVPN = false
    var hideLocation = false
    var hideRotationLock = false
    var hideAlarm = false
    var hideRingerSilence = false
    var hideQuietMode = false
    var hideWifi = false
    var hideBluetooth = false
    var hideBattery = false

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
        batteryDetailOn = try c.decodeIfPresent(Bool.self, forKey: .batteryDetailOn) ?? false
        let savedBatteryDetailText = try c.decodeIfPresent(String.self, forKey: .batteryDetailText) ?? ""
        batteryDetailText = savedBatteryDetailText == "HELLO" ? "" : savedBatteryDetailText
        gsmOn = try c.decodeIfPresent(Bool.self, forKey: .gsmOn) ?? false
        gsmBars = try c.decodeIfPresent(Int.self, forKey: .gsmBars) ?? 4
        secondaryGsmOn = try c.decodeIfPresent(Bool.self, forKey: .secondaryGsmOn) ?? false
        secondaryGsmBars = try c.decodeIfPresent(Int.self, forKey: .secondaryGsmBars) ?? 4
        wifiOn = try c.decodeIfPresent(Bool.self, forKey: .wifiOn) ?? false
        wifiBars = try c.decodeIfPresent(Int.self, forKey: .wifiBars) ?? 3
        showWifiStrength = try c.decodeIfPresent(Bool.self, forKey: .showWifiStrength) ?? false
        breadcrumbOn = try c.decodeIfPresent(Bool.self, forKey: .breadcrumbOn) ?? false
        breadcrumb = try c.decodeIfPresent(String.self, forKey: .breadcrumb) ?? ""
        hideVPN = try c.decodeIfPresent(Bool.self, forKey: .hideVPN) ?? false
        hideLocation = try c.decodeIfPresent(Bool.self, forKey: .hideLocation) ?? false
        hideRotationLock = try c.decodeIfPresent(Bool.self, forKey: .hideRotationLock) ?? false
        hideAlarm = try c.decodeIfPresent(Bool.self, forKey: .hideAlarm) ?? false
        hideRingerSilence = try c.decodeIfPresent(Bool.self, forKey: .hideRingerSilence) ?? false
        hideQuietMode = try c.decodeIfPresent(Bool.self, forKey: .hideQuietMode) ?? false
        hideWifi = try c.decodeIfPresent(Bool.self, forKey: .hideWifi) ?? false
        hideBluetooth = try c.decodeIfPresent(Bool.self, forKey: .hideBluetooth) ?? false
        hideBattery = try c.decodeIfPresent(Bool.self, forKey: .hideBattery) ?? false
    }

    var isEmpty: Bool { self == StatusBarConfig() }

    var hasHiddenIcons: Bool {
        hideVPN || hideLocation || hideRotationLock || hideAlarm || hideRingerSilence || hideQuietMode
            || hideWifi || hideBluetooth || hideBattery
    }

    /// Battery Detail Text is an addition to Battery Percentage, never a standalone battery mode.
    var hasStoredBatteryDetailText: Bool {
        batteryOn && batteryDetailOn && !batteryDetailText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasBatteryDetailText: Bool {
        hasStoredBatteryDetailText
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
            || hasHiddenIcons
    }

    /// Only undo an applied icon override. Incomplete text fields still go
    /// through normal validation instead of unexpectedly triggering restore.
    func restoresLastHiddenIcon(from previous: StatusBarConfig) -> Bool {
        previous.hasHiddenIcons && !hasAnyArchiveOverride
            && !carrierOn && !secondaryCarrierOn && !timeOn
    }

    func toNative() -> VehicleStatusBarConfig {
        var c = VehicleStatusBarConfig()
        c.overrideCarrier = carrierOn ? 1 : 0
        c.overrideSecondaryCarrier = secondaryCarrierOn ? 1 : 0
        c.overrideTime = timeOn ? 1 : 0
        c.overrideBattery = batteryOn ? 1 : 0
        c.batteryCapacity = Int32(battery)
        c.overrideBatteryDetailString = hasBatteryDetailText ? 1 : 0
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
        setStatusBarCString(batteryDetailText, into: &c.batteryDetailString)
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
            if config.hasAnyArchiveOverride {
                guard let data = StatusBarArchive.data(from: config) else {
                    throw StatusBarStoreError.io("Could not build StatusBarOverrides.archive.")
                }
                try StatusBarHotd0g.writeCreating(archiveFile, data)
                guard try StatusBarHotd0g.readOptional(archiveFile) == data else {
                    throw StatusBarStoreError.io("Verification failed: StatusBarOverrides.archive.")
                }
                log("wrote + verified StatusBarOverrides.archive (\(data.count)B)")
            }
        } else {
            let data = VehicleStatusBarOverrideData(config.toNative())
            try StatusBarHotd0g.writeCreating(file, data)
            guard try StatusBarHotd0g.readOptional(file) == data else {
                throw StatusBarStoreError.io("Verification failed: statusBarOverrides.")
            }
            log("wrote + verified statusBarOverrides (\(data.count)B)")
        }
    }

    func restore(log: (String) -> Void) throws {
        // Stock iOS has neither override file. Removing both also avoids writing
        // a stale snapshot back after an app reinstall or bundle-ID change.
        try StatusBarHotd0g.remove(file)
        log("removed statusBarOverrides")
        try StatusBarHotd0g.remove(archiveFile)
        log("removed and verified StatusBarOverrides.archive")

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
        log("removed and verified StatusBarOverrides.archive")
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

nonisolated private struct StatusBarInitialPreferences: Sendable {
    let iconSize: Double?
    let showWifiStrength: Bool
}

nonisolated private final class StatusBarIconSizeLoadLatch: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var result: Result<StatusBarInitialPreferences, NSError>?
    private var didSignal = false
    private var didConsume = false

    func signal(_ result: Result<StatusBarInitialPreferences, NSError>) {
        lock.lock()
        guard !didSignal else { lock.unlock(); return }
        self.result = result
        didSignal = true
        lock.unlock()
        semaphore.signal()
    }

    func waitAndTake() -> Result<StatusBarInitialPreferences, NSError>? {
        semaphore.wait()
        return takeIfAvailable()
    }

    func takeIfAvailable() -> Result<StatusBarInitialPreferences, NSError>? {
        lock.lock()
        defer { lock.unlock() }
        guard didSignal, !didConsume else { return nil }
        didConsume = true
        let completed = result
        result = nil
        return completed
    }
}

@MainActor
final class StatusBarModel: ObservableObject {
    static let shared = StatusBarModel()

    @Published var config = StatusBarConfig()
    @Published var busy = false
    @Published var busyTitle = ""
    @Published var log: [String] = []
    @Published var alertMessage: String?
    @Published var diagnostics = ""
    @Published var offerRespring = false
    @Published var iconSizeOn = false
    @Published var iconSizeValue = 11.0
    @Published private(set) var iconSizeLoaded = false

    private var applied = StatusBarConfig()
    private var appliedIconSizeOn = false
    private var appliedIconSizeValue = 11.0
    private let iconSizeLoadLatch = StatusBarIconSizeLoadLatch()
    private var didStartIconSizeLoad = false
    private var iconSizeLoadPending = false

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
    var iconSizeHasChanges: Bool {
        iconSizeOn != appliedIconSizeOn
            || (iconSizeOn && abs(iconSizeValue - appliedIconSizeValue) > 0.001)
    }

    private var statusFieldsChanged: Bool {
        var desired = config
        var current = applied
        desired.showWifiStrength = false
        current.showWifiStrength = false
        return desired != current
    }

    var canApply: Bool {
        statusFieldsChanged
            || config.showWifiStrength != applied.showWifiStrength
            || (usesArchive && config.hasCarrierName)
            || iconSizeHasChanges
    }

    init() {
        if let saved = loadConfig() {
            config = saved
            applied = saved
        }
    }

    private func readInitialPreferences() async throws -> StatusBarInitialPreferences {
        try await Task.detached(priority: .userInitiated) {
            let preferences = try VehicleSpringBoardPreferenceStore.dictionary(for: .globalPreferences)
            return StatusBarInitialPreferences(
                iconSize: (preferences["ControlIconViewFontPointSize"] as? NSNumber)?.doubleValue,
                showWifiStrength: (preferences["SBShowRSSI"] as? NSNumber)?.boolValue == true
            )
        }.value
    }

    private func synchronizeIconSizeState() async {
        guard let preferences = try? await readInitialPreferences() else { return }
        iconSizeOn = preferences.iconSize != nil
        let storedIconSize = max(1, preferences.iconSize ?? 11.0)
        iconSizeValue = min(100, storedIconSize)
        appliedIconSizeOn = iconSizeOn
        // Preserve the actual stored value for change detection. A value left
        // by the removed custom-entry UI (>100) must be considered dirty so the
        // next Apply normalizes it to the supported slider range.
        appliedIconSizeValue = storedIconSize
        config.showWifiStrength = preferences.showWifiStrength
        applied.showWifiStrength = preferences.showWifiStrength
    }

    /// Starts the preference read off-main, then the first visit waits on the
    /// same one-shot semaphore/latch pattern used by Cards.
    func startIconSizeLoadAtLaunch() {
        guard !didStartIconSizeLoad else { return }
        didStartIconSizeLoad = true
        iconSizeLoadPending = true
        let latch = iconSizeLoadLatch

        Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<StatusBarInitialPreferences, NSError>
            do {
                let preferences = try VehicleSpringBoardPreferenceStore.dictionary(for: .globalPreferences)
                result = .success(StatusBarInitialPreferences(
                    iconSize: (preferences["ControlIconViewFontPointSize"] as? NSNumber)?.doubleValue,
                    showWifiStrength: (preferences["SBShowRSSI"] as? NSNumber)?.boolValue == true
                ))
            } catch {
                result = .failure(error as NSError)
            }
            latch.signal(result)
            await self?.finishIconSizeLoadFromBackground()
        }
    }

    func waitForIconSizeBeforeOpening() {
        startIconSizeLoadAtLaunch()
        guard iconSizeLoadPending, !iconSizeLoaded else { return }
        guard let result = iconSizeLoadLatch.waitAndTake() else { return }
        finishIconSizeLoad(result)
    }

    private func finishIconSizeLoadFromBackground() {
        guard iconSizeLoadPending,
              let result = iconSizeLoadLatch.takeIfAvailable() else { return }
        finishIconSizeLoad(result)
    }

    private func finishIconSizeLoad(_ result: Result<StatusBarInitialPreferences, NSError>) {
        let preferences: StatusBarInitialPreferences
        switch result {
        case .success(let loadedPreferences):
            preferences = loadedPreferences
        case .failure(let error):
            preferences = StatusBarInitialPreferences(iconSize: nil, showWifiStrength: false)
            AirliftBridge.shared.appendFeatureLog("statusbar", "Initial preference read failed: \(error.localizedDescription)")
        }
        iconSizeOn = preferences.iconSize != nil
        let storedIconSize = max(1, preferences.iconSize ?? 11.0)
        iconSizeValue = min(100, storedIconSize)
        appliedIconSizeOn = iconSizeOn
        // Preserve the actual stored value for change detection. A value left
        // by the removed custom-entry UI (>100) must be considered dirty so the
        // next Apply normalizes it to the supported slider range.
        appliedIconSizeValue = storedIconSize
        config.showWifiStrength = preferences.showWifiStrength
        applied.showWifiStrength = preferences.showWifiStrength
        iconSizeLoaded = true
        iconSizeLoadPending = false
    }

    func apply() async -> StatusBarOperationResult? {
        guard !busy else { return nil }
        guard canApply else { return nil }
        let desired = config
        let desiredIconSizeOn = iconSizeOn
        let desiredIconSizeValue = min(100, max(1, iconSizeValue))
        var desiredStatusFields = desired
        desiredStatusFields.showWifiStrength = false
        var appliedStatusFields = applied
        appliedStatusFields.showWifiStrength = false
        let applyStatusConfig = desiredStatusFields != appliedStatusFields
            || (usesArchive && desired.hasCarrierName)
        let applyWifiStrength = desired.showWifiStrength != applied.showWifiStrength
        let applyIconSize = iconSizeHasChanges
        let restoringIcons = applyStatusConfig && usesArchive && (
            desired.restoresLastHiddenIcon(from: applied)
                || (applied.hasStoredBatteryDetailText && !desired.hasAnyArchiveOverride)
        )

        busy = true
        log = []
        let collector = StatusBarLogCollector()
        if desired.hasBatteryDetailText {
            collector.add("Battery Detail Text is written into the same battery entry as Battery Percentage through Hotd0g")
        }
        if desired.hideBattery && usesArchive {
            collector.add("Hide Battery writes a disabled STStatusBarDataBatteryEntry; verify on device whether SpringBoard suppresses the battery glyph")
        }

        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                if applyStatusConfig {
                    if restoringIcons {
                        try StatusBarStore.shared.restoreIconArchive(log: { collector.add($0) })
                    } else {
                        try StatusBarStore.shared.apply(desired, log: { collector.add($0) })
                    }
                }
                if applyWifiStrength {
                    if desired.showWifiStrength {
                        try VehicleSpringBoardPreferenceStore.write(
                            .globalPreferences,
                            changes: ["SBShowRSSI": true]
                        )
                        collector.add("wrote SBShowRSSI = true")
                    } else {
                        // Samae treats this as a plain boolean toggle: OFF is
                        // an explicit false, while Restore Original separately
                        // restores the value captured before Vehicle's first write.
                        try VehicleSpringBoardPreferenceStore.write(
                            .globalPreferences,
                            changes: ["SBShowRSSI": false]
                        )
                        collector.add("wrote SBShowRSSI = false")
                    }
                }
                if applyIconSize {
                    if desiredIconSizeOn {
                        let changes: [String: Any?] = ["ControlIconViewFontPointSize": desiredIconSizeValue]
                        try VehicleSpringBoardPreferenceStore.write(.globalPreferences, changes: changes)
                        collector.add("wrote ControlIconViewFontPointSize = \(desiredIconSizeValue) pt")
                    } else {
                        let restored = try VehicleSpringBoardPreferenceStore.restoreOriginals(
                            for: [.globalPreferences: ["ControlIconViewFontPointSize"]]
                        )
                        let key = VehicleSpringBoardPreferenceDomain.globalPreferences.rawValue
                            + "|ControlIconViewFontPointSize"
                        if !restored.contains(key) {
                            let changes: [String: Any?] = ["ControlIconViewFontPointSize": nil]
                            try VehicleSpringBoardPreferenceStore.write(.globalPreferences, changes: changes)
                        }
                        collector.add("restored ControlIconViewFontPointSize")
                    }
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
            if applyStatusConfig || applyWifiStrength {
                applied = desired
                saveConfig(desired)
            }
            await synchronizeIconSizeState()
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
                let resetKeys: Set<String> = ["ControlIconViewFontPointSize", "SBShowRSSI"]
                // Status Bar Reset deliberately disables these two overrides:
                // remove the custom point-size key and force numeric Wi-Fi RSSI OFF.
                try VehicleSpringBoardPreferenceStore.write(
                    .globalPreferences,
                    changes: [
                        "ControlIconViewFontPointSize": nil,
                        "SBShowRSSI": false
                    ]
                )
                try VehicleSpringBoardPreferenceStore.discardOriginals(
                    for: [.globalPreferences: resetKeys]
                )
                collector.add("disabled Show Wifi Strength and cleared Icon Size")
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
            await synchronizeIconSizeState()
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
