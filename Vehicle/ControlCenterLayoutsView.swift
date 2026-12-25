import SwiftUI
import Combine
import UniformTypeIdentifiers
import UIKit

private let vehicleControlsIconStateRemotePath = "/var/mobile/Library/ControlCenter/ControlsIconState.plist"
private let vehicleLayoutDeleteColor = Color(red: 233.0 / 255.0, green: 81.0 / 255.0, blue: 81.0 / 255.0)

private struct VehicleSavedControlCenterLayout: Codable, Identifiable, Equatable {
    let id: String
    var displayName: String
    let createdAt: Date
}

private enum VehicleControlCenterPathPart {
    case key(String)
    case index(Int)
}

private struct VehicleControlCenterDocument {
    private let root: [String: Any]
    private let collectionPath: [VehicleControlCenterPathPart]

    init(data: Data) throws {
        var format = PropertyListSerialization.PropertyListFormat.xml
        let parsed = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
        guard let dictionary = parsed as? [String: Any],
              let path = Self.findControlLayoutCollection(in: dictionary, path: []) else {
            throw VehicleControlCenterLayoutsError.invalidControlsIconState
        }
        root = dictionary
        collectionPath = path
    }

    // ControlsIconState is an undocumented SpringBoard format. Public references
    // confirm the file/path on iOS 18+, but do not define a stable key schema.
    // Therefore the validator checks plist integrity and a recognizable, non-empty
    // collection of control/module entries without requiring one private key name.
    private static func findControlLayoutCollection(
        in value: Any,
        path: [VehicleControlCenterPathPart]
    ) -> [VehicleControlCenterPathPart]? {
        if let dictionary = value as? [String: Any] {
            for key in dictionary.keys.sorted() {
                guard let child = dictionary[key] else { continue }
                let normalized = key.lowercased().filter { $0.isLetter || $0.isNumber }
                let isControlContext = normalized.contains("control")
                    || normalized.contains("module")
                    || normalized.contains("page")
                    || normalized.contains("iconstate")
                    || normalized.contains("icon")
                    || normalized.contains("group")
                    || normalized.contains("layout")

                if isControlContext,
                   isNonEmptyCollection(child),
                   containsControlEntry(child) {
                    return path + [.key(key)]
                }
                if let result = findControlLayoutCollection(in: child, path: path + [.key(key)]) {
                    return result
                }
            }
        } else if let array = value as? [Any] {
            for (index, child) in array.enumerated() {
                if let result = findControlLayoutCollection(in: child, path: path + [.index(index)]) {
                    return result
                }
            }
        }
        return nil
    }

    private static func isNonEmptyCollection(_ value: Any) -> Bool {
        if let array = value as? [Any] { return !array.isEmpty }
        if let dictionary = value as? [String: Any] { return !dictionary.isEmpty }
        return false
    }

    private static func containsControlEntry(_ value: Any) -> Bool {
        if let dictionary = value as? [String: Any] {
            let identifierKeys = [
                "identifier", "moduleidentifier", "controlidentifier", "extensionbundleidentifier",
                "bundleidentifier", "kind", "controlkind", "moduleid", "type"
            ]
            if dictionary.contains(where: { key, value in
                identifierKeys.contains(key.lowercased().filter { $0.isLetter || $0.isNumber })
                    && ((value as? String)?.isEmpty == false || value is NSNumber)
            }) {
                return true
            }
            return dictionary.values.contains(where: containsControlEntry)
        }
        if let array = value as? [Any] {
            return array.contains(where: containsControlEntry)
        }
        if let string = value as? String {
            return string.contains(".") && !string.isEmpty
        }
        return false
    }

    func validatedData(_ original: Data) throws -> Data {
        guard Self.valueExists(root, at: collectionPath[...]) else {
            throw VehicleControlCenterLayoutsError.invalidControlsIconState
        }
        var format = PropertyListSerialization.PropertyListFormat.xml
        _ = try PropertyListSerialization.propertyList(from: original, options: [], format: &format)
        return original
    }

