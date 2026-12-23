import SwiftUI
import Combine
import UniformTypeIdentifiers
import UIKit

private let vehicleIconStateRemotePath = "/var/mobile/Library/SpringBoard/IconState.plist"
private let vehicleLayoutDeleteColor = Color(red: 233.0 / 255.0, green: 81.0 / 255.0, blue: 81.0 / 255.0)

private struct VehicleSavedIconLayout: Codable, Identifiable, Equatable {
    let id: String
    var displayName: String
    let createdAt: Date
}

private enum VehicleIconStatePathPart {
    case key(String)
    case index(Int)
}

private struct VehicleIconStateDocument {
    private var root: Any
    private let iconListsPath: [VehicleIconStatePathPart]

    init(data: Data) throws {
        var format = PropertyListSerialization.PropertyListFormat.xml
        let rootValue = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
        guard let found = Self.findIconLists(in: rootValue, path: []), !found.pages.isEmpty else {
            throw VehicleLayoutsError.invalidIconState
        }
        root = rootValue
        iconListsPath = found.path
    }

    private static func findIconLists(
        in value: Any,
        path: [VehicleIconStatePathPart]
    ) -> (path: [VehicleIconStatePathPart], pages: [[Any]])? {
        if let dictionary = value as? [String: Any] {
            if let candidate = dictionary["iconLists"] as? [Any],
               candidate.allSatisfy({ $0 is [Any] }),
               let pages = candidate as? [[Any]],
               pages.contains(where: { page in page.contains(where: hasBundleIdentifier) }) {
                return (path + [.key("iconLists")], pages)
            }

            let orderedKeys = dictionary.keys.sorted { lhs, rhs in
                if lhs == "iconState" { return true }
                if rhs == "iconState" { return false }
                return lhs < rhs
            }
            for key in orderedKeys {
                guard let child = dictionary[key] else { continue }
                if let result = findIconLists(in: child, path: path + [.key(key)]) { return result }
            }
        } else if let array = value as? [Any] {
            for (index, child) in array.enumerated() {
                if let result = findIconLists(in: child, path: path + [.index(index)]) { return result }
            }
        }
        return nil
    }

    private static func hasBundleIdentifier(_ value: Any) -> Bool {
        if let dictionary = value as? [String: Any] {
            if dictionary["bundleIdentifier"] is String || dictionary["displayIdentifier"] is String { return true }
            return dictionary.values.contains(where: hasBundleIdentifier)
        }
        if let array = value as? [Any] { return array.contains(where: hasBundleIdentifier) }
        return false
    }

    // Keep the full root/path validation model used by Erosion; this method also
    // proves that the selected file can be safely re-serialized as an IconState.
    func validatedData(_ original: Data) throws -> Data {
        guard Self.valueExists(root, at: iconListsPath[...]) else {
            throw VehicleLayoutsError.invalidIconState
        }
        var format = PropertyListSerialization.PropertyListFormat.xml
        _ = try PropertyListSerialization.propertyList(from: original, options: [], format: &format)
        return original
    }

    private static func valueExists(_ value: Any, at path: ArraySlice<VehicleIconStatePathPart>) -> Bool {
        guard let first = path.first else { return true }
        switch first {
        case .key(let key):
            guard let dictionary = value as? [String: Any], let child = dictionary[key] else { return false }
            return valueExists(child, at: path.dropFirst())
        case .index(let index):
            guard let array = value as? [Any], array.indices.contains(index) else { return false }
            return valueExists(array[index], at: path.dropFirst())
        }
    }
}

private enum VehicleLayoutsError: LocalizedError {
    case invalidIconState

    var errorDescription: String? {
        "This file does not contain a recognizable IconState iconLists structure."
    }
}

@MainActor
private final class VehicleLayoutsStore: ObservableObject {
    static let shared = VehicleLayoutsStore()

    @Published private(set) var layouts: [VehicleSavedIconLayout] = []
    @Published private(set) var selectedLayoutID: String?

