import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PartyUI

struct RootTabView: View {
    @StateObject private var manager = VehicleManager.shared
    @State private var showingSettings = false
    @AppStorage(VehicleTheme.accentDefaultsKey) private var accentHex = VehicleTheme.defaultAccentHex

    private var accentColor: Color { VehicleTheme.color(fromHex: accentHex) }

    var body: some View {
        ZStack {
            NavigationStack {
                HomeView()
                    .navigationTitle("Vehicle")
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                showingSettings = true
                            } label: {
                                Image(systemName: "gear")
                                    .symbolRenderingMode(.monochrome)
                                    .foregroundStyle(Color(uiColor: .label))
                            }
                            .tint(Color(uiColor: .label))
                            .accessibilityLabel("Settings")
                        }
                    }
            }
            .environmentObject(manager)
            .sheet(isPresented: $showingSettings) {
                VehicleSettingsView()
                    .environmentObject(manager)
            }

            if manager.shouldRespring {
                RespringView()
                    .brightness(-1.0)
                    .ignoresSafeArea()
                    .zIndex(10)
            }
        }
        .environment(\.vehicleAccentColor, accentColor)
        .tint(accentColor)
    }
}

private struct HomeView: View {
    @EnvironmentObject private var manager: VehicleManager
    @ObservedObject private var airlift = AirliftBridge.shared
    @ObservedObject private var cards = CardsOverwriteManager.shared
    @ObservedObject private var toneManager = AirBeepToneManager.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var airliftReady = false
    @State private var showingCarrierPicker = false
    @AppStorage(VehicleTheme.accentDefaultsKey) private var accentHex = VehicleTheme.defaultAccentHex

    private var accentColor: Color { VehicleTheme.color(fromHex: accentHex) }

    private var carrierBookmarkFooter: AttributedString {
        var prefix = AttributedString("If you have problems with career bookmark, try ")
        prefix.foregroundColor = .secondary

        var action = AttributedString("opening folder")
        action.foregroundColor = accentColor
        action.link = URL(string: "vehicle://carrier-folder")

        var suffix = AttributedString(" (any from On My iPhone).")
        suffix.foregroundColor = .secondary
        return prefix + action + suffix
    }

    private var homeSectionsLocked: Bool {
        vehicleIsIOS26() && !airliftReady
    }

