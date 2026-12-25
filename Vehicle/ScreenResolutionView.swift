import SwiftUI

struct ScreenResolutionView: View {
    @EnvironmentObject private var vehicleManager: VehicleManager
    @StateObject private var model = VehicleScreenResolutionModel.shared

    var body: some View {
        List {
            Section {
                LabeledContent("Device", value: model.deviceName)
                LabeledContent("Current", value: model.currentResolution)
                    .monospacedDigit()
                LabeledContent("Original", value: model.originalResolution)
                    .monospacedDigit()
            } header: {
                HeaderLabel("Device", symbol: "iphone")
            }

            Section {
                TextField("Width", text: Binding(
                    get: { model.widthText },
                    set: { model.editWidth($0) }
                ))
                .keyboardType(.numberPad)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .multilineTextAlignment(.leading)
                .monospacedDigit()

                TextField("Height", text: Binding(
                    get: { model.heightText },
                    set: { model.editHeight($0) }
                ))
                .keyboardType(.numberPad)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .multilineTextAlignment(.leading)
                .monospacedDigit()

                Picker("Presets", selection: Binding(
                    get: { model.selectedPresetID },
                    set: { model.selectPreset($0) }
                )) {
                    Text("Default").tag("Default")
                    ForEach(model.presets) { preset in
                        Text(preset.title).tag(preset.id)
                    }
                }
                .disabled(model.isBusy || !model.isLoaded)
            } header: {
                HeaderLabel("Resolution", symbol: "gear")
            }
        }
        .navigationTitle("Resolution")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    resetResolution()
                } label: {
                    Image(systemName: "arrow.circlepath")
                        .foregroundStyle(Color(uiColor: .label))
                }
                .tint(Color(uiColor: .label))
                .disabled(model.isBusy || !model.isLoaded)
                .accessibilityLabel("Reset resolution")

                Button {
                    applyResolution()
                } label: {
                    Image(systemName: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                // Keep Apply enabled while the initial read is being prepared;
                // the action still validates the dimensions before writing.
                .disabled(model.isBusy && model.isLoaded)
                .accessibilityLabel("Apply resolution")
            }
        }
        .task {
            await model.loadInitialStateBeforeOpening()
        }
    }

    private func applyResolution() {
        Task { @MainActor in
            let result = await model.apply()
            switch result {
            case .success:
                VehicleAlertPresenter.shared.showCancelAndRespringPrompt(
                    title: "Successfully applied resolution!",
                    message: "Respring your device to take applied changes.",
                    onRespring: { vehicleManager.shouldRespring = true }
                )
            case .failure(let error):
                print("(rs) apply failed: \(error.localizedDescription)")
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to apply resolution!",
                    message: "Check logs for more info."
                )
            }
        }
    }

    private func resetResolution() {
        Task { @MainActor in
            let result = await model.reset()
            switch result {
            case .success:
                VehicleAlertPresenter.shared.showCancelAndRespringPrompt(
                    title: "Successfully reseted resolution!",
                    message: "Respring your device to take changes. If it doesn’t help — reboot your device.",
                    onRespring: { vehicleManager.shouldRespring = true }
                )
            case .failure(let error):
                print("(rs) reset failed: \(error.localizedDescription)")
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to reset resolution!",
                    message: "Check logs for more info."
                )
            }
        }
    }
}
