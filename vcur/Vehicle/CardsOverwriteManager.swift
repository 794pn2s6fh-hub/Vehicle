import Foundation
import UIKit
import Combine
import ZIPFoundation

@MainActor
final class CardsOverwriteManager: ObservableObject {
    private static let savedCardIDsKey = "vehicle.cardsOverwrite.cardIDs"
    private static let savedActiveCardIDKey = "vehicle.cardsOverwrite.activeCardID"

    @Published private(set) var cardIDs: [String] = [] {
        didSet { UserDefaults.standard.set(cardIDs, forKey: Self.savedCardIDsKey) }
    }
    @Published private(set) var currentArtworkByCardID: [String: Data] = [:]
    @Published private(set) var editedArtworkByCardID: [String: Data] = [:]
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


    init() {
        let defaults = UserDefaults.standard
        let savedIDs = defaults.stringArray(forKey: Self.savedCardIDsKey) ?? []
        cardIDs = savedIDs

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
            && AirliftBridge.shared.airliftFeatureReady()
    }

    func displayedArtworkData(for cardID: String) -> Data? {
        editedArtworkByCardID[cardID] ?? currentArtworkByCardID[cardID]
    }

    func selectCard(_ cardID: String) {
        guard cardIDs.contains(cardID) else { return }
        activeCardID = cardID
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
        if activeCardID == cardID {
            activeCardID = cardIDs.first
        }
    }

    func setImageData(_ data: Data) {
        guard !data.isEmpty, UIImage(data: data) != nil, let activeCardID else { return }
        editedArtworkByCardID[activeCardID] = data
        Self.writeArtworkCache(data, cardID: activeCardID, kind: .edited)
        appendLog("Loaded replacement artwork for \(activeCardID)")
    }