    private let fileManager = FileManager.default
    private let rootDirectory: URL
    private let manifestURL: URL
    private let selectedLayoutKey = "vehicle.layouts.selectedLayoutID"
    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private init() {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        rootDirectory = support.appendingPathComponent("Vehicle/Layouts", isDirectory: true)
        manifestURL = rootDirectory.appendingPathComponent("layouts.json")
        try? fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        loadManifest()
    }

    @discardableResult
    func addLayout(
        data: Data,
        displayName: String? = nil,
        select: Bool = true,
        placeAtTop: Bool = false,
        ignoreValidity: Bool = false
    ) throws -> VehicleSavedIconLayout {
        let validatedData: Data
        if ignoreValidity {
            // Ignore the app-specific iconLists structure check, but do not save
            // arbitrary bytes: the fetched/imported data must still be a plist.
            var format = PropertyListSerialization.PropertyListFormat.xml
            _ = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
            validatedData = data
        } else {
            validatedData = try VehicleIconStateDocument(data: data).validatedData(data)
        }
        let now = Date()
        let id = UUID().uuidString
        let trimmedName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let record = VehicleSavedIconLayout(
            id: id,
            displayName: (trimmedName?.isEmpty == false) ? trimmedName! : "Layout \(dateFormatter.string(from: now))",
            createdAt: now
        )
        let directory = rootDirectory.appendingPathComponent(id, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try validatedData.write(to: directory.appendingPathComponent("IconState.plist"), options: .atomic)
        } catch {
            try? fileManager.removeItem(at: directory)
            throw error
        }
        if placeAtTop {
            layouts.insert(record, at: 0)
        } else {
            layouts.append(record)
        }
        if select { selectLayout(id) }
        saveManifest()
        return record
    }

    func selectLayout(_ id: String?) {
        guard let id else {
            selectedLayoutID = nil
            UserDefaults.standard.removeObject(forKey: selectedLayoutKey)
            return
        }
        guard layouts.contains(where: { $0.id == id }) else { return }
        selectedLayoutID = id
        UserDefaults.standard.set(id, forKey: selectedLayoutKey)
    }

    /// Removes only Vehicle's locally imported/fetched layouts. The active
    /// SpringBoard IconState.plist is never touched by this action.
    func clearLocal() {
        try? fileManager.removeItem(at: rootDirectory)
        try? fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        layouts.removeAll()
        selectLayout(nil)
        saveManifest()
    }

    func delete(id: String) {
        guard let index = layouts.firstIndex(where: { $0.id == id }) else { return }
        try? fileManager.removeItem(at: rootDirectory.appendingPathComponent(id, isDirectory: true))
        layouts.remove(at: index)
        if selectedLayoutID == id {
            selectLayout(nil)
        }
        saveManifest()
    }

