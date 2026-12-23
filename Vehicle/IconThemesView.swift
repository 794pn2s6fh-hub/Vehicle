import SwiftUI
import UniformTypeIdentifiers
import UIKit
import PhotosUI

struct IconThemesView: View {
    @EnvironmentObject private var vehicleManager: VehicleManager
    @StateObject private var model = VehicleIconThemeModel.shared
    @State private var showingZIPImporter = false
    @State private var showingPhotoPicker = false
    @State private var searchText = ""
    @State private var photoPickerBundleID: String?
    @State private var selectedPhoto: PhotosPickerItem?

    private let deleteColor = Color(red: 233.0 / 255.0, green: 81.0 / 255.0, blue: 81.0 / 255.0)

    private var visibleRows: [VehicleIconThemeListEntry] {
        let installedOrManual = Set(
            model.installedBundleIDs.union(model.manualApps.map { $0.bundleID })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        )
        let skipped = Set(VehicleIconThemeStore.themeSkippedBundleIDs.map { $0.lowercased() })
        // Match Samae: if installed-app discovery returns no IDs, do not hide
        // every imported icon. A failed/empty scan must not make themes vanish.
        let hasInstalledCatalog = !model.installedBundleIDs.isEmpty
        var rows: [VehicleIconThemeListEntry] = []
        var represented = Set<String>()
        let manualNames = Dictionary(
            model.manualApps.map { ($0.bundleID.lowercased(), $0.title) },
            uniquingKeysWith: { first, _ in first }
        )

        for item in model.pendingItems {
            let id = item.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard (!hasInstalledCatalog || installedOrManual.contains(id)), !skipped.contains(id),
                  !model.stagedDeletionIDs.contains(id),
                  matchesSearch(manualNames[id] ?? item.title, bundleID: item.bundleID) else { continue }
            rows.append(.pending(item, displayTitle: manualNames[id] ?? item.title))
            represented.insert(id)
        }

        for record in model.records {
            let id = record.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard (!hasInstalledCatalog || installedOrManual.contains(id)), !skipped.contains(id),
                  !model.stagedDeletionIDs.contains(id), !represented.contains(id),
                  matchesSearch(manualNames[id] ?? record.title, bundleID: record.bundleID) else { continue }
            rows.append(.record(record, displayTitle: manualNames[id] ?? record.title))
            represented.insert(id)
        }

        for app in model.manualApps {
            let id = app.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !represented.contains(id), matchesSearch(app.title, bundleID: app.bundleID) else { continue }
            rows.append(.manual(app))
            represented.insert(id)
        }

        return rows.sorted {
            let order = $0.title.localizedCaseInsensitiveCompare($1.title)
            if order == .orderedSame {
                return $0.bundleID.localizedCaseInsensitiveCompare($1.bundleID) == .orderedAscending
            }
            return order == .orderedAscending
        }
    }