    /// One Airlift directory read obtains the Cards tree. All .pkpass traversal
    /// and artwork extraction is performed locally from that snapshot.
    func scanCardsAndLoadArtworks() {
        guard !isReadingCards, !isApplying else { return }
        guard AirliftBridge.shared.airliftFeatureReady() else {
            VehicleAlertPresenter.shared.showOK(
                title: "Airlift required",
                message: "Enable LocalDevVPN and import a valid pairing file in Settings."
            )
            return
        }

        isReadingCards = true
        AirliftBridge.shared.readRemotePathForFileOperations(
            path: "/var/mobile/Library/Passes/Cards",
            kind: .folder,
            quiet: true
        ) { [weak self] success, snapshotURL, detail in
            guard let self else { return }
            guard success, let snapshotURL else {
                self.isReadingCards = false
                AirliftBridge.shared.appendFeatureLog("cards", "Scan failed: \(detail)")
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to scan cards!",
                    message: "Airlift could not read /var/mobile/Library/Passes/Cards. Check logs for more info."
                )
                return
            }

            Task.detached(priority: .userInitiated) { [weak self] in
                let result: Result<[String: Data], NSError>
                do {
                    result = .success(try Self.extractCardArtworks(from: snapshotURL))
                } catch {
                    result = .failure(error as NSError)
                }
                await self?.finishCardScan(result)
            }
        }
    }

    private func finishCardScan(_ result: Result<[String: Data], NSError>) {
        isReadingCards = false
        switch result {
        case .success(let artworks):
            let sortedIDs = artworks.keys.sorted()
            cardIDs = sortedIDs
            currentArtworkByCardID = artworks
            for (cardID, data) in artworks {
                Self.writeArtworkCache(data, cardID: cardID, kind: .current)
            }
            editedArtworkByCardID = editedArtworkByCardID.filter { sortedIDs.contains($0.key) }
            appendLog("fetched and saved card artworks (\(sortedIDs.count))")
            if let activeCardID, sortedIDs.contains(activeCardID) {
                self.activeCardID = activeCardID
            } else {
                activeCardID = sortedIDs.first
            }
        case .failure:
            // Scan details are intentionally kept out of the app logs.
            VehicleAlertPresenter.shared.showOK(
                title: "Failed to scan cards!",
                message: "The Cards directory was read, but its snapshot could not be parsed. Check logs for more info."
            )
        }
    }

    func applySelectedCards() {
        let targets: [(cardID: String, imageData: Data)] = cardIDs.compactMap { cardID in
            guard let data = editedArtworkByCardID[cardID] else { return nil }
            return (cardID, data)
        }
        guard canApply, !targets.isEmpty else { return }

        let pairingPath = AirliftBridge.shared.pairingFilePath()
        isApplying = true
        lastApplySucceeded = nil
        appendLog("Applying artwork to \(targets.count) card(s), sequentially")
        AirliftBridge.shared.beginFeatureOperationLogScope()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var successCount = 0
            var failureCount = 0

            for (index, target) in targets.enumerated() {
                guard let image = UIImage(data: target.imageData),
                      let skins = Self.prepareAllCardSkins(from: image),
                      !skins.isEmpty else {
                    failureCount += 1
                    Task { @MainActor in self?.appendLog("[\(index + 1)/\(targets.count)] Could not prepare artwork for \(target.cardID)") }
                    continue
                }

                let stage = FileManager.default.temporaryDirectory
                    .appendingPathComponent("vehicle_cards_\(UUID().uuidString)", isDirectory: true)
                do {
                    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
                    for (name, data) in skins {
                        try data.write(to: stage.appendingPathComponent(name), options: .atomic)
                    }
                } catch {
                    failureCount += 1
                    try? FileManager.default.removeItem(at: stage)
                    let reason = error.localizedDescription
                    Task { @MainActor in self?.appendLog("[\(index + 1)/\(targets.count)] Staging failed: \(reason)") }
                    continue
                }

                let remoteTarget = "/var/mobile/Library/Passes/Cards/\(target.cardID).pkpass"
                let writeResult = Self.writeDirectory(pairingPath: pairingPath, source: stage.path, target: remoteTarget)
                try? FileManager.default.removeItem(at: stage)

                if writeResult.ok {
                    successCount += 1
                    if let writtenPreview = skins["cardBackgroundCombined@2x.png"] {
                        Task { @MainActor in
                            self?.currentArtworkByCardID[target.cardID] = writtenPreview
                            Self.writeArtworkCache(writtenPreview, cardID: target.cardID, kind: .current)
                            self?.appendLog("[\(index + 1)/\(targets.count)] Artwork written for \(target.cardID)")
                        }
                    }
                    let cacheResult = Self.invalidateCache(pairingPath: pairingPath, cardID: target.cardID)
                    if !cacheResult {
                        Task { @MainActor in self?.appendLog("[\(index + 1)/\(targets.count)] Artwork written, but Wallet cache invalidation reported an error") }
                    }
                } else {
                    failureCount += 1
                    Task { @MainActor in self?.appendLog("[\(index + 1)/\(targets.count)] Write failed for \(target.cardID): \(writeResult.message)") }
                }
            }

            let succeeded = !targets.isEmpty && successCount == targets.count
            Task { @MainActor in
                self?.appendLog("Finished: \(successCount)/\(targets.count) card(s) written; \(failureCount) failed")
                self?.lastApplySucceeded = succeeded
                self?.isApplying = false
                AirliftBridge.shared.endFeatureOperationLogScope()
            }
        }
    }

    private func appendLog(_ message: String) {
        AirliftBridge.shared.appendFeatureLog("cards", message)
    }

    private enum ArtworkCacheKind: Equatable {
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
        let suffix = kind == .current ? "current.pngdata" : "edited.pngdata"
        return cacheDirectory().appendingPathComponent("\(key).\(suffix)")
    }

    private nonisolated static func readArtworkCache(cardID: String, kind: ArtworkCacheKind) -> Data? {
        try? Data(contentsOf: cacheFileURL(cardID: cardID, kind: kind))
    }

    private nonisolated static func writeArtworkCache(_ data: Data, cardID: String, kind: ArtworkCacheKind) {
        let directory = cacheDirectory()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: cacheFileURL(cardID: cardID, kind: kind), options: .atomic)
        } catch {
            print("(cards) failed to cache artwork: \(error.localizedDescription)")
        }
    }

    private nonisolated static func extractCardArtworks(from snapshotURL: URL) throws -> [String: Data] {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: snapshotURL.path, isDirectory: &isDirectory) else {
            throw NSError(domain: "VehicleCards", code: 1, userInfo: [NSLocalizedDescriptionKey: "The Airlift snapshot does not exist."])
        }
        let workingRoot: URL
        var extractedRoot: URL?
        if isDirectory.boolValue {
            workingRoot = snapshotURL
        } else {
            let directory = fileManager.temporaryDirectory
                .appendingPathComponent("vehicle_cards_scan_\(UUID().uuidString)", isDirectory: true)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            do {
                try fileManager.unzipItem(at: snapshotURL, to: directory)
            } catch {
                try? fileManager.removeItem(at: directory)
                try? fileManager.removeItem(at: snapshotURL)
                throw error
            }
            extractedRoot = directory
            workingRoot = directory
        }
        defer {
            if let extractedRoot { try? fileManager.removeItem(at: extractedRoot) }
            try? fileManager.removeItem(at: snapshotURL)
        }

        guard let enumerator = fileManager.enumerator(
            at: workingRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw NSError(domain: "VehicleCards", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not enumerate the Airlift Cards snapshot."])
        }

        var result: [String: Data] = [:]
        while let fileURL = enumerator.nextObject() as? URL {
            guard fileURL.lastPathComponent == "cardBackgroundCombined@2x.png",
                  (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let passDirectory = fileURL.deletingLastPathComponent()
            let folderName = passDirectory.lastPathComponent
            guard folderName.hasSuffix(".pkpass") else { continue }
            let cardID = String(folderName.dropLast(".pkpass".count))
            guard isValidCardID(cardID),
                  (try? passDirectory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  let data = try? Data(contentsOf: fileURL),
                  UIImage(data: data) != nil else { continue }
            result[cardID] = data
        }
        return result
    }

    private nonisolated static func isValidCardID(_ value: String) -> Bool {
        guard (20...64).contains(value.count), !value.contains("/") else { return false }
        return value.range(of: "^[A-Za-z0-9+/_=-]+$", options: .regularExpression) != nil
    }

    /// Erosion's artwork pipeline, fixed to the requested automatic stretch mode.
    private nonisolated static func prepareAllCardSkins(from image: UIImage) -> [String: Data]? {
        let normalized = normalizeAndDownsample(image, maxDimension: 2560)
        let target3x = CGSize(width: 1536, height: 969)
        let target2x = CGSize(width: 1024, height: 646)
        guard let image3x = renderStretched(normalized, targetSize: target3x)?.pngData(),
              let image2x = renderStretched(normalized, targetSize: target2x)?.pngData() else { return nil }

        var skins: [String: Data] = [:]
        for name in ["cardBackgroundCombined@3x.png", "diffuse@3x.png", "background@3x.png", "strip@3x.png"] {
            skins[name] = image3x
        }
        for name in ["cardBackgroundCombined@2x.png", "diffuse@2x.png", "background@2x.png", "strip@2x.png"] {
            skins[name] = image2x
        }

        let bounds = CGRect(origin: .zero, size: target3x)
        let pdf = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            UIImage(data: image3x)?.draw(in: bounds)
        }
        skins["cardBackgroundCombined.pdf"] = pdf
        skins["background.pdf"] = pdf
        skins["strip.pdf"] = pdf
        return skins
    }

    private nonisolated static func renderStretched(_ image: UIImage, targetSize: CGSize) -> UIImage? {
        guard targetSize.width > 0, targetSize.height > 0, image.size.width > 0, image.size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    private nonisolated static func normalizeAndDownsample(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let scale = min(1.0, maxDimension / max(size.width, size.height))
        let target = CGSize(width: max(1, floor(size.width * scale)), height: max(1, floor(size.height * scale)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    private nonisolated static func writeDirectory(pairingPath: String, source: String, target: String) -> (ok: Bool, message: String) {
        var outError: UnsafeMutablePointer<CChar>?
        let code = pairingPath.withCString { pairingCString in
            source.withCString { sourceCString in
                target.withCString { targetCString in
                    al_exploit_write_dir(pairingCString, sourceCString, targetCString, nil, nil, &outError)
                }
            }
        }
        let message = outError.map { String(cString: $0) } ?? ""
        if let outError { al_string_free(outError) }
        return (code == 0, message.isEmpty ? "rc=\(code)" : message)
    }

    private nonisolated static func invalidateCache(pairingPath: String, cardID: String) -> Bool {
        let stage = FileManager.default.temporaryDirectory
            .appendingPathComponent("vehicle_cards_cache_\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
            for leaf in ["FrontFace", "Preview", "PlaceHolder"] {
                try Data("corrupted".utf8).write(to: stage.appendingPathComponent(leaf), options: .atomic)
            }
        } catch {
            try? FileManager.default.removeItem(at: stage)
            return false
        }
        defer { try? FileManager.default.removeItem(at: stage) }

        let first = writeDirectory(
            pairingPath: pairingPath,
            source: stage.path,
            target: "/var/mobile/Library/Passes/Cards/\(cardID).cache"
        )
        let second = writeDirectory(
            pairingPath: pairingPath,
            source: stage.path,
            target: "/var/mobile/Library/Passes/Cards/\(cardID).pkcache"
        )
        return first.ok && second.ok
    }
}
