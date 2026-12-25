// SPDX-License-Identifier: GPL-3.0-only
//
// Derived from Samae's IconThemeStore.swift (GPL-3.0-only).
// Icon theme operations: WebClips, IconState/DesiredIconState updates,
// transactional backups, rollback, and per-icon restore.
// Vehicle file access is routed through its ResSet27 Hotd0g bridge.

import Foundation
import UIKit
import Darwin

nonisolated enum VehicleIconThemeError: LocalizedError {
    case invalidInput(String)
    case io(String)

    var errorDescription: String? {
        switch self {
        case .invalidInput(let message): return message
        case .io(let message): return "Read/write failed: " + message
        }
    }
}

nonisolated struct VehicleIconImport: Identifiable, Sendable {
    let bundleID: String
    let title: String
    let png: Data
    var id: String { bundleID }
}

nonisolated struct VehiclePendingIcon: Identifiable, Codable, Equatable, Sendable {
    let bundleID: String
    let title: String
    let filename: String
    let createdAt: Date
    var id: String { bundleID }
}

nonisolated struct VehicleThemedIconRecord: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let bundleID: String
    let webclipID: String
    let title: String
    let hideOriginal: Bool
    let createdAt: Date
    var replacedLayouts: [String]? = nil
}

nonisolated struct VehicleHomeScreenApp: Identifiable, Hashable, Sendable {
    let bundleID: String
    let displayName: String
    var id: String { bundleID }
}

nonisolated struct VehicleManualIconApp: Identifiable, Codable, Equatable, Sendable {
    let bundleID: String
    let title: String
    var id: String { bundleID.lowercased() }
}

nonisolated struct VehicleGalleryIconState: Identifiable, Codable, Equatable, Sendable {
    let bundleID: String
    var pendingFilename: String?
    var appliedFilename: String?
    var fallbackFilename: String?
    var isClearPending: Bool
    var id: String { bundleID.lowercased() }
}

nonisolated enum VehicleIconThemeStoredFile {
    static func readIfPresent(_ url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    static func dictionary(_ data: Data, at url: URL) throws -> [String: Any] {
        let value = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dictionary = value as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: url])
        }
        return dictionary
    }
}

