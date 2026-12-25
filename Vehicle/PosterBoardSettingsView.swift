import SwiftUI

struct PosterBoardSettingsView: View {
    @AppStorage("pbContainerPath") private var containerPath = ""
    @AppStorage("pbContainerPathSource") private var containerPathSource = ""
    @StateObject private var poster = VehiclePosterManager.shared
    @State private var isResetting = false
    @State private var isFetchingPath = false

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
                .disabled(containerPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isResetting)

                Button("Reset MercuryPoster", role: .destructive) {
                    reset(relativePath: VehiclePosterPaths.mercuryDescriptors, name: "MercuryPoster")
                }
                .disabled(containerPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isResetting)
            } header: {
                HeaderLabel("Settings", symbol: "gear")
            }
        }
        .navigationTitle("PosterBoard Settings")
        .navigationBarTitleDisplayMode(.inline)
    }

    @MainActor
    private func fetchPath() async {
        guard !isFetchingPath else { return }
        isFetchingPath = true
        defer { isFetchingPath = false }

        let path = await Task.detached(priority: .userInitiated) {
            VehicleContainerAccess.resolveContainer(
                bundleID: "com.apple.PosterBoard",
                defaultsKey: "pbContainerPath",
                forceRefresh: true
            )
        }.value

        guard let path, !path.isEmpty else {
            print("(pb) PosterBoard container was not found through ContainerAccess")
            VehicleAlertPresenter.shared.showOK(
                title: "Failed to get PosterBoard path!",
                message: "Could not resolve the PosterBoard container. Please retry Fetch."
            )
            return
        }

        containerPath = path
        containerPathSource = "container-access"
        UserDefaults.standard.set(path, forKey: "pbContainerPath")
        UserDefaults.standard.set("container-access", forKey: "pbContainerPathSource")
        print("(pb) fetched PosterBoard container through ContainerAccess")
        VehicleHaptics.soft()
    }

    private func reset(relativePath: String, name: String) {
        guard !isResetting else { return }
        isResetting = true
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) { () -> (Bool, String, String?) in
                guard let container = VehicleContainerAccess.resolveContainer(
                    bundleID: "com.apple.PosterBoard",
                    defaultsKey: "pbContainerPath"
                ) else {
                    return (false, "Could not resolve the PosterBoard container through ContainerManager metadata.", nil)
                }

                let target = URL(fileURLWithPath: container, isDirectory: true)
                    .appendingPathComponent(relativePath, isDirectory: true)
                do {
                    // Reset the selected PosterBoard descriptor directory.
                    let contents = try FileManager.default.contentsOfDirectory(
                        at: target,
                        includingPropertiesForKeys: nil
                    )
                    for item in contents {
                        try FileManager.default.removeItem(at: item)
                    }
                    return (true, "", container)
                } catch {
                    return (false, error.localizedDescription, container)
                }
            }.value

            isResetting = false
            if result.0 {
                containerPath = result.2 ?? containerPath
                containerPathSource = "container-access"
                print("(pb) reset \(name)")
                VehicleHaptics.soft()
            } else {
                print("(pb) failed to reset \(name): \(result.1)")
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to reset \(name)!",
                    message: result.1.isEmpty ? "The selected directory could not be reset." : result.1
                )
            }
        }
    }
}
