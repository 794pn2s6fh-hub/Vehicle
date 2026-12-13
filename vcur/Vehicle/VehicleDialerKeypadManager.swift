import SwiftUI
import Combine
import Foundation
import UIKit
import ZIPFoundation

// The dialer keypad IDs and artwork filenames follow Erosion's KeypadManager.
enum VehicleDialerKeypadID: String, CaseIterable, Identifiable, Sendable {
    case one, two, three, four, five, six, seven, eight, nine, star, zero, pound

    var id: String { rawValue }

    private var assetKey: String {
        switch self {
        case .one: return "-1-"
        case .two: return "-2-A B C"
        case .three: return "-3-D E F"
        case .four: return "-4-G H I"
        case .five: return "-5-J K L"
        case .six: return "-6-M N O"
        case .seven: return "-7-P Q R S"
        case .eight: return "-8-T U V"
        case .nine: return "-9-W X Y Z"
        case .star: return "-*-"
        case .zero: return "-0-+"
        case .pound: return "-#-"
        }
    }

    var fileNames: [String] {
        let prefix = DialerPasscodePrefix.currentCode
        let suffixes = ["--mask.png", "--white.png", "-hi-mask.png", "-hi-white.png", "--white-bold.png", "--mask-bold.png"]
        return suffixes.map { prefix + assetKey + $0 }
    }

    var allFileNames: [String] {
        let candidates = [DialerPasscodePrefix.currentCode, "other", "en"]
        var seen = Set<String>()
        let prefixes = candidates.filter { seen.insert($0).inserted }
        let suffixes = ["--mask.png", "--white.png", "-hi-mask.png", "-hi-white.png", "--white-bold.png", "--mask-bold.png"]
        return prefixes.flatMap { prefix in suffixes.map { prefix + assetKey + $0 } }
    }

    var dialerNumber: String {
        switch self {
        case .one: return "1"
        case .two: return "2"
        case .three: return "3"
        case .four: return "4"
        case .five: return "5"
        case .six: return "6"
        case .seven: return "7"
        case .eight: return "8"
        case .nine: return "9"
        case .star: return "*"
        case .zero: return "0"
        case .pound: return "#"
        }
    }

    var dialerLetters: String {
        switch self {
        case .two: return "ABC"
        case .three: return "DEF"
        case .four: return "GHI"
        case .five: return "JKL"
        case .six: return "MNO"
        case .seven: return "PQRS"
        case .eight: return "TUV"
        case .nine: return "WXYZ"
        default: return ""
        }
    }

    func preferredFileName(for appearance: UIUserInterfaceStyle) -> String {
        let names = fileNames
        return appearance == .dark ? names[1] : names[0]
    }
}

struct VehicleDialerKeypadItem: Identifiable, Equatable, Sendable {
    let id = UUID()
    var keypadID: VehicleDialerKeypadID
    var imageData = Data()
    var originalImageData = Data()
}

private enum VehicleDialerKeypadStorage {
    static var directoryURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("Vehicle/DialerKeypad", isDirectory: true)
    }

    private static func fileURL(for id: VehicleDialerKeypadID, original: Bool) -> URL {
        directoryURL.appendingPathComponent("\(id.rawValue).\(original ? "original" : "current").keydata")
    }

    static func load() -> [VehicleDialerKeypadItem]? {
        let items = VehicleDialerKeypadID.allCases.map { id in
            VehicleDialerKeypadItem(
                keypadID: id,
                imageData: (try? Data(contentsOf: fileURL(for: id, original: false))) ?? Data(),
                originalImageData: (try? Data(contentsOf: fileURL(for: id, original: true))) ?? Data()
            )
        }
        return items.contains { !$0.imageData.isEmpty || !$0.originalImageData.isEmpty } ? items : nil
    }

    static func save(_ items: [VehicleDialerKeypadItem]) {
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            for id in VehicleDialerKeypadID.allCases {
                guard let item = items.first(where: { $0.keypadID == id }) else { continue }
                try write(item.imageData, to: fileURL(for: id, original: false))
                try write(item.originalImageData, to: fileURL(for: id, original: true))
            }
        } catch {
            print("(kp) failed to save Phone keypad artwork: \(error.localizedDescription)")
        }
    }

    private static func write(_ data: Data, to url: URL) throws {
        if data.isEmpty {
            try? FileManager.default.removeItem(at: url)
        } else {
            try data.write(to: url, options: .atomic)
        }
    }
}

