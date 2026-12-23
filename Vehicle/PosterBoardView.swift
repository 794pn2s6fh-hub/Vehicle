import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PosterBoardView: View {
    @Environment(\.vehicleAccentColor) private var accentColor
    @StateObject private var poster = VehiclePosterManager.shared
    @AppStorage("pbContainerPath") private var containerPath = ""
    @AppStorage("pbSelectedImportPathsData") private var selectedImportPathsData = Data()
    @State private var showingImporter = false
    @State private var showingSettings = false
    @State private var isApplying = false

    private var selectedImportPaths: [String] {
        get { (try? JSONDecoder().decode([String].self, from: selectedImportPathsData)) ?? [] }
        nonmutating set { selectedImportPathsData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    private var selectedItems: [VehicleImportedWallpaper] {
        poster.imports.filter { selectedImportPaths.contains($0.id.path) }
    }

    private var applyDisabled: Bool {
        (!vehicleIsIOS26() && containerPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            || selectedItems.isEmpty
            || isApplying
    }

    var body: some View {
        ZStack {
            List {
                Section {
                    Button("Open PosterBoard") {
                        VehiclePosterBoardLauncher.open()
                    }

                    Button("Import") {
                        showingImporter = true
                    }
                } header: {
                    HeaderLabel("Actions", symbol: "gearshape")
                }

                Section {
                    if poster.imports.isEmpty {
                        VehicleEmptyAlert(
                            title: "No imported wallpapers!",
                            text: "Import .tendies to apply custom wallpapers."
                        )
                    } else {
                        ForEach(poster.imports) { item in
                            let isSelected = selectedImportPaths.contains(item.id.path)
                            Button {
                                withAnimation(.snappy(duration: 0.12)) {
                                    if isSelected {
                                        selectedImportPaths.removeAll { $0 == item.id.path }
                                    } else {
                                        selectedImportPaths.append(item.id.path)
                                    }
                                }
                            } label: {
                                HStack {
                                    Text(item.names)
                                        .foregroundStyle(.primary)
                                    Spacer(minLength: 12)
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 19, weight: .semibold))
                                            .foregroundStyle(accentColor)
                                            .transition(.symbolEffect(.drawOn, options: .speed(3)))
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .onDelete { offsets in
                            let removedItems = offsets.map { poster.imports[$0] }
                            withAnimation {
                                let removedPaths = Set(removedItems.map { $0.id.path })
                                selectedImportPaths.removeAll { removedPaths.contains($0) }
                                poster.deleteImported(removedItems)
                            }
                        }
                    }
                } header: {
                    HeaderLabel("Imported", symbol: "arrow.down.to.line")
                }
            }
        }
        .navigationTitle("Wallpapers")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showingSettings = true
                } label: {
                    Image(systemName: "gear")
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(Color(uiColor: .label))
                }
                .tint(Color(uiColor: .label))
                .accessibilityLabel("PosterBoard Settings")

                Button {
                    applySelectedWallpapers()
                } label: {
                    Image(systemName: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .tint(accentColor)
                .disabled(applyDisabled)
                .accessibilityLabel("Apply selected wallpapers")
            }
        }
        .navigationDestination(isPresented: $showingSettings) {
            PosterBoardSettingsView()
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.zip, .tendies]
        ) { result in
            poster.importWallpaper(result)
        }
        .onAppear {
            poster.refresh()
            let availablePaths = Set(poster.imports.map { $0.id.path })
            selectedImportPaths.removeAll { !availablePaths.contains($0) }
        }
    }

    private func applySelectedWallpapers() {
        guard !applyDisabled else { return }
        isApplying = true
        Task { @MainActor in
            defer { isApplying = false }
            do {
                if vehicleIsIOS26() {
                    try await poster.applySelectedAirlift(selectedItems)
                } else {
                    try poster.applySelected(selectedItems, containerPath: containerPath)
                }
                VehicleHaptics.soft()
                VehicleAlertPresenter.shared.showAction(
                    title: "Successfully applied wallpapers!",
                    message: "Open PosterBoard and close it from app switcher to see changes.",
                    actionTitle: "Open PosterBoard",
                    action: { VehiclePosterBoardLauncher.open() }
                )
            } catch {
                print("(pb) failed to apply selected wallpapers: \(error.localizedDescription)")
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to apply Tweaks!",
                    message: "Check logs for more info."
                )
            }
        }
    }
}

private enum VehiclePosterBoardLauncher {
    static func open() {
        guard let workspaceClass = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type,
              let workspace = workspaceClass
                .perform(NSSelectorFromString("defaultWorkspace"))?
                .takeUnretainedValue() as? NSObject else {
            print("(pb) could not access LSApplicationWorkspace")
            return
        }

        let result = workspace.perform(
            NSSelectorFromString("openApplicationWithBundleID:"),
            with: "com.apple.PosterBoard"
        )
        if result == nil {
            print("(pb) LSApplicationWorkspace did not open com.apple.PosterBoard")
        }
    }
}

extension UTType {
    static let tendies = UTType(exportedAs: "com.ceoca.vehicle.tendies", conformingTo: .zip)
}
