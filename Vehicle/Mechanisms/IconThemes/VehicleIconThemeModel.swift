// SPDX-License-Identifier: GPL-3.0-only
// Icon theme workflow adapted from Samae's IconThemeModel (GPL-3.0-only).
// ZIP and Gallery image changes are staged locally; Delete restores immediately.

import Foundation
import Combine

nonisolated private struct VehicleIconThemeLocalSnapshot: Sendable {
    let records: [VehicleThemedIconRecord]
    let pending: [VehiclePendingIcon]
    let manualApps: [VehicleManualIconApp]
    let stagedDeletionIDs: Set<String>
    let galleryIcons: [VehicleGalleryIconState]
    let manualApplyIDs: Set<String>

    static func load() -> VehicleIconThemeLocalSnapshot {
        let store = VehicleIconThemeStore.shared
        let staged = store.loadStagedDeletions()
        return VehicleIconThemeLocalSnapshot(
            records: store.loadRecords(),
            pending: store.loadPending(),
            manualApps: store.loadManualApps(),
            stagedDeletionIDs: Set(staged.map { $0.bundleID.lowercased() }),
            galleryIcons: store.loadGalleryIcons(),
            manualApplyIDs: store.loadManualApplyIDs()
        )
    }
}

@MainActor
final class VehicleIconThemeModel: ObservableObject {
    static let shared = VehicleIconThemeModel()

    @Published private(set) var records: [VehicleThemedIconRecord] = []
    @Published private(set) var pendingItems: [VehiclePendingIcon] = []
    @Published private(set) var installedBundleIDs: Set<String> = []
    @Published private(set) var manualApps: [VehicleManualIconApp] = []
    @Published private(set) var stagedDeletionIDs: Set<String> = []
    @Published private(set) var galleryIcons: [VehicleGalleryIconState] = []
    @Published private(set) var manualApplyIDs: Set<String> = []
    @Published private(set) var isBusy = false
    // Apply is armed only when one of the supported import/add actions leaves
    // real pending work. The value is reconstructed from persisted staging
    // state at initialization, without waiting for installed-app discovery.
    @Published var applyIsArmedForCurrentSession = false
    @Published private(set) var isLoading = true
    @Published private(set) var didCompleteInitialRefresh = false

    // Expensive installed-app discovery is independent from the small local
    // JSON reads above. Run it quietly at launch and publish it when available.
    private var didStartAutomaticLaunchRefresh = false
    private var automaticLaunchRefreshTask: Task<Set<String>, Never>?

    var hasUnappliedChanges: Bool {
        // Importing ZIP icons or choosing a Gallery image enables Apply.
        // Deleting a row is immediate and deliberately does not dirty Apply.
        let visibleManualIDs = Set(manualApps.map { $0.bundleID.lowercased() })
        let newManualApps = !manualApplyIDs.isDisjoint(with: visibleManualIDs)
        return !pendingItems.isEmpty
            || galleryIcons.contains { $0.pendingFilename != nil || $0.isClearPending }
            || newManualApps
    }

    var isEmpty: Bool {
        records.isEmpty && pendingItems.isEmpty && manualApps.isEmpty && galleryIcons.isEmpty
    }

    var hasResettableIcons: Bool {
        !records.isEmpty || !pendingItems.isEmpty || !stagedDeletionIDs.isEmpty || !galleryIcons.isEmpty
    }

    private init() {
        // These files are Vehicle's own small local records. Load them before
        // the view is first drawn; do not make the empty-state wait for CSStore.
        applyLocalSnapshot(VehicleIconThemeLocalSnapshot.load())
    }

    private func applyLocalSnapshot(_ snapshot: VehicleIconThemeLocalSnapshot) {
        records = snapshot.records
        pendingItems = snapshot.pending
        manualApps = snapshot.manualApps
        stagedDeletionIDs = snapshot.stagedDeletionIDs
        galleryIcons = snapshot.galleryIcons
        manualApplyIDs = snapshot.manualApplyIDs
        applyIsArmedForCurrentSession = hasUnappliedChanges
        didCompleteInitialRefresh = true
    }

