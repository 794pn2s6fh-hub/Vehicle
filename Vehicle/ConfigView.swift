import SwiftUI

struct ConfigView: View {
    @EnvironmentObject private var manager: VehicleManager

    @State private var footnoteText = ""
    @State private var supervised = false
    @State private var orgName = ""
    @State private var cloudConfiguration = NSMutableDictionary()

    var body: some View {
        List {
            Section {
                VStack(spacing: 14) {
                    HStack {
                        Image(systemName: "flashlight.off.fill")
                            .resizable()
                            .foregroundStyle(.white)
                            .scaledToFit()
                            .frame(width: 26, height: 26)
                            .padding()
                            .modifier(VehicleQuickActionBackground())
                        Spacer()
                        Image(systemName: "camera.fill")
                            .resizable()
                            .foregroundStyle(.white)
                            .scaledToFit()
                            .frame(width: 26, height: 26)
                            .padding()
                            .modifier(VehicleQuickActionBackground())
                    }
                    .padding(.horizontal, 35)

                    VStack {
                        Text(footnoteText)
                            .foregroundStyle(.white)
                            .font(.system(size: 9))
                            .frame(height: 10)
                        Capsule()
                            .fill(.white)
                            .frame(width: 145, height: 4)
                    }
                }
                .padding(.top, 25)
                .padding(.bottom, 10)
                .listRowInsets(EdgeInsets())
                .listRowBackground(
                    Group {
                        Image("VehicleFootnoteBackground")
                            .resizable()
                            .scaledToFill()
                            .offset(y: 10)
                    }
                )

                TextField("Footnote", text: $footnoteText)
            } header: {
                HeaderLabel("Footnote", symbol: "textformat.size")
            }

            // Keep the existing Supervision controls and behavior unchanged.
            Section {
                VehiclePlainToggle("Supervision", isOn: $supervised)
                TextField("Organization", text: $orgName)
            } header: {
                HeaderLabel("Supervision", symbol: "eye")
            }
        }
        .navigationTitle("Configurations")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: applyConfiguration) {
                    Image(systemName: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .tint(VehicleTheme.accent)
                .accessibilityLabel("Apply configuration")
            }
        }
        .onAppear(perform: prepareConfiguration)
    }

    private func prepareConfiguration() {
        if !fm.isWritableFile(atPath: VehicleConfigPaths.sharedDeviceConfiguration.path) {
            let result = wq.grantAccess(path: VehicleConfigPaths.profiles.path)
            guard result.0 else {
                print("(cn) failed to get write access to ConfigurationProfiles: \(result.2)")
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to get write access!",
                    message: "Check logs for more info."
                )
                return
            }
        }

        if !fm.fileExists(atPath: VehicleConfigPaths.sharedDeviceConfiguration.path) {
            do {
                let dictionary = ["LockScreenFootnote": ""]
                let data = try PropertyListSerialization.data(
                    fromPropertyList: dictionary,
                    format: .binary,
                    options: 0
                )
                try data.write(to: VehicleConfigPaths.sharedDeviceConfiguration)
            } catch {
                print("(cn) failed to create SharedDeviceConfiguration.plist: \(error.localizedDescription)")
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to create configuration file!",
                    message: "Check logs for more info."
                )
            }
        }

        loadConfiguration()
    }

    private func loadConfiguration() {
        if let footnoteDictionary = NSMutableDictionary(contentsOf: VehicleConfigPaths.sharedDeviceConfiguration) {
            footnoteText = footnoteDictionary["LockScreenFootnote"] as? String ?? ""
        }

        if let configuration = NSMutableDictionary(contentsOf: VehicleConfigPaths.cloudConfiguration) {
            cloudConfiguration = configuration
            supervised = configuration["IsSupervised"] as? Bool ?? false
            orgName = configuration["OrganizationName"] as? String ?? ""
        }
    }

    private func applyConfiguration() {
        let footnoteDictionary = ["LockScreenFootnote": footnoteText]
        cloudConfiguration["IsSupervised"] = supervised
        cloudConfiguration["OrganizationName"] = orgName

        do {
            let footnoteData = try PropertyListSerialization.data(
                fromPropertyList: footnoteDictionary,
                format: .binary,
                options: 0
            )
            try footnoteData.write(to: VehicleConfigPaths.sharedDeviceConfiguration)

            let configurationData = try PropertyListSerialization.data(
                fromPropertyList: cloudConfiguration,
                format: .binary,
                options: 0
            )
            try configurationData.write(to: VehicleConfigPaths.cloudConfiguration)

            print("(cn) successfully applied configuration tweaks")
            VehicleHaptics.soft()
            VehicleAlertPresenter.shared.showRespringPrompt(
                title: "Successfully applied tweaks!",
                message: "Respring your device to see changes.",
                onRespring: { manager.shouldRespring = true }
            )
        } catch {
            print("(cn) failed to apply configuration tweaks: \(error.localizedDescription)")
            VehicleAlertPresenter.shared.showOK(
                title: "Failed to apply Tweaks!",
                message: "Check logs for more info."
            )
        }
    }
}

private struct VehicleQuickActionBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 19.0, *) {
            content.glassEffect(.clear.interactive(), in: .circle)
        } else {
            content.background(.ultraThinMaterial, in: .circle)
        }
    }
}
