// SPDX-License-Identifier: GPL-3.0-only
// Badge database mechanism adapted from Facet's BadgeStore.swift.

import Foundation
import Combine
import SQLite3
import SwiftUI

nonisolated private enum VehicleBadgeStoreError: LocalizedError {
    case access(String)
    case sqlite(String)

    var errorDescription: String? {
        switch self {
        case .access(let message): return message
        case .sqlite(let message): return "SQLite: \(message)"
        }
    }
}

nonisolated struct VehicleAppBadgeItem: Identifiable, Hashable, Sendable {
    let bundleID: String
    let displayName: String
    var badge: String
    var id: String { bundleID }
}

/// Resolves each application's localized display name from LaunchServices,
/// rather than deriving it from the Bundle ID or reusing Facet's icon scan.
nonisolated private enum VehicleBadgeAppNameResolver {
    static func displayName(for bundleID: String) -> String {
        guard let workspaceClass = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type,
              let workspace = workspaceClass
                .perform(NSSelectorFromString("defaultWorkspace"))?
                .takeUnretainedValue() as? NSObject,
              workspace.responds(to: NSSelectorFromString("applicationProxyForIdentifier:")),
              let proxy = workspace
                .perform(NSSelectorFromString("applicationProxyForIdentifier:"), with: bundleID)?
                .takeUnretainedValue() as? NSObject else {
            return fallbackName(from: bundleID)
        }

        let localizedNameForContext = NSSelectorFromString("localizedNameForContext:")
        if proxy.responds(to: localizedNameForContext),
           let name = proxy.perform(localizedNameForContext, with: nil)?.takeUnretainedValue() as? String {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }

        let localizedName = NSSelectorFromString("localizedName")
        if proxy.responds(to: localizedName),
           let name = proxy.perform(localizedName)?.takeUnretainedValue() as? String {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }

        let bundleURLSelector = NSSelectorFromString("bundleURL")
        if proxy.responds(to: bundleURLSelector),
           let bundleURL = proxy.perform(bundleURLSelector)?.takeUnretainedValue() as? URL,
           let bundle = Bundle(url: bundleURL) {
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let name = bundle.object(forInfoDictionaryKey: key) as? String {
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                }
            }
        }

        return fallbackName(from: bundleID)
    }

    private static func fallbackName(from bundleID: String) -> String {
        let genericComponents: Set<String> = ["app", "ios", "mobile", "application", "client", "bundle"]
        let components = bundleID.split(separator: ".").map(String.init)
        guard let component = components.reversed().first(where: {
            !genericComponents.contains($0.lowercased())
        }) else {
            return "App"
        }
        return component
            .replacingOccurrences(of: "mobile", with: "", options: [.anchored, .caseInsensitive])
            .replacingOccurrences(of: "app", with: "", options: [.anchored, .caseInsensitive])
            .localizedCapitalized
    }
}

nonisolated private final class VehicleBadgeLoadLatch: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var result: Result<[VehicleAppBadgeItem], NSError>?
    private var didSignal = false
    private var didConsume = false

    func signal(_ result: Result<[VehicleAppBadgeItem], NSError>) {
        lock.lock()
        guard !didSignal else { lock.unlock(); return }
        self.result = result
        didSignal = true
        lock.unlock()
        semaphore.signal()
    }

    func waitAndTake() -> Result<[VehicleAppBadgeItem], NSError>? {
        semaphore.wait()
        return takeIfAvailable()
    }

    func takeIfAvailable() -> Result<[VehicleAppBadgeItem], NSError>? {
        lock.lock()
        defer { lock.unlock() }
        guard didSignal, !didConsume else { return nil }
        didConsume = true
        let completed = result
        result = nil
        return completed
    }
}

nonisolated private struct VehicleBadgeBackupSnapshot: Codable, Sendable {
    let createdAt: Date
    let badges: [String: String]
}