    func hasGalleryIcon(for bundleID: String) -> Bool {
        galleryIcons.contains { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
    }

    func refresh() async {
        guard !isBusy else { return }

        // Publish local imports/deletions as soon as their files are read. The
        // installed-app catalog can take much longer and must not hold back rows
        // or the No imported themes empty state.
        let snapshot = await Task.detached(priority: .userInitiated) {
            VehicleIconThemeLocalSnapshot.load()
        }.value
        applyLocalSnapshot(snapshot)

        if let automaticLaunchRefreshTask {
            installedBundleIDs = await automaticLaunchRefreshTask.value
        } else {
            let installed = await Task.detached(priority: .userInitiated) {
                Set(VehicleIconThemeStore.installedBundleIDs().map {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                })
            }.value
            installedBundleIDs = installed
        }
        isLoading = false
    }

    func startAutomaticRefreshAtLaunch() {
        guard !didStartAutomaticLaunchRefresh else { return }
        didStartAutomaticLaunchRefresh = true
        isLoading = true

        let task = Task.detached(priority: .userInitiated) {
            hd_set_log_suppressed(true)
            defer { hd_set_log_suppressed(false) }
            // Keep the complete scan: Home Screen IconState plus LaunchServices
            // CSStore. It is intentionally independent from local row loading.
            return Set(VehicleIconThemeStore.installedBundleIDs().map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            })
        }
        automaticLaunchRefreshTask = task

        Task { [weak self] in
            let installed = await task.value
            guard let self else { return }
            self.installedBundleIDs = installed
            self.isLoading = false
        }
    }

    /// Await only the installed-app catalog when this section appears. The
    /// locally persisted rows and empty state are already available immediately.
    func loadAutomaticRefreshBeforeOpening() async {
        startAutomaticRefreshAtLaunch()
        guard let task = automaticLaunchRefreshTask else { return }
        installedBundleIDs = await task.value
        isLoading = false
    }

    func importArchive(_ url: URL) async -> Result<Int, NSError> {
        guard !isBusy else { return .failure(operationInProgress(code: 1)) }
        isBusy = true
        let result: Result<Int, NSError> = await Task.detached(priority: .userInitiated) {
            do {
                let icons = try VehicleIconThemeRepository.icons(fromZipAt: url)
                return .success(try VehicleIconThemeStore.shared.stage(icons))
            } catch {
                return .failure(error as NSError)
            }
        }.value
        isBusy = false
        await refresh()
        return result
    }

    func addManualBundleID(_ bundleID: String, title: String) async -> Result<Void, NSError> {
        guard !isBusy else { return .failure(operationInProgress(code: 6)) }
        let cleanID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else {
            return .failure(NSError(domain: "Vehicle.IconThemes", code: 7,
                                    userInfo: [NSLocalizedDescriptionKey: "Bundle ID cannot be empty." ]))
        }
        let normalizedID = cleanID.lowercased()
        let isAlreadyManual = manualApps.contains {
            $0.bundleID.caseInsensitiveCompare(cleanID) == .orderedSame
        }
        let isAlreadyVisibleFromInstalledCatalog = installedBundleIDs.contains(normalizedID) && (
            pendingItems.contains { $0.bundleID.caseInsensitiveCompare(cleanID) == .orderedSame }
                || records.contains { $0.bundleID.caseInsensitiveCompare(cleanID) == .orderedSame }
        )
        // A ZIP may already contain this Bundle ID while the installed-app
        // catalog has missed it. In that case Plus must still let the user
        // explicitly mark the ID as installed/eligible for Apply.
        let alreadyListed = isAlreadyManual
            || stagedDeletionIDs.contains(normalizedID)
            || isAlreadyVisibleFromInstalledCatalog
        guard !alreadyListed else {
            return .failure(NSError(domain: "Vehicle.IconThemes", code: 8,
                                    userInfo: [NSLocalizedDescriptionKey: "This Bundle ID is already in the list." ]))
        }

        isBusy = true
        let result: Result<Void, NSError> = await Task.detached(priority: .userInitiated) {
            do {
                let displayName = title.trimmingCharacters(in: .whitespacesAndNewlines)
                try VehicleIconThemeStore.shared.addManualApp(bundleID: cleanID, title: displayName)
                return .success(())
            } catch {
                return .failure(error as NSError)
            }
        }.value
        isBusy = false
        await refresh()
        return result
    }