    func fileURL(for id: String) -> URL? {
        guard layouts.contains(where: { $0.id == id }) else { return nil }
        let url = rootDirectory.appendingPathComponent(id, isDirectory: true).appendingPathComponent("IconState.plist")
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    // Legacy Airlift writer is retained for a future transport selector; current Apply uses Hotd0g.
    func applySelected(using airlift: AirliftBridge) async -> Bool {
        guard let selectedLayoutID, let url = fileURL(for: selectedLayoutID) else { return false }
        return await airlift.writeBack(localURL: url, remotePath: vehicleIconStateRemotePath, logFeature: "layouts")
    }

    func applySelectedWithHotd0g() async -> (Bool, String?) {
        guard let selectedLayoutID, let url = fileURL(for: selectedLayoutID) else {
            return (false, "The selected IconState.plist is unavailable.")
        }
        guard let data = try? Data(contentsOf: url) else {
            return (false, "The selected IconState.plist could not be read locally.")
        }
        return await Task.detached(priority: .userInitiated) {
            do {
                try VehicleHotd0gFileAccess.writeCreating(vehicleIconStateRemotePath, data)
                let readBack = try VehicleHotd0gFileAccess.read(vehicleIconStateRemotePath)
                guard readBack == data else {
                    return (false, Optional("Hotd0g write completed, but IconState.plist read-back did not match."))
                }
                return (true, Optional<String>.none)
            } catch {
                return (false, Optional(error.localizedDescription))
            }
        }.value
    }

    private func loadManifest() {
        guard let data = try? Data(contentsOf: manifestURL),
              let stored = try? JSONDecoder().decode([VehicleSavedIconLayout].self, from: data) else {
            layouts = []
            selectedLayoutID = nil
            return
        }
        layouts = stored.filter {
            fileManager.fileExists(atPath: rootDirectory.appendingPathComponent($0.id, isDirectory: true)
                .appendingPathComponent("IconState.plist").path)
        }
        let savedSelection = UserDefaults.standard.string(forKey: selectedLayoutKey)
        selectedLayoutID = savedSelection.flatMap { id in layouts.contains(where: { $0.id == id }) ? id : nil }
    }

    private func saveManifest() {
        do {
            let data = try JSONEncoder().encode(layouts)
            try data.write(to: manifestURL, options: .atomic)
        } catch {
            print("(als) failed to save layout manifest: \(error.localizedDescription)")
        }
    }
}

@MainActor
struct LayoutsView: View {
    @Environment(\.vehicleAccentColor) private var accentColor
    @EnvironmentObject private var manager: VehicleManager
    @StateObject private var store = VehicleLayoutsStore.shared
    @State private var isFetching = false
    @State private var isApplying = false
    @State private var showingImporter = false
    @AppStorage("vehicle.layouts.ignoreValidity") private var ignoreLayoutsValidity = false

