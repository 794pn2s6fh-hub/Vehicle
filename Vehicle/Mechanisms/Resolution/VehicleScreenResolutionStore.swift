// Resolution storage adapted from the ResSet27 mechanism supplied for this project.
// Device display catalog attribution is recorded in NOTICE-ResSet27.md.

import Foundation
import Combine
import UIKit
import Darwin
import CoreFoundation

nonisolated private enum VehicleScreenResolutionStoreError: LocalizedError {
    case invalidPlist
    case invalidDimensions
    case verificationFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidPlist:
            return "The display resolution preference could not be decoded."
        case .invalidDimensions:
            return "Resolution must be between 320×480 and 4096×4096 pixels."
        case .verificationFailed(let operation):
            return "The resolution could not be verified after \(operation)."
        }
    }
}

nonisolated enum VehicleScreenResolutionStore {
    static let preferencePath = "/private/var/mobile/Library/Preferences/com.apple.iokit.IOMobileGraphicsFamily.plist"
    static let nativeBackupPath = "/private/var/mobile/Library/Preferences/com.apple.iokit.IOMobileGraphicsFamily.native.plist"
    private static let preferenceDomain = "com.apple.iokit.IOMobileGraphicsFamily"

    static func currentOverride() throws -> (width: Int, height: Int)? {
        guard let data = try VehicleResSet27Hotd0gBridge.readOptionalData(at: preferencePath) else {
            return nil
        }

        guard let dictionary = try PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        ) as? [String: Any] else {
            throw VehicleScreenResolutionStoreError.invalidPlist
        }

        guard let width = integer(dictionary["canvas_width"]),
              let height = integer(dictionary["canvas_height"]) else {
            return nil
        }
        return (width, height)
    }

    static func apply(
        width: Int,
        height: Int,
        nativeWidth: Int,
        nativeHeight: Int
    ) throws {
        guard (320...4096).contains(width), (480...4096).contains(height),
              (320...4096).contains(nativeWidth), (480...4096).contains(nativeHeight) else {
            throw VehicleScreenResolutionStoreError.invalidDimensions
        }

        // Swiss Knife's more stable apply path keeps a native-resolution backup
        // before touching the active preference. Both files still go through
        // Vehicle's Hotd0g LocalStorage bridge (no KFD / direct sandbox bypass).
        let nativeData = try PropertyListSerialization.data(
            fromPropertyList: ["canvas_width": nativeWidth, "canvas_height": nativeHeight],
            format: .binary,
            options: 0
        )
        try VehicleResSet27Hotd0gBridge.writeData(nativeData, to: nativeBackupPath)

        let dictionary: [String: Any] = [
            "canvas_width": width,
            "canvas_height": height
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: dictionary,
            format: .binary,
            options: 0
        )

        // Match Swiss Knife's apply sequence: remove the previous active plist
        // before writing the two-key binary override. Keep an in-memory copy so
        // a failed write/verification can restore the previous working value.
        let previousOverride = try VehicleResSet27Hotd0gBridge.readOptionalData(at: preferencePath)
        if previousOverride != nil {
            try VehicleResSet27Hotd0gBridge.removeItem(at: preferencePath)
        }
        do {
            try VehicleResSet27Hotd0gBridge.writeData(data, to: preferencePath)
            guard let saved = try currentOverride(), saved.width == width, saved.height == height else {
                throw VehicleScreenResolutionStoreError.verificationFailed("writing")
            }
        } catch {
            if let previousOverride {
                try? VehicleResSet27Hotd0gBridge.writeData(previousOverride, to: preferencePath)
            }
            throw error
        }

        updatePreferencesCache(width: width, height: height)
    }

    static func reset() throws {
        if try VehicleResSet27Hotd0gBridge.readOptionalData(at: preferencePath) != nil {
            try VehicleResSet27Hotd0gBridge.removeItem(at: preferencePath)
        }
        if try VehicleResSet27Hotd0gBridge.readOptionalData(at: nativeBackupPath) != nil {
            try VehicleResSet27Hotd0gBridge.removeItem(at: nativeBackupPath)
        }
        guard try VehicleResSet27Hotd0gBridge.readOptionalData(at: preferencePath) == nil else {
            throw VehicleScreenResolutionStoreError.verificationFailed("resetting")
        }
        updatePreferencesCache(width: nil, height: nil)
    }

    private static func updatePreferencesCache(width: Int?, height: Int?) {
        let widthValue: CFPropertyList? = width.map { NSNumber(value: $0) }
        let heightValue: CFPropertyList? = height.map { NSNumber(value: $0) }
        CFPreferencesSetValue("canvas_width" as CFString, widthValue, preferenceDomain as CFString,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSetValue("canvas_height" as CFString, heightValue, preferenceDomain as CFString,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        _ = CFPreferencesSynchronize(preferenceDomain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    private static func currentDictionary() throws -> [String: Any] {
        guard let data = try VehicleResSet27Hotd0gBridge.readOptionalData(at: preferencePath) else {
            return [:]
        }
        guard let dictionary = try PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        ) as? [String: Any] else {
            throw VehicleScreenResolutionStoreError.invalidPlist
        }
        return dictionary
    }

    private static func integer(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        return value as? Int
    }
}

nonisolated struct VehicleScreenResolutionSnapshot: Sendable {
    let deviceName: String
    let currentWidth: Int
    let currentHeight: Int
    let originalWidth: Int
    let originalHeight: Int
}

nonisolated private struct VehicleResolutionDisplayCatalogEntry: Decodable, Sendable {
    struct Model: Decodable, Sendable {
        let name: String
        let ids: [String]
    }

    let width: Int
    let height: Int
    let models: [Model]
}

nonisolated struct VehicleResolutionPreset: Identifiable, Hashable, Sendable {
    let width: Int
    let height: Int

    var id: String { "\(width)×\(height)" }
    var title: String { id }
}

nonisolated struct VehicleResolutionNativeDisplay: Sendable {
    let name: String
    let width: Int
    let height: Int
}

nonisolated enum VehicleScreenResolutionDeviceCatalog {
    private static let entries: [VehicleResolutionDisplayCatalogEntry] = {
        guard let url = Bundle.main.url(forResource: "Displays", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([VehicleResolutionDisplayCatalogEntry].self, from: data) else {
            return []
        }
        return decoded
    }()

    static let presets: [VehicleResolutionPreset] = {
        let unique = Set(entries.map { VehicleResolutionPreset(width: $0.width, height: $0.height) })
        // Match Swiss Knife: a flat catalog ordered by total pixel count,
        // lowest to highest, rather than by width then height.
        return unique.sorted { ($0.width * $0.height) < ($1.width * $1.height) }
    }()

    /// The Original display is selected by the hardware identifier and cached
    /// once per model. A later resolution override must never rewrite it.
    static func nativeDisplay(
        machineIdentifier: String,
        observedWidth: Int,
        observedHeight: Int,
        fallbackName: String
    ) -> VehicleResolutionNativeDisplay {
        let cacheKey = "vehicle.screenResolution.nativeDisplay.v1.\(machineIdentifier)"
        if let saved = UserDefaults.standard.dictionary(forKey: cacheKey),
           let name = saved["name"] as? String,
           let width = saved["width"] as? Int,
           let height = saved["height"] as? Int,
           width > 0, height > 0 {
            return VehicleResolutionNativeDisplay(name: name, width: width, height: height)
        }

        let matches = entries.filter { entry in
            entry.models.contains { $0.ids.contains(machineIdentifier) }
        }
        let selected = matches.first {
            ($0.width == observedWidth && $0.height == observedHeight) ||
            ($0.width == observedHeight && $0.height == observedWidth)
        } ?? matches.first
        let model = selected?.models.first { $0.ids.contains(machineIdentifier) }
        let display = VehicleResolutionNativeDisplay(
            name: model?.name.components(separatedBy: " (").first ?? fallbackName,
            width: selected?.width ?? observedWidth,
            height: selected?.height ?? observedHeight
        )
        UserDefaults.standard.set([
            "name": display.name,
            "width": display.width,
            "height": display.height
        ], forKey: cacheKey)
        return display
    }
}

@MainActor
final class VehicleScreenResolutionModel: ObservableObject {
    static let shared = VehicleScreenResolutionModel()

    @Published private(set) var deviceName = ""
    @Published private(set) var currentResolution = ""
    @Published private(set) var originalResolution = ""
    @Published var widthText = ""
    @Published var heightText = ""
    @Published var selectedPresetID = "Default"
    @Published private(set) var isBusy = false
    @Published private(set) var isLoaded = false

    private var originalWidth = 0
    private var originalHeight = 0
    private var didStartInitialLoad = false
    private var initialLoadTask: Task<Result<VehicleScreenResolutionSnapshot, NSError>, Never>?

    private init() {}

    var canApply: Bool {
        guard let width = Int(widthText), let height = Int(heightText) else { return false }
        return (320...4096).contains(width) && (480...4096).contains(height)
    }

    var presets: [VehicleResolutionPreset] {
        VehicleScreenResolutionDeviceCatalog.presets
    }

    func selectPreset(_ identifier: String) {
        selectedPresetID = identifier
        if identifier == "Default" {
            widthText = String(originalWidth)
            heightText = String(originalHeight)
            VehicleHaptics.soft()
            return
        }
        guard let preset = presets.first(where: { $0.id == identifier }) else { return }
        widthText = String(preset.width)
        heightText = String(preset.height)
        VehicleHaptics.soft()
    }

    func editWidth(_ value: String) {
        widthText = value
        selectedPresetID = "Default"
    }

    func editHeight(_ value: String) {
        heightText = value
        selectedPresetID = "Default"
    }

    /// Starts the one-shot Hotd0g read on a detached task.
    func startInitialLoadAtLaunch() {
        guard !didStartInitialLoad else { return }
        didStartInitialLoad = true
        isBusy = true

        let bounds = UIScreen.main.nativeBounds
        let observedWidth = Int(bounds.width)
        let observedHeight = Int(bounds.height)
        let machineIdentifier = machineName()
        let nativeDisplay = VehicleScreenResolutionDeviceCatalog.nativeDisplay(
            machineIdentifier: machineIdentifier,
            observedWidth: observedWidth,
            observedHeight: observedHeight,
            fallbackName: UIDevice.current.model
        )
        initialLoadTask = Task.detached(priority: .userInitiated) {
            hd_set_log_suppressed(true)
            defer { hd_set_log_suppressed(false) }
            do {
                // Read the live preference to validate the Hotd0g path, but
                // Current deliberately mirrors the observed nativeBounds.
                _ = try VehicleScreenResolutionStore.currentOverride()
                return .success(VehicleScreenResolutionSnapshot(
                    deviceName: nativeDisplay.name,
                    currentWidth: observedWidth,
                    currentHeight: observedHeight,
                    originalWidth: nativeDisplay.width,
                    originalHeight: nativeDisplay.height
                ))
            } catch {
                return .failure(error as NSError)
            }
        }
    }

    /// Await the detached read without stopping the main thread.
    func loadInitialStateBeforeOpening() async {
        startInitialLoadAtLaunch()
        guard !isLoaded, let task = initialLoadTask else { return }
        let result = await task.value
        guard !isLoaded else { return }
        finishInitialLoad(result)
    }

    private func finishInitialLoad(_ result: Result<VehicleScreenResolutionSnapshot, NSError>) {
        switch result {
        case .success(let snapshot):
            update(from: snapshot)
            isLoaded = true
        case .failure(let error):
            // Preserve both displays from the same captured hardware record;
            // don't replace the Original value with a failed preference read.
            let bounds = UIScreen.main.nativeBounds
            let observedWidth = Int(bounds.width)
            let observedHeight = Int(bounds.height)
            let nativeDisplay = VehicleScreenResolutionDeviceCatalog.nativeDisplay(
                machineIdentifier: machineName(),
                observedWidth: observedWidth,
                observedHeight: observedHeight,
                fallbackName: UIDevice.current.model
            )
            deviceName = nativeDisplay.name
            originalWidth = nativeDisplay.width
            originalHeight = nativeDisplay.height
            originalResolution = "\(nativeDisplay.height) × \(nativeDisplay.width)"
            currentResolution = "\(observedHeight) × \(observedWidth)"
            widthText = String(observedWidth)
            heightText = String(observedHeight)
            print("(rs) initial read failed: \(error.localizedDescription)")
            VehicleAlertPresenter.shared.showOK(
                title: "Failed to read resolution!",
                message: error.localizedDescription
            )
            isLoaded = true
        }
        isBusy = false
    }

    func apply() async -> Result<Void, NSError> {
        guard canApply, let width = Int(widthText), let height = Int(heightText), !isBusy else {
            return .failure(NSError(
                domain: "Vehicle.ScreenResolution",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Enter a valid width and height (320–4096 px)."]
            ))
        }

        isBusy = true
        // Capture main-actor state before entering the detached operation.
        let nativeWidth = originalWidth
        let nativeHeight = originalHeight
        let result = await Task.detached(priority: .userInitiated) {
            hd_set_log_suppressed(true)
            defer { hd_set_log_suppressed(false) }
            do {
                try VehicleScreenResolutionStore.apply(width: width, height: height, nativeWidth: nativeWidth, nativeHeight: nativeHeight)
                return Result<Void, NSError>.success(())
            } catch {
                return Result<Void, NSError>.failure(error as NSError)
            }
        }.value
        isBusy = false

        if case .success = result {
            currentResolution = "\(height) × \(width)"
            VehicleHaptics.soft()
        }
        return result
    }

    func reset() async -> Result<Void, NSError> {
        guard !isBusy else {
            return .failure(NSError(
                domain: "Vehicle.ScreenResolution",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "A resolution operation is already in progress."]
            ))
        }

        isBusy = true
        let result = await Task.detached(priority: .userInitiated) {
            hd_set_log_suppressed(true)
            defer { hd_set_log_suppressed(false) }
            do {
                try VehicleScreenResolutionStore.reset()
                return Result<Void, NSError>.success(())
            } catch {
                return Result<Void, NSError>.failure(error as NSError)
            }
        }.value
        isBusy = false

        if case .success = result {
            widthText = String(originalWidth)
            heightText = String(originalHeight)
            selectedPresetID = "Default"
            currentResolution = originalResolution
            VehicleHaptics.soft()
        }
        return result
    }

    private func update(from snapshot: VehicleScreenResolutionSnapshot) {
        deviceName = snapshot.deviceName
        originalWidth = snapshot.originalWidth
        originalHeight = snapshot.originalHeight
        currentResolution = "\(snapshot.currentHeight) × \(snapshot.currentWidth)"
        originalResolution = "\(snapshot.originalHeight) × \(snapshot.originalWidth)"
        widthText = String(snapshot.currentWidth)
        heightText = String(snapshot.currentHeight)
    }
}
