import Foundation
import Darwin
import UIKit
import CoreGraphics
import CryptoKit
import Combine
import ZIPFoundation

nonisolated private struct VehicleCardsHotd0gScan: Sendable {
    let cardIDs: [String]
    let artworks: [String: Data]
    let metadata: [String: VehicleCardMetadata]
    let rootDirectory: String
}

nonisolated private struct VehicleCardMetadata: Codable, Sendable {
    let organization: String
    let title: String
    let network: String
    let passType: String
}

nonisolated struct VehicleCardsBackupSummary: Identifiable, Sendable {
    let id: String
    let cardID: String
    let cardName: String
    let createdAt: Date
    let fileCount: Int
    let direction: String
}

nonisolated private struct VehicleCardsBackupManifest: Codable, Sendable {
    nonisolated struct Entry: Codable, Sendable {
        let kind: String
        let target: String
        let existed: Bool
        let storage: String?
    }

    let id: String
    let cardID: String
    let cardName: String
    let createdAt: TimeInterval
    let direction: String
    let entries: [Entry]
}

nonisolated private struct VehicleCardsSkinFile: Sendable {
    let name: String
    let data: Data
}

nonisolated private enum VehicleCardsArtworkKind: Sendable {
    case png(CGSize)
    case pdf
}

nonisolated private struct VehicleCardsApplyResult: Sendable {
    let written: Int
    let preview: Data
    let artworkHash: String
}

@MainActor
final class CardsOverwriteManager: ObservableObject {
    static let shared = CardsOverwriteManager()

    private static let savedCardIDsKey = "vehicle.cardsOverwrite.cardIDs"
    private static let savedActiveCardIDKey = "vehicle.cardsOverwrite.activeCardID"
    private static let savedCardsRootKey = "vehicle.cardsOverwrite.cardsRoot"

    @Published private(set) var cardIDs: [String] = [] {
        didSet { UserDefaults.standard.set(cardIDs, forKey: Self.savedCardIDsKey) }
    }
    @Published private(set) var currentArtworkByCardID: [String: Data] = [:]
    @Published private(set) var editedArtworkByCardID: [String: Data] = [:]
    private var cardMetadataByCardID: [String: VehicleCardMetadata] = [:]
    @Published private(set) var activeCardID: String? {
        didSet {
            if let activeCardID {
                UserDefaults.standard.set(activeCardID, forKey: Self.savedActiveCardIDKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.savedActiveCardIDKey)
            }
        }
    }
    @Published private(set) var isReadingCards = false
    @Published private(set) var isApplying = false
    @Published private(set) var lastApplySucceeded: Bool?

    private var didCompleteSuccessfulScan = false
    private var scanRequestedAfterCurrent = false
    private var cardsRootDirectory: String?

    private init() {
        let defaults = UserDefaults.standard
        let savedIDs = defaults.stringArray(forKey: Self.savedCardIDsKey) ?? []
        cardIDs = savedIDs
        cardsRootDirectory = defaults.string(forKey: Self.savedCardsRootKey)

        var current: [String: Data] = [:]
        var edited: [String: Data] = [:]
        for cardID in savedIDs {
            if let data = Self.readArtworkCache(cardID: cardID, kind: .current), UIImage(data: data) != nil {
                current[cardID] = data
            }
            if let data = Self.readArtworkCache(cardID: cardID, kind: .edited), UIImage(data: data) != nil {
                edited[cardID] = data
            }
        }
        currentArtworkByCardID = current
        editedArtworkByCardID = edited

        if let savedActive = defaults.string(forKey: Self.savedActiveCardIDKey), savedIDs.contains(savedActive) {
            activeCardID = savedActive
        } else {
            activeCardID = savedIDs.first
        }
    }

    var canApply: Bool {
        !isApplying
            && !isReadingCards
            && !editedArtworkByCardID.filter { cardIDs.contains($0.key) }.isEmpty
    }

    func displayedArtworkData(for cardID: String) -> Data? {
        editedArtworkByCardID[cardID] ?? currentArtworkByCardID[cardID]
    }

    func selectCard(_ cardID: String) {
        guard cardIDs.contains(cardID) else { return }
        activeCardID = cardID
    }

