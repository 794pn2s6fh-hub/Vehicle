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

struct VehicleCardOverlayTransform: Equatable {
    var scale: CGFloat = 1
    var rotationDegrees: Double = 0
    var offsetXFraction: CGFloat = 0
    var offsetYFraction: CGFloat = 0
}

struct VehicleCardOverlayLayer: Identifiable, Equatable {
    let id: UUID
    let data: Data
    var transform: VehicleCardOverlayTransform

    init(id: UUID = UUID(), data: Data, transform: VehicleCardOverlayTransform = VehicleCardOverlayTransform()) {
        self.id = id
        self.data = data
        self.transform = transform
    }
}

/// Transfers the finished launch-scan result to the main thread without requiring
/// the main thread to run while it is waiting. The Wallet scan itself stays detached.
nonisolated private final class VehicleCardsScanLatch: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var result: Result<VehicleCardsHotd0gScan, NSError>?
    private var didSignal = false
    private var didConsume = false

    func signal(_ result: Result<VehicleCardsHotd0gScan, NSError>) {
        lock.lock()
        guard !didSignal else {
            lock.unlock()
            return
        }
        self.result = result
        didSignal = true
        lock.unlock()
        semaphore.signal()
    }

    func waitAndTake() -> Result<VehicleCardsHotd0gScan, NSError>? {
        semaphore.wait()
        return takeIfAvailable()
    }

    func takeIfAvailable() -> Result<VehicleCardsHotd0gScan, NSError>? {
        lock.lock()
        defer { lock.unlock() }
        guard didSignal, !didConsume else { return nil }
        didConsume = true
        let completedResult = result
        result = nil
        return completedResult
    }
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
    // Additional image layers are intentionally process-local, like an unapplied
    // card-skin import. They are never written to disk or UserDefaults.
    // Multiple imported overlay layers are held in memory only, in display order.
    @Published private(set) var overlayLayersByCardID: [String: [VehicleCardOverlayLayer]] = [:]
    @Published private(set) var selectedOverlayIDByCardID: [String: UUID] = [:]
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
    private var didStartAutomaticLaunchScan = false
    private var automaticLaunchScanCompletionPending = false
    private let automaticLaunchScanLatch = VehicleCardsScanLatch()
    @Published private(set) var hasCompletedAutomaticLaunchScan = false
    private var cardsRootDirectory: String?

    private init() {
        let defaults = UserDefaults.standard
        let savedIDs = defaults.stringArray(forKey: Self.savedCardIDsKey) ?? []
        cardIDs = savedIDs
        cardsRootDirectory = defaults.string(forKey: Self.savedCardsRootKey)

        // Imported, unapplied artwork is process-local only. Remove any edited
        // cache files left by older builds so they cannot reappear after restart.
        Self.clearEditedArtworkCacheFiles()

        var current: [String: Data] = [:]
        for cardID in savedIDs {
            if let data = Self.readArtworkCache(cardID: cardID, kind: .current), UIImage(data: data) != nil {
                current[cardID] = data
            }
        }
        currentArtworkByCardID = current
        editedArtworkByCardID = [:]

        if let savedActive = defaults.string(forKey: Self.savedActiveCardIDKey), savedIDs.contains(savedActive) {
            activeCardID = savedActive
        } else {
            activeCardID = savedIDs.first
        }
    }

    var canApply: Bool {
        !isApplying
            && !isReadingCards
            && cardIDs.contains { cardID in
                (editedArtworkByCardID[cardID] != nil || !(overlayLayersByCardID[cardID] ?? []).isEmpty)
                    && displayedArtworkData(for: cardID) != nil
            }
    }

    func displayedArtworkData(for cardID: String) -> Data? {
        editedArtworkByCardID[cardID] ?? currentArtworkByCardID[cardID]
    }

    func overlayLayers(for cardID: String) -> [VehicleCardOverlayLayer] {
        overlayLayersByCardID[cardID] ?? []
    }

    /// Adds a new transparent layer without replacing any earlier imports.
    /// All unapplied layers stay process-local and disappear after relaunch.
    func setOverlayImageData(_ data: Data, for cardID: String?) {
        guard let cardID, cardIDs.contains(cardID),
              let sourceImage = UIImage(data: data),
              let normalizedData = Self.normalizedOverlayPNGData(from: sourceImage) else {
            return
        }
        var layers = overlayLayersByCardID[cardID] ?? []
        var initialTransform = VehicleCardOverlayTransform()
        if !layers.isEmpty {
            // Golden-angle offsets keep each newly imported layer at least partly
            // exposed so it can be individually selected and manipulated.
            let angle = Double(layers.count) * 2.399963229728653
            let radius = min(0.10 + sqrt(Double(layers.count)) * 0.045, 0.28)
            initialTransform.offsetXFraction = CGFloat(cos(angle) * radius)
            initialTransform.offsetYFraction = CGFloat(sin(angle) * radius)
        }
        let newLayer = VehicleCardOverlayLayer(data: normalizedData, transform: initialTransform)
        layers.append(newLayer)
        overlayLayersByCardID[cardID] = layers
        selectedOverlayIDByCardID[cardID] = newLayer.id
    }

    func selectedOverlayID(for cardID: String) -> UUID? {
        selectedOverlayIDByCardID[cardID]
    }

    func clearOverlaySelection(for cardID: String) {
        selectedOverlayIDByCardID.removeValue(forKey: cardID)
    }

    func selectOverlay(for cardID: String, overlayID: UUID) {
        guard (overlayLayersByCardID[cardID] ?? []).contains(where: { $0.id == overlayID }) else { return }
        selectedOverlayIDByCardID[cardID] = overlayID
        bringOverlayToFront(for: cardID, overlayID: overlayID)
    }

    func overlayZIndex(for cardID: String, overlayID: UUID) -> Double {
        Double((overlayLayersByCardID[cardID] ?? []).firstIndex(where: { $0.id == overlayID }) ?? 0)
    }

    /// Raises the layer currently receiving a touch so each imported image can
    /// be manipulated independently, including when their frames overlap.
    func bringOverlayToFront(for cardID: String, overlayID: UUID) {
        guard var layers = overlayLayersByCardID[cardID],
              let index = layers.firstIndex(where: { $0.id == overlayID }),
              index != layers.count - 1 else { return }
        let selected = layers.remove(at: index)
        layers.append(selected)
        overlayLayersByCardID[cardID] = layers
    }

    func removeOverlay(for cardID: String, overlayID: UUID) {
        guard var layers = overlayLayersByCardID[cardID] else { return }
        layers.removeAll { $0.id == overlayID }
        if selectedOverlayIDByCardID[cardID] == overlayID {
            selectedOverlayIDByCardID.removeValue(forKey: cardID)
        }
        if layers.isEmpty {
            overlayLayersByCardID.removeValue(forKey: cardID)
        } else {
            overlayLayersByCardID[cardID] = layers
        }
    }

    func moveOverlay(
        for cardID: String,
        overlayID: UUID,
        deltaXFraction: CGFloat,
        deltaYFraction: CGFloat
    ) {
        updateOverlay(for: cardID, overlayID: overlayID) { transform in
            transform.offsetXFraction += deltaXFraction
            transform.offsetYFraction += deltaYFraction
        }
    }

    func scaleOverlay(for cardID: String, overlayID: UUID, multiplier: CGFloat) {
        guard multiplier.isFinite, multiplier > 0 else { return }
        updateOverlay(for: cardID, overlayID: overlayID) { transform in
            transform.scale = min(max(transform.scale * multiplier, 0.15), 8)
        }
    }

    func rotateOverlay(for cardID: String, overlayID: UUID, degrees: Double) {
        guard degrees.isFinite else { return }
        updateOverlay(for: cardID, overlayID: overlayID) { transform in
            transform.rotationDegrees += degrees
        }
    }

    private func updateOverlay(
        for cardID: String,
        overlayID: UUID,
        update: (inout VehicleCardOverlayTransform) -> Void
    ) {
        guard var layers = overlayLayersByCardID[cardID],
              let index = layers.firstIndex(where: { $0.id == overlayID }) else { return }
        update(&layers[index].transform)
        overlayLayersByCardID[cardID] = layers
    }

    /// Exports one card as a ZIP containing the currently composed artwork and
    /// a text file with the same metadata shown/used by Vehicle and Facet.
    func exportCardArchive(for cardID: String) throws -> URL {
        guard cardIDs.contains(cardID),
              let imageData = composedArtworkData(for: cardID),
              let image = UIImage(data: imageData),
              let pngData = image.pngData() else {
            throw NSError(
                domain: "VehicleCardsExport",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "The selected card has no exportable artwork."]
            )
        }

        let fileManager = FileManager.default
        let exportID = UUID().uuidString
        let stagingDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("Vehicle-Card-Export-\(exportID)", isDirectory: true)
        let archiveURL = fileManager.temporaryDirectory
            .appendingPathComponent("Vehicle-Card-\(Self.exportSafeFileComponent(cardID))-\(exportID)")
            .appendingPathExtension("zip")
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: stagingDirectory) }

        let imageName = "\(Self.exportSafeFileComponent(cardID)).png"
        try pngData.write(to: stagingDirectory.appendingPathComponent(imageName), options: .atomic)
        let info = [
            "hash: \(cardID)",
            "name: \(displayName(for: cardID))",
            "subtitle: \(subtitle(for: cardID))",
            "type: \(type(for: cardID))"
        ].joined(separator: "\n")
        try info.write(
            to: stagingDirectory.appendingPathComponent("card info.txt"),
            atomically: true,
            encoding: .utf8
        )
        try fileManager.zipItem(
            at: stagingDirectory,
            to: archiveURL,
            shouldKeepParent: false,
            compressionMethod: .deflate
        )
        return archiveURL
    }

    /// Composes the visible base card and its optional in-memory overlay at the
    /// standard Wallet card-face aspect ratio. Offsets are stored proportionally
    /// so the same placement works on different screen sizes and in exports.
    private func composedArtworkData(
        for cardID: String,
        outputSize: CGSize = CGSize(width: 1536, height: 969)
    ) -> Data? {
        guard let baseData = displayedArtworkData(for: cardID),
              let baseImage = UIImage(data: baseData) else { return nil }
        let layers = overlayLayersByCardID[cardID] ?? []
        guard !layers.isEmpty else { return baseData }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: outputSize, format: format)
        let stretch = UserDefaults.standard.bool(forKey: "vehicle.cardsOverwrite.stretchImages")

        return renderer.image { rendererContext in
            let baseRect: CGRect
            if stretch {
                baseRect = CGRect(origin: .zero, size: outputSize)
            } else {
                let scale = max(
                    outputSize.width / max(baseImage.size.width, 1),
                    outputSize.height / max(baseImage.size.height, 1)
                )
                let drawSize = CGSize(width: baseImage.size.width * scale, height: baseImage.size.height * scale)
                baseRect = CGRect(
                    x: (outputSize.width - drawSize.width) / 2,
                    y: (outputSize.height - drawSize.height) / 2,
                    width: drawSize.width,
                    height: drawSize.height
                )
            }
            baseImage.draw(in: baseRect)

            for layer in layers {
                guard let overlayImage = UIImage(data: layer.data) else { continue }
                let overlayBox = CGSize(width: outputSize.width * 0.60, height: outputSize.height * 0.60)
                let fitScale = min(
                    overlayBox.width / max(overlayImage.size.width, 1),
                    overlayBox.height / max(overlayImage.size.height, 1)
                )
                let overlaySize = CGSize(
                    width: overlayImage.size.width * fitScale,
                    height: overlayImage.size.height * fitScale
                )

                let context = rendererContext.cgContext
                context.saveGState()
                context.translateBy(
                    x: outputSize.width * (0.5 + layer.transform.offsetXFraction),
                    y: outputSize.height * (0.5 + layer.transform.offsetYFraction)
                )
                context.rotate(by: layer.transform.rotationDegrees * .pi / 180)
                context.scaleBy(x: layer.transform.scale, y: layer.transform.scale)
                overlayImage.draw(in: CGRect(
                    x: -overlaySize.width / 2,
                    y: -overlaySize.height / 2,
                    width: overlaySize.width,
                    height: overlaySize.height
                ))
                context.restoreGState()
            }
        }.pngData()
    }

    /// Mirrors Facet's WalletCard.displayName priority: pass title, organization, then ID.
    func displayName(for cardID: String) -> String {
        guard let metadata = cardMetadataByCardID[cardID] else { return cardID }
        let title = metadata.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { return title }
        let organization = metadata.organization.trimmingCharacters(in: .whitespacesAndNewlines)
        if !organization.isEmpty { return organization }
        return cardID
    }

    /// Facet WalletCard.subtitle: organization, network, and applied marker.
    func subtitle(for cardID: String) -> String {
        guard let metadata = cardMetadataByCardID[cardID] else { return "" }
        var parts: [String] = []
        if !metadata.organization.isEmpty { parts.append(metadata.organization) }
        if !metadata.network.isEmpty { parts.append(metadata.network) }
        if Self.loadAppliedIndex()[cardID] != nil { parts.append("已换卡面") }
        return parts.joined(separator: " · ")
    }

    /// Facet's Card Info type is passTypeIdentifier from pass.json.
    func type(for cardID: String) -> String {
        cardMetadataByCardID[cardID]?.passType ?? ""
    }

    /// Exports the exact artwork currently shown in Cards, including unapplied
    /// in-memory imports, plus the full Wallet pass ID and displayed name.
    func exportCurrentCardArtworksArchive() throws -> URL {
        guard !cardIDs.isEmpty else {
            throw NSError(
                domain: "VehicleCardsExport",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "There are no Wallet cards to export."]
            )
        }

        let fileManager = FileManager.default
        let exportID = UUID().uuidString
        let stagingDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("Vehicle-Cards-Export-\(exportID)", isDirectory: true)
        let archiveURL = fileManager.temporaryDirectory
            .appendingPathComponent("Vehicle-Cards-\(exportID)")
            .appendingPathExtension("zip")

        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: stagingDirectory) }

        var document = [
            "Vehicle Cards Export",
            "Generated: \(ISO8601DateFormatter().string(from: Date()))",
            ""
        ]

        var exportedImageCount = 0
        for (index, cardID) in cardIDs.enumerated() {
            let name = displayName(for: cardID)
            let safeID = Self.exportSafeFileComponent(cardID)
            var imageFileName = "Not available"

            if let data = displayedArtworkData(for: cardID),
               let image = UIImage(data: data),
               let pngData = image.pngData() {
                imageFileName = "\(safeID).png"
                try pngData.write(to: stagingDirectory.appendingPathComponent(imageFileName), options: .atomic)
                exportedImageCount += 1
            }

            document.append("Card \(index + 1)")
            document.append("Hash: \(cardID)")
            document.append("Name: \(name)")
            document.append("Image: \(imageFileName)")
            document.append("")
        }

        guard exportedImageCount > 0 else {
            throw NSError(
                domain: "VehicleCardsExport",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "No card artwork is currently available to export."]
            )
        }

        let infoURL = stagingDirectory.appendingPathComponent("Cards.txt")
        try document.joined(separator: "\n").write(to: infoURL, atomically: true, encoding: .utf8)
        try fileManager.zipItem(
            at: stagingDirectory,
            to: archiveURL,
            shouldKeepParent: false,
            compressionMethod: .deflate
        )
        return archiveURL
    }

    private nonisolated static func exportSafeFileComponent(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_ .")
        let cleaned = value.unicodeScalars.map { allowed.contains($0) ? String($0) : "_" }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? UUID().uuidString : cleaned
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
        // Keep unapplied imports in memory for this app process only.
        // Re-entering Cards retains this dictionary; relaunching Vehicle clears it.
        editedArtworkByCardID[targetID] = normalizedData
        appendLog("Loaded replacement artwork for \(targetID)")
    }

    /// Clears only images imported for preview and not yet applied to Wallet.
    /// The scan result cache and actual Wallet pass files are left untouched.
    func clearImportedArtwork() {
        guard !editedArtworkByCardID.isEmpty || !overlayLayersByCardID.isEmpty else { return }
        editedArtworkByCardID.removeAll()
        overlayLayersByCardID.removeAll()
        selectedOverlayIDByCardID.removeAll()
    }

    /// Removes this card's cached artwork and edits from Vehicle only.
    /// The actual Wallet pass on the device is never deleted or modified.
    func clearCardData(for cardID: String) {
        guard cardIDs.contains(cardID) else { return }
        try? FileManager.default.removeItem(at: Self.cacheFileURL(cardID: cardID, kind: .current))
        try? FileManager.default.removeItem(at: Self.cacheFileURL(cardID: cardID, kind: .edited))
        currentArtworkByCardID.removeValue(forKey: cardID)
        editedArtworkByCardID.removeValue(forKey: cardID)
        overlayLayersByCardID.removeValue(forKey: cardID)
        selectedOverlayIDByCardID.removeValue(forKey: cardID)
        cardIDs.removeAll { $0 == cardID }
        cardMetadataByCardID.removeValue(forKey: cardID)
        if activeCardID == cardID { activeCardID = cardIDs.first }
    }

    /// Facet's app-launch flow: run one quiet Wallet scan for this process.
    /// This does not alter the manual toolbar scan or its force/retry behavior.
    func startAutomaticCardScanAtLaunch() {
        guard !didStartAutomaticLaunchScan else { return }
        didStartAutomaticLaunchScan = true
        automaticLaunchScanCompletionPending = true

        if isReadingCards {
            // Another Wallet read is already in progress. Do not start a second
            // Hotd0g/XPC operation; that in-flight read will finish normally.
            automaticLaunchScanCompletionPending = false
            hasCompletedAutomaticLaunchScan = true
            return
        }
        guard !isApplying else {
            automaticLaunchScanCompletionPending = false
            hasCompletedAutomaticLaunchScan = true
            return
        }

        isReadingCards = true
        let completionLatch = automaticLaunchScanLatch

        Task.detached(priority: .userInitiated) { [weak self] in
            hd_set_log_suppressed(true)
            let result: Result<VehicleCardsHotd0gScan, NSError>
            do {
                result = .success(try Self.scanCardsWithFacetHotd0g())
            } catch {
                result = .failure(error as NSError)
            }
            hd_set_log_suppressed(false)
            // Signal before hopping back to MainActor: the Cards screen may be
            // deliberately holding the main thread until this exact point.
            completionLatch.signal(result)
            await self?.finishAutomaticLaunchScanFromBackground()
        }
    }

    /// Called on Cards' first appearance. This intentionally blocks the main
    /// thread while the launch scan is still running, then applies its result
    /// synchronously before SwiftUI continues presenting the Cards screen.
    func waitForAutomaticLaunchScanBeforeOpeningCards() {
        startAutomaticCardScanAtLaunch()
        guard automaticLaunchScanCompletionPending, !hasCompletedAutomaticLaunchScan else { return }
        guard let result = automaticLaunchScanLatch.waitAndTake() else { return }
        finishCardScan(result, completesAutomaticLaunchScan: true)
    }

    private func finishAutomaticLaunchScanFromBackground() {
        guard !hasCompletedAutomaticLaunchScan,
              let result = automaticLaunchScanLatch.takeIfAvailable() else { return }
        finishCardScan(result, completesAutomaticLaunchScan: true)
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

        Task.detached(priority: .userInitiated) { [weak self] in
            hd_set_log_suppressed(true)
            let result: Result<VehicleCardsHotd0gScan, NSError>
            do {
                // Manual and launch scans intentionally share the exact same
                // Facet/Hotd0g discovery path.
                result = .success(try Self.scanCardsWithFacetHotd0g())
            } catch {
                result = .failure(error as NSError)
            }
            hd_set_log_suppressed(false)
            await self?.finishCardScan(result)
        }
    }

    private func finishCardScan(
        _ result: Result<VehicleCardsHotd0gScan, NSError>,
        completesAutomaticLaunchScan: Bool = false
    ) {
        defer {
            if completesAutomaticLaunchScan || automaticLaunchScanCompletionPending {
                automaticLaunchScanCompletionPending = false
                hasCompletedAutomaticLaunchScan = true
            }
        }
        isReadingCards = false
        // The automatic launch scan is silent. Haptics are reserved for an
        // explicitly requested scan while the user is in Cards.
        if !completesAutomaticLaunchScan {
            VehicleHaptics.soft()
        }
        guard case .success(let scan) = result else {
            if !completesAutomaticLaunchScan, case .failure(let error) = result {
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

        let sortedIDs = scan.cardIDs.sorted()
        if !completesAutomaticLaunchScan {
            appendLog("Wallet card scan completed: found \(sortedIDs.count) card(s)")
        }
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
        overlayLayersByCardID = overlayLayersByCardID.filter { sortedIDs.contains($0.key) }

        if sortedIDs.isEmpty {
            currentArtworkByCardID = [:]
            editedArtworkByCardID = [:]
            overlayLayersByCardID = [:]
            activeCardID = nil
        } else if let activeCardID, sortedIDs.contains(activeCardID) {
            self.activeCardID = activeCardID
        } else {
            activeCardID = sortedIDs.first
        }

        // A successful in-flight scan already satisfies a queued forced request.
        scanRequestedAfterCurrent = false
    }

    func applySelectedCards() {
        let targets: [(cardID: String, imageData: Data)] = cardIDs.compactMap { cardID in
            guard editedArtworkByCardID[cardID] != nil || !(overlayLayersByCardID[cardID] ?? []).isEmpty,
                  let data = composedArtworkData(for: cardID) else { return nil }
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
        let stretchCardImages = UserDefaults.standard.bool(forKey: "vehicle.cardsOverwrite.stretchImages")
        appendLog("Applying artwork to \(targets.count) card(s) with Facet-style file planning and Hotd0g I/O")

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var successCount = 0
            var failureCount = 0

            for (index, target) in targets.enumerated() {
                do {
                    let result = try Self.applyArtwork(
                        target.imageData,
                        cardID: target.cardID,
                        cardsRoot: rootDirectory,
                        stretchCardImages: stretchCardImages
                    )
                    successCount += 1
                    Task { @MainActor in
                        self?.currentArtworkByCardID[target.cardID] = result.preview
                        Self.writeArtworkCache(result.preview, cardID: target.cardID, kind: .current)
                        if !(self?.overlayLayersByCardID[target.cardID] ?? []).isEmpty {
                            // Once the layers have been applied, the resulting
                            // composed image becomes the new in-memory skin.
                            self?.editedArtworkByCardID[target.cardID] = target.imageData
                            self?.overlayLayersByCardID.removeValue(forKey: target.cardID)
                            self?.selectedOverlayIDByCardID.removeValue(forKey: target.cardID)
                        }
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

    /// Remove persisted temporary imports created by older Vehicle builds.
    /// Current artwork cache files are intentionally preserved.
    private nonisolated static func clearEditedArtworkCacheFiles() {
        let directory = cacheDirectory()
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }

        for file in files where file.lastPathComponent.hasSuffix(".edited.pngdata") {
            try? FileManager.default.removeItem(at: file)
        }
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
            if logErrors { print("(crd) failed to cache artwork: \(error.localizedDescription)") }
        }
    }

    /// Direct port of Facet's CardStore.acquire() + CardStore.scan() read path.
    /// Kept separate from the existing manual scanner so the toolbar action is
    /// left behaviorally unchanged.
    private nonisolated static func scanCardsWithFacetHotd0g() throws -> VehicleCardsHotd0gScan {
        let fileManager = FileManager.default
        let candidates = [
            "/private/var/mobile/Library/Passes/Cards",
            "/private/var/mobile/Library/Passes"
        ]
        var cardsRoot: String?
        var lastError: NSError?

        for candidate in candidates {
            let grant = dictionary(hd_grant_path(candidate))
            guard grant["ok"] as? Bool == true else {
                let detail = grant["detail"] as? String ?? grant["error"] as? String ?? "unknown access error"
                lastError = cardError(1, "Could not obtain access: " + detail)
                continue
            }

            var root = candidate
            if candidate.hasSuffix("/Passes"),
               fileManager.fileExists(atPath: candidate + "/Cards") {
                root = candidate + "/Cards"
            }
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: root, isDirectory: &isDirectory), isDirectory.boolValue else {
                lastError = cardError(2, "Grant acquired but directory could not be opened: " + root)
                continue
            }
            cardsRoot = root
            break
        }

        guard let root = cardsRoot else {
            throw lastError ?? cardError(3, "The Wallet Cards directory could not be opened.")
        }

        let names: [String]
        do {
            names = try fileManager.contentsOfDirectory(atPath: root)
        } catch {
            throw cardError(4, "Could not list cards: " + error.localizedDescription)
        }

        // Exact filename priority from Facet's CardStore.readFirstArt().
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

        for name in names.sorted() where name.hasSuffix(".pkpass") {
            let cardID = String(name.dropLast(".pkpass".count))
            let passDirectory = root + "/" + name
            ids.append(cardID)
            metadata[cardID] = readPassJSON(passDirectory, fileManager: fileManager)

            // Facet selects the first present artwork candidate, then decodes it.
            // Keep that same behavior for the automatic launch scan.
            var artworkData: Data?
            for artworkName in artworkNames {
                if let data = fileManager.contents(atPath: passDirectory + "/" + artworkName) {
                    artworkData = data
                    break
                }
            }
            let thumbnail = artworkData
                .flatMap { imageFromArt($0) }
                .flatMap { thumbnailData(from: $0) }
            if let thumbnail {
                artworks[cardID] = thumbnail
            }
        }

        guard !ids.isEmpty else {
            throw cardError(5, "No .pkpass found in the Passes directory")
        }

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

    private nonisolated static func normalizedOverlayPNGData(from image: UIImage, maxDimension: CGFloat = 2560) -> Data? {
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
        format.opaque = false
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            // Keep transparent pixels for overlay stickers and graphics.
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
        fileManager: FileManager,
        stretchCardImages: Bool
    ) -> [VehicleCardsSkinFile] {
        let names = (try? fileManager.contentsOfDirectory(atPath: directory)) ?? []
        var output: [VehicleCardsSkinFile] = []
        for name in names.sorted() {
            guard let kind = artKind(for: name) else { continue }
            switch kind {
            case .png(let size):
                if let data = pngData(from: image, size: size, stretchCardImages: stretchCardImages) {
                    output.append(VehicleCardsSkinFile(name: name, data: data))
                }
            case .pdf:
                output.append(VehicleCardsSkinFile(name: name, data: pdfData(from: image, stretchCardImages: stretchCardImages)))
            }
        }
        return output
    }

    /// When Stretch Card Images is off, preserve aspect ratio and crop from the
    /// center (aspect-fill). When enabled, reproduce the previous direct stretch.
    private nonisolated static func artworkRect(
        for image: UIImage,
        in size: CGSize,
        stretches: Bool
    ) -> CGRect {
        let bounds = CGRect(origin: .zero, size: size)
        guard !stretches,
              image.size.width > 0, image.size.height > 0,
              size.width > 0, size.height > 0 else { return bounds }
        let scale = max(size.width / image.size.width, size.height / image.size.height)
        let scaled = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return CGRect(
            x: (size.width - scaled.width) / 2,
            y: (size.height - scaled.height) / 2,
            width: scaled.width,
            height: scaled.height
        )
    }

    private nonisolated static func pngData(
        from image: UIImage,
        size: CGSize,
        stretchCardImages: Bool
    ) -> Data? {
        guard image.size.width > 0, image.size.height > 0, size.width > 0, size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            renderer.cgContext.clip(to: CGRect(origin: .zero, size: size))
            image.draw(in: artworkRect(for: image, in: size, stretches: stretchCardImages))
        }.pngData()
    }

    private nonisolated static func pdfData(
        from image: UIImage,
        size: CGSize = CGSize(width: 1536, height: 969),
        stretchCardImages: Bool
    ) -> Data {
        let bounds = CGRect(origin: .zero, size: size)
        return UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            context.cgContext.clip(to: bounds)
            image.draw(in: artworkRect(for: image, in: size, stretches: stretchCardImages))
        }
    }

    private nonisolated static func applyArtwork(
        _ sourceData: Data,
        cardID: String,
        cardsRoot: String,
        stretchCardImages: Bool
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

        let skins = artPlan(in: passDirectory, image: normalizedImage, fileManager: fileManager, stretchCardImages: stretchCardImages)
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
            print("(crd) failed to save applied index: \(error.localizedDescription)")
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

