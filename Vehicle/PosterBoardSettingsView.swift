import SwiftUI

struct PosterBoardSettingsView: View {
    @AppStorage("pbContainerPath") private var containerPath = ""
    @AppStorage("pbContainerPathSource") private var containerPathSource = ""
    @AppStorage("vehicle.worseQueryHashFetching") private var worseQueryFetching = false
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
                .disabled(isFetchingPath || (!worseQueryFetching && vehicleIsIOS27OrLater() && !airliftReady))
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
                .disabled((!vehicleIsIOS26() && containerPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || isResetting || (vehicleIsIOS26() && !airliftReady))

                Button("Reset MercuryPoster", role: .destructive) {
                    reset(relativePath: VehiclePosterPaths.mercuryDescriptors, name: "MercuryPoster")
                }
                .disabled((!vehicleIsIOS26() && containerPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || isResetting || (vehicleIsIOS26() && !airliftReady))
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

        if worseQueryFetching {
            let path = await Task.detached(priority: .utility) {
                fsHandlers.getContainerPathWithWorseQuery(forMatch: "com.apple.PosterBoard")
            }.value

            guard !path.isEmpty else {
                print("(pb) Worse Query fetch failed for com.apple.PosterBoard")
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to get PosterBoard path!",
                    message: "Worse Query could not locate the PosterBoard container. Check Logs."
                )
                return
            }

            containerPath = path
            containerPathSource = "worse_query"
            UserDefaults.standard.set(path, forKey: "pbContainerPath")
            UserDefaults.standard.set("worse_query", forKey: "pbContainerPathSource")
            print("(pb) Worse Query fetched PosterBoard container path: \(path)")
            VehicleHaptics.soft()
            return
        }

        guard airlift.airliftFeatureReady() else {
            var reasons: [String] = []
            if !NetworkStatus.loopbackVPNUp() { reasons.append("LocalDevVPN is not connected") }
            if !AirliftBridge.shared.hasPairing() { reasons.append("pairing file is missing or empty") }
            print("(pb) InstallationProxy fetch failed: \(reasons.joined(separator: "; "))")
            VehicleAlertPresenter.shared.showOK(
                title: "Failed to get PosterBoard path!",
                message: "Check logs for more details."
            )
            return
        }

        let path: String?
        if vehicleIsIOS26() {
            path = await airlift.findAppContainer(bundleID: "com.apple.PosterBoard", logFeature: "wallpapers")
        } else {
            path = await VehiclePosterBoardPathResolver.installationProxy()
        }
        guard let path, !path.isEmpty else {
            VehicleAlertPresenter.shared.showOK(
                title: "Failed to get PosterBoard path!",
                message: "Check logs for more details."
            )
            return
        }

        containerPath = path
        containerPathSource = vehicleIsIOS26() ? "airlift" : "installationProxy"
        print("(pb) fetched and saved PosterBoard container path (\(containerPathSource))")
    }

    private func reset(relativePath: String, name: String) {
        guard !isResetting else { return }
        isResetting = true
        if vehicleIsIOS26() {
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
        let access = wq.grantAccess(path: root.path)
        guard access.0, access.1 >= 0 else {
            print("(pb) failed to access \(name): \(access.2)")
            VehicleAlertPresenter.shared.showOK(
                title: "Failed to reset \(name)!",
                message: "Worse Query could not grant access. Check logs for more info."
            )
            return
        }
        defer { releaseSandboxAccess(access.1) }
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