    func removeManualApp(_ app: VehicleManualIconApp) async -> Result<Void, NSError> {
        guard !isBusy else { return .failure(operationInProgress(code: 9)) }
        isBusy = true
        let result: Result<Void, NSError> = await Task.detached(priority: .userInitiated) {
            do {
                let store = VehicleIconThemeStore.shared
                try store.removeManualApp(bundleID: app.bundleID)
                try store.discardGalleryIcon(bundleID: app.bundleID)
                return .success(())
            } catch {
                return .failure(error as NSError)
            }
        }.value
        isBusy = false
        await refresh()
        return result
    }

    func stageGalleryImage(bundleID: String, png: Data) async -> Result<Void, NSError> {
        guard !isBusy else { return .failure(operationInProgress(code: 10)) }
        isBusy = true
        let result: Result<Void, NSError> = await Task.detached(priority: .userInitiated) {
            do {
                try VehicleIconThemeStore.shared.stageGalleryIcon(bundleID: bundleID, png: png)
                return .success(())
            } catch {
                return .failure(error as NSError)
            }
        }.value
        isBusy = false
        await refresh()
        return result
    }

    func clearGalleryImage(bundleID: String) async -> Result<Void, NSError> {
        guard !isBusy else { return .failure(operationInProgress(code: 11)) }
        isBusy = true
        let result: Result<Void, NSError> = await Task.detached(priority: .userInitiated) {
            do {
                try VehicleIconThemeStore.shared.clearGalleryIcon(bundleID: bundleID)
                return .success(())
            } catch {
                return .failure(error as NSError)
            }
        }.value
        isBusy = false
        await refresh()
        return result
    }

    func deletePending(_ item: VehiclePendingIcon) async -> Result<Void, NSError> {
        guard !isBusy else { return .failure(operationInProgress(code: 3)) }
        isBusy = true
        let result: Result<Void, NSError> = await Task.detached(priority: .userInitiated) {
            do {
                try VehicleIconThemeStore.shared.deletePending(item)
                return .success(())
            } catch {
                return .failure(error as NSError)
            }
        }.value
        isBusy = false
        await refresh()
        return result
    }

    /// Deleting an applied row immediately restores the original app icon and
    /// removes the themed WebClip. Delete never enables the Apply button.
    func deleteApplied(_ record: VehicleThemedIconRecord) async -> Result<Void, NSError> {
        guard !isBusy else { return .failure(operationInProgress(code: 4)) }
        isBusy = true
        let result: Result<Void, NSError> = await Task.detached(priority: .userInitiated) {
            do {
                let store = VehicleIconThemeStore.shared
                try store.restore(record)
                try store.discardGalleryIcon(bundleID: record.bundleID)
                return .success(())
            } catch {
                return .failure(error as NSError)
            }
        }.value
        isBusy = false
        await refresh()
        return result
    }

    /// Deletes every piece of state for one Bundle ID in a single swipe.
    /// It restores an active WebClip immediately, then removes pending ZIP,
    /// Gallery, manual-app and legacy staged-deletion state for that same ID.
    func deleteBundle(_ bundleID: String) async -> Result<Void, NSError> {
        guard !isBusy else { return .failure(operationInProgress(code: 4)) }
        isBusy = true
        let result: Result<Void, NSError> = await Task.detached(priority: .userInitiated) {
            do {
                let store = VehicleIconThemeStore.shared
                let records = try store.recordsForMutation().filter {
                    $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame
                }
                let staged = store.loadStagedDeletions().filter {
                    $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame
                }
                var byWebClip: [String: VehicleThemedIconRecord] = [:]
                for record in records + staged { byWebClip[record.webclipID] = record }
                for record in byWebClip.values {
                    try store.restore(record)
                }
                try store.removeStagedDeletions(bundleID: bundleID)
                try store.removePending(bundleID: bundleID)
                try store.removeManualApp(bundleID: bundleID)
                try store.discardGalleryIcon(bundleID: bundleID)
                try store.removeManualApplyID(bundleID: bundleID)
                return .success(())
            } catch {
                return .failure(error as NSError)
            }
        }.value
        isBusy = false
        await refresh()
        return result
    }