/// Uses Facet's FrontBoard applicationState.db / SBApplicationBadgeKey mechanism.
/// Badge edits are backed up before a batch write and only persisted when Apply is tapped.
nonisolated final class VehicleBadgeStore: @unchecked Sendable {
    static let shared = VehicleBadgeStore()

    private let fileManager = FileManager.default
    private let frontBoardDirectory = "/private/var/mobile/Library/FrontBoard"
    private let databasePath = "/private/var/mobile/Library/FrontBoard/applicationState.db"
    private let badgeKey = "SBApplicationBadgeKey"
    private let backupDirectory = "/private/var/mobile/Library/FrontBoard/.facet-backups"
    private var backupPath: String { backupDirectory + "/badges-backup.json" }

    private init() {}

    private func dictionary(_ value: Any?) -> [String: Any] {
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

    private func ensureAccess() throws {
        let directGrant = dictionary(hd_grant_path(frontBoardDirectory))
        if directGrant["ok"] as? Bool != true {
            let fallbackGrant = dictionary(hd_grant_path("/private/var/mobile/Library"))
            guard fallbackGrant["ok"] as? Bool == true else {
                let detail = fallbackGrant["detail"] as? String
                    ?? fallbackGrant["error"] as? String
                    ?? directGrant["detail"] as? String
                    ?? directGrant["error"] as? String
                    ?? "Hotd0g could not grant FrontBoard access."
                throw VehicleBadgeStoreError.access(detail)
            }
        }
        guard fileManager.fileExists(atPath: databasePath) else {
            throw VehicleBadgeStoreError.access("FrontBoard applicationState.db was not found.")
        }
    }

    private func openDatabase(readWrite: Bool) throws -> OpaquePointer {
        var database: OpaquePointer?
        let flags = readWrite ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY
        let result = sqlite3_open_v2(databasePath, &database, flags, nil)
        guard result == SQLITE_OK, let handle = database else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "rc=\(result)"
            if let database { sqlite3_close(database) }
            throw VehicleBadgeStoreError.sqlite(message)
        }
        sqlite3_busy_timeout(handle, 3000)
        return handle
    }

    private func decodeBadgeColumn(_ statement: OpaquePointer, index: Int32) -> String {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_INTEGER:
            let value = sqlite3_column_int64(statement, index)
            return value == 0 ? "" : String(value)
        case SQLITE_FLOAT:
            let value = Int64(sqlite3_column_double(statement, index))
            return value == 0 ? "" : String(value)
        case SQLITE_TEXT:
            guard let value = sqlite3_column_text(statement, index) else { return "" }
            return String(cString: value)
        case SQLITE_BLOB:
            guard let bytes = sqlite3_column_blob(statement, index) else { return "" }
            let length = Int(sqlite3_column_bytes(statement, index))
            let data = Data(bytes: bytes, count: length)
            if let propertyList = try? PropertyListSerialization.propertyList(from: data, format: nil) {
                if let number = propertyList as? NSNumber {
                    return number.int64Value == 0 ? "" : number.stringValue
                }
                if let string = propertyList as? String { return string }
            }
            return ""
        default:
            return ""
        }
    }

    private func readRawBadges(from database: OpaquePointer) -> [String: String] {
        let sql = """
            SELECT a.application_identifier, kvs.value
            FROM kvs
            JOIN application_identifier_tab a ON kvs.application_identifier = a.id
            JOIN key_tab k ON kvs.key = k.id
            WHERE k.key = ?
            """
        var values: [String: String] = [:]
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { return values }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, (badgeKey as NSString).utf8String, -1, nil)
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let rawID = sqlite3_column_text(statement, 0) else { continue }
            let bundleID = String(cString: rawID)
            let value = decodeBadgeColumn(statement, index: 1)
            if !value.isEmpty && value != "0" { values[bundleID] = value }
        }
        return values
    }

    func loadBadges() throws -> [VehicleAppBadgeItem] {
        try ensureAccess()
        let database = try openDatabase(readWrite: false)
        defer { sqlite3_close(database) }

        // Only applications with a currently stored, non-empty badge are shown.
        return readRawBadges(from: database)
            .map { bundleID, badge in
                VehicleAppBadgeItem(bundleID: bundleID, displayName: bundleID, badge: badge)
            }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    private func loadBackupSnapshot() -> VehicleBadgeBackupSnapshot? {
        guard fileManager.fileExists(atPath: backupPath),
              let data = try? VehicleHotd0gFileAccess.read(backupPath) else { return nil }
        return try? JSONDecoder().decode(VehicleBadgeBackupSnapshot.self, from: data)
    }

    private func saveOperationBackup() {
        guard let database = try? openDatabase(readWrite: false) else { return }
        let current = readRawBadges(from: database)
        sqlite3_close(database)

        // Keep a previous non-empty snapshot rather than replacing it with an
        // empty database state, matching Facet's BadgeStore behavior.
        if current.isEmpty, let existing = loadBackupSnapshot(), !existing.badges.isEmpty {
            return
        }

        let snapshot = VehicleBadgeBackupSnapshot(createdAt: Date(), badges: current)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        do {
            try fileManager.createDirectory(
                atPath: backupDirectory,
                withIntermediateDirectories: true
            )
            try VehicleHotd0gFileAccess.writeCreating(backupPath, data)
        } catch {
            // Facet treats its in-place backup as best-effort before writing.
        }
    }

    func applyBadges(_ changes: [String: String]) throws {
        guard !changes.isEmpty else { return }
        try ensureAccess()
        saveOperationBackup()
        for (bundleID, value) in changes.sorted(by: { $0.key < $1.key }) {
            try writeBadgeInternal(value, for: bundleID)
        }

        // Verify the final database state so a Reset is never treated as
        // successful while FrontBoard still reports the old badge value.
        let verificationDatabase = try openDatabase(readWrite: false)
        defer { sqlite3_close(verificationDatabase) }
        let actual = readRawBadges(from: verificationDatabase)
        for (bundleID, value) in changes {
            let expected = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedExpected: String
            if expected.isEmpty || expected == "0" {
                normalizedExpected = ""
            } else if let numeric = Int64(expected) {
                normalizedExpected = String(numeric)
            } else {
                normalizedExpected = expected
            }
            let normalizedActual = actual[bundleID] ?? ""
            guard normalizedActual == normalizedExpected else {
                throw VehicleBadgeStoreError.sqlite("Badge value for \(bundleID) did not persist (expected \(normalizedExpected.isEmpty ? "None" : normalizedExpected), found \(normalizedActual.isEmpty ? "None" : normalizedActual)).")
            }
        }
    }

    private func writeBadgeInternal(_ value: String, for bundleID: String) throws {
        let database = try openDatabase(readWrite: true)
        defer {
            sqlite3_exec(database, "PRAGMA wal_checkpoint(PASSIVE);", nil, nil, nil)
            sqlite3_close(database)
        }

        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "0" {
            let sql = """
                DELETE FROM kvs
                WHERE application_identifier IN (SELECT id FROM application_identifier_tab WHERE application_identifier = ?)
                  AND key IN (SELECT id FROM key_tab WHERE key = ?)
                """
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
                  let statement else {
                throw VehicleBadgeStoreError.sqlite(String(cString: sqlite3_errmsg(database)))
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, (bundleID as NSString).utf8String, -1, nil)
            sqlite3_bind_text(statement, 2, (badgeKey as NSString).utf8String, -1, nil)
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw VehicleBadgeStoreError.sqlite(String(cString: sqlite3_errmsg(database)))
            }
            return
        }

        try executeBindOne(database, sql: "INSERT OR IGNORE INTO application_identifier_tab (application_identifier) VALUES (?)", text: bundleID)
        try executeBindOne(database, sql: "INSERT OR IGNORE INTO key_tab (key) VALUES (?)", text: badgeKey)

        guard let applicationID = queryID(
            database,
            sql: "SELECT id FROM application_identifier_tab WHERE application_identifier = ?",
            text: bundleID
        ), let keyID = queryID(database, sql: "SELECT id FROM key_tab WHERE key = ?", text: badgeKey) else {
            throw VehicleBadgeStoreError.sqlite("Could not resolve the application or badge key row.")
        }

        var exists = false
        var checkStatement: OpaquePointer?
        if sqlite3_prepare_v2(database, "SELECT 1 FROM kvs WHERE application_identifier = ? AND key = ?", -1, &checkStatement, nil) == SQLITE_OK,
           let checkStatement {
            defer { sqlite3_finalize(checkStatement) }
            sqlite3_bind_int64(checkStatement, 1, applicationID)
            sqlite3_bind_int64(checkStatement, 2, keyID)
            exists = sqlite3_step(checkStatement) == SQLITE_ROW
        }

        let sql = exists
            ? "UPDATE kvs SET value = ? WHERE application_identifier = ? AND key = ?"
            : "INSERT INTO kvs (value, application_identifier, key) VALUES (?, ?, ?)"
        var writeStatement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &writeStatement, nil) == SQLITE_OK,
              let writeStatement else {
            throw VehicleBadgeStoreError.sqlite(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(writeStatement) }

        if let number = Int64(trimmed) {
            sqlite3_bind_int64(writeStatement, 1, number)
        } else {
            sqlite3_bind_text(writeStatement, 1, (trimmed as NSString).utf8String, -1, nil)
        }
        sqlite3_bind_int64(writeStatement, 2, applicationID)
        sqlite3_bind_int64(writeStatement, 3, keyID)
        guard sqlite3_step(writeStatement) == SQLITE_DONE else {
            throw VehicleBadgeStoreError.sqlite(String(cString: sqlite3_errmsg(database)))
        }
    }

    private func executeBindOne(_ database: OpaquePointer, sql: String, text: String) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw VehicleBadgeStoreError.sqlite(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, (text as NSString).utf8String, -1, nil)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw VehicleBadgeStoreError.sqlite(String(cString: sqlite3_errmsg(database)))
        }
    }

    private func queryID(_ database: OpaquePointer, sql: String, text: String) -> Int64? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, (text as NSString).utf8String, -1, nil)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return sqlite3_column_int64(statement, 0)
    }
}