@MainActor
final class VehicleDialerKeypadManager: ObservableObject {
    static let shared = VehicleDialerKeypadManager()

    @Published var items: [VehicleDialerKeypadItem] = VehicleDialerKeypadStorage.load() ??
        VehicleDialerKeypadID.allCases.map { VehicleDialerKeypadItem(keypadID: $0) }
    @Published private(set) var lastImportError: String?

    private init() {}

    var hasArtwork: Bool { items.contains { !$0.imageData.isEmpty } }

    func update(_ id: VehicleDialerKeypadID, imageData: Data, originalData: Data? = nil) {
        guard let index = items.firstIndex(where: { $0.keypadID == id }) else { return }
        items[index].imageData = imageData
        if let originalData { items[index].originalImageData = originalData }
        VehicleDialerKeypadStorage.save(items)
    }

    func clearKeypads() {
        for index in items.indices {
            items[index].imageData = Data()
            items[index].originalImageData = Data()
        }
        VehicleDialerKeypadStorage.save(items)
    }

    func hideKeys(with transparentPNG: Data) {
        for id in VehicleDialerKeypadID.allCases {
            update(id, imageData: transparentPNG, originalData: transparentPNG)
        }
    }

    func changeSize(size: KPSize, customWidth: Int = 0, customHeight: Int = 0) {
        for item in items {
            guard !item.originalImageData.isEmpty else { continue }
            update(item.keypadID, imageData: resizedData(item.originalImageData, size: size, customWidth: customWidth, customHeight: customHeight))
        }
    }