    func applyPending() async -> Result<Int, NSError> {
        guard !isBusy else { return .failure(operationInProgress(code: 2)) }
        guard hasUnappliedChanges else {
            return .failure(NSError(domain: "Vehicle.IconThemes", code: 12,
                                    userInfo: [NSLocalizedDescriptionKey: "There are no changes to apply."]))
        }
        isBusy = true
        let result: Result<Int, NSError> = await Task.detached(priority: .userInitiated) {
            do {
                let store = VehicleIconThemeStore.shared
                let installed = Set(VehicleIconThemeStore.installedBundleIDs().map {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                })
                let manualApps = store.loadManualApps()
                let manualIDs = Set(manualApps.map {
                    $0.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                })
                let manualApplyIDs = store.loadManualApplyIDs()
                let knownTitles = Dictionary(manualApps.map { ($0.bundleID.lowercased(), $0.title) },
                                             uniquingKeysWith: { first, _ in first })
                let excluded = Set(VehicleIconThemeStore.themeSkippedBundleIDs.map { $0.lowercased() })
                var appliedCount = 0

                // Commit staged deletions first. restore() is idempotent, so a
                // previous interrupted Apply cannot leave a permanent tombstone.
                for record in store.loadStagedDeletions() {
                    try store.restore(record)
                    try store.completeStagedDeletion(record)
                    try store.discardGalleryIcon(bundleID: record.bundleID)
                    try store.removePending(bundleID: record.bundleID)
                    appliedCount += 1
                }

                // Clear applies only to images selected from the photo library.
                // If a ZIP/theme image existed underneath, put it back; otherwise
                // restore the original app icon by removing our WebClip.
                for state in store.loadGalleryIcons().filter({ $0.isClearPending }) {
                    let record = store.record(forBundleID: state.bundleID)
                    if state.fallbackFilename != nil {
                        guard let fallback = store.galleryFallbackPNG(for: state.bundleID) else {
                            throw VehicleIconThemeError.io("The saved Clear fallback is missing; the current Home Screen icon was left untouched.")
                        }
                        let title = record?.title ?? knownTitles[state.bundleID.lowercased()] ?? VehicleIconThemeStore.friendlyName(for: state.bundleID)
                        _ = try store.apply(bundleID: state.bundleID, title: title, iconPNG: fallback,
                                            hideOriginal: true, hideLabel: false)
                        try store.removePending(bundleID: state.bundleID)
                    } else if let record {
                        try store.restore(record)
                    }
                    try store.completeGalleryClear(bundleID: state.bundleID)
                    appliedCount += 1
                }

                let imports = try store.pendingImports()
                let importByID = Dictionary(imports.map { ($0.bundleID.lowercased(), $0) },
                                             uniquingKeysWith: { first, _ in first })
                let galleryStates = store.loadGalleryIcons().filter { $0.pendingFilename != nil && !$0.isClearPending }
                let galleryIDs = Set(galleryStates.map { $0.bundleID.lowercased() })
                let candidates = Set(importByID.keys).union(galleryIDs).union(manualApplyIDs)
                var canonicalBundleIDs: [String: String] = [:]
                for item in imports { canonicalBundleIDs[item.bundleID.lowercased()] = item.bundleID }
                for state in galleryStates { canonicalBundleIDs[state.bundleID.lowercased()] = state.bundleID }
                for app in manualApps { canonicalBundleIDs[app.bundleID.lowercased()] = app.bundleID }
                // Match Samae's empty-tolerant install filter: when neither
                // IconState nor LaunchServices can provide an installed-app
                // catalog, do not reject every ZIP icon. Manual IDs remain an
                // explicit allow-list when a catalog is available.
                let eligible = candidates.filter { id in
                    (installed.isEmpty || installed.contains(id) || manualIDs.contains(id))
                        && !excluded.contains(id)
                }.sorted()

                if eligible.isEmpty && appliedCount == 0 && !candidates.isEmpty {
                    throw VehicleIconThemeError.invalidInput(
                        "None of the ZIP's icons match eligible apps installed on this device. Check Bundle IDs or add an app manually."
                    )
                }

                for id in eligible {
                    let bundleID = canonicalBundleIDs[id] ?? id
                    let icon = importByID[id]
                    let gallery = store.galleryIcon(for: id)
                    let title = knownTitles[id] ?? icon?.title ?? store.record(forBundleID: id)?.title
                        ?? VehicleIconThemeStore.friendlyName(for: bundleID)

                    if let gallery, gallery.pendingFilename == nil, gallery.appliedFilename != nil, let icon {
                        // An already-applied Gallery image remains the active override.
                        // Importing a theme only refreshes the underlying Clear fallback.
                        try store.stageGalleryFallback(bundleID: bundleID, image: icon.png)
                        try store.removePending(bundleID: bundleID)
                        try store.removeManualApplyID(bundleID: bundleID)
                    } else if let gallery,
                              let galleryData = store.galleryPNG(filename: gallery.pendingFilename) {
                        // Preserve the ZIP's icon as the Clear fallback when both
                        // a theme and a Gallery image are pending for this Bundle ID.
                        if let icon, store.galleryFallbackPNG(for: id) == nil {
                            try store.stageGalleryFallback(bundleID: bundleID, image: icon.png)
                        }
                        _ = try store.apply(bundleID: bundleID, title: title, iconPNG: galleryData,
                                            hideOriginal: true, hideLabel: false)
                        try store.markGalleryIconApplied(bundleID: bundleID)
                        if icon != nil { try store.removePending(bundleID: bundleID) }
                        try store.removeManualApplyID(bundleID: bundleID)
                        appliedCount += 1
                    } else if let icon {
                        _ = try store.apply(bundleID: bundleID, title: title, iconPNG: icon.png,
                                            hideOriginal: true, hideLabel: false)
                        try store.removePending(bundleID: bundleID)
                        try store.removeManualApplyID(bundleID: bundleID)
                        appliedCount += 1
                    } else if manualApplyIDs.contains(id) {
                        guard let placeholder = VehicleIconThemeStore.placeholderPNG(), !placeholder.isEmpty else {
                            throw VehicleIconThemeError.io("The fallback icon image is missing from the app bundle.")
                        }
                        _ = try store.apply(bundleID: bundleID, title: title, iconPNG: placeholder,
                                            hideOriginal: true, hideLabel: false)
                        try store.removeManualApplyID(bundleID: bundleID)
                        appliedCount += 1
                    }
                }

                return .success(appliedCount)
            } catch {
                return .failure(error as NSError)
            }
        }.value

        isBusy = false
        await refresh()
        return result
    }

    func resetAll() async -> Result<Void, NSError> {
        guard !isBusy else { return .failure(operationInProgress(code: 5)) }
        isBusy = true
        let result: Result<Void, NSError> = await Task.detached(priority: .userInitiated) {
            do {
                let store = VehicleIconThemeStore.shared
                for record in try store.recordsForMutation() {
                    try store.restore(record)
                }
                for record in store.loadStagedDeletions() {
                    try store.completeStagedDeletion(record)
                }
                try store.clearStagedDeletions()
                try store.clearPending()
                try store.clearAllGalleryIcons()
                try store.clearManualApplyIDs()
                return .success(())
            } catch {
                return .failure(error as NSError)
            }
        }.value
        isBusy = false
        await refresh()
        return result
    }

    private func operationInProgress(code: Int) -> NSError {
        NSError(domain: "Vehicle.IconThemes", code: code,
                userInfo: [NSLocalizedDescriptionKey: "Another icon-theme operation is already in progress."])
    }
}
