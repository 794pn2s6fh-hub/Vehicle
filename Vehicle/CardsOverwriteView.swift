import SwiftUI
import Foundation
import UIKit
import PhotosUI
import UniformTypeIdentifiers

struct CardsOverwriteView: View {
    @StateObject private var cards = CardsOverwriteManager.shared
    @State private var showingImagePicker = false
    @State private var showingOverlayImagePicker = false
    @State private var selectedImagePickerCardID: String?
    @State private var selectedOverlayPickerCardID: String?
    @State private var awaitingApplyResult = false
    @State private var exportedArchive: VehicleCardsExportedArchive?
    @AppStorage("vehicle.cardsOverwrite.stretchImages") private var stretchCardImages = false

    var body: some View {
        cardEditor
        .navigationTitle("Cards")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(action: beginCardScan) {
                    Image(systemName: "wave.3.right")
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(Color(uiColor: .label))
                }
                .tint(Color(uiColor: .label))
                .disabled(cards.isReadingCards || cards.isApplying)
                .accessibilityLabel("Scan cards")

                Button {
                    awaitingApplyResult = true
                    cards.applySelectedCards()
                } label: {
                    Image(systemName: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!cards.canApply)
                .accessibilityLabel("Apply card artwork")
            }
        }
        .sheet(isPresented: $showingImagePicker) {
            VehicleCardImagePicker { data in
                cards.setImageData(data, for: selectedImagePickerCardID)
            }
        }
        .sheet(isPresented: $showingOverlayImagePicker) {
            VehicleCardMultiImagePicker { images in
                for data in images {
                    cards.setOverlayImageData(data, for: selectedOverlayPickerCardID)
                }
            }
        }
        .sheet(item: $exportedArchive) { export in
            VehicleCardsShareSheet(url: export.url)
        }
        .task {
            await cards.loadAutomaticLaunchScanBeforeOpeningCards()
            if let active = cards.activeCardID {
                cards.selectCard(active)
            }
        }
        .onChange(of: cards.isApplying) { wasApplying, isApplying in
            guard awaitingApplyResult, wasApplying, !isApplying else { return }
            awaitingApplyResult = false
            if cards.lastApplySucceeded == true {
                VehicleAlertPresenter.shared.showOK(
                    title: "Successfully applied artworks!",
                    message: "Do Apple Pay or reopen Wallet app to see applied changes."
                )
                VehicleHaptics.soft()
            } else {
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to apply Tweaks!",
                    message: "Check logs for more info."
                )
            }
        }
    }

    private func beginCardScan() {
        guard !cards.isReadingCards, !cards.isApplying else { return }
        // Manual toolbar scans must bypass the successful-scan guard.
        cards.scanCardsAndLoadArtworks(force: true)
    }

    private var cardEditor: some View {
        GeometryReader { geometry in
            let cardWidth = min(max(geometry.size.width * 0.82, 250), 460)
            let cardHeight = cardWidth * 969.0 / 1536.0

            // Cards use the original tap-to-replace interaction. There is no List
            // row or swipe-action layer in this editor.
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 38) {
                    if cards.hasCompletedAutomaticLaunchScan && cards.cardIDs.isEmpty {
                        VehicleEmptyAlert(
                            title: "No saved cards!",
                            text: "No Wallet cards were found on this device."
                        )
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            Color(.secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
                        )
                    }

                    ForEach(cards.cardIDs, id: \.self) { cardID in
                        VehicleCardArtworkRow(
                            cardID: cardID,
                            cards: cards,
                            width: cardWidth,
                            height: cardHeight,
                            stretches: stretchCardImages,
                            onReplace: {
                                selectedImagePickerCardID = cardID
                                cards.selectCard(cardID)
                                showingImagePicker = true
                            },
                            onImportOverlay: {
                                selectedOverlayPickerCardID = cardID
                                showingOverlayImagePicker = true
                            },
                            onExport: {
                                exportCard(cardID)
                            }
                        )
                        .frame(width: cardWidth, height: cardHeight)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .background(Color.clear)
        }
    }

    private func exportCard(_ cardID: String) {
        do {
            let url = try cards.exportCardArchive(for: cardID)
            exportedArchive = VehicleCardsExportedArchive(url: url)
            VehicleHaptics.soft()
        } catch {
            VehicleAlertPresenter.shared.showOK(
                title: "Card export failed",
                message: error.localizedDescription
            )
        }
    }
}