    var body: some View {
        List {
            Section {
                LogView()
                    .modifier(TerminalPlatter())
            } header: {
                HeaderLabel("Logs", symbol: "terminal")
            } footer: {
                Text(carrierBookmarkFooter)
            }

            if manager.hotd0gAvailable {
                Section {
                    NavigationLink("Liquid Glass", destination: LiquidGlassView())
                    NavigationLink("Screen Resolution", destination: ScreenResolutionView())
                } header: {
                    HeaderLabel("SpringBoard", symbol: "apps.iphone")
                }
            }

            Section {
                NavigationLink("Custom Keypads", destination: CustomKeypadsView())

                if manager.hotd0gAvailable {
                    if UIDevice.current.userInterfaceIdiom != .pad {
                        NavigationLink("Cards Overwrite", destination: CardsOverwriteView())
                    }
                    airliftFeatureRow("Home Screen Layouts", enabled: true) {
                        LayoutsView()
                    }
                }
            } header: {
                HeaderLabel("Userspace", symbol: "house")
            }

            Section {
                if vehicleIsIOS26() || vehicleIsIOS273DB1OrLater() || manager.hasActiveAppGroup {
                    NavigationLink("MobileGestalt", destination: MobileGestaltView())
                }
                if manager.hotd0gAvailable {
                    NavigationLink("Miscellaneous", destination: SystemTweaksView())
                }
                NavigationLink("PosterBoard", destination: PosterBoardView())
                    .disabled(homeSectionsLocked)
                let usesHotd0gForConfig = vehicleIsIOS26() || vehicleIsIOS273DB2OrLater()
                if usesHotd0gForConfig ? manager.hotd0gAvailable : manager.hasActiveAppGroup {
                    NavigationLink("Config", destination: ConfigView())
                }
            } header: {
                HeaderLabel("System", symbol: "gear")
            }

            if manager.hotd0gAvailable {
                Section {
                    NavigationLink("Icon Themes", destination: IconThemesView())
                    NavigationLink("Recording Tones", destination: AirBeepView())
                } header: {
                    HeaderLabel("Apps", symbol: "app")
                }

                Section {
                    NavigationLink("Status Bar", destination: StatusBarView())
                } header: {
                    HeaderLabel("Control Center", symbol: "switch.2")
                }
            }
        }
        .task {
            if manager.hotd0gAvailable {
                // Start every existing device scan independently at app launch.
                // Each section keeps its own latch; there is no cross-section
                // callback chain and no scan waits for another one to finish.
                cards.startAutomaticCardScanAtLaunch()
                VehicleSpringBoardModel.shared.startInitialLoadAtLaunch()
                VehicleIconThemeModel.shared.startAutomaticRefreshAtLaunch()
                VehicleSystemTweaksLaunchScan.shared.startAtLaunch()
                toneManager.startInitialDeviceStateCheckIfNeeded()
                StatusBarModel.shared.startIconSizeLoadAtLaunch()
            }
            manager.refreshAppGroupStatus()
            refreshAirliftReadiness()
        }
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == "vehicle", url.host == "carrier-folder" else {
                return .systemAction
            }
            showingCarrierPicker = true
            return .handled
        })
        .sheet(isPresented: $showingCarrierPicker) {
            VehicleHotd0gCarrierPicker { url in
                VehicleHotd0gCarrierBookmark.save(url: url)
            }
        }
        .onChange(of: airlift.pairingStatus) { _, _ in refreshAirliftReadiness() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                refreshAirliftReadiness()
            }
        }
    }

    @MainActor
    private func refreshAirliftReadiness() {
        let ready = airlift.airliftFeatureReady()
        guard ready != airliftReady else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            airliftReady = ready
        }
    }

    @ViewBuilder
    private func airliftFeatureRow<Destination: View>(
        _ title: String,
        enabled: Bool,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink(destination: destination()) {
            HStack(spacing: 16) {
                Text(title)
                    .foregroundStyle(enabled ? Color.primary : Color.secondary)
                Spacer(minLength: 12)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

private struct FileAccessView: View {
    var body: some View {
        List {}
            .navigationTitle("File Access")
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct VehicleSettingsView: View {
    private var accentColor: Color { VehicleTheme.color(fromHex: accentHex) }

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var manager: VehicleManager
    @ObservedObject private var airlift = AirliftBridge.shared

    @AppStorage("atomic_write") private var persistAfterReboot = true
    @AppStorage("vehicle.layouts.ignoreValidity") private var ignoreLayoutsValidity = false
    @AppStorage("vehicle.cardsOverwrite.stretchImages") private var stretchCardImages = false
    @AppStorage(VehicleTheme.accentDefaultsKey) private var accentHex = VehicleTheme.defaultAccentHex
    @State private var showingPairingImporter = false

    private var accentColorBinding: Binding<Color> {
        Binding(
            get: { VehicleTheme.color(fromHex: accentHex) },
            set: { newColor in
                guard let hex = VehicleTheme.permittedHex(from: newColor) else { return }
                accentHex = hex
            }
        )
    }

    private var creditsFooter: AttributedString {
        var prefix = AttributedString("This app was made by ")
        prefix.foregroundColor = .secondary

        var author = AttributedString("ceoca")
        author.foregroundColor = accentColor
        author.link = URL(string: "https://t.me/usrlibexec")

        var suffix = AttributedString(".")
        suffix.foregroundColor = .secondary
        return prefix + author + suffix
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Link(destination: URL(string: "https://github.com/794pn2s6fh-hub/Vehicle.git")!) {
                        VehicleAppInfoCell()
                    }
                    .tint(.white)
                } header: {
                    HeaderLabel("Information", symbol: "info.circle")
                }

                Section {
                    HStack {
                        Text("Accent Color")
                        Spacer()
                        ColorPicker("", selection: accentColorBinding, supportsOpacity: true)
                            .labelsHidden()
                    }
                    Button("Reset Color") {
                        accentHex = VehicleTheme.defaultAccentHex
                    }
                } header: {
                    HeaderLabel("Appearance", symbol: "paintbrush")
                }

                Section {
                    Toggle("mg Persist after Reboot", isOn: $persistAfterReboot)
                    Toggle("Ignore Layouts Validity", isOn: $ignoreLayoutsValidity)
                    Toggle("Stretch Card Images", isOn: $stretchCardImages)
                } header: {
                    HeaderLabel("Settings", symbol: "gear")
                }

                Section {
                    VehicleLinkCreditCell(
                        image: Image("CreditJailbreakParty"),
                        name: "jailbreak.party",
                        description: "Erosion & Party UI",
                        url: "https://github.com/jailbreakdotparty"
                    )
                    VehicleLinkCreditCell(
                        image: Image("CreditJohnny"),
                        name: "0xjohnny",
                        description: "worse_query sandbox escape",
                        url: "https://github.com/0xjohnnydev"
                    )
                    VehicleLinkCreditCell(
                        image: Image("CreditForcequit"),
                        name: "forcequitOS",
                        description: "worse_query sandbox escape & pathleak",
                        url: "https://github.com/forcequitOS"
                    )
                    VehicleLinkCreditCell(
                        image: Image("CreditLostfnm"),
                        name: "lostfnm",
                        description: "hotd0g sandbox escape",
                        url: "https://github.com/lostfnm"
                    )
                    VehicleLinkCreditCell(
                        image: Image("CreditHuami1314"),
                        name: "huami1314",
                        description: "Facet & splork",
                        url: "https://github.com/huami1314"
                    )
                    VehicleLinkCreditCell(
                        image: Image("CreditRooootdev"),
                        name: "rooootdev",
                        description: "BlobSwap",
                        url: "https://github.com/rooootdev"
                    )
                    VehicleLinkCreditCell(
                        image: Image("CreditJondie"),
                        name: "Jond_ie",
                        description: "ResSet 27",
                        url: "https://github.com/Jond-ie"
                    )
                    VehicleLinkCreditCell(
                        image: Image("CreditMikasa"),
                        name: "Mikasa-san",
                        description: "Samae & a lot of tweaks",
                        url: "https://github.com/Mikasa-san"
                    )
                } header: {
                    HeaderLabel("Credits", symbol: "heart.fill")
                } footer: {
                    Text(creditsFooter)
                }

                Section {
                    Button("Respring") {
                        manager.shouldRespring = true
                        dismiss()
                    }
                } header: {
                    HeaderLabel("Actions", symbol: "gearshape")
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .foregroundStyle(Color(uiColor: .label))
                    }
                    .tint(Color(uiColor: .label))
                    .accessibilityLabel("Close")
                }
            }
            .fileImporter(
                isPresented: $showingPairingImporter,
                allowedContentTypes: [.propertyList, .data],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    airlift.importPairingFile(from: url)
                    if !PairingController.hasValidPairingFile() {
                        VehicleAlertPresenter.shared.showOK(
                            title: "Pairing",
                            message: airlift.pairingStatus.isEmpty ? "Could not import pairing file." : airlift.pairingStatus
                        )
                    }
                case .failure(let error):
                    airlift.importPairingFileError(error)
                    VehicleAlertPresenter.shared.showOK(
                        title: "Pairing",
                        message: "Import cancelled or failed: \(error.localizedDescription)"
                    )
                }
            }
        }
    }
}