    /// Explicit card identity avoids an import landing on a different selection
    /// if SwiftUI changes the active row while PHPicker is still loading data.
    func setImageData(_ data: Data, for cardID: String? = nil) {
        guard let targetID = cardID ?? activeCardID, cardIDs.contains(targetID) else {
            appendLog("Image import ignored: no active Wallet card was selected")
            return
        }
        guard let image = UIImage(data: data), let normalizedData = Self.normalizedPNGData(from: image) else {
            appendLog("Image import failed: the selected image could not be decoded or rendered")
            return
        }
        editedArtworkByCardID[targetID] = normalizedData
        Self.writeArtworkCache(normalizedData, cardID: targetID, kind: .edited)
        appendLog("Loaded replacement artwork for \(targetID)")
    }

    /// Removes this card's cached artwork and edits from Vehicle only.
    /// The actual Wallet pass on the device is never deleted or modified.
    func clearCardData(for cardID: String) {
        guard cardIDs.contains(cardID) else { return }
        try? FileManager.default.removeItem(at: Self.cacheFileURL(cardID: cardID, kind: .current))
        try? FileManager.default.removeItem(at: Self.cacheFileURL(cardID: cardID, kind: .edited))
        currentArtworkByCardID.removeValue(forKey: cardID)
        editedArtworkByCardID.removeValue(forKey: cardID)
        cardIDs.removeAll { $0 == cardID }
        cardMetadataByCardID.removeValue(forKey: cardID)
        if activeCardID == cardID { activeCardID = cardIDs.first }
    }

    /// Performs a Wallet pass discovery only when explicitly requested by the
    /// Cards toolbar. `force` bypasses the successful-scan guard for later taps.
    func scanCardsAndLoadArtworks(force: Bool = false) {
        guard !isApplying else { return }
        if isReadingCards {
            if force {
                scanRequestedAfterCurrent = true
                appendLog("A manual Wallet scan was queued behind the current scan")
            }
            return
        }
        guard force || !didCompleteSuccessfulScan else { return }
        isReadingCards = true
        appendLog("Started manual Wallet card scan using Hotd0g")

        Task.detached(priority: .utility) { [weak self] in
            hd_set_log_suppressed(true)
            let result: Result<VehicleCardsHotd0gScan, NSError>
            do {
                result = .success(try Self.scanCardsWithHotd0g())
            } catch {
                result = .failure(error as NSError)
            }
            hd_set_log_suppressed(false)
            await self?.finishCardScan(result)
        }
    }

    private func finishCardScan(_ result: Result<VehicleCardsHotd0gScan, NSError>) {
        isReadingCards = false
        guard case .success(let scan) = result else {
            if case .failure(let error) = result {
                appendLog("Wallet card scan failed: \(error.localizedDescription)")
            }
            // Keep cached cards visible on transient Hotd0g/XPC failures. The
            // next manual scan can retry because success was not set.
            if scanRequestedAfterCurrent {
                scanRequestedAfterCurrent = false
                scanCardsAndLoadArtworks(force: true)
            }
            return
        }

        let previousCardIDs = Set(cardIDs)
        let sortedIDs = scan.cardIDs.sorted()
        let newlyAppearedCards = sortedIDs.contains { !previousCardIDs.contains($0) }
        appendLog("Wallet card scan completed: found \(sortedIDs.count) card(s)")
        didCompleteSuccessfulScan = true
        cardsRootDirectory = scan.rootDirectory
        UserDefaults.standard.set(scan.rootDirectory, forKey: Self.savedCardsRootKey)
        cardIDs = sortedIDs
        cardMetadataByCardID = scan.metadata

        var mergedCurrent = currentArtworkByCardID.filter { sortedIDs.contains($0.key) }
        for (cardID, data) in scan.artworks {
            mergedCurrent[cardID] = data
            Self.writeArtworkCache(data, cardID: cardID, kind: .current, logErrors: false)
        }
        currentArtworkByCardID = mergedCurrent
        editedArtworkByCardID = editedArtworkByCardID.filter { sortedIDs.contains($0.key) }

        if sortedIDs.isEmpty {
            currentArtworkByCardID = [:]
            editedArtworkByCardID = [:]
            activeCardID = nil
        } else if let activeCardID, sortedIDs.contains(activeCardID) {
            self.activeCardID = activeCardID
        } else {
            activeCardID = sortedIDs.first
        }

        // Give a subtle confirmation when new Wallet cards become available,
        // even if the user has already navigated away from the Cards screen.
        if newlyAppearedCards { VehicleHaptics.soft() }

        // A successful in-flight scan already satisfies a queued forced request.
        scanRequestedAfterCurrent = false
    }