    func fetchCurrentKeys(size: KPSize, customWidth: Int = 0, customHeight: Int = 0) async -> (Bool, String) {
        if vehicleIsIOS26() {
            return await fetchCurrentKeysViaAirlift(size: size, customWidth: customWidth, customHeight: customHeight)
        }
        let appearance = UIScreen.main.traitCollection.userInterfaceStyle
        let result: (Bool, [VehicleDialerKeypadID: Data], String) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let container = Self.resolveMobilePhoneContainer()
                guard !container.isEmpty else {
                    continuation.resume(returning: (false, [:], "MobilePhone container could not be resolved through Worse Query or Hotd0g."))
                    return
                }
                let access = VehicleContainerPathResolver.grantAccess(path: container)
                guard access.0 else {
                    continuation.resume(returning: (false, [:], "Worse Query and Hotd0g access failed: \(access.2)"))
                    return
                }
                defer { if access.1 >= 0 { releaseSandboxAccess(access.1) } }

                let target = URL(fileURLWithPath: container, isDirectory: true)
                    .appendingPathComponent("Library/Caches/TelephonyUI-10", isDirectory: true)
                var loaded: [VehicleDialerKeypadID: Data] = [:]
                for id in VehicleDialerKeypadID.allCases {
                    let url = target.appendingPathComponent(id.preferredFileName(for: appearance))
                    if let data = try? Data(contentsOf: url), !data.isEmpty {
                        loaded[id] = data
                    }
                }
                guard !loaded.isEmpty else {
                    continuation.resume(returning: (false, loaded, "No current TelephonyUI-10 keypad artwork was found."))
                    return
                }
                continuation.resume(returning: (true, loaded, container))
            }
        }

        guard result.0 else { return (false, result.2) }
        UserDefaults.standard.set(result.2, forKey: "mpContainerPath")
        // The resolver stores whether this path came from Worse Query or Hotd0g.
        // Do not overwrite that backend label after the file read succeeds.
        for (id, data) in result.1 {
            let processed = resizedData(data, size: size, customWidth: customWidth, customHeight: customHeight)
            update(id, imageData: processed, originalData: data)
        }
        print("(kp) fetched and saved current Phone keys (\(result.1.count)/12)")
        return (true, "Loaded \(result.1.count)/12 current Phone keypad assets.")
    }

    func applyKeypadItems() async -> (Bool, String) {
        if vehicleIsIOS26() {
            return await applyKeypadItemsViaAirlift()
        }
        let stagedItems = items
        let result = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let container = Self.resolveMobilePhoneContainer()
                guard !container.isEmpty else {
                    continuation.resume(returning: (false, "MobilePhone container could not be resolved through Worse Query or Hotd0g."))
                    return
                }
                let access = VehicleContainerPathResolver.grantAccess(path: container, preferHotd0g: vehicleIsIOS273DB1OrLater())
                guard access.0 else {
                    continuation.resume(returning: (false, "Worse Query and Hotd0g access failed: \(access.2)"))
                    return
                }
                defer { if access.1 >= 0 { releaseSandboxAccess(access.1) } }

                let target = URL(fileURLWithPath: container, isDirectory: true)
                    .appendingPathComponent("Library/Caches/TelephonyUI-10", isDirectory: true)
                do {
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                    var written = 0
                    for item in stagedItems where !item.imageData.isEmpty {
                        for filename in item.keypadID.fileNames {
                            try item.imageData.write(to: target.appendingPathComponent(filename), options: .atomic)
                            written += 1
                        }
                    }
                    guard written > 0 else {
                        continuation.resume(returning: (false, "No keypad artwork is selected. Import or choose images first."))
                        return
                    }
                    continuation.resume(returning: (true, "Wrote \(written) TelephonyUI keypad assets."))
                } catch {
                    continuation.resume(returning: (false, error.localizedDescription))
                }
            }
        }
        if result.0 {
            print("(kp) applied custom Phone keys")
        } else {
            print("(kp) failed to apply Phone keys: \(result.1)")
        }
        return result
    }

    func resetKeypadItems() async -> (Bool, String) {
        if vehicleIsIOS26() && !vehicleIsIOS273DB1OrLater() {
            return await resetKeypadItemsViaAirlift()
        }
        let result = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let container = Self.resolveMobilePhoneContainer()
                guard !container.isEmpty else {
                    continuation.resume(returning: (false, "MobilePhone container could not be resolved through Worse Query or Hotd0g."))
                    return
                }
                let access = VehicleContainerPathResolver.grantAccess(path: container, preferHotd0g: vehicleIsIOS273DB1OrLater())
                guard access.0 else {
                    continuation.resume(returning: (false, "Worse Query and Hotd0g access failed: \(access.2)"))
                    return
                }
                defer { if access.1 >= 0 { releaseSandboxAccess(access.1) } }

                let target = URL(fileURLWithPath: container, isDirectory: true)
                    .appendingPathComponent("Library/Caches/TelephonyUI-10", isDirectory: true)
                do {
                    if FileManager.default.fileExists(atPath: target.path) {
                        let files = try FileManager.default.contentsOfDirectory(at: target, includingPropertiesForKeys: nil)
                        for file in files { try FileManager.default.removeItem(at: file) }
                    }
                    continuation.resume(returning: (true, "TelephonyUI-10 keypad cache was reset."))
                } catch {
                    continuation.resume(returning: (false, error.localizedDescription))
                }
            }
        }
        if result.0 {
            clearKeypads()
            print("(kp) reset Phone keys")
        } else {
            print("(kp) failed to reset Phone keys: \(result.1)")
        }
        return result
    }

    private func fetchCurrentKeysViaAirlift(size: KPSize, customWidth: Int, customHeight: Int) async -> (Bool, String) {
        let bridge = AirliftBridge.shared
        guard bridge.airliftFeatureReady() else {
            return (false, "Enable LocalDevVPN and import a valid pairing file before fetching Phone keys.")
        }
        guard let container = await bridge.findAppContainer(bundleID: "com.apple.mobilephone", logFeature: "dialer") else {
            return (false, "Airlift could not resolve the MobilePhone container.")
        }
        UserDefaults.standard.set(container, forKey: "mpContainerPath")
        UserDefaults.standard.set("airlift", forKey: "mpContainerPathSource")

        let remotePath = URL(fileURLWithPath: container, isDirectory: true)
            .appendingPathComponent("Library/Caches/TelephonyUI-10", isDirectory: true).path + "/"
        let archiveData: Data? = await withCheckedContinuation { continuation in
            bridge.readRemoteFolderArchive(path: remotePath, logLabel: "Phone current keys", feature: "dialer") {
                continuation.resume(returning: $0)
            }
        }
        guard let archiveData, !archiveData.isEmpty else {
            return (false, "Airlift could not read the TelephonyUI-10 snapshot.")
        }

        let archiveURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("Vehicle-TelephonyUI-10-\(UUID().uuidString).zip")
        do {
            try archiveData.write(to: archiveURL, options: .atomic)
            defer { try? FileManager.default.removeItem(at: archiveURL) }
            let language = DialerPasscodePrefix.currentCode.lowercased()
            let appearance = UIScreen.main.traitCollection.userInterfaceStyle == .dark ? "white" : "mask"
            let parsed = await Task.detached(priority: .userInitiated) {
                Self.extractTheme(from: archiveURL, preferredLanguage: language, preferredAppearance: appearance)
            }.value
            guard let parsed, !parsed.isEmpty else {
                return (false, "No recognized TelephonyUI-10 keypad images were found in the Airlift snapshot.")
            }
            for (id, data) in parsed {
                update(id, imageData: resizedData(data, size: size, customWidth: customWidth, customHeight: customHeight), originalData: data)
            }
            print("(kp) Airlift fetched and saved current Phone keys (\(parsed.count)/12)")
            return (true, "Loaded \(parsed.count)/12 current Phone keypad assets via Airlift.")
        } catch {
            return (false, "Could not process the Airlift TelephonyUI-10 snapshot: \(error.localizedDescription)")
        }
    }

    private func applyKeypadItemsViaAirlift() async -> (Bool, String) {
        let bridge = AirliftBridge.shared
        guard bridge.airliftFeatureReady() else {
            return (false, "Enable LocalDevVPN and import a valid pairing file before applying Phone keys.")
        }
        guard let container = await bridge.findAppContainer(bundleID: "com.apple.mobilephone", logFeature: "dialer") else {
            return (false, "Airlift could not resolve the MobilePhone container.")
        }
        let stage = FileManager.default.temporaryDirectory
            .appendingPathComponent("Vehicle-TelephonyUI-10-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: stage) }
            var written = 0
            for item in items where !item.imageData.isEmpty {
                for name in item.keypadID.fileNames {
                    try item.imageData.write(to: stage.appendingPathComponent(name), options: .atomic)
                    written += 1
                }
            }
            guard written > 0 else {
                return (false, "No Phone keypad artwork is selected. Import or choose images first.")
            }
            let target = URL(fileURLWithPath: container, isDirectory: true)
                .appendingPathComponent("Library/Caches/TelephonyUI-10", isDirectory: true).path
            let succeeded = await bridge.writeDirectoryBatch(localDirectoryURL: stage, remotePath: target, logFeature: "dialer")
            guard succeeded else { return (false, "Airlift could not write the TelephonyUI-10 keypad assets. Check Logs.") }
            print("(kp) Airlift applied custom Phone keys (\(written) assets)")
            return (true, "Wrote \(written) Phone keypad assets via Airlift.")
        } catch {
            return (false, "Could not stage Phone keypad assets: \(error.localizedDescription)")
        }
    }

    private func resetKeypadItemsViaAirlift() async -> (Bool, String) {
        let bridge = AirliftBridge.shared
        guard bridge.airliftFeatureReady() else {
            return (false, "Enable LocalDevVPN and import a valid pairing file before resetting Phone keys.")
        }
        guard let container = await bridge.findAppContainer(bundleID: "com.apple.mobilephone", logFeature: "dialer") else {
            return (false, "Airlift could not resolve the MobilePhone container.")
        }
        let target = URL(fileURLWithPath: container, isDirectory: true)
            .appendingPathComponent("Library/Caches/TelephonyUI-10", isDirectory: true).path
        guard await bridge.removeRemotePath(target, logFeature: "dialer") else {
            return (false, "Airlift could not remove the TelephonyUI-10 cache. Check Logs.")
        }
        let stageRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("Vehicle-Dialer-Reset-\(UUID().uuidString)", isDirectory: true)
        let emptyFolder = stageRoot.appendingPathComponent("TelephonyUI-10", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: emptyFolder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: stageRoot) }
            guard await bridge.createRemoteDirectory(localURL: emptyFolder, remotePath: target) else {
                return (false, "Airlift removed the keypad cache but could not recreate the empty directory.")
            }
            clearKeypads()
            print("(kp) Airlift reset Phone keys")
            return (true, "Phone keypad cache reset via Airlift.")
        } catch {
            try? FileManager.default.removeItem(at: stageRoot)
            return (false, "Could not stage an empty TelephonyUI-10 directory: \(error.localizedDescription)")
        }
    }

    func importTheme(fromURL fileURL: URL) async -> Bool {
        lastImportError = nil
        let preferredLanguage = DialerPasscodePrefix.currentCode.lowercased()
        let preferredAppearance = UIScreen.main.traitCollection.userInterfaceStyle == .dark ? "white" : "mask"
        let parsed = await Task.detached(priority: .userInitiated) {
            Self.extractTheme(from: fileURL, preferredLanguage: preferredLanguage, preferredAppearance: preferredAppearance)
        }.value

        guard let parsed else {
            lastImportError = "No compatible TelephonyUI keypad images were found in the archive."
            print("(kp) failed to import Phone keypad theme: \(lastImportError ?? "unknown error")")
            return false
        }
        for (id, data) in parsed {
            update(id, imageData: data, originalData: data)
        }
        print("(kp) imported and saved Phone keypad theme (\(parsed.count)/12 keys)")
        return true
    }

    nonisolated private static func extractTheme(
        from fileURL: URL,
        preferredLanguage: String,
        preferredAppearance: String
    ) -> [VehicleDialerKeypadID: Data]? {
        let fileManager = FileManager.default
        let extractionRoot = fileManager.temporaryDirectory
            .appendingPathComponent("VehicleDialerTheme-\(UUID().uuidString)", isDirectory: true)

        do {
            try fileManager.createDirectory(at: extractionRoot, withIntermediateDirectories: true)
            defer { try? fileManager.removeItem(at: extractionRoot) }
            try fileManager.unzipItem(at: fileURL, to: extractionRoot)

            let extractedFiles = (fileManager.enumerator(
                at: extractionRoot,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )?.allObjects.compactMap { $0 as? URL } ?? []).filter { url in
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                    return false
                }
                return ["png", "jpg", "jpeg", "heic"].contains(url.pathExtension.lowercased())
            }
            guard !extractedFiles.isEmpty else { return nil }

            let preferred = preferredAppearance
            let alternate = preferred == "white" ? "mask" : "white"

            func filenameParts(_ url: URL) -> [String] {
                url.deletingPathExtension().lastPathComponent
                    .lowercased()
                    .split(separator: "-", omittingEmptySubsequences: true)
                    .map(String.init)
            }

            func parsedAppearance(_ url: URL) -> String? {
                let parts = filenameParts(url)
                for part in parts.dropFirst(min(2, parts.count)) {
                    if part.hasPrefix("mask") { return "mask" }
                    if part.hasPrefix("white") { return "white" }
                }
                return nil
            }

            func versionRank(_ url: URL) -> Int {
                let components = url.pathComponents.map { $0.lowercased() }
                if components.contains("telephonyui-10") { return 0 }
                if components.contains("telephonyui-9") { return 1 }
                if components.contains("telephonyui-8") { return 2 }
                return 3
            }

            func languageRank(_ url: URL) -> Int {
                let prefix = filenameParts(url).first ?? ""
                if prefix == preferredLanguage { return 0 }
                if prefix == "other" { return 1 }
                if prefix == "en" { return 2 }
                return 3
            }

            func variantRank(_ url: URL) -> Int {
                let name = url.lastPathComponent.lowercased()
                if name.contains("-bold.") { return 2 }
                if name.contains("-hi-") { return 1 }
                return 0
            }

            func sortedCandidates(for keypad: VehicleDialerKeypadID, appearance: String) -> [URL] {
                extractedFiles.filter { url in
                    let parts = filenameParts(url)
                    guard parts.count >= 3,
                          parts[1] == keypad.dialerNumber,
                          parsedAppearance(url) == appearance else {
                        return false
                    }
                    return true
                }.sorted { lhs, rhs in
                    let leftRank = (languageRank(lhs), versionRank(lhs), variantRank(lhs), lhs.path.lowercased())
                    let rightRank = (languageRank(rhs), versionRank(rhs), variantRank(rhs), rhs.path.lowercased())
                    if leftRank.0 != rightRank.0 { return leftRank.0 < rightRank.0 }
                    if leftRank.1 != rightRank.1 { return leftRank.1 < rightRank.1 }
                    if leftRank.2 != rightRank.2 { return leftRank.2 < rightRank.2 }
                    return leftRank.3 < rightRank.3
                }
            }

            var imported: [VehicleDialerKeypadID: Data] = [:]
            for keypad in VehicleDialerKeypadID.allCases {
                // Match Erosion: prefer the active appearance, and only fall back
                // to the opposite appearance when this key has no active variant.
                let preferredCandidates = sortedCandidates(for: keypad, appearance: preferred)
                let candidates = preferredCandidates.isEmpty
                    ? sortedCandidates(for: keypad, appearance: alternate)
                    : preferredCandidates

                for candidate in candidates {
                    guard let data = try? Data(contentsOf: candidate),
                          !data.isEmpty,
                          UIImage(data: data) != nil else {
                        continue
                    }
                    imported[keypad] = data
                    break
                }
            }
            return imported.isEmpty ? nil : imported
        } catch {
            return nil
        }
    }

    nonisolated private static func resolveMobilePhoneContainer() -> String {
        // Re-resolve to avoid stale paths. Worse Query is tried first and
        // Hotd0g is used silently when the inode lookup does not find the app.
        guard let resolution = VehicleContainerPathResolver.resolve(bundleID: "com.apple.mobilephone") else {
            return ""
        }
        UserDefaults.standard.set(resolution.path, forKey: "mpContainerPath")
        UserDefaults.standard.set(resolution.source.rawValue, forKey: "mpContainerPathSource")
        return resolution.path
    }

    private func resizedData(_ data: Data, size: KPSize, customWidth: Int, customHeight: Int) -> Data {
        switch size {
        case .defSize:
            return KeypadManager.shared.resizeAndRet(withData: data, isDefault: true)
        case .custom:
            guard let image = UIImage(data: data) else { return data }
            let width = customWidth > 0 ? customWidth : Int(image.size.width)
            let height = customHeight > 0 ? customHeight : Int(image.size.height)
            return KeypadManager.shared.resizeAndRet(withData: data, customSize: CGSize(width: width, height: height))
        default:
            return KeypadManager.shared.resizeAndRet(withData: data, newSize: size.float)
        }
    }
}

/// The icon-drawing transition and native key artwork presentation used by Erosion's Dialer Themer.
struct VehicleKeypadArtworkImage: View {
    let image: UIImage

    var body: some View {
        let divisor: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 2.1 : 3.0
        Image(uiImage: image)
            .resizable()
            .frame(width: image.size.width / divisor, height: image.size.height / divisor)
            .background {
                Circle()
                    .fill(Color.clear)
                    .glassEffect(.clear, in: .circle)
                    .frame(width: 78, height: 78)
            }
    }
}