@MainActor
final class VehicleAppBadgeModel: ObservableObject {
    @Published private(set) var items: [VehicleAppBadgeItem] = []
    @Published private(set) var stagedValues: [String: String] = [:]
    @Published private(set) var isLoading = false
    @Published private(set) var isApplying = false

    private var originalValues: [String: String] = [:]
    private var knownItemsByBundleID: [String: VehicleAppBadgeItem] = [:]
    private var didStartLoad = false
    private var didCompleteLoad = false
    private var initialLoadError: String?
    private let loadLatch = VehicleBadgeLoadLatch()

    var hasChanges: Bool { !stagedValues.isEmpty }

    /// Starts the same detached-read / semaphore-latch flow used by Cards.
    func startInitialLoad() {
        guard !didStartLoad else { return }
        didStartLoad = true
        isLoading = true
        let latch = loadLatch

        Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<[VehicleAppBadgeItem], NSError>
            do {
                result = .success(try VehicleBadgeStore.shared.loadBadges())
            } catch {
                result = .failure(error as NSError)
            }
            // Signal before hopping back to MainActor. The view may be waiting
            // on the main thread exactly as Cards does during its first scan.
            latch.signal(result)
            await self?.finishInitialLoadIfAvailable()
        }
    }

    func waitForInitialLoadBeforeDisplaying() -> String? {
        startInitialLoad()
        if didCompleteLoad { return initialLoadError }
        guard let result = loadLatch.waitAndTake() else { return initialLoadError }
        return finishInitialLoad(result)
    }

    private func finishInitialLoadIfAvailable() {
        guard !didCompleteLoad,
              let result = loadLatch.takeIfAvailable() else { return }
        _ = finishInitialLoad(result)
    }

    @discardableResult
    private func finishInitialLoad(_ result: Result<[VehicleAppBadgeItem], NSError>) -> String? {
        guard !didCompleteLoad else { return nil }
        isLoading = false
        didCompleteLoad = true

        switch result {
        case .success(let loadedItems):
            // Resolve localized display names on MainActor. The detached database
            // read has already signalled its latch, so LaunchServices can never
            // deadlock against the main-thread wait used by Cards.
            let namedItems = loadedItems.map { item in
                VehicleAppBadgeItem(
                    bundleID: item.bundleID,
                    displayName: VehicleBadgeAppNameResolver.displayName(for: item.bundleID),
                    badge: item.badge
                )
            }
            let sortedItems = namedItems.sorted {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
            items = sortedItems
            knownItemsByBundleID = Dictionary(uniqueKeysWithValues: sortedItems.map { ($0.bundleID, $0) })
            originalValues = Dictionary(uniqueKeysWithValues: sortedItems.map { ($0.bundleID, $0.badge) })
            initialLoadError = nil
            return nil
        case .failure(let error):
            initialLoadError = error.localizedDescription
            return initialLoadError
        }
    }

    /// A reset is a staged delete and immediately removes that app from the
    /// visible list. The database changes only when Apply is pressed.
    func stage(_ value: String, for bundleID: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed == "0") ? "" : trimmed
        let original = originalValues[bundleID] ?? ""

        if normalized == original {
            stagedValues.removeValue(forKey: bundleID)
        } else {
            stagedValues[bundleID] = normalized
        }

        if normalized.isEmpty {
            withAnimation(.easeInOut(duration: 0.16)) {
                items.removeAll { $0.bundleID == bundleID }
            }
            return
        }

        guard var item = knownItemsByBundleID[bundleID] else { return }
        item.badge = normalized
        knownItemsByBundleID[bundleID] = item
        if let index = items.firstIndex(where: { $0.bundleID == bundleID }) {
            items[index] = item
        } else {
            items.append(item)
        }
        items.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    func applyStaged() async -> String? {
        guard !stagedValues.isEmpty, !isApplying else { return nil }
        isApplying = true
        let changes = stagedValues
        let errorMessage = await Task.detached(priority: .userInitiated) { () -> String? in
            do {
                try VehicleBadgeStore.shared.applyBadges(changes)
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value
        isApplying = false

        guard errorMessage == nil else { return errorMessage }
        for (bundleID, value) in changes {
            let normalized = (value == "0") ? "" : value
            originalValues[bundleID] = normalized
            if var knownItem = knownItemsByBundleID[bundleID] {
                knownItem.badge = normalized
                knownItemsByBundleID[bundleID] = knownItem
            }
        }
        stagedValues.removeAll()
        withAnimation(.easeInOut(duration: 0.16)) {
            items.removeAll { $0.badge.isEmpty || $0.badge == "0" }
        }
        return nil
    }
}

@MainActor
struct VehicleAppBadgesView: View {
    @EnvironmentObject private var manager: VehicleManager
    @Environment(\.vehicleAccentColor) private var accentColor
    @StateObject private var badges = VehicleAppBadgeModel()

    private let resetColor = Color(red: 233.0 / 255.0, green: 81.0 / 255.0, blue: 81.0 / 255.0)

    var body: some View {
        List {
            Section {
                if badges.items.isEmpty {
                    if !badges.isLoading {
                        VehicleEmptyAlert(
                            title: "No app badges!",
                            text: "No applications with active notification badges were found."
                        )
                    }
                } else {
                    ForEach(badges.items) { item in
                        Button {
                            showBadgeInput(for: item)
                        } label: {
                            HStack(spacing: 12) {
                                Text(item.displayName)
                                    .font(.system(size: 17, weight: .regular, design: .default))
                                    .foregroundStyle(accentColor)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 8)
                                if !item.badge.isEmpty && item.badge != "0" {
                                    Text(item.badge)
                                        .font(.caption.bold().monospacedDigit())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Color.red, in: Capsule())
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .tint(accentColor)
                        // Keep the native List button press/highlight response.
                        .buttonStyle(.automatic)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button("Reset", systemImage: "arrow.counterclockwise", role: .destructive) {
                                badges.stage("", for: item.bundleID)
                            }
                            .tint(resetColor)
                        }
                    }
                }
            } header: {
                HeaderLabel("Badges", symbol: "app.badge")
            } footer: {
                Text("Please note that applied badge will reset after opening app.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("App Badges")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    applyBadges()
                } label: {
                    Image(systemName: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!badges.hasChanges || badges.isApplying || badges.isLoading)
                .accessibilityLabel("Apply app badges")
            }
        }
        .onAppear {
            if let error = badges.waitForInitialLoadBeforeDisplaying() {
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to load app badges!",
                    message: error
                )
            }
        }
    }

    private func showBadgeInput(for item: VehicleAppBadgeItem) {
        VehicleAlertPresenter.shared.showTextInput(
            title: item.displayName,
            message: "Type text/number which you’d like to see:",
            placeholder: "",
            initialValue: item.badge
        ) { value in
            badges.stage(value, for: item.bundleID)
        }
    }

    private func applyBadges() {
        guard badges.hasChanges, !badges.isApplying else { return }
        Task { @MainActor in
            let error = await badges.applyStaged()
            if let error {
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to apply Tweaks!",
                    message: "Check logs for more info."
                )
                print("(bd) apply failed: \(error)")
            } else {
                VehicleHaptics.soft()
                VehicleAlertPresenter.shared.showCancelAndRespringPrompt(
                    title: "Successfully applied badges!",
                    message: "Respring your device to see applied changes.",
                    onRespring: { manager.shouldRespring = true }
                )
            }
        }
    }
}
