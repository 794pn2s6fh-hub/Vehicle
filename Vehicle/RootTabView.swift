import SwiftUI
import UniformTypeIdentifiers
import PartyUI

struct RootTabView: View {
    @StateObject private var manager = VehicleManager.shared
    @State private var showingSettings = false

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
            .allowsHitTesting(!vehicleIsUnsupportedBuild())

            if vehicleIsUnsupportedBuild() {
                VehicleUnsupportedBuildGateView()
                    .zIndex(1000)
            }

            if manager.shouldRespring {
                RespringView()
                    .brightness(-1.0)
                    .ignoresSafeArea()
                    .zIndex(10)
            }
        }
    }
}

private struct HomeView: View {
    @ObservedObject private var airlift = AirliftBridge.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var airliftReady = false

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
            }

            Section {
                NavigationLink("Custom Keypads", destination: CustomKeypadsView())

                if !vehicleIsIOS272OrLater() {
                    airliftFeatureRow("Cards Overwrite", enabled: airliftReady) {
                        CardsOverwriteView()
                    }
                    airliftFeatureRow("Home Screen Layouts", enabled: airliftReady) {
                        LayoutsView()
                    }
                }
            } header: {
                HeaderLabel("Userspace", symbol: "house")
            }
            .disabled(homeSectionsLocked)

            Section {
                if !vehicleIsIOS26() {
                    NavigationLink("MobileGestalt", destination: MobileGestaltView())
                }
                NavigationLink("PosterBoard", destination: PosterBoardView())
                if !vehicleIsIOS26() {
                    NavigationLink("Config", destination: ConfigView())
                }
            } header: {
                HeaderLabel("System", symbol: "gear")
            }
            .disabled(homeSectionsLocked)
        }
        .task {
            refreshAirliftReadiness()
        }
        .onChange(of: airlift.pairingStatus) { _, _ in refreshAirliftReadiness() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshAirliftReadiness() }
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

private struct VehicleSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var manager: VehicleManager
    @ObservedObject private var airlift = AirliftBridge.shared

    @AppStorage("atomic_write") private var persistAfterReboot = true
    @AppStorage("vehicle.worseQueryHashFetching") private var worseQueryFetching = false

    @State private var showingPairingImporter = false

    private var creditsFooter: AttributedString {
        var prefix = AttributedString("This app was made by ")
        prefix.foregroundColor = .secondary

        var author = AttributedString("ceoca")
        author.foregroundColor = VehicleTheme.accent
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
                    Button {
                        showingPairingImporter = true
                    } label: {
                        HStack {
                            Text("Import Pairing File")
                                .foregroundStyle(airlift.hasPairing() ? Color(uiColor: .tertiaryLabel) : VehicleTheme.accent)
                            Spacer()
                            if PairingController.hasValidPairingFile() {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.green)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .disabled(airlift.hasPairing())

                    Button(role: .destructive) {
                        airlift.deletePairing()
                    } label: {
                        Text("Delete Pairing File")
                    }
                    .disabled(!airlift.hasPairing())
                } header: {
                    HeaderLabel("Pairing", symbol: "doc.text")
                }

                Section {
                    Toggle("Persist after Reboot", isOn: $persistAfterReboot)
                    Toggle("worse_query fetching", isOn: $worseQueryFetching)
                } header: {
                    HeaderLabel("Settings", symbol: "gear")
                } footer: {
                    Text("Persist after Reboot will keep your MobileGestalt tweaks enabled even after reboot.")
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
                        description: "Airlift & worse_query sandbox escapes",
                        url: "https://github.com/0xjohnnydev"
                    )
                    VehicleLinkCreditCell(
                        image: Image("CreditForcequit"),
                        name: "forcequitOS",
                        description: "worse_query sandbox escape & pathleak",
                        url: "https://github.com/forcequitOS"
                    )
                    VehicleLinkCreditCell(
                        image: Image("CreditMak5er"),
                        name: "Mak5er",
                        description: "Airlift on-device",
                        url: "https://github.com/mak5er"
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

/// Erosion's app-information cell layout, using Vehicle's supplied artwork and metadata.
private struct VehicleAppInfoCell: View {
    var body: some View {
        HStack(spacing: 14) {
            VehicleAppIconCell(image: Image("VehicleAboutIcon"))
            VStack(alignment: .leading) {
                Text("Vehicle")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.white)
                Text("v1.0")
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

private struct VehicleUnsupportedBuildGateView: View {
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 18) {
                Text("Your iOS version is NOT supported!")
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                Text("Tweaks probably won’t apply. Please leave this app.")
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.72))
                Button("Exit") {
                    exitinator()
                }
                .font(.headline)
                .frame(minWidth: 132)
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .padding(.top, 8)
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .ignoresSafeArea()
        .statusBarHidden(true)
    }
}