/// BlobSwap-style, security-scoped carrier folder bookmark.
/// The selected bookmark is an optional override; Hotd0g retains its original
/// automatic iCloud Drive carrier as a fallback.
@MainActor
enum VehicleHotd0gCarrierBookmark {
    private static let defaultsKey = "carrier_bm"
    private static var activeURL: URL?

    static func restoreSavedBookmark() {
        guard let bookmark = UserDefaults.standard.data(forKey: defaultsKey) else {
            hd_set_carrier_bookmark(nil)
            return
        }

        var stale = false
        guard let url = try? URL(
            resolvingBookmarkData: bookmark,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ), !stale, url.startAccessingSecurityScopedResource() else {
            hd_set_carrier_bookmark(nil)
            return
        }

        activeURL = url
        hd_set_carrier_bookmark(bookmark)
    }

    static func save(url: URL) {
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            print("(hd) selected carrier is not a directory")
            return
        }

        guard url.startAccessingSecurityScopedResource() else {
            print("(hd) failed to start security-scoped access for selected carrier")
            return
        }

        do {
            let bookmark = try url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            if let activeURL, activeURL != url {
                activeURL.stopAccessingSecurityScopedResource()
            }
            activeURL = url
            UserDefaults.standard.set(bookmark, forKey: defaultsKey)
            hd_set_carrier_bookmark(bookmark)
        } catch {
            url.stopAccessingSecurityScopedResource()
            print("(hd) failed to save carrier bookmark: \(error.localizedDescription)")
            VehicleAlertPresenter.shared.showOK(
                title: "Failed to save folder bookmark!",
                message: "Check logs for more info."
            )
        }
    }
}