    private static func valueExists(_ value: Any, at path: ArraySlice<VehicleControlCenterPathPart>) -> Bool {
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

private enum VehicleControlCenterLayoutsError: LocalizedError {
    case invalidControlsIconState

    var errorDescription: String? {
        "This file does not contain a recognizable Control Center layout collection. Enable Ignore Layouts Validity to bypass the structure check."
    }
}

@MainActor
private final class VehicleControlCenterLayoutsStore: ObservableObject {
    static let shared = VehicleControlCenterLayoutsStore()

    @Published private(set) var controlCenterLayouts: [VehicleSavedControlCenterLayout] = []
    @Published private(set) var selectedLayoutID: String?

    private let fileManager = FileManager.default
    private let rootDirectory: URL
    private let manifestURL: URL
    private let selectedLayoutKey = "vehicle.controlCenterLayouts.selectedLayoutID"
    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private init() {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        rootDirectory = support.appendingPathComponent("Vehicle/ControlCenterLayouts", isDirectory: true)
        manifestURL = rootDirectory.appendingPathComponent("control-center-layouts.json")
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
    ) throws -> VehicleSavedControlCenterLayout {
        let validatedData: Data
        if ignoreValidity {
            // Ignore the app-specific controlCollections structure check, but do not save
            // arbitrary bytes: the fetched/imported data must still be a plist.
            var format = PropertyListSerialization.PropertyListFormat.xml
            _ = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
            validatedData = data
        } else {
            validatedData = try VehicleControlCenterDocument(data: data).validatedData(data)
        }
        let now = Date()
        let id = UUID().uuidString
        let trimmedName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let record = VehicleSavedControlCenterLayout(
            id: id,
            displayName: (trimmedName?.isEmpty == false) ? trimmedName! : "Layout \(dateFormatter.string(from: now))",
            createdAt: now
        )
        let directory = rootDirectory.appendingPathComponent(id, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try validatedData.write(to: directory.appendingPathComponent("ControlsIconState.plist"), options: .atomic)
        } catch {
            try? fileManager.removeItem(at: directory)
            throw error
        }
        if placeAtTop {
            controlCenterLayouts.insert(record, at: 0)
        } else {
            controlCenterLayouts.append(record)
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
        guard controlCenterLayouts.contains(where: { $0.id == id }) else { return }
        selectedLayoutID = id
        UserDefaults.standard.set(id, forKey: selectedLayoutKey)
    }

    /// Removes only Vehicle's locally imported/fetched Control Center layouts. The active
    /// system ControlsIconState.plist is never touched by this action.
    func clearLocal() {
        try? fileManager.removeItem(at: rootDirectory)
        try? fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        controlCenterLayouts.removeAll()
        selectLayout(nil)
        saveManifest()
    }

    func delete(id: String) {
        guard let index = controlCenterLayouts.firstIndex(where: { $0.id == id }) else { return }
        try? fileManager.removeItem(at: rootDirectory.appendingPathComponent(id, isDirectory: true))
        controlCenterLayouts.remove(at: index)
        if selectedLayoutID == id {
            selectLayout(nil)
        }
        saveManifest()
    }

    func fileURL(for id: String) -> URL? {
        guard controlCenterLayouts.contains(where: { $0.id == id }) else { return nil }
        let url = rootDirectory.appendingPathComponent(id, isDirectory: true).appendingPathComponent("ControlsIconState.plist")
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    // Legacy Airlift writer is retained for a future transport selector; current Apply uses Hotd0g.
    func applySelected(using airlift: AirliftBridge) async -> Bool {
        guard let selectedLayoutID, let url = fileURL(for: selectedLayoutID) else { return false }
        return await airlift.writeBack(localURL: url, remotePath: vehicleControlsIconStateRemotePath, logFeature: "control-center-layouts")
    }

    func applySelectedWithHotd0g() async -> (Bool, String?) {
        guard let selectedLayoutID, let url = fileURL(for: selectedLayoutID) else {
            return (false, "The selected ControlsIconState.plist is unavailable.")
        }
        guard let data = try? Data(contentsOf: url) else {
            return (false, "The selected ControlsIconState.plist could not be read locally.")
        }
        return await Task.detached(priority: .userInitiated) {
            do {
                try VehicleHotd0gFileAccess.writeCreating(vehicleControlsIconStateRemotePath, data)
                let readBack = try VehicleHotd0gFileAccess.read(vehicleControlsIconStateRemotePath)
                guard readBack == data else {
                    return (false, Optional("Hotd0g write completed, but ControlsIconState.plist read-back did not match."))
                }
                return (true, Optional<String>.none)
            } catch {
                return (false, Optional(error.localizedDescription))
            }
        }.value
    }

    private func loadManifest() {
        guard let data = try? Data(contentsOf: manifestURL),
              let stored = try? JSONDecoder().decode([VehicleSavedControlCenterLayout].self, from: data) else {
            controlCenterLayouts = []
            selectedLayoutID = nil
            return
        }
        controlCenterLayouts = stored.filter {
            fileManager.fileExists(atPath: rootDirectory.appendingPathComponent($0.id, isDirectory: true)
                .appendingPathComponent("ControlsIconState.plist").path)
        }
        let savedSelection = UserDefaults.standard.string(forKey: selectedLayoutKey)
        selectedLayoutID = savedSelection.flatMap { id in controlCenterLayouts.contains(where: { $0.id == id }) ? id : nil }
    }

    private func saveManifest() {
        do {
            let data = try JSONEncoder().encode(controlCenterLayouts)
            try data.write(to: manifestURL, options: .atomic)
        } catch {
            print("(cc) failed to save Control Center layout manifest: \(error.localizedDescription)")
        }
    }
}

@MainActor
struct ControlCenterLayoutsView: View {
    @Environment(\.vehicleAccentColor) private var accentColor
    @EnvironmentObject private var manager: VehicleManager
    @StateObject private var store = VehicleControlCenterLayoutsStore.shared
    @State private var isFetching = false
    @State private var isApplying = false
    @State private var showingImporter = false
    @AppStorage("vehicle.layouts.ignoreValidity") private var ignoreLayoutsValidity = false

    var body: some View {
        List {
            Section {
                if store.controlCenterLayouts.isEmpty {
                    VehicleEmptyAlert(
                        title: "No layouts found!",
                        text: "Fetch your current layout or import ControlsIconState.plist."
                    )
                } else {
                    ForEach(store.controlCenterLayouts) { controlCenterLayout in
                        let isSelected = store.selectedLayoutID == controlCenterLayout.id
                        Button {
                            withAnimation(.snappy(duration: 0.12)) {
                                store.selectLayout(isSelected ? nil : controlCenterLayout.id)
                            }
                        } label: {
                            HStack {
                                Text(controlCenterLayout.displayName)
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
                                exportLayout(controlCenterLayout.id)
                            } label: {
                                Label("Export", systemImage: "square.and.arrow.up")
                            }
                            .tint(Color(uiColor: .label))
                            Button(role: .destructive) {
                                withAnimation { store.delete(id: controlCenterLayout.id) }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .tint(vehicleLayoutDeleteColor)
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { store.controlCenterLayouts[$0].id }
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

                Button("Clear", role: .destructive) {
                    withAnimation { store.clearLocal() }
                }
            } header: {
                HeaderLabel("Actions", symbol: "gearshape")
            }
        }
        .navigationTitle("Control Center Layouts")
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
                .accessibilityLabel("Apply selected Control Center layout")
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
                    return (try VehicleHotd0gFileAccess.read(vehicleControlsIconStateRemotePath), nil)
                } catch {
                    return (nil, error.localizedDescription)
                }
            }.value

            isFetching = false
            guard let data = outcome.0 else {
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to get current Control Center layout",
                    message: outcome.1 ?? "The exported ControlsIconState snapshot could not be read."
                )
                return
            }
            do {
                let saved = try store.addLayout(data: data, select: false, placeAtTop: true, ignoreValidity: ignoreLayoutsValidity)
                print("(cc) fetched and saved \(saved.displayName)")
                VehicleHaptics.soft()
            } catch {
                VehicleAlertPresenter.shared.showOK(
                    title: "Invalid ControlsIconState.plist",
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
            path: vehicleControlsIconStateRemotePath,
            kind: .file,
            feature: "control-center-layouts",
            quiet: true
        ) { success, snapshotURL, detail in
            guard success, let snapshotURL else {
                Task { @MainActor in
                    isFetching = false
                    VehicleAlertPresenter.shared.showOK(
                        title: "Failed to get current Control Center layout",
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
                            title: "Failed to read ControlsIconState.plist",
                            message: "The exported ControlsIconState snapshot could not be read."
                        )
                        return
                    }
                    do {
                        let saved = try store.addLayout(data: data, select: false, placeAtTop: true, ignoreValidity: ignoreLayoutsValidity)
                        print("(cc) fetched and saved \(saved.displayName)")
                        VehicleHaptics.soft()
                    } catch {
                        VehicleAlertPresenter.shared.showOK(
                            title: "Invalid ControlsIconState.plist",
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
            print("(cc) imported and saved \(saved.displayName)")
            VehicleHaptics.soft()
        } catch {
            VehicleAlertPresenter.shared.showOK(
                title: "Failed to import ControlsIconState.plist",
                message: error.localizedDescription
            )
        }
    }

    private func exportLayout(_ id: String) {
        guard let url = store.fileURL(for: id) else {
            VehicleAlertPresenter.shared.showOK(
                title: "Layout unavailable",
                message: "The saved ControlsIconState.plist could not be found."
            )
            return
        }
        presentVehicleControlCenterShareSheet(with: url)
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
                    title: "Successfully applied Control Center layout!",
                    message: "Respring your device to see changes.",
                    onRespring: { manager.shouldRespring = true }
                )
            } else {
                if let failureDetail {
                    AirliftBridge.shared.appendFeatureLog("control-center-layouts", "Hotd0g Apply failed: \(failureDetail)")
                }
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to apply Control Center layout!",
                    message: "Check logs for more info."
                )
            }
        }
    }
}


@MainActor
private func presentVehicleControlCenterShareSheet(with url: URL) {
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