    var body: some View {
        List {
            Section {
                if store.layouts.isEmpty {
                    VehicleEmptyAlert(
                        title: "No layouts found!",
                        text: "Fetch your current layout or import IconState.plist."
                    )
                } else {
                    ForEach(store.layouts) { layout in
                        let isSelected = store.selectedLayoutID == layout.id
                        Button {
                            withAnimation(.snappy(duration: 0.12)) {
                                store.selectLayout(isSelected ? nil : layout.id)
                            }
                        } label: {
                            HStack {
                                Text(layout.displayName)
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 12)
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 19, weight: .semibold))
                                        .foregroundStyle(accentColor)
                                        .transition(.symbolEffect(.drawOn, options: .speed(3)))
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                exportLayout(layout.id)
                            } label: {
                                Label("Export", systemImage: "square.and.arrow.up")
                            }
                            .tint(Color(uiColor: .label))
                            Button(role: .destructive) {
                                withAnimation { store.delete(id: layout.id) }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .tint(vehicleLayoutDeleteColor)
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { store.layouts[$0].id }
                        withAnimation {
                            for id in ids { store.delete(id: id) }
                        }
                    }
                }
            } header: {
                HeaderLabel("Saved", symbol: "icloud.and.arrow.down")
            }

            Section {
                Button("Fetch") {
                    fetchCurrentLayout()
                }

                Button("Import") {
                    showingImporter = true
                }
            } header: {
                HeaderLabel("Actions", symbol: "gearshape")
            }
        }
        .navigationTitle("Home Screen Layouts")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    applySelectedLayout()
                } label: {
                    Image(systemName: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .tint(accentColor)
                .disabled(store.selectedLayoutID == nil || isApplying)
                .accessibilityLabel("Apply selected layout")
            }
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: false
        ) { result in
            importLayout(result)
        }
    }

    private func fetchCurrentLayout() {
        guard !isFetching else { return }
        isFetching = true
        Task {
            let outcome = await Task.detached(priority: .utility) { () -> (Data?, String?) in
                do {
                    return (try VehicleHotd0gFileAccess.read(vehicleIconStateRemotePath), nil)
                } catch {
                    return (nil, error.localizedDescription)
                }
            }.value

            isFetching = false
            guard let data = outcome.0 else {
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to get current layout",
                    message: outcome.1 ?? "The exported layout snapshot could not be read."
                )
                return
            }
            do {
                let saved = try store.addLayout(data: data, select: false, placeAtTop: true, ignoreValidity: ignoreLayoutsValidity)
                print("(als) fetched and saved \(saved.displayName)")
                VehicleHaptics.soft()
            } catch {
                VehicleAlertPresenter.shared.showOK(
                    title: "Invalid IconState.plist",
                    message: error.localizedDescription
                )
            }
        }
    }

    // Kept intact as the legacy transport implementation; not called by the current Fetch button.
    private func fetchCurrentLayoutViaAirlift() {
        guard !isFetching else { return }
        isFetching = true
        AirliftBridge.shared.readRemotePathForFileOperations(
            path: vehicleIconStateRemotePath,
            kind: .file,
            feature: "layouts",
            quiet: true
        ) { success, snapshotURL, detail in
            guard success, let snapshotURL else {
                Task { @MainActor in
                    isFetching = false
                    VehicleAlertPresenter.shared.showOK(
                        title: "Failed to get current layout",
                        message: detail
                    )
                }
                return
            }
            DispatchQueue.global(qos: .utility).async {
                let data = try? Data(contentsOf: snapshotURL)
                try? FileManager.default.removeItem(at: snapshotURL)
                Task { @MainActor in
                    isFetching = false
                    guard let data else {
                        VehicleAlertPresenter.shared.showOK(
                            title: "Failed to read IconState.plist",
                            message: "The exported layout snapshot could not be read."
                        )
                        return
                    }
                    do {
                        let saved = try store.addLayout(data: data, select: false, placeAtTop: true, ignoreValidity: ignoreLayoutsValidity)
                        print("(als) fetched and saved \(saved.displayName)")
                        VehicleHaptics.soft()
                    } catch {
                        VehicleAlertPresenter.shared.showOK(
                            title: "Invalid IconState.plist",
                            message: error.localizedDescription
                        )
                    }
                }
            }
        }
    }

    private func importLayout(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let saved = try store.addLayout(data: data, select: true, ignoreValidity: ignoreLayoutsValidity)
            print("(als) imported and saved \(saved.displayName)")
            VehicleHaptics.soft()
        } catch {
            VehicleAlertPresenter.shared.showOK(
                title: "Failed to import layout",
                message: error.localizedDescription
            )
        }
    }

    private func exportLayout(_ id: String) {
        guard let url = store.fileURL(for: id) else {
            VehicleAlertPresenter.shared.showOK(
                title: "Layout unavailable",
                message: "The saved IconState.plist could not be found."
            )
            return
        }
        presentVehicleShareSheet(with: url)
    }

    private func applySelectedLayout() {
        guard store.selectedLayoutID != nil, !isApplying else { return }
        isApplying = true
        Task {
            let (succeeded, failureDetail) = await store.applySelectedWithHotd0g()
            isApplying = false
            if succeeded {
                VehicleHaptics.soft()
                VehicleAlertPresenter.shared.showRespringPrompt(
                    title: "Successfully applied layout!",
                    message: "Respring your device to see changes.",
                    onRespring: { manager.shouldRespring = true }
                )
            } else {
                if let failureDetail {
                    AirliftBridge.shared.appendFeatureLog("layouts", "Hotd0g Apply failed: \(failureDetail)")
                }
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to apply layout!",
                    message: "Check logs for more info."
                )
            }
        }
    }
}


@MainActor
private func presentVehicleShareSheet(with url: URL) {
    guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
          let window = windowScene.windows.first,
          var topController = window.rootViewController else { return }

    while let presented = topController.presentedViewController {
        topController = presented
    }

    let activityController = UIActivityViewController(activityItems: [url], applicationActivities: nil)
    if let popover = activityController.popoverPresentationController {
        let sourceView = topController.view!
        popover.sourceView = sourceView
        popover.sourceRect = CGRect(x: sourceView.bounds.midX, y: sourceView.bounds.midY, width: 0, height: 0)
        popover.permittedArrowDirections = []
    }
    topController.present(activityController, animated: true)
}