private struct VehicleCardArtworkRow: View {
    let cardID: String
    @ObservedObject var cards: CardsOverwriteManager
    let width: CGFloat
    let height: CGFloat
    let stretches: Bool
    let onReplace: () -> Void
    let onImportOverlay: () -> Void
    let onExport: () -> Void

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
    }

    var body: some View {
        ZStack {
            baseArtwork

            ForEach(cards.overlayLayers(for: cardID)) { layer in
                VehicleCardOverlayArtwork(
                    cardID: cardID,
                    layer: layer,
                    cards: cards,
                    cardWidth: width,
                    cardHeight: height
                )
                .zIndex(cards.overlayZIndex(for: cardID, overlayID: layer.id))
            }

            let displayName = cards.displayName(for: cardID)
            if displayName != cardID {
                Text(displayName)
                    .font(.system(size: 15, weight: .medium, design: .default))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.65), radius: 2, x: 0, y: 1)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, 17)
                    .padding(.bottom, 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .allowsHitTesting(false)
                    .zIndex(2)
            }
        }
        .frame(width: width, height: height)
        .clipShape(cardShape)
        .overlay(alignment: .topTrailing) {
            cardActions
                .padding(.top, 8)
                .padding(.trailing, 8)
                .zIndex(3)
        }
    }

    @ViewBuilder
    private var baseArtwork: some View {
        Group {
            if let data = cards.displayedArtworkData(for: cardID), let image = UIImage(data: data) {
                if stretches {
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: width, height: height)
                } else {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: width, height: height)
                }
            } else {
                ZStack {
                    cardShape.fill(Color(.secondarySystemBackground))
                    Image(systemName: "creditcard")
                        .font(.system(size: 34, weight: .regular))
                        .foregroundStyle(.secondary)
                }
                .frame(width: width, height: height)
            }
        }
        .frame(width: width, height: height)
        .contentShape(cardShape)
        .onTapGesture {
            if cards.selectedOverlayID(for: cardID) != nil {
                cards.clearOverlaySelection(for: cardID)
            } else {
                onReplace()
            }
        }
    }

    // Match the Logs capsule exactly: same glass material, capsule shape,
    // button dimensions and horizontal/vertical insets.
    private var cardActions: some View {
        HStack(spacing: 0) {
            Button(action: onImportOverlay) {
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Import overlay image")

            Button(action: onExport) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Export card")
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .glassEffect(.regular.interactive(), in: Capsule())
    }


}

private struct VehicleCardOverlayArtwork: View {
    let cardID: String
    let layer: VehicleCardOverlayLayer
    @ObservedObject var cards: CardsOverwriteManager
    let cardWidth: CGFloat
    let cardHeight: CGFloat

    @GestureState private var dragTranslation: CGSize = .zero
    @GestureState private var magnification: CGFloat = 1
    @GestureState private var rotation: Angle = .zero

    var body: some View {
        Group {
            if let image = UIImage(data: layer.data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: cardWidth * 0.60, height: cardHeight * 0.60)
                    .scaleEffect(layer.transform.scale * magnification)
                    .rotationEffect(.degrees(layer.transform.rotationDegrees) + rotation)
                    .offset(
                        x: layer.transform.offsetXFraction * cardWidth + dragTranslation.width,
                        y: layer.transform.offsetYFraction * cardHeight + dragTranslation.height
                    )
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded {
                        cards.selectOverlay(for: cardID, overlayID: layer.id)
                    })
                    .simultaneousGesture(dragOverlayGesture)
                    .simultaneousGesture(scaleOverlayGesture)
                    .simultaneousGesture(rotateOverlayGesture)
                    .onLongPressGesture(minimumDuration: 0.5, maximumDistance: 2) {
                        // SwiftUI recognizes this while the finger is still held.
                        // Any meaningful movement, pinch or rotation cancels it.
                        cards.removeOverlay(for: cardID, overlayID: layer.id)
                    }
            }
        }
        .allowsHitTesting(true)
    }

    private var dragOverlayGesture: some Gesture {
        DragGesture(minimumDistance: 3)
            .updating($dragTranslation) { value, state, _ in
                state = value.translation
            }
            .onChanged { _ in
                cards.selectOverlay(for: cardID, overlayID: layer.id)
            }
            .onEnded { value in
                cards.moveOverlay(
                    for: cardID,
                    overlayID: layer.id,
                    deltaXFraction: value.translation.width / max(cardWidth, 1),
                    deltaYFraction: value.translation.height / max(cardHeight, 1)
                )
            }
    }

    private var scaleOverlayGesture: some Gesture {
        MagnificationGesture()
            .updating($magnification) { value, state, _ in
                state = value
            }
            .onChanged { _ in
                cards.selectOverlay(for: cardID, overlayID: layer.id)
            }
            .onEnded { value in
                cards.scaleOverlay(for: cardID, overlayID: layer.id, multiplier: value)
            }
    }

    private var rotateOverlayGesture: some Gesture {
        RotationGesture()
            .updating($rotation) { value, state, _ in
                state = value
            }
            .onChanged { _ in
                cards.selectOverlay(for: cardID, overlayID: layer.id)
            }
            .onEnded { value in
                cards.rotateOverlay(for: cardID, overlayID: layer.id, degrees: value.degrees)
            }
    }
}

