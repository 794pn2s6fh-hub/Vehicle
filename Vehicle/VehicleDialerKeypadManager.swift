import SwiftUI
import Combine
import Foundation
import UIKit
import ZIPFoundation

// Phone keypad IDs and artwork filenames match the TelephonyUI cache format.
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

    func fileNames(forPrefix prefix: String) -> [String] {
        let suffixes = ["--mask.png", "--white.png", "-hi-mask.png", "-hi-white.png", "--white-bold.png", "--mask-bold.png"]
        return suffixes.map { prefix + assetKey + $0 }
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

    func preferredFileName(for appearance: UIUserInterfaceStyle, prefix: String) -> String {
        let names = fileNames(forPrefix: prefix)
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

    func fetchCurrentKeys(prefix: String, size: KPSize, customWidth: Int = 0, customHeight: Int = 0) async -> (Bool, String) {
        let assetPrefix = DialerPasscodePrefix.assetPrefix(fromSettings: prefix)
        guard !assetPrefix.isEmpty else {
            return (false, "Enter a prefix before fetching the current Phone keys.")
        }

        let appearance = UIScreen.main.traitCollection.userInterfaceStyle
        let result = await Task.detached(priority: .userInitiated) { () -> (Bool, String, [VehicleDialerKeypadID: Data]) in
            guard let container = VehicleContainerAccess.resolveContainer(
                bundleID: "com.apple.mobilephone",
                defaultsKey: "mpContainerPath"
            ) else {
                return (false, "Could not resolve the MobilePhone container. Use Dialer Hash → Fetch first.", [:])
            }

            let target = URL(fileURLWithPath: container, isDirectory: true)
                .appendingPathComponent("Library/Caches/TelephonyUI-10", isDirectory: true)
            var loaded: [VehicleDialerKeypadID: Data] = [:]
            for id in VehicleDialerKeypadID.allCases {
                let fileURL = target.appendingPathComponent(
                    id.preferredFileName(for: appearance, prefix: assetPrefix)
                )
                if let data = try? Data(contentsOf: fileURL), !data.isEmpty {
                    loaded[id] = data
                }
            }

            guard !loaded.isEmpty else {
                return (false, "No current TelephonyUI-10 keypad artwork was found for the \(assetPrefix)- prefix.", [:])
            }
            return (true, container, loaded)
        }.value

        guard result.0 else { return (false, result.1) }
        for (id, data) in result.2 {
            let processed = resizedData(data, size: size, customWidth: customWidth, customHeight: customHeight)
            update(id, imageData: processed, originalData: data)
        }
        print("(kp) fetched and saved current Phone keys (\(result.2.count)/12)")
        return (true, "Loaded \(result.2.count)/12 current Phone keypad assets for the \(assetPrefix)- prefix.")
    }

    func applyKeypadItems(prefix: String) async -> (Bool, String) {
        let assetPrefix = DialerPasscodePrefix.assetPrefix(fromSettings: prefix)
        guard !assetPrefix.isEmpty else {
            return (false, "Enter a prefix before applying Phone keys.")
        }

        let stagedItems = items
        let result = await Task.detached(priority: .userInitiated) { () -> (Bool, String) in
            guard let container = VehicleContainerAccess.resolveContainer(
                bundleID: "com.apple.mobilephone",
                defaultsKey: "mpContainerPath"
            ) else {
                return (false, "Could not resolve the MobilePhone container. Use Dialer Hash → Fetch first.")
            }

            let target = URL(fileURLWithPath: container, isDirectory: true)
                .appendingPathComponent("Library/Caches/TelephonyUI-10", isDirectory: true)
            var failed = 0
            var written = 0

            for item in stagedItems where !item.imageData.isEmpty {
                for fileName in item.keypadID.fileNames(forPrefix: assetPrefix) {
                    do {
                        try item.imageData.write(to: target.appendingPathComponent(fileName), options: .atomic)
                        written += 1
                    } catch {
                        failed += 1
                    }
                }
            }

            guard written > 0 else {
                return (false, "No keypad artwork is selected. Import or choose images first.")
            }
            guard failed == 0 else {
                return (false, "Failed to write \(failed) keypad asset file(s) for the \(assetPrefix)- prefix.")
            }
            return (true, "Wrote \(written) TelephonyUI keypad assets for the \(assetPrefix)- prefix.")
        }.value

        if result.0 {
            print("(kp) applied custom Phone keys")
        } else {
            print("(kp) failed to apply Phone keys: \(result.1)")
        }
        return result
    }

    func resetKeypadItems(prefix: String) async -> (Bool, String) {
        let assetPrefix = DialerPasscodePrefix.assetPrefix(fromSettings: prefix)
        guard !assetPrefix.isEmpty else {
            return (false, "Enter a prefix before resetting Phone keys.")
        }

        let namesToRemove = Set(VehicleDialerKeypadID.allCases.flatMap { $0.fileNames(forPrefix: assetPrefix) })
        let result = await Task.detached(priority: .userInitiated) { () -> (Bool, String) in
            guard let container = VehicleContainerAccess.resolveContainer(
                bundleID: "com.apple.mobilephone",
                defaultsKey: "mpContainerPath"
            ) else {
                return (false, "Could not resolve the MobilePhone container. Use Dialer Hash → Fetch first.")
            }

            let target = URL(fileURLWithPath: container, isDirectory: true)
                .appendingPathComponent("Library/Caches/TelephonyUI-10", isDirectory: true)
            guard FileManager.default.fileExists(atPath: target.path) else {
                return (true, "No Phone keypad cache exists for the \(assetPrefix)- prefix.")
            }

            do {
                let files = try FileManager.default.contentsOfDirectory(
                    at: target,
                    includingPropertiesForKeys: []
                )
                var removed = 0
                for fileURL in files where namesToRemove.contains(fileURL.lastPathComponent) {
                    try FileManager.default.removeItem(at: fileURL)
                    removed += 1
                }
                return (true, "Reset \(removed) Phone keypad asset file(s) for the \(assetPrefix)- prefix.")
            } catch {
                return (false, error.localizedDescription)
            }
        }.value

        if result.0 {
            clearKeypads()
            print("(kp) reset Phone keys")
        } else {
            print("(kp) failed to reset Phone keys: \(result.1)")
        }
        return result
    }

    func importTheme(fromURL fileURL: URL, prefix: String) async -> Bool {
        lastImportError = nil
        let preferredLanguage = DialerPasscodePrefix.assetPrefix(fromSettings: prefix)
        guard !preferredLanguage.isEmpty else {
            lastImportError = "Enter a prefix before importing Phone keypad artwork."
            return false
        }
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
                          parts[0] == preferredLanguage,
                          parts[1] == keypad.dialerNumber,
                          parsedAppearance(url) == appearance else {
                        return false
                    }
                    return true
                }.sorted { lhs, rhs in
                    let leftRank = (versionRank(lhs), variantRank(lhs), lhs.path.lowercased())
                    let rightRank = (versionRank(rhs), variantRank(rhs), rhs.path.lowercased())
                    if leftRank.0 != rightRank.0 { return leftRank.0 < rightRank.0 }
                    if leftRank.1 != rightRank.1 { return leftRank.1 < rightRank.1 }
                    return leftRank.2 < rightRank.2
                }
            }

            var imported: [VehicleDialerKeypadID: Data] = [:]
            for keypad in VehicleDialerKeypadID.allCases {
                // Prefer the active appearance, and only fall back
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

/// The icon-drawing transition and native key artwork presentation used by Dialer Themer.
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