    private func matchesSearch(_ title: String, bundleID: String) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || title.localizedCaseInsensitiveContains(query) || bundleID.localizedCaseInsensitiveContains(query)
    }

    var body: some View {
        List {
            // Keep the List's section identity stable. The first load intentionally
            // leaves the list blank (no progress indicator), then subsequent model
            // refreshes update rows in place instead of replacing the whole List.
            if model.didCompleteInitialRefresh && !model.isLoading &&
                (!visibleRows.isEmpty || (model.isEmpty && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)) {
                Section {
                    if model.isEmpty {
                        VehicleEmptyAlert(
                            title: "No imported themes!",
                            text: "Import .zip with your icons to apply icon themes."
                        )
                    } else {
                        ForEach(visibleRows) { entry in
                            iconRow(entry)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button("Delete", systemImage: "trash", role: .destructive) {
                                        Task { await deleteEntry(entry) }
                                    }
                                    .tint(deleteColor)
                                }
                        }
                    }
                } header: {
                    HeaderLabel("Saved", symbol: "icloud.and.arrow.down")
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search")
        .navigationTitle("Icons")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ControlGroup {
                    Button {
                        showAddAppPrompt()
                    } label: {
                        Image(systemName: "plus")
                            .symbolRenderingMode(.monochrome)
                            .foregroundStyle(Color(uiColor: .label))
                    }
                    .tint(Color(uiColor: .label))
                    .disabled(model.isBusy || model.isLoading)
                    .accessibilityLabel("Add app by Bundle ID")

                    Button {
                        showingZIPImporter = true
                    } label: {
                        Image(systemName: "arrow.down.to.line")
                            .symbolRenderingMode(.monochrome)
                            .foregroundStyle(Color(uiColor: .label))
                    }
                    .tint(Color(uiColor: .label))
                    .disabled(model.isBusy || model.isLoading)
                    .accessibilityLabel("Import icon theme ZIP")

                    Button {
                        resetIconThemes()
                    } label: {
                        Image(systemName: "arrow.circlepath")
                            .symbolRenderingMode(.monochrome)
                            .foregroundStyle(Color(uiColor: .label))
                    }
                    .tint(Color(uiColor: .label))
                    .disabled(model.isBusy || model.isLoading || !model.hasResettableIcons)
                    .accessibilityLabel("Reset icon themes")
                }
                .tint(Color(uiColor: .label))
            }

            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    applyIconThemes()
                } label: {
                    Image(systemName: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isBusy || model.isLoading || !model.applyIsArmedForCurrentSession)
                .accessibilityLabel("Apply icon themes")
            }
        }
        .fileImporter(
            isPresented: $showingZIPImporter,
            allowedContentTypes: [.zip],
            allowsMultipleSelection: false
        ) { result in
            importZIP(result)
        }
        .photosPicker(isPresented: $showingPhotoPicker, selection: $selectedPhoto, matching: .images)
        .onChange(of: selectedPhoto) { _, item in
            guard let item, let bundleID = photoPickerBundleID else { return }
            Task { await importGalleryImage(item, bundleID: bundleID) }
        }
        .onAppear {
            model.waitForAutomaticRefreshBeforeOpening()
        }
    }

    @ViewBuilder
    private func iconRow(_ entry: VehicleIconThemeListEntry) -> some View {
        HStack(spacing: 12) {
            Button {
                photoPickerBundleID = entry.bundleID
                selectedPhoto = nil
                showingPhotoPicker = true
            } label: {
                VehicleIconThemeThumbnail(data: imageData(for: entry.bundleID))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Choose icon image for \(entry.title)")

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(entry.bundleID)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private func imageData(for bundleID: String) -> Data? {
        if let state = model.galleryIcons.first(where: { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }) {
            if state.isClearPending {
                if let fallback = VehicleIconThemeStore.shared.galleryFallbackPNG(for: bundleID) { return fallback }
                return nil
            } else if let gallery = VehicleIconThemeStore.shared.galleryPreviewPNG(for: bundleID) {
                return gallery
            }
        }

        if let pending = model.pendingItems.first(where: { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }) {
            return VehicleIconThemeStore.shared.pendingPNG(for: pending)
        }
        if let record = model.records.first(where: { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }) {
            return VehicleIconThemeStore.shared.thumbnailData(for: record)
        }
        return nil
    }

    private func importZIP(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else {
                VehicleAlertPresenter.shared.showOK(title: "Failed to import icon themes!", message: "No ZIP file was selected.")
                return
            }
            let didStartAccessing = url.startAccessingSecurityScopedResource()
            Task { @MainActor in
                defer { if didStartAccessing { url.stopAccessingSecurityScopedResource() } }
                let outcome = await model.importArchive(url)
                switch outcome {
                case .success(let count):
                    if count > 0 { model.applyIsArmedForCurrentSession = true }
                case .failure(let error):
                    VehicleAlertPresenter.shared.showOK(title: "Failed to import icon themes!", message: error.localizedDescription)
                }
            }
        case .failure(let error):
            VehicleAlertPresenter.shared.showOK(title: "Failed to import icon themes!", message: error.localizedDescription)
        }
    }

    private func showAddAppPrompt() {
        VehicleAlertPresenter.shared.showAddIconThemeAppPrompt { name, bundleID in
            Task { @MainActor in
                let outcome = await model.addManualBundleID(bundleID, title: name)
                switch outcome {
                case .success:
                    model.applyIsArmedForCurrentSession = true
                case .failure(let error):
                    VehicleAlertPresenter.shared.showOK(
                        title: "Failed to add app!",
                        message: error.localizedDescription
                    )
                }
            }
        }
    }

    private func importGalleryImage(_ item: PhotosPickerItem, bundleID: String) async {
        defer {
            selectedPhoto = nil
            photoPickerBundleID = nil
        }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data),
                  let png = VehicleIconThemeRepository.png(from: image, size: CGSize(width: 256, height: 256)) else {
                VehicleAlertPresenter.shared.showOK(title: "Failed to import icon!", message: "The selected photo could not be read.")
                return
            }
            let outcome = await model.stageGalleryImage(bundleID: bundleID, png: png)
            switch outcome {
            case .success:
                model.applyIsArmedForCurrentSession = true
            case .failure(let error):
                VehicleAlertPresenter.shared.showOK(title: "Failed to import icon!", message: error.localizedDescription)
            }
        } catch {
            VehicleAlertPresenter.shared.showOK(title: "Failed to import icon!", message: error.localizedDescription)
        }
    }

    private func applyIconThemes() {
        Task { @MainActor in
            let outcome = await model.applyPending()
            switch outcome {
            case .success(let count):
                model.applyIsArmedForCurrentSession = false
                if count > 0 {
                    VehicleAlertPresenter.shared.showCancelAndRespringPrompt(
                        title: "Successfully applied icon themes!",
                        message: "Respring your device to take applied changes.",
                        onRespring: { vehicleManager.shouldRespring = true }
                    )
                }
            case .failure(let error):
                print("(ic) apply failed: \(error.localizedDescription)")
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to apply icon themes!",
                    message: "Check logs for more info."
                )
            }
        }
    }

    private func resetIconThemes() {
        Task { @MainActor in
            let outcome = await model.resetAll()
            switch outcome {
            case .success:
                model.applyIsArmedForCurrentSession = false
                VehicleAlertPresenter.shared.showCancelAndRespringPrompt(
                    title: "Successfully reseted icon themes!",
                    message: "Respring your device to take changes.",
                    onRespring: { vehicleManager.shouldRespring = true }
                )
            case .failure(let error):
                print("(ic) reset failed: \(error.localizedDescription)")
                VehicleAlertPresenter.shared.showOK(title: "Failed to reset icon themes!", message: "Check logs for more info.")
            }
        }
    }

    private func deleteEntry(_ entry: VehicleIconThemeListEntry) async {
        let outcome = await model.deleteBundle(entry.bundleID)
        switch outcome {
        case .success:
            if !model.hasUnappliedChanges {
                model.applyIsArmedForCurrentSession = false
            }
        case .failure(let error):
            VehicleAlertPresenter.shared.showOK(title: "Failed to delete icon entry!", message: error.localizedDescription)
        }
    }

}

private enum VehicleIconThemeListEntry: Identifiable {
    case pending(VehiclePendingIcon, displayTitle: String)
    case record(VehicleThemedIconRecord, displayTitle: String)
    case manual(VehicleManualIconApp)

    var id: String { bundleID.lowercased() }
    var bundleID: String {
        switch self {
        case .pending(let item, _): return item.bundleID
        case .record(let record, _): return record.bundleID
        case .manual(let app): return app.bundleID
        }
    }
    var title: String {
        switch self {
        case .pending(_, let displayTitle): return displayTitle
        case .record(_, let displayTitle): return displayTitle
        case .manual(let app): return app.title
        }
    }
}

private struct VehicleIconThemeThumbnail: View {
    let data: Data?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(uiColor: .secondarySystemFill))
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image("IconThemePlaceholder")
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}
