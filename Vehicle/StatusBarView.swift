import SwiftUI

struct StatusBarView: View {
    @EnvironmentObject private var manager: VehicleManager
    @StateObject private var model = StatusBarModel.shared

    var body: some View {
        List {
            Section {
                Toggle("Custom Carrier Text", isOn: $model.config.carrierOn)
                if model.config.carrierOn {
                    TextField("Text", text: $model.config.carrier)
                        .textInputAutocapitalization(.never)
                }

                Toggle("Custom Secondary Carrier Text", isOn: $model.config.secondaryCarrierOn)
                if model.config.secondaryCarrierOn {
                    TextField("Text", text: $model.config.secondaryCarrier)
                        .textInputAutocapitalization(.never)
                }

                if model.usesArchive {
                    Picker("Network", selection: $model.config.cellularType) {
                        Text("5G").tag(10)
                        Text("5GA").tag(15)
                        Text("5G+").tag(11)
                        Text("5G UW").tag(12)
                        Text("5G UC").tag(13)
                        Text("5GE").tag(7)
                        Text("4G").tag(5)
                        Text("LTE").tag(6)
                        Text("LTE-A").tag(8)
                        Text("LTE+").tag(9)
                        Text("3G").tag(4)
                        Text("EDGE").tag(3)
                        Text("GPRS").tag(2)
                        Text("1x").tag(1)
                        Text("Satellite").tag(14)
                        Text("None").tag(0)
                    }
                    }
            } header: {
                HeaderLabel("Carrier", symbol: "antenna.radiowaves.left.and.right")
            }

            Section {
                Toggle("Clock Text", isOn: $model.config.timeOn)
                if model.config.timeOn {
                    TextField("Text", text: $model.config.time)
                }

                Toggle("Battery Percentage", isOn: $model.config.batteryOn)
                if model.config.batteryOn {
                    HStack(spacing: 14) {
                        Text("\(model.config.battery)%")
                            .monospacedDigit()
                            .frame(minWidth: 42, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { Double(min(100, max(1, model.config.battery))) },
                                set: { model.config.battery = Int($0.rounded()) }
                            ),
                            in: 1...100,
                            step: 1
                        )
                                .accessibilityLabel("Battery percentage")
                    }
                    Toggle("Battery Detail Text", isOn: $model.config.batteryDetailOn)
                    if model.config.batteryDetailOn {
                        TextField("Text", text: $model.config.batteryDetailText)
                            .textInputAutocapitalization(.never)
                    }
                }

                Toggle("Cellular Bars", isOn: $model.config.gsmOn)
                if model.config.gsmOn {
                    Stepper(value: $model.config.gsmBars, in: 0...4) {
                        LabeledContent("Bars", value: "\(model.config.gsmBars)")
                    }
                }

                Toggle("Second SIM Bars", isOn: $model.config.secondaryGsmOn)
                if model.config.secondaryGsmOn {
                    Stepper(value: $model.config.secondaryGsmBars, in: 0...4) {
                        LabeledContent("Bars", value: "\(model.config.secondaryGsmBars)")
                    }
                }

                Toggle("Show Wifi Strength", isOn: $model.config.showWifiStrength)

                Toggle("Wifi Bars", isOn: $model.config.wifiOn)
                if model.config.wifiOn {
                    Stepper(value: $model.config.wifiBars, in: 0...3) {
                        LabeledContent("Bars", value: "\(model.config.wifiBars)")
                    }
                }

                Toggle("Icon Size", isOn: $model.iconSizeOn)
                if model.iconSizeOn {
                    HStack(spacing: 14) {
                        Text("\(Int(model.iconSizeValue.rounded())) pt")
                            .monospacedDigit()
                            .frame(minWidth: 58, alignment: .leading)

                        Slider(value: $model.iconSizeValue, in: 1...100, step: 1)
                            .accessibilityLabel("Icon size in points")
                    }
                }

            } header: {
                HeaderLabel("Overrides", symbol: "hammer")
            }

            if model.usesArchive {
                Section {
                    Toggle("Hide VPN", isOn: $model.config.hideVPN)
                    Toggle("Hide Location", isOn: $model.config.hideLocation)
                    Toggle("Hide Rotation Lock", isOn: $model.config.hideRotationLock)
                    Toggle("Hide Alarm", isOn: $model.config.hideAlarm)
                    Toggle("Hide Silent Bell", isOn: $model.config.hideRingerSilence)
                    Toggle("Hide Focus", isOn: $model.config.hideQuietMode)
                    Toggle("Hide Wifi", isOn: $model.config.hideWifi)
                    Toggle("Hide Bluetooth", isOn: $model.config.hideBluetooth)
                    Toggle("Hide Battery", isOn: $model.config.hideBattery)
                } header: {
                    HeaderLabel("Hide Items", symbol: "eye.slash")
                }
            }
        }
        .navigationTitle("Status Bar")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            model.waitForIconSizeBeforeOpening()
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    restoreOriginalStatusBar()
                } label: {
                    Image(systemName: "arrow.circlepath")
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(Color(uiColor: .label))
                }
                .tint(Color(uiColor: .label))
                .disabled(model.busy)
                .accessibilityLabel("Restore original status bar")

                Button {
                    applyStatusBar()
                } label: {
                    Image(systemName: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.busy)
                .accessibilityLabel("Apply status bar overrides")
            }
        }
    }

    private func applyStatusBar() {
        Task { @MainActor in
            guard let result = await model.apply() else { return }
            switch result {
            case .applied:
                VehicleHaptics.soft()
                VehicleAlertPresenter.shared.showRespringPrompt(
                    title: "Successfully applied overrides!",
                    message: "Respring your device to see changes.",
                    onRespring: { manager.shouldRespring = true }
                )
            case .restored:
                VehicleHaptics.soft()
                VehicleAlertPresenter.shared.showCancelAndRespringPrompt(
                    title: "Successfully reseted overrides!",
                    message: "Respring your device to take changes.",
                    onRespring: { manager.shouldRespring = true }
                )
            case .failed:
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to apply Tweaks!",
                    message: "Check logs for more info."
                )
            }
        }
    }

    private func restoreOriginalStatusBar() {
        Task { @MainActor in
            guard let result = await model.restoreOriginal() else { return }
            switch result {
            case .restored:
                VehicleHaptics.soft()
                VehicleAlertPresenter.shared.showCancelAndRespringPrompt(
                    title: "Successfully reseted overrides!",
                    message: "Respring your device to take changes.",
                    onRespring: { manager.shouldRespring = true }
                )
            case .failed:
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to reset overrides!",
                    message: "Check logs for more info."
                )
            case .applied:
                break
            }
        }
    }
}
