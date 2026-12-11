import SwiftUI
import UIKit
import PhotosUI

struct CardsOverwriteView: View {
    @StateObject private var cards = CardsOverwriteManager()
    @State private var showingImagePicker = false
    @State private var awaitingApplyResult = false
    @AppStorage("vehicle.cardsOverwrite.hasShownFirstScanAlert") private var hasShownFirstScanAlert = false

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
                .tint(VehicleTheme.accent)
                .disabled(!cards.canApply)
                .accessibilityLabel("Apply card artwork")
            }
        }
        .sheet(isPresented: $showingImagePicker) {
            VehicleCardImagePicker { data in
                cards.setImageData(data)
            }
        }
        .onAppear {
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
                    message: "Do Apple Pay to see applied changes."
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
        guard !hasShownFirstScanAlert else {
            cards.scanCardsAndLoadArtworks()
            return
        }

        VehicleAlertPresenter.shared.showOK(
            title: "Scanning your cards.",
            message: "This will happen automatically. DO NOT leave Vehicle while scanning."
        ) {
            hasShownFirstScanAlert = true
            cards.scanCardsAndLoadArtworks()
        }
    }

    private var cardEditor: some View {
        GeometryReader { geometry in
            let cardWidth = min(max(geometry.size.width * 0.82, 250), 460)
            let cardHeight = cardWidth * 969.0 / 1536.0

            ScrollView(.vertical) {
                ZStack(alignment: .top) {
                    VStack(spacing: 20) {
                        if cards.cardIDs.isEmpty {
                            VehicleEmptyAlert(
                                title: "No saved cards!",
                                text: "Click scan button above to manage your cards’ overrides."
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
                            VStack(spacing: 9) {
                                cardArtwork(for: cardID, width: cardWidth, height: cardHeight)
                                    .accessibilityLabel("Choose artwork for card \(cardID)")

                                Text(cardID)
                                    .font(.system(size: 10, weight: .regular, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .frame(maxWidth: cardWidth + 20)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 15)
                .padding(.top, 8)
                .padding(.bottom, 18)
            }
            .scrollIndicators(.hidden)
        }
    }

    @ViewBuilder
    private func cardArtwork(for cardID: String, width: CGFloat, height: CGFloat) -> some View {
        let image = cards.displayedArtworkData(for: cardID).flatMap { UIImage(data: $0) }
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: width, height: height)
                    .clipped()
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                    Image(systemName: "creditcard")
                        .font(.system(size: 34, weight: .regular))
                        .foregroundStyle(.secondary)
                }
                .frame(width: width, height: height)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture {
            cards.selectCard(cardID)
            showingImagePicker = true
        }
        .overlay(alignment: .topTrailing) {
            Button {
                cards.clearCardData(for: cardID)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(.red)
                    .frame(width: 38, height: 38)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: Circle())
            .padding(8)
            .accessibilityLabel("Clear card data")
        }
        .buttonStyle(.plain)
    }
}

/// The same PHPicker-backed image selection used by Erosion's Card Editor.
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
                  provider.canLoadObject(ofClass: UIImage.self) else { return }
            provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
                guard let data = (object as? UIImage)?.pngData(), !data.isEmpty else { return }
                DispatchQueue.main.async {
                    self?.parent.completion?(data)
                }
            }
        }
    }
}