private struct VehicleHotd0gCarrierPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let parent: VehicleHotd0gCarrierPicker

        init(_ parent: VehicleHotd0gCarrierPicker) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            parent.onPick(url)
            parent.dismiss()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.dismiss()
        }
    }
}

/// Erosion's app-information cell layout, using Vehicle's supplied artwork and metadata.
private struct VehicleAppInfoCell: View {
    var body: some View {
        HStack(spacing: 14) {
            VehicleAppIconCell(image: Image("VehicleAboutIcon"))
            VStack(alignment: .leading) {
                Text("Vehicle")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.white)
                Text("v1.2")
                    .foregroundStyle(Color.white)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Erosion's AppIconCell, with the supplied Vehicle icon.
private struct VehicleAppIconCell: View {
    var image: Image

    var body: some View {
        if #available(iOS 19.0, *) {
            image
                .resizable()
                .scaledToFit()
                .frame(width: 64, height: 64)
                .background(Color(.systemGray6))
                .clipShape(.rect(cornerRadius: 18))
                .glassEffect(.regular, in: .rect(cornerRadius: 18))
        } else {
            image
                .resizable()
                .scaledToFit()
                .frame(width: 64, height: 64)
                .background(Color(.systemGray5))
                .clipShape(.rect(cornerRadius: 14))
                .overlay {
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(Color.secondary.opacity(0.2), lineWidth: 1.5)
                }
        }
    }
}

/// Direct adaptation of Erosion's LinkCreditCell; layout and interaction are retained.
private struct VehicleLinkCreditCell: View {
    var image: Image
    var name: String
    var description: String
    var url: String
    @Environment(\.openURL) private var openURL

    private var iconSpacing: CGFloat {
        if #available(iOS 19.0, *) { return 14 }
        return 16
    }

    var body: some View {
        Button {
            guard let destination = URL(string: url) else { return }
            openURL(destination)
        } label: {
            HStack(spacing: iconSpacing) {
                VehicleLinkCreditIcon(image: image)
                VStack(alignment: .leading) {
                    Text(name)
                        .fontWeight(.semibold)
                    Text(description)
                        .multilineTextAlignment(.leading)
                        .font(.subheadline)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !url.isEmpty {
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .imageScale(.small)
                }
            }
        }
        .foregroundStyle(Color(.label))
    }
}

/// Erosion's LinkCreditIcon, preserving its iOS 19 glass treatment.
private struct VehicleLinkCreditIcon: View {
    var image: Image

    var body: some View {
        if #available(iOS 19.0, *) {
            image
                .resizable()
                .scaledToFit()
                .frame(width: 40, height: 40)
                .background(Color(.systemGray6))
                .clipShape(.capsule)
                .glassEffect(.regular, in: .capsule)
        } else {
            image
                .resizable()
                .scaledToFit()
                .frame(width: 40, height: 40)
                .background(Color(.systemGray6))
                .clipShape(.rect(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.primary.opacity(0.2), lineWidth: 1)
                }
        }
    }
}