private struct VehicleCardsExportedArchive: Identifiable {
    let id = UUID()
    let url: URL
}

private struct VehicleCardsShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = controller.view
            popover.sourceRect = CGRect(
                x: controller.view.bounds.midX,
                y: controller.view.bounds.midY,
                width: 0,
                height: 0
            )
            popover.permittedArrowDirections = []
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// The PHPicker-backed image selection used by the Card Editor.
private struct VehicleCardImagePicker: UIViewControllerRepresentable {
    var completion: ((Data) -> Void)? = nil

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: VehicleCardImagePicker

        init(_ parent: VehicleCardImagePicker) {
            self.parent = parent
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard let provider = results.first?.itemProvider,
                  provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { return }
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] data, _ in
                guard let data, !data.isEmpty else { return }
                // Keep the provider callback lightweight. CardsOverwriteManager
                // decodes and normalizes the source on the main actor before caching it.
                DispatchQueue.main.async {
                    self?.parent.completion?(data)
                }
            }
        }
    }
}


/// PHPicker variant for adding any number of independent overlay layers.
private struct VehicleCardMultiImagePicker: UIViewControllerRepresentable {
    let completion: ([Data]) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        // Keep the original one-at-a-time picker flow. Repeated imports can
        // still append any number of separate overlay layers to the same card.
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(completion: completion)
    }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let completion: ([Data]) -> Void

        init(completion: @escaping ([Data]) -> Void) {
            self.completion = completion
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard !results.isEmpty else { return }

            let providers = results.map(\.itemProvider)
            let providerCount = providers.count
            let group = DispatchGroup()
            let collector = VehicleCardPickerDataCollector()

            for (index, provider) in providers.enumerated() {
                guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { continue }
                group.enter()
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    if let data, !data.isEmpty {
                        collector.store(data, at: index)
                    }
                    group.leave()
                }
            }

            group.notify(queue: .main) {
                let orderedData = collector.orderedData(count: providerCount)
                Task { @MainActor in
                    self.completion(orderedData)
                }
            }
        }
    }
}

/// Thread-safe result collector for PHPicker's asynchronous item-provider callbacks.
nonisolated private final class VehicleCardPickerDataCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int: Data] = [:]

    func store(_ data: Data, at index: Int) {
        lock.lock()
        values[index] = data
        lock.unlock()
    }

    func orderedData(count: Int) -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        return (0..<count).compactMap { values[$0] }
    }
}