nonisolated final class VehicleIconThemeStore {
    static let shared = VehicleIconThemeStore()

    private let fm = FileManager.default
    private let libraryRoot = "/private/var/mobile/Library"
    private let webClipsDir = "/private/var/mobile/Library/WebClips"
    private let iconStatePath = "/private/var/mobile/Library/SpringBoard/IconState.plist"
    private let desiredIconStatePath = "/private/var/mobile/Library/SpringBoard/DesiredIconState.plist"

    private var baseDir: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vehicle/IconThemes", isDirectory: true)
    }
    private var backupsDir: URL { baseDir.appendingPathComponent("Backups", isDirectory: true) }
    private var thumbnailsDir: URL { baseDir.appendingPathComponent("Thumbnails", isDirectory: true) }
    private var pendingDir: URL { baseDir.appendingPathComponent("Pending", isDirectory: true) }
    private var galleryDir: URL { baseDir.appendingPathComponent("Gallery", isDirectory: true) }
    private var recordsURL: URL { baseDir.appendingPathComponent("records.json") }
    private var pendingURL: URL { pendingDir.appendingPathComponent("pending.json") }
    private var deletionsURL: URL { baseDir.appendingPathComponent("pending-deletions.json") }
    private var manualAppsURL: URL { baseDir.appendingPathComponent("manual-apps.json") }
    private var manualApplyIDsURL: URL { baseDir.appendingPathComponent("manual-apps-needing-apply.json") }
    private var galleryURL: URL { galleryDir.appendingPathComponent("gallery.json") }
    private var iconStateBackupURL: URL { backupsDir.appendingPathComponent("IconState.plist") }
    private var desiredIconStateBackupURL: URL { backupsDir.appendingPathComponent("DesiredIconState.plist") }

    // MARK: - Persistent app-side state

    func loadRecords() -> [VehicleThemedIconRecord] {
        (try? readRecords()) ?? []
    }

    func recordsForMutation() throws -> [VehicleThemedIconRecord] {
        try readRecords()
    }

    fileprivate func readRecords() throws -> [VehicleThemedIconRecord] {
        guard let data = try VehicleIconThemeStoredFile.readIfPresent(recordsURL) else { return [] }
        let list = try JSONDecoder().decode([VehicleThemedIconRecord].self, from: data)
        guard list.allSatisfy({ !$0.webclipID.isEmpty && !$0.webclipID.contains("/") }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return list.sorted { $0.createdAt > $1.createdAt }
    }

    private func saveRecords(_ records: [VehicleThemedIconRecord]) throws {
        try fm.createDirectory(at: baseDir, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(records)
        try data.write(to: recordsURL, options: .atomic)
    }

    func thumbnailData(for record: VehicleThemedIconRecord) -> Data? {
        try? Data(contentsOf: thumbnailsDir.appendingPathComponent("\(record.webclipID).png"))
    }

    private func saveThumbnail(_ data: Data, webclipID: String) {
        try? fm.createDirectory(at: thumbnailsDir, withIntermediateDirectories: true)
        try? data.write(to: thumbnailsDir.appendingPathComponent("\(webclipID).png"), options: .atomic)
    }

    private func removeThumbnail(webclipID: String) {
        try? fm.removeItem(at: thumbnailsDir.appendingPathComponent("\(webclipID).png"))
    }

    func loadPending() -> [VehiclePendingIcon] {
        (try? readPending()) ?? []
    }

    private func readPending() throws -> [VehiclePendingIcon] {
        guard let data = try VehicleIconThemeStoredFile.readIfPresent(pendingURL) else { return [] }
        let items = try JSONDecoder().decode([VehiclePendingIcon].self, from: data)
        guard items.allSatisfy({
            !$0.bundleID.isEmpty &&
            !$0.filename.isEmpty &&
            !$0.filename.contains("/") &&
            $0.filename.hasSuffix(".png")
        }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return items.sorted {
            let order = $0.title.localizedCaseInsensitiveCompare($1.title)
            if order == .orderedSame {
                return $0.bundleID.localizedCaseInsensitiveCompare($1.bundleID) == .orderedAscending
            }
            return order == .orderedAscending
        }
    }

    private func savePending(_ items: [VehiclePendingIcon]) throws {
        try fm.createDirectory(at: pendingDir, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(items)
        try data.write(to: pendingURL, options: .atomic)
    }

    func pendingPNG(for item: VehiclePendingIcon) -> Data? {
        try? Data(contentsOf: pendingDir.appendingPathComponent(item.filename))
    }

    /// Stages ZIP icons in the app container. Existing pending icons with the same
    /// bundle ID are replaced; active WebClip records are not touched until Apply.
    @discardableResult
    func stage(_ imports: [VehicleIconImport]) throws -> Int {
        var pending = try readPending()
        var added = 0
        try fm.createDirectory(at: pendingDir, withIntermediateDirectories: true)

        for icon in imports {
            guard !icon.png.isEmpty else { continue }
            if let index = pending.firstIndex(where: { $0.bundleID.caseInsensitiveCompare(icon.bundleID) == .orderedSame }) {
                try? fm.removeItem(at: pendingDir.appendingPathComponent(pending[index].filename))
                pending.remove(at: index)
            }
            let filename = UUID().uuidString + ".png"
            try icon.png.write(to: pendingDir.appendingPathComponent(filename), options: .atomic)
            pending.append(VehiclePendingIcon(
                bundleID: icon.bundleID,
                title: icon.title,
                filename: filename,
                createdAt: Date()
            ))
            try updateGalleryFallbackIfNeeded(bundleID: icon.bundleID, image: icon.png)
            added += 1
        }
        try savePending(pending)
        return added
    }

    func pendingImports() throws -> [VehicleIconImport] {
        try readPending().compactMap { item in
            guard let data = pendingPNG(for: item), !data.isEmpty else { return nil }
            return VehicleIconImport(bundleID: item.bundleID, title: item.title, png: data)
        }
    }

    func removePending(bundleID: String) throws {
        var pending = try readPending()
        let removed = pending.filter { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
        pending.removeAll { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
        for item in removed {
            try? fm.removeItem(at: pendingDir.appendingPathComponent(item.filename))
        }
        try savePending(pending)
    }

    func clearPending() throws {
        let items = try readPending()
        for item in items {
            try? fm.removeItem(at: pendingDir.appendingPathComponent(item.filename))
        }
        try savePending([])
    }

    func clearStagedDeletions() throws {
        try fm.createDirectory(at: baseDir, withIntermediateDirectories: true)
        try JSONEncoder().encode([VehicleThemedIconRecord]()).write(to: deletionsURL, options: .atomic)
    }

    func deletePending(_ item: VehiclePendingIcon) throws {
        var pending = try readPending()
        pending.removeAll { $0.bundleID == item.bundleID && $0.filename == item.filename }
        try? fm.removeItem(at: pendingDir.appendingPathComponent(item.filename))
        try savePending(pending)
    }

    // MARK: - Manually added Bundle IDs

    func loadManualApps() -> [VehicleManualIconApp] {
        guard let data = try? Data(contentsOf: manualAppsURL),
              let apps = try? JSONDecoder().decode([VehicleManualIconApp].self, from: data) else { return [] }
        return sortedApps(apps)
    }

    func addManualApp(bundleID: String, title: String) throws {
        let cleanID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else {
            throw VehicleIconThemeError.invalidInput("Bundle ID cannot be empty.")
        }
        var apps = loadManualApps()
        if !apps.contains(where: { $0.bundleID.caseInsensitiveCompare(cleanID) == .orderedSame }) {
            apps.append(VehicleManualIconApp(bundleID: cleanID, title: title.isEmpty ? Self.friendlyName(for: cleanID) : title))
        }
        try fm.createDirectory(at: baseDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(sortedApps(apps)).write(to: manualAppsURL, options: .atomic)
        try markManualAppNeedsApply(bundleID: cleanID)
    }

    func removeManualApp(bundleID: String) throws {
        let apps = loadManualApps().filter { $0.bundleID.caseInsensitiveCompare(bundleID) != .orderedSame }
        try fm.createDirectory(at: baseDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(apps).write(to: manualAppsURL, options: .atomic)
        try removeManualApplyID(bundleID: bundleID)
    }

    func loadManualApplyIDs() -> Set<String> {
        guard let data = try? Data(contentsOf: manualApplyIDsURL),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(ids.map { $0.lowercased() })
    }

    func markManualAppNeedsApply(bundleID: String) throws {
        var ids = loadManualApplyIDs()
        ids.insert(bundleID.lowercased())
        try fm.createDirectory(at: baseDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(ids.sorted()).write(to: manualApplyIDsURL, options: .atomic)
    }

    func removeManualApplyID(bundleID: String) throws {
        var ids = loadManualApplyIDs()
        ids.remove(bundleID.lowercased())
        try fm.createDirectory(at: baseDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(ids.sorted()).write(to: manualApplyIDsURL, options: .atomic)
    }

    func clearManualApplyIDs() throws {
        try fm.createDirectory(at: baseDir, withIntermediateDirectories: true)
        try JSONEncoder().encode([String]()).write(to: manualApplyIDsURL, options: .atomic)
    }

    func removeStagedDeletions(bundleID: String) throws {
        let staged = loadStagedDeletions().filter {
            $0.bundleID.caseInsensitiveCompare(bundleID) != .orderedSame
        }
        try fm.createDirectory(at: baseDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(staged).write(to: deletionsURL, options: .atomic)
    }

    private func sortedApps(_ apps: [VehicleManualIconApp]) -> [VehicleManualIconApp] {
        apps.sorted {
            let order = $0.title.localizedCaseInsensitiveCompare($1.title)
            if order == .orderedSame {
                return $0.bundleID.localizedCaseInsensitiveCompare($1.bundleID) == .orderedAscending
            }
            return order == .orderedAscending
        }
    }

    // MARK: - Deferred WebClip deletion

    func loadStagedDeletions() -> [VehicleThemedIconRecord] {
        guard let data = try? Data(contentsOf: deletionsURL),
              let records = try? JSONDecoder().decode([VehicleThemedIconRecord].self, from: data) else { return [] }
        return records
    }

    func stageDeletion(_ record: VehicleThemedIconRecord) throws {
        var staged = loadStagedDeletions()
        if !staged.contains(where: { $0.id == record.id && $0.webclipID == record.webclipID }) {
            staged.append(record)
        }
        try fm.createDirectory(at: baseDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(staged).write(to: deletionsURL, options: .atomic)
    }

    func completeStagedDeletion(_ record: VehicleThemedIconRecord) throws {
        let staged = loadStagedDeletions().filter { !($0.id == record.id && $0.webclipID == record.webclipID) }
        try fm.createDirectory(at: baseDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(staged).write(to: deletionsURL, options: .atomic)
    }

    // MARK: - Gallery icon overrides

    func loadGalleryIcons() -> [VehicleGalleryIconState] {
        guard let data = try? Data(contentsOf: galleryURL),
              let states = try? JSONDecoder().decode([VehicleGalleryIconState].self, from: data) else { return [] }
        return states
    }

    func galleryIcon(for bundleID: String) -> VehicleGalleryIconState? {
        loadGalleryIcons().first { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
    }

    func galleryPNG(filename: String?) -> Data? {
        guard let filename, !filename.isEmpty, !filename.contains("/") else { return nil }
        return try? Data(contentsOf: galleryDir.appendingPathComponent(filename))
    }

    func galleryPreviewPNG(for bundleID: String) -> Data? {
        guard let state = galleryIcon(for: bundleID), !state.isClearPending else { return nil }
        return galleryPNG(filename: state.pendingFilename ?? state.appliedFilename)
    }

    func galleryFallbackPNG(for bundleID: String) -> Data? {
        guard let state = galleryIcon(for: bundleID) else { return nil }
        return galleryPNG(filename: state.fallbackFilename)
    }

    func hasGalleryIcon(for bundleID: String) -> Bool {
        guard let state = galleryIcon(for: bundleID) else { return false }
        return state.pendingFilename != nil || state.appliedFilename != nil || state.isClearPending
    }

    func stageGalleryIcon(bundleID: String, png: Data) throws {
        guard !png.isEmpty else { throw VehicleIconThemeError.invalidInput("The selected image is empty.") }
        try fm.createDirectory(at: galleryDir, withIntermediateDirectories: true)
        var states = loadGalleryIcons()
        let index = states.firstIndex { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
        var state = index.map { states[$0] } ?? VehicleGalleryIconState(
            bundleID: bundleID,
            pendingFilename: nil,
            appliedFilename: nil,
            fallbackFilename: nil,
            isClearPending: false
        )

        if state.fallbackFilename == nil && state.appliedFilename == nil {
            let record = loadRecords().first { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
            let themePending = (try? readPending())?.first { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
            var fallback = record.flatMap { thumbnailData(for: $0) }

            // A theme record may outlive its cached thumbnail. Read the current
            // WebClip icon through Hotd0g before replacing it, so Clear can put
            // the exact theme image back instead of accidentally removing it.
            if fallback == nil, let record {
                let activeIconPath = "\(webClipsDir)/\(record.webclipID).webclip/icon.png"
                fallback = try VehicleResSet27Hotd0gBridge.readOptionalData(at: activeIconPath)
                if fallback == nil {
                    throw VehicleIconThemeError.io("The current theme icon could not be preserved for Clear.")
                }
            }
            if fallback == nil, let themePending {
                fallback = pendingPNG(for: themePending)
            }
            if let fallback {
                let fallbackName = "fallback-\(UUID().uuidString).png"
                try fallback.write(to: galleryDir.appendingPathComponent(fallbackName), options: .atomic)
                state.fallbackFilename = fallbackName
            }
        }

        if let old = state.pendingFilename { try? fm.removeItem(at: galleryDir.appendingPathComponent(old)) }
        let filename = "gallery-\(UUID().uuidString).png"
        try png.write(to: galleryDir.appendingPathComponent(filename), options: .atomic)
        state.pendingFilename = filename
        state.isClearPending = false
        if let index { states[index] = state } else { states.append(state) }
        try saveGalleryIcons(states)
    }

    func clearGalleryIcon(bundleID: String) throws {
        var states = loadGalleryIcons()
        guard let index = states.firstIndex(where: { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }) else { return }
        var state = states[index]
        if let pending = state.pendingFilename {
            try? fm.removeItem(at: galleryDir.appendingPathComponent(pending))
            state.pendingFilename = nil
        }
        if state.appliedFilename != nil {
            state.isClearPending = true
            states[index] = state
        } else {
            if let fallback = state.fallbackFilename { try? fm.removeItem(at: galleryDir.appendingPathComponent(fallback)) }
            states.remove(at: index)
        }
        try saveGalleryIcons(states)
    }

    func markGalleryIconApplied(bundleID: String) throws {
        var states = loadGalleryIcons()
        guard let index = states.firstIndex(where: { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }),
              let pending = states[index].pendingFilename else { return }
        if let previous = states[index].appliedFilename, previous != pending {
            try? fm.removeItem(at: galleryDir.appendingPathComponent(previous))
        }
        states[index].appliedFilename = pending
        states[index].pendingFilename = nil
        states[index].isClearPending = false
        try saveGalleryIcons(states)
    }

    func completeGalleryClear(bundleID: String) throws {
        var states = loadGalleryIcons()
        guard let index = states.firstIndex(where: { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }) else { return }
        let state = states.remove(at: index)
        for filename in [state.pendingFilename, state.appliedFilename, state.fallbackFilename].compactMap({ $0 }) {
            try? fm.removeItem(at: galleryDir.appendingPathComponent(filename))
        }
        try saveGalleryIcons(states)
    }

    func clearAllGalleryIcons() throws {
        for state in loadGalleryIcons() {
            for filename in [state.pendingFilename, state.appliedFilename, state.fallbackFilename].compactMap({ $0 }) {
                try? fm.removeItem(at: galleryDir.appendingPathComponent(filename))
            }
        }
        try saveGalleryIcons([])
    }

    func stageGalleryFallback(bundleID: String, image: Data) throws {
        try updateGalleryFallbackIfNeeded(bundleID: bundleID, image: image)
    }

    func discardGalleryIcon(bundleID: String) throws {
        var states = loadGalleryIcons()
        guard let index = states.firstIndex(where: { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }) else { return }
        let state = states.remove(at: index)
        for filename in [state.pendingFilename, state.appliedFilename, state.fallbackFilename].compactMap({ $0 }) {
            try? fm.removeItem(at: galleryDir.appendingPathComponent(filename))
        }
        try saveGalleryIcons(states)
    }

    private func updateGalleryFallbackIfNeeded(bundleID: String, image: Data) throws {
        var states = loadGalleryIcons()
        guard let index = states.firstIndex(where: { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }) else { return }
        let filename = "fallback-\(UUID().uuidString).png"
        try image.write(to: galleryDir.appendingPathComponent(filename), options: .atomic)
        let previous = states[index].fallbackFilename
        states[index].fallbackFilename = filename
        try saveGalleryIcons(states)
        if let previous { try? fm.removeItem(at: galleryDir.appendingPathComponent(previous)) }
    }

    private func saveGalleryIcons(_ states: [VehicleGalleryIconState]) throws {
        try fm.createDirectory(at: galleryDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(states).write(to: galleryURL, options: .atomic)
    }

    // MARK: - Home Screen app discovery

    func scanHomeScreenApps() throws -> [VehicleHomeScreenApp] {
        // Preserve the original Vehicle scanner: ResSet27 ensures access and
        // falls back to Hotd0g status/read when Foundation cannot read IconState.
        let data = try VehicleResSet27Hotd0gBridge.readData(at: iconStatePath)
        let dictionary = try VehicleIconThemeStoredFile.dictionary(
            data,
            at: URL(fileURLWithPath: iconStatePath)
        )
        var found: [String] = []
        var seen = Set<String>()

        func collect(_ value: Any?) {
            if let string = value as? String {
                if string.contains("."), seen.insert(string).inserted { found.append(string) }
            } else if let array = value as? [Any] {
                for item in array { collect(item) }
            } else if let object = value as? [String: Any] {
                if let nested = object["iconLists"] { collect(nested) }
            }
        }

        collect(dictionary["buttonBar"])
        collect(dictionary["iconLists"])
        return found.map {
            VehicleHomeScreenApp(bundleID: $0, displayName: Self.friendlyName(for: $0))
        }
    }

    /// Same installed-app filtering as Samae: IconState plus the LaunchServices CSStore.
    static func installedBundleIDs() -> Set<String> {
        var ids = Set<String>()
        if let apps = try? shared.scanHomeScreenApps() {
            for app in apps where app.bundleID.contains(".") { ids.insert(app.bundleID) }
        }
        for bundleID in VehicleIconAppCatalog.nameByBundleID().keys where bundleID.contains(".") {
            ids.insert(bundleID)
        }
        return ids
    }

    static func placeholderPNG() -> Data? {
        UIImage(named: "IconThemePlaceholder")?.pngData()
    }

    /// Resolve the app name without scanning protected app-installation roots.
    /// LaunchServices CSStore is the primary source; known labels and the
    /// Bundle ID suffix are safe deterministic fallbacks.
    static func friendlyName(for bundleID: String) -> String {
        let known: [String: String] = [
            "com.tencent.xin": "WeChat",
            "com.tencent.mqq": "QQ",
            "com.alipay.iphoneclient": "Alipay",
            "com.ss.iphone.ugc.Aweme": "Douyin",
            "com.zhiliaoapp.musically": "TikTok",
            "com.xingin.discover": "Xiaohongshu",
            "tv.danmaku.bilianime": "Bilibili",
            "com.taobao.taobao4iphone": "Taobao",
            "com.360buy.jdmobile": "JD",
            "com.sina.weibo": "Weibo",
            "com.netease.cloudmusic": "NetEase Music",
            "com.tencent.QQMusic": "QQ Music",
            "com.autonavi.amap": "Amap",
            "com.baidu.map": "Baidu Maps",
            "ph.telegra.Telegraph": "Telegram",
            "com.atebits.Tweetie2": "X",
            "com.burbn.instagram": "Instagram",
            "com.google.ios.youtube": "YouTube",
            "com.apple.Preferences": "Settings",
            "com.apple.mobilephone": "Phone",
            "com.apple.MobileSMS": "Messages",
            "com.apple.mobilesafari": "Safari",
            "com.apple.mobileslideshow": "Photos",
            "com.apple.camera": "Camera",
            "com.apple.Music": "Music",
            "com.apple.AppStore": "App Store",
            "com.apple.Passbook": "Wallet",
            "com.apple.mobilemail": "Mail",
            "com.apple.mobilenotes": "Notes",
            "com.apple.mobilecal": "Calendar",
            "com.apple.mobiletimer": "Clock",
            "com.apple.weather": "Weather",
            "com.apple.Maps": "Maps",
            "com.apple.DocumentsApp": "Files",
            "com.apple.shortcuts": "Shortcuts",
            "com.apple.calculator": "Calculator",
            "com.apple.Health": "Health",
            "com.apple.facetime": "FaceTime",
            "com.apple.MobileAddressBook": "Contacts",
            "com.google.Tachyon": "Google Meet"
        ]
        if bundleID == "com.apple.MobileStore" { return "iTunes Store" }
        if let launchServicesName = VehicleIconAppCatalog.cachedName(for: bundleID),
           !launchServicesName.isEmpty {
            return launchServicesName
        }
        if let knownName = known[bundleID] { return knownName }
        let last = bundleID.split(separator: ".").last.map(String.init) ?? bundleID
        return last.isEmpty ? bundleID : last.prefix(1).uppercased() + last.dropFirst()
    }

    static let clockBundleID = "com.apple.mobiletimer"
    static let calendarBundleID = "com.apple.mobilecal"

    static var themeSkippedBundleIDs: Set<String> {
        var result = Set<String>()
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "Samae.skipClockTheme") == nil || defaults.bool(forKey: "Samae.skipClockTheme") {
            result.insert(clockBundleID)
        }
        if defaults.object(forKey: "Samae.skipCalendarTheme") == nil || defaults.bool(forKey: "Samae.skipCalendarTheme") {
            result.insert(calendarBundleID)
        }
        return result
    }

    func record(forBundleID bundleID: String) -> VehicleThemedIconRecord? {
        loadRecords().first { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
    }

    // MARK: - Apply / Restore WebClip icons

    func apply(
        bundleID: String,
        title: String,
        iconPNG: Data,
        hideOriginal: Bool = true,
        hideLabel: Bool = false
    ) throws -> VehicleThemedIconRecord {
        let cleanID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else {
            throw VehicleIconThemeError.invalidInput("Bundle ID cannot be empty.")
        }
        guard !cleanTitle.isEmpty, !iconPNG.isEmpty else {
            throw VehicleIconThemeError.invalidInput("The icon image or display name is empty.")
        }

        try VehicleResSet27Hotd0gBridge.ensureAccess(to: libraryRoot, requireWritable: true)
        try backupIconStateIfNeeded()

        var records = try readRecords()
        let existingIndex = records.firstIndex { $0.bundleID.caseInsensitiveCompare(cleanID) == .orderedSame }
        let webclipID = existingIndex.map { records[$0].webclipID }
            ?? UUID().uuidString.replacingOccurrences(of: "-", with: "")

        try ensureDirectory(webClipsDir)
        try VehicleResSet27Hotd0gBridge.ensureAccess(to: webClipsDir, requireWritable: true)

        let clipDir = "\(webClipsDir)/\(webclipID).webclip"
        let existed = fm.fileExists(atPath: clipDir)
        let iconPath = "\(clipDir)/icon.png"
        let infoPath = "\(clipDir)/Info.plist"
        let originalIcon = try readOptionalSystemFile(iconPath)
        let originalInfo = try readOptionalSystemFile(infoPath)
        try ensureDirectory(clipDir)

        var committed = false
        defer {
            if !committed {
                do {
                    if existed {
                        for (path, original) in [(iconPath, originalIcon), (infoPath, originalInfo)] {
                            if let original {
                                try writeRawFile(path, data: original)
                            } else if fm.fileExists(atPath: path) {
                                try VehicleResSet27Hotd0gBridge.removeItem(at: path)
                            }
                        }
                    } else {
                        try removeWebClipDirectory(clipDir)
                    }
                } catch {
                    // Rollback is best-effort, but never silently replace the original WebClip.
                }
            }
        }

        try writeRawFile(iconPath, data: iconPNG)

        let info: [String: Any] = [
            "ApplicationBundleIdentifier": cleanID,
            "IsAppClip": false,
            "FullScreen": true,
            "ContentMode": "UIWebClipContentModeRecommended",
            "Title": hideLabel ? "" : cleanTitle,
            "IconIsPrecomposed": true,
            "RemovalDisallowed": false
        ]
        let infoData = try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
        try writeRawFile(infoPath, data: infoData)

        let previous = existingIndex.map { records[$0] }
        var record = VehicleThemedIconRecord(
            id: previous?.id ?? UUID(),
            bundleID: cleanID,
            webclipID: webclipID,
            title: cleanTitle,
            hideOriginal: hideOriginal,
            createdAt: Date()
        )

        try updateLayouts(bundle: cleanID, clip: webclipID, previous: previous, hide: hideOriginal) { replaced in
            record.replacedLayouts = replaced
            if let index = existingIndex {
                records[index] = record
            } else {
                records.insert(record, at: 0)
            }
            try saveRecords(records)
        }

        committed = true
        saveThumbnail(iconPNG, webclipID: webclipID)
        return record
    }

    func restore(_ record: VehicleThemedIconRecord) throws {
        try VehicleResSet27Hotd0gBridge.ensureAccess(to: libraryRoot, requireWritable: true)
        let clipDir = "\(webClipsDir)/\(record.webclipID).webclip"
        var records = try readRecords()
        // Idempotent restoration matters when an Apply operation is resumed
        // after an interrupted staged deletion. Use the stored snapshot if the
        // JSON record was already removed but the WebClip cleanup was not.
        let current = records.first(where: { $0.id == record.id && $0.webclipID == record.webclipID }) ?? record
        try updateLayouts(bundle: current.bundleID, clip: current.webclipID, previous: current, hide: nil)
        try removeWebClipDirectory(clipDir)
        records.removeAll { $0.id == record.id }
        try saveRecords(records)
        removeThumbnail(webclipID: record.webclipID)
    }

    // MARK: - IconState backups and edits

    private func backupIconStateIfNeeded() throws {
        try fm.createDirectory(at: backupsDir, withIntermediateDirectories: true)
        for (path, data, _) in try layouts() {
            let name = (path as NSString).lastPathComponent
            let url = backupsDir.appendingPathComponent(name)
            if let saved = try VehicleIconThemeStoredFile.readIfPresent(url) {
                _ = try VehicleIconThemeStoredFile.dictionary(saved, at: url)
                continue
            }
            try data.write(to: url, options: .atomic)
        }
    }

    private func layouts() throws -> [(path: String, original: Data, layout: [String: Any])] {
        var result: [(path: String, original: Data, layout: [String: Any])] = []
        for path in [iconStatePath, desiredIconStatePath] {
            let data = try VehicleResSet27Hotd0gBridge.readOptionalData(at: path)
            guard let data else {
                if path == iconStatePath { throw CocoaError(.fileReadNoSuchFile) }
                continue
            }
            result.append((path, data, try VehicleIconThemeStoredFile.dictionary(data, at: URL(fileURLWithPath: path))))
        }
        return result
    }

    private func updateLayouts(
        bundle: String,
        clip: String,
        previous: VehicleThemedIconRecord?,
        hide: Bool?,
        commit: ([String]) throws -> Void = { _ in }
    ) throws {
        var replaced: [String] = []
        var writes: [(path: String, original: Data, edited: Data)] = []

        for (path, original, layout) in try layouts() {
            let name = (path as NSString).lastPathComponent
            let displaced: Bool
            if let known = previous?.replacedLayouts {
                displaced = known.contains(name)
            } else if previous?.hideOriginal == true {
                let backupURL = backupsDir.appendingPathComponent(name)
                if let bytes = try VehicleIconThemeStoredFile.readIfPresent(backupURL) {
                    displaced = VehicleIconLayout.contains(bundle, in: try VehicleIconThemeStoredFile.dictionary(bytes, at: backupURL))
                } else {
                    displaced = true
                }
            } else {
                displaced = false
            }

            var edited = layout
            if VehicleIconLayout.update(
                &edited,
                bundle: bundle,
                clip: clip,
                wasReplaced: displaced,
                hideOriginal: hide
            ) {
                replaced.append(name)
            }
            let bytes = try PropertyListSerialization.data(fromPropertyList: edited, format: .binary, options: 0)
            writes.append((path, original, bytes))
        }

        // Keep both layouts recoverable until the records transaction commits.
        var attempted = 0
        do {
            for write in writes {
                attempted += 1
                try writeRawFile(write.path, data: write.edited)
            }
            try commit(replaced)
        } catch {
            for write in writes.prefix(attempted).reversed() {
                try? writeRawFile(write.path, data: write.original)
            }
            throw error
        }
    }

    // MARK: - Low-level Hotd0g file operations

    private func ensureDirectory(_ path: String) throws {
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue { return }

        let parent = (path as NSString).deletingLastPathComponent
        try VehicleResSet27Hotd0gBridge.ensureAccess(to: parent, requireWritable: true)
        if mkdir(path, 0o755) != 0, errno != EEXIST {
            throw VehicleIconThemeError.io("mkdir \(path): \(String(cString: strerror(errno)))")
        }
        var verify = ObjCBool(false)
        guard fm.fileExists(atPath: path, isDirectory: &verify), verify.boolValue else {
            throw VehicleIconThemeError.io("could not create directory \(path)")
        }
    }

    private func readOptionalSystemFile(_ path: String) throws -> Data? {
        try VehicleResSet27Hotd0gBridge.readOptionalData(at: path)
    }

    private func writeRawFile(_ path: String, data: Data) throws {
        try VehicleResSet27Hotd0gBridge.ensureAccess(to: path, requireWritable: true)
        let fd = open(path, O_CREAT | O_WRONLY | O_TRUNC, 0o644)
        guard fd >= 0 else {
            throw VehicleIconThemeError.io("\((path as NSString).lastPathComponent): \(String(cString: strerror(errno)))")
        }
        defer { close(fd) }

        var ok = true
        data.withUnsafeBytes { raw in
            var remaining = raw.count
            var base = raw.baseAddress
            while remaining > 0 {
                let count = Darwin.write(fd, base, remaining)
                if count <= 0 { ok = false; break }
                remaining -= count
                base = base?.advanced(by: count)
            }
        }
        if !ok || fsync(fd) != 0 {
            throw VehicleIconThemeError.io("write \((path as NSString).lastPathComponent): \(String(cString: strerror(errno)))")
        }
    }

    private func removeWebClipDirectory(_ directory: String) throws {
        try? VehicleResSet27Hotd0gBridge.ensureAccess(to: webClipsDir, requireWritable: true)
        try? VehicleResSet27Hotd0gBridge.ensureAccess(to: directory, requireWritable: true)
        guard fm.fileExists(atPath: directory) else { return }

        do {
            try fm.removeItem(atPath: directory)
            return
        } catch {
            // FileManager may fail to delete through a consumed extension. Empty
            // the WebClip deepest-first, then remove directories with syscalls.
            if let subs = try? fm.subpathsOfDirectory(atPath: directory) {
                for sub in subs.sorted(by: { $0.count > $1.count }) {
                    let full = directory + "/" + sub
                    var info = stat()
                    if lstat(full, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR {
                        _ = rmdir(full)
                    } else {
                        try? VehicleResSet27Hotd0gBridge.removeItem(at: full)
                    }
                }
            }
            try? VehicleResSet27Hotd0gBridge.ensureAccess(to: webClipsDir, requireWritable: true)
            if rmdir(directory) == 0 || !fm.fileExists(atPath: directory) { return }
            try? fm.removeItem(atPath: directory)
            if fm.fileExists(atPath: directory) {
                throw VehicleIconThemeError.io("Couldn't remove the WebClip. Reboot the device and try again.")
            }
        }
    }
}
