import SwiftUI

struct PosterBoardSettingsView: View {
    @AppStorage("pbContainerPath") private var containerPath = ""
    @AppStorage("pbContainerPathSource") private var containerPathSource = ""
    @ObservedObject private var airlift = AirliftBridge.shared
    @StateObject private var poster = VehiclePosterManager.shared
    @State private var isResetting = false
    @State private var airliftReady = false
    @State private var isFetchingPath = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        List {
            Section {
                TextField("Container Path", text: $containerPath, axis: .vertical)

                Button("Fetch") {
                    Task { await fetchPath() }
                }
                // Fetch stays available while the asynchronous resolver runs.
            } header: {
                HeaderLabel("PosterBoard Hash", symbol: "photo.on.rectangle.angled")
            }

            Section {
                Button("Clear Imported") {
                    poster.cleanImported()
                }

                Button("Reset Collections", role: .destructive) {
                    reset(relativePath: VehiclePosterPaths.collectionsDescriptors, name: "Collections")
                }
                .disabled((!vehicleIsIOS26() && containerPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || isResetting || (vehicleIsIOS26() && !vehicleIsIOS273DB1OrLater() && !airliftReady))

                Button("Reset MercuryPoster", role: .destructive) {
                    reset(relativePath: VehiclePosterPaths.mercuryDescriptors, name: "MercuryPoster")
                }
                .disabled((!vehicleIsIOS26() && containerPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || isResetting || (vehicleIsIOS26() && !vehicleIsIOS273DB1OrLater() && !airliftReady))
            } header: {
                HeaderLabel("Settings", symbol: "gear")
            }
        }
        .navigationTitle("PosterBoard Settings")
        .navigationBarTitleDisplayMode(.inline)
        .task { refreshAirliftReadiness() }
        .onChange(of: airlift.pairingStatus) { _, _ in refreshAirliftReadiness() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshAirliftReadiness() }
        }
    }

    @MainActor
    private func refreshAirliftReadiness() {
        airliftReady = airlift.airliftFeatureReady()
    }

    @MainActor
    private func fetchPath() async {
        guard !isFetchingPath else { return }
        isFetchingPath = true
        defer { isFetchingPath = false }

        if vehicleIsIOS26() {
            guard airlift.airliftFeatureReady() else {
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to get PosterBoard path!",
                    message: "Check logs for more details."
                )
                return
            }
            guard let path = await airlift.findAppContainer(
                bundleID: "com.apple.PosterBoard",
                logFeature: "wallpapers"
            ), !path.isEmpty else {
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to get PosterBoard path!",
                    message: "Check logs for more details."
                )
                return
            }
            containerPath = path
            containerPathSource = "airlift"
            UserDefaults.standard.set(path, forKey: "pbContainerPath")
            UserDefaults.standard.set("airlift", forKey: "pbContainerPathSource")
            VehicleHaptics.soft()
            print("(pb) fetched PosterBoard container through Airlift")
            return
        }

        let resolution = await Task.detached(priority: .utility) {
            VehicleContainerPathResolver.resolve(
                bundleID: "com.apple.PosterBoard",
                allowHotd0gFallback: VehicleManager.launchHotd0gAvailable
            )
        }.value
        guard let resolution, !resolution.path.isEmpty else {
            print("(pb) PosterBoard container was not found through Worse Query or Hotd0g")
            VehicleAlertPresenter.shared.showOK(
                title: "Failed to get PosterBoard path!",
                message: "Check logs for more details."
            )
            return
        }

        containerPath = resolution.path
        containerPathSource = resolution.source.rawValue
        UserDefaults.standard.set(resolution.path, forKey: "pbContainerPath")
        UserDefaults.standard.set(resolution.source.rawValue, forKey: "pbContainerPathSource")
        print("(pb) fetched PosterBoard container through \(resolution.source.rawValue)")
        VehicleHaptics.soft()
    }

    private func reset(relativePath: String, name: String) {
        guard !isResetting else { return }
        isResetting = true
        if vehicleIsIOS26() && !vehicleIsIOS273DB1OrLater() {
            Task { @MainActor in
                let succeeded = await poster.resetRemoteAirlift(relativePath: relativePath)
                isResetting = false
                if succeeded {
                    print("(pb) reset \(name) via Airlift")
                    VehicleHaptics.soft()
                } else {
                    VehicleAlertPresenter.shared.showOK(
                        title: "Failed to reset \(name)!",
                        message: "Airlift could not reset the remote descriptor directory. Check Logs."
                    )
                }
            }
            return
        }
        defer { isResetting = false }
        let root = URL(fileURLWithPath: containerPath, isDirectory: true)
            .appendingPathComponent(relativePath, isDirectory: true)
        let hotd0gAvailable = VehicleManager.launchHotd0gAvailable
        let access = VehicleContainerPathResolver.grantAccess(
            path: root.path,
            preferHotd0g: hotd0gAvailable && vehicleIsIOS273DB1OrLater(),
            allowHotd0g: hotd0gAvailable
        )
        guard access.0 else {
            print("(pb) failed to access \(name): \(access.2)")
            VehicleAlertPresenter.shared.showOK(
                title: "Failed to reset \(name)!",
                message: "Worse Query could not grant access. Check logs for more info."
            )
            return
        }
        defer { if access.1 >= 0 { releaseSandboxAccess(access.1) } }
        do {
            let contents = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            for item in contents { try fm.removeItem(at: item) }
            print("(pb) reset \(name)")
            VehicleHaptics.soft()
        } catch {
            print("(pb) failed to reset \(name): \(error.localizedDescription)")
            VehicleAlertPresenter.shared.showOK(title: "Failed to reset \(name)!", message: "Check logs for more info.")
        }
    }
}