    func applySelectedCards() {
        let targets: [(cardID: String, imageData: Data)] = cardIDs.compactMap { cardID in
            guard let data = editedArtworkByCardID[cardID] else { return nil }
            return (cardID, data)
        }
        guard canApply, !targets.isEmpty else { return }
        guard let rootDirectory = cardsRootDirectory, !rootDirectory.isEmpty else {
            lastApplySucceeded = false
            appendLog("Apply stopped: the Wallet Cards directory has not been resolved yet")
            return
        }

        isApplying = true
        lastApplySucceeded = nil
        appendLog("Applying artwork to \(targets.count) card(s) with Facet-style file planning and Hotd0g I/O")

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var successCount = 0
            var failureCount = 0

            for (index, target) in targets.enumerated() {
                do {
                    let result = try Self.applyArtwork(
                        target.imageData,
                        cardID: target.cardID,
                        cardsRoot: rootDirectory
                    )
                    successCount += 1
                    Task { @MainActor in
                        self?.currentArtworkByCardID[target.cardID] = result.preview
                        Self.writeArtworkCache(result.preview, cardID: target.cardID, kind: .current)
                        self?.appendLog("[\(index + 1)/\(targets.count)] Wrote and verified \(result.written) existing artwork file(s) for \(target.cardID), sha256=\(result.artworkHash.prefix(12))…")
                    }
                } catch {
                    failureCount += 1
                    let detail = error.localizedDescription
                    Task { @MainActor in
                        self?.appendLog("[\(index + 1)/\(targets.count)] Apply failed for \(target.cardID): \(detail)")
                    }
                }
            }

            let succeeded = !targets.isEmpty && successCount == targets.count
            Task { @MainActor in
                self?.appendLog("Finished: \(successCount)/\(targets.count) card(s) written; \(failureCount) failed")
                self?.lastApplySucceeded = succeeded
                self?.isApplying = false
            }
        }
    }

    func backupHistory(for cardID: String) -> [VehicleCardsBackupSummary] {
        Self.loadBackupSummaries().filter { $0.cardID == cardID }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// Kept available as the non-UI restore mechanism used by Facet. The current
    /// card editor layout remains untouched and does not add backup controls.
    func restoreBackup(_ backupID: String) async throws -> Int {
        guard let rootDirectory = cardsRootDirectory, !rootDirectory.isEmpty else {
            throw NSError(domain: "VehicleCards", code: 20, userInfo: [NSLocalizedDescriptionKey: "Wallet Cards directory is not available."])
        }
        let restored = try await Task.detached(priority: .userInitiated) {
            try Self.restoreBackup(backupID, cardsRoot: rootDirectory)
        }.value
        appendLog("Restored \(restored) file(s) from backup \(backupID)")
        return restored
    }

    func deleteBackup(_ backupID: String) {
        try? FileManager.default.removeItem(at: Self.backupsDirectory().appendingPathComponent(backupID, isDirectory: true))
    }

    private func appendLog(_ message: String) {
        AirliftBridge.shared.appendFeatureLog("cards", message)
    }

    nonisolated private enum ArtworkCacheKind: String, Sendable {
        case current
        case edited
    }

    private nonisolated static func cacheDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Vehicle/CardsOverwrite", isDirectory: true)
    }

    private nonisolated static func cacheFileURL(cardID: String, kind: ArtworkCacheKind) -> URL {
        let key = Data(cardID.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        return cacheDirectory().appendingPathComponent("\(key).\(kind.rawValue).pngdata")
    }

    private nonisolated static func readArtworkCache(cardID: String, kind: ArtworkCacheKind) -> Data? {
        try? Data(contentsOf: cacheFileURL(cardID: cardID, kind: kind))
    }

    private nonisolated static func writeArtworkCache(
        _ data: Data,
        cardID: String,
        kind: ArtworkCacheKind,
        logErrors: Bool = true
    ) {
        let directory = cacheDirectory()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: cacheFileURL(cardID: cardID, kind: kind), options: .atomic)
        } catch {
            if logErrors { print("(cards) failed to cache artwork: \(error.localizedDescription)") }
        }
    }

    private nonisolated static func scanCardsWithHotd0g() throws -> VehicleCardsHotd0gScan {
        let fileManager = FileManager.default
        let candidates = [
            "/private/var/mobile/Library/Passes/Cards",
            "/private/var/mobile/Library/Passes"
        ]
        var cardsRoot: String?
        var lastError: Error?

        for candidate in candidates {
            let grant = dictionary(hd_grant_path(candidate))
            guard grant["ok"] as? Bool == true else {
                lastError = NSError(
                    domain: "VehicleCards",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: grant["detail"] as? String ?? grant["error"] as? String ?? "Hotd0g grant failed"]
                )
                continue
            }

            var root = candidate
            if candidate.hasSuffix("/Passes"), fileManager.fileExists(atPath: candidate + "/Cards") {
                root = candidate + "/Cards"
            }
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: root, isDirectory: &isDirectory), isDirectory.boolValue {
                cardsRoot = root
                break
            }
        }

        guard let root = cardsRoot else {
            throw lastError ?? NSError(
                domain: "VehicleCards",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "The Wallet Cards directory could not be opened."]
            )
        }

        let packageNames: [String]
        do {
            packageNames = try fileManager.contentsOfDirectory(atPath: root)
        } catch {
            throw NSError(domain: "VehicleCards", code: 3, userInfo: [NSLocalizedDescriptionKey: error.localizedDescription])
        }

        // Same priority and exact filename list as Facet's CardStore.readFirstArt().
        let artworkNames = [
            "cardBackgroundCombined@3x.png",
            "cardBackgroundCombined@2x.png",
            "cardBackgroundCombined.png",
            "cardBackgroundCombined.pdf",
            "strip@3x.png",
            "strip@2x.png",
            "strip.png",
            "strip.pdf",
            "background@3x.png",
            "background@2x.png",
            "background.png",
            "background.pdf",
            "diffuse@3x.png",
            "diffuse@2x.png",
            "diffuse.png"
        ]

        var ids: [String] = []
        var artworks: [String: Data] = [:]
        var metadata: [String: VehicleCardMetadata] = [:]

        for name in packageNames.sorted() where name.hasSuffix(".pkpass") {
            let cardID = String(name.dropLast(".pkpass".count))
            let passDirectory = root + "/" + name
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: passDirectory, isDirectory: &isDirectory), isDirectory.boolValue else {
                continue
            }
            ids.append(cardID)
            metadata[cardID] = readPassJSON(passDirectory, fileManager: fileManager)

            // Continue to the next artwork candidate when a non-empty file exists
            // but is not decodable. This fixes cards with an invalid first variant.
            for artworkName in artworkNames {
                let path = passDirectory + "/" + artworkName
                guard let data = fileManager.contents(atPath: path), !data.isEmpty,
                      let image = imageFromArt(data),
                      let thumbnail = thumbnailData(from: image) else { continue }
                artworks[cardID] = thumbnail
                break
            }
        }

        // Like Facet, an accessible but empty Cards folder is a successful scan.
        return VehicleCardsHotd0gScan(
            cardIDs: ids,
            artworks: artworks,
            metadata: metadata,
            rootDirectory: root
        )
    }

    private nonisolated static func readPassJSON(
        _ directory: String,
        fileManager: FileManager
    ) -> VehicleCardMetadata {
        guard let data = fileManager.contents(atPath: directory + "/pass.json"),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return VehicleCardMetadata(organization: "", title: "", network: "", passType: "")
        }
        let organization = object["organizationName"] as? String ?? ""
        let logo = object["logoText"] as? String ?? ""
        let description = object["description"] as? String ?? ""
        let passType = object["passTypeIdentifier"] as? String ?? ""
        var network = (object["paymentInformation"] as? [String: Any])?["network"] as? String ?? ""
        if network.isEmpty {
            network = (object["nfc"] as? [String: Any])?["message"] as? String ?? ""
        }
        let title = !logo.isEmpty ? logo : (!description.isEmpty ? description : organization)
        return VehicleCardMetadata(organization: organization, title: title, network: network, passType: passType)
    }

    private nonisolated static func imageFromArt(_ data: Data) -> UIImage? {
        if let image = UIImage(data: data) { return image }
        guard let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider),
              let page = document.page(at: 1) else { return nil }
        let rect = page.getBoxRect(.mediaBox)
        guard rect.width > 0, rect.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { renderer in
            let context = renderer.cgContext
            context.translateBy(x: 0, y: rect.height)
            context.scaleBy(x: 1, y: -1)
            context.drawPDFPage(page)
        }
    }

    private nonisolated static func thumbnailData(from image: UIImage, maxDimension: CGFloat = 480) -> Data? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(1, maxDimension / max(image.size.width, image.size.height))
        let target = CGSize(width: max(1, floor(image.size.width * scale)), height: max(1, floor(image.size.height * scale)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }.pngData()
    }

    private nonisolated static func normalizedPNGData(from image: UIImage, maxDimension: CGFloat = 2560) -> Data? {
        let imageSize = image.size
        guard imageSize.width > 0, imageSize.height > 0 else { return nil }
        let longest = max(imageSize.width, imageSize.height)
        let scale = min(1, maxDimension / longest)
        let target = CGSize(
            width: max(1, floor(imageSize.width * scale)),
            height: max(1, floor(imageSize.height * scale))
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            // Drawing through UIKit also bakes the source image orientation into pixels.
            image.draw(in: CGRect(origin: .zero, size: target))
        }.pngData()
    }

    private nonisolated static func artKind(for name: String) -> VehicleCardsArtworkKind? {
        let lower = name.lowercased()
        guard lower.hasSuffix(".png") || lower.hasSuffix(".pdf") else { return nil }
        let stems = ["cardbackgroundcombined", "background", "diffuse", "strip"]
        guard stems.contains(where: { lower.hasPrefix($0) }) else { return nil }
        if lower.hasSuffix(".pdf") { return .pdf }
        if lower.contains("@3x") { return .png(CGSize(width: 1536, height: 969)) }
        if lower.contains("@2x") { return .png(CGSize(width: 1024, height: 646)) }
        return .png(CGSize(width: 512, height: 323))
    }

    /// Recreates exactly the set of artwork files already present in this pass.
    /// In particular, PDF-only cards stay PDF-only instead of receiving unrelated PNGs.
    private nonisolated static func artPlan(
        in directory: String,
        image: UIImage,
        fileManager: FileManager
    ) -> [VehicleCardsSkinFile] {
        let names = (try? fileManager.contentsOfDirectory(atPath: directory)) ?? []
        var output: [VehicleCardsSkinFile] = []
        for name in names.sorted() {
            guard let kind = artKind(for: name) else { continue }
            switch kind {
            case .png(let size):
                if let data = pngData(from: image, size: size) {
                    output.append(VehicleCardsSkinFile(name: name, data: data))
                }
            case .pdf:
                output.append(VehicleCardsSkinFile(name: name, data: pdfData(from: image)))
            }
        }
        return output
    }

    /// Facet's aspect-fill renderer: preserve aspect ratio, crop to the artwork
    /// dimensions, and emit opaque PNG data.
    private nonisolated static func pngData(from image: UIImage, size: CGSize) -> Data? {
        guard image.size.width > 0, image.size.height > 0, size.width > 0, size.height > 0 else { return nil }
        let scale = max(size.width / image.size.width, size.height / image.size.height)
        let scaled = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let origin = CGPoint(x: (size.width - scaled.width) / 2, y: (size.height - scaled.height) / 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: origin, size: scaled))
        }.pngData()
    }

    private nonisolated static func pdfData(from image: UIImage, size: CGSize = CGSize(width: 1536, height: 969)) -> Data {
        let bounds = CGRect(origin: .zero, size: size)
        return UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            image.draw(in: bounds)
        }
    }

    private nonisolated static func applyArtwork(
        _ sourceData: Data,
        cardID: String,
        cardsRoot: String
    ) throws -> VehicleCardsApplyResult {
        guard !cardID.isEmpty, !cardID.contains("/"), !cardID.contains("..") else {
            throw cardError(10, "Invalid Wallet card identifier.")
        }
        let rootGrant = dictionary(hd_grant_path(cardsRoot))
        guard rootGrant["ok"] as? Bool == true else {
            throw cardError(11, rootGrant["detail"] as? String ?? rootGrant["error"] as? String ?? "Hotd0g could not grant the Cards directory.")
        }

        let fileManager = FileManager.default
        let passDirectory = cardsRoot + "/" + cardID + ".pkpass"
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: passDirectory, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw cardError(12, "The selected Wallet pass no longer exists.")
        }
        guard let sourceImage = UIImage(data: sourceData),
              let normalizedData = normalizedPNGData(from: sourceImage),
              let normalizedImage = UIImage(data: normalizedData) else {
            throw cardError(13, "The imported image could not be decoded.")
        }

        let skins = artPlan(in: passDirectory, image: normalizedImage, fileManager: fileManager)
        guard !skins.isEmpty else {
            throw cardError(14, "This card has no supported card-face artwork file to replace.")
        }

        let backupID = "\(cardID)-\(backupTimestamp())-\(UUID().uuidString)"
        let backupDirectory = backupsDirectory().appendingPathComponent(backupID, isDirectory: true)
        let filesDirectory = backupDirectory.appendingPathComponent("files", isDirectory: true)
        try fileManager.createDirectory(at: filesDirectory, withIntermediateDirectories: true)
        var entries: [VehicleCardsBackupManifest.Entry] = []
        var manifestPublished = false
        defer {
            if !manifestPublished { try? fileManager.removeItem(at: backupDirectory) }
        }

        // Backup all artwork leaves before the first write.
        for skin in skins.sorted(by: { $0.name < $1.name }) {
            let target = passDirectory + "/" + skin.name
            guard let original = fileManager.contents(atPath: target), !original.isEmpty else {
                throw cardError(15, "Could not read the original artwork file \(skin.name) for backup.")
            }
            let storedName = "skin__" + skin.name
            try original.write(to: filesDirectory.appendingPathComponent(storedName), options: .atomic)
            entries.append(.init(kind: "skin", target: skin.name, existed: true, storage: storedName))
        }

        // Match Facet's cache list and backup semantics: inspect only existing
        // cache directories, and preserve each old leaf before invalidating it.
        var cacheTargets: [String] = []
        for suffix in [".cache", ".pkcache"] {
            let cacheDirectory = cardsRoot + "/" + cardID + suffix
            var cacheIsDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: cacheDirectory, isDirectory: &cacheIsDirectory), cacheIsDirectory.boolValue else {
                continue
            }
            for leaf in ["FrontFace", "Preview", "PlaceHolder"] {
                let target = cacheDirectory + "/" + leaf
                let existed = fileManager.fileExists(atPath: target)
                var storage: String?
                if existed {
                    let values = try URL(fileURLWithPath: target).resourceValues(forKeys: [.isRegularFileKey])
                    guard values.isRegularFile == true,
                          let original = fileManager.contents(atPath: target) else {
                        throw cardError(16, "Wallet cache entry is not a readable regular file: \(leaf)")
                    }
                    storage = "cache__\(suffix)__\(leaf)"
                    try original.write(to: filesDirectory.appendingPathComponent(storage!), options: .atomic)
                }
                entries.append(.init(kind: "cache", target: "\(suffix)|\(leaf)", existed: existed, storage: storage))
                cacheTargets.append(target)
            }
        }

        let manifest = VehicleCardsBackupManifest(
            id: backupID,
            cardID: cardID,
            cardName: cardID,
            createdAt: Date().timeIntervalSince1970,
            direction: "flash",
            entries: entries
        )
        let manifestData = try JSONEncoder().encode(manifest)
        try manifestData.write(to: backupDirectory.appendingPathComponent("manifest.json"), options: .atomic)
        manifestPublished = true

        // Write only the files that exist in this particular pass.
        var written = 0
        for skin in skins.sorted(by: { $0.name < $1.name }) {
            let target = passDirectory + "/" + skin.name
            let result = writeHotd0gFile(path: target, data: skin.data)
            guard result.ok else {
                throw cardError(17, "Could not write \(skin.name): \(result.message)")
            }
            written += 1
        }

        // Wallet caches are invalidated only after a durable backup exists.
        let corrupted = Data("corrupted".utf8)
        for target in cacheTargets {
            let result = writeHotd0gFile(path: target, data: corrupted)
            guard result.ok else {
                throw cardError(18, "Artwork was written, but Wallet cache invalidation failed at \(URL(fileURLWithPath: target).lastPathComponent): \(result.message)")
            }
        }

        // Facet-style read-back verification: do not report success until every
        // card-face file contains the exact bytes that were requested.
        for skin in skins {
            guard let actual = fileManager.contents(atPath: passDirectory + "/" + skin.name), actual == skin.data else {
                throw cardError(19, "Read-back verification failed for \(skin.name).")
            }
        }

        let preferred = skins.first(where: { $0.name == "cardBackgroundCombined@3x.png" })
            ?? skins.first(where: { $0.name == "cardBackgroundCombined@2x.png" })
            ?? skins.first(where: { $0.name == "cardBackgroundCombined.pdf" })
            ?? skins.first
        let preview = thumbnailData(from: normalizedImage) ?? preferred?.data ?? normalizedData
        let hash = digest(preferred?.data ?? normalizedData)
        saveAppliedTimestamp(cardID: cardID, timestamp: Date().timeIntervalSince1970)
        pruneBackups(cardID: cardID, keep: 8)

        return VehicleCardsApplyResult(written: written, preview: preview, artworkHash: hash)
    }

    private nonisolated static func restoreBackup(_ backupID: String, cardsRoot: String) throws -> Int {
        let fileManager = FileManager.default
        let backupDirectory = backupsDirectory().appendingPathComponent(backupID, isDirectory: true)
        let manifestURL = backupDirectory.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(VehicleCardsBackupManifest.self, from: data),
              manifest.id == backupID,
              !manifest.cardID.isEmpty,
              !manifest.cardID.contains("/"),
              !manifest.cardID.contains(".."),
              manifest.entries.contains(where: { $0.kind == "skin" }) else {
            throw cardError(30, "The selected Wallet backup manifest is invalid or unreadable.")
        }
        let grant = dictionary(hd_grant_path(cardsRoot))
        guard grant["ok"] as? Bool == true else {
            throw cardError(31, grant["detail"] as? String ?? grant["error"] as? String ?? "Hotd0g could not grant the Cards directory.")
        }

        let passDirectory = cardsRoot + "/" + manifest.cardID + ".pkpass"
        guard fileManager.fileExists(atPath: passDirectory) else {
            throw cardError(32, "The Wallet pass for this backup no longer exists.")
        }

        var operations: [(target: String, original: Data?)] = []
        for entry in manifest.entries {
            let target: String
            if entry.kind == "skin", !entry.target.contains("/"), artKind(for: entry.target) != nil {
                target = passDirectory + "/" + entry.target
            } else if entry.kind == "cache" {
                let parts = entry.target.components(separatedBy: "|")
                guard parts.count == 2,
                      [".cache", ".pkcache"].contains(parts[0]),
                      ["FrontFace", "Preview", "PlaceHolder"].contains(parts[1]) else {
                    throw cardError(33, "The Wallet cache backup manifest is invalid.")
                }
                let cacheDirectory = cardsRoot + "/" + manifest.cardID + parts[0]
                guard fileManager.fileExists(atPath: cacheDirectory) else { continue }
                target = cacheDirectory + "/" + parts[1]
            } else {
                throw cardError(34, "The Wallet backup contains an unsupported entry.")
            }

            if entry.existed {
                guard let storage = entry.storage, !storage.contains("/"),
                      let original = try? Data(contentsOf: backupDirectory.appendingPathComponent("files/" + storage)),
                      entry.kind != "skin" || !original.isEmpty else {
                    throw cardError(35, "A required original Wallet file is missing from the backup.")
                }
                operations.append((target, original))
            } else {
                operations.append((target, nil))
            }
        }

        var restored = 0
        for operation in operations {
            if let original = operation.original {
                let result = writeHotd0gFile(path: operation.target, data: original)
                guard result.ok,
                      fileManager.contents(atPath: operation.target) == original else {
                    throw cardError(36, "Could not restore and verify \(URL(fileURLWithPath: operation.target).lastPathComponent).")
                }
                restored += 1
            } else if fileManager.fileExists(atPath: operation.target) {
                let result = dictionary(hd_remove(operation.target))
                guard result["ok"] as? Bool == true else {
                    throw cardError(37, "Could not remove a file that was absent before the original apply.")
                }
            }
        }
        removeAppliedTimestamp(cardID: manifest.cardID)
        return restored
    }

    private nonisolated static func writeHotd0gFile(path: String, data: Data) -> (ok: Bool, message: String) {
        let result = dictionary(hd_write_file(path, data))
        if result["ok"] as? Bool == true { return (true, "") }

        let stage = result["stage"] as? String ?? "unknown"
        let detail = result["detail"] as? String ?? result["error"] as? String ?? "unknown Hotd0g write error"
        let code = (result["errnoValue"] as? NSNumber)?.int32Value
        if stage == "open", code == ENOENT {
            let create = dictionary(hd_create_file_exclusive(path, data))
            if create["ok"] as? Bool == true { return (true, "") }
            return (false, "\(create["stage"] as? String ?? "create"): \(create["detail"] as? String ?? create["error"] as? String ?? "unknown create error")")
        }
        let grantStage = result["grantStage"] as? String
        if stage == "grant", let grantStage, !grantStage.isEmpty {
            return (false, "grant/\(grantStage): \(detail)")
        }
        return (false, "\(stage): \(detail)")
    }

    private nonisolated static func dictionary(_ value: Any?) -> [String: Any] {
        if let dictionary = value as? [String: Any] { return dictionary }
        if let dictionary = value as? NSDictionary {
            var output: [String: Any] = [:]
            for (key, item) in dictionary {
                if let key = key as? String { output[key] = item }
            }
            return output
        }
        return [:]
    }

    private nonisolated static func backupsDirectory() -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return documents
            .appendingPathComponent("Vehicle", isDirectory: true)
            .appendingPathComponent("CardsOverwrite", isDirectory: true)
            .appendingPathComponent("Backups", isDirectory: true)
    }

    private nonisolated static func loadBackupSummaries() -> [VehicleCardsBackupSummary] {
        guard let directories = try? FileManager.default.contentsOfDirectory(
            at: backupsDirectory(),
            includingPropertiesForKeys: nil
        ) else { return [] }
        return directories.compactMap { directory in
            guard let data = try? Data(contentsOf: directory.appendingPathComponent("manifest.json")),
                  let manifest = try? JSONDecoder().decode(VehicleCardsBackupManifest.self, from: data) else { return nil }
            return VehicleCardsBackupSummary(
                id: manifest.id,
                cardID: manifest.cardID,
                cardName: manifest.cardName,
                createdAt: Date(timeIntervalSince1970: manifest.createdAt),
                fileCount: manifest.entries.filter(\.existed).count,
                direction: manifest.direction
            )
        }
    }

    private nonisolated static func pruneBackups(cardID: String, keep: Int) {
        let entries = loadBackupSummaries().filter { $0.cardID == cardID }.sorted { $0.createdAt > $1.createdAt }
        for entry in entries.dropFirst(keep) {
            try? FileManager.default.removeItem(at: backupsDirectory().appendingPathComponent(entry.id, isDirectory: true))
        }
    }

    private nonisolated static func appliedIndexURL() -> URL {
        backupsDirectory().deletingLastPathComponent().appendingPathComponent("applied.json")
    }

    private nonisolated static func loadAppliedIndex() -> [String: TimeInterval] {
        guard let data = try? Data(contentsOf: appliedIndexURL()),
              let result = try? JSONDecoder().decode([String: TimeInterval].self, from: data) else { return [:] }
        return result
    }

    private nonisolated static func saveAppliedTimestamp(cardID: String, timestamp: TimeInterval) {
        var index = loadAppliedIndex()
        index[cardID] = timestamp
        let url = appliedIndexURL()
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(index).write(to: url, options: .atomic)
        } catch {
            print("(cards) failed to save applied index: \(error.localizedDescription)")
        }
    }

    private nonisolated static func removeAppliedTimestamp(cardID: String) {
        var index = loadAppliedIndex()
        index.removeValue(forKey: cardID)
        let url = appliedIndexURL()
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(index).write(to: url, options: .atomic)
    }

    private nonisolated static func backupTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }

    private nonisolated static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func cardError(_ code: Int, _ message: String) -> NSError {
        NSError(domain: "VehicleCards", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

