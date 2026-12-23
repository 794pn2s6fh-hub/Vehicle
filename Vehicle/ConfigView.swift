import SwiftUI

struct ConfigView: View {
    @EnvironmentObject private var manager: VehicleManager

    @State private var footnoteText = ""
    @State private var supervised = false
    @State private var orgName = ""
    @State private var isApplying = false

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
                .disabled(isApplying)
                .accessibilityLabel("Apply configuration")
            }
        }
        .onAppear(perform: loadConfiguration)
    }

    private func loadConfiguration() {
        do {
            let snapshot = try VehicleConfigStore.load()
            footnoteText = snapshot.footnote
            supervised = snapshot.supervised
            orgName = snapshot.organizationName
        } catch {
            print("(cn) failed to load configuration: \(error.localizedDescription)")
            VehicleAlertPresenter.shared.showOK(
                title: "Failed to get write access!",
                message: "Check logs for more info."
            )
        }
    }

    private func applyConfiguration() {
        guard !isApplying else { return }
        isApplying = true
        let desiredFootnote = footnoteText
        let desiredSupervised = supervised
        let desiredOrganization = orgName
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<Void, Error> in
                do {
                    try VehicleConfigStore.apply(
                        footnote: desiredFootnote,
                        supervised: desiredSupervised,
                        organizationName: desiredOrganization
                    )
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            isApplying = false
            switch result {
            case .success:
                print("(cn) successfully applied configuration tweaks")
                VehicleHaptics.soft()
                VehicleAlertPresenter.shared.showRespringPrompt(
                    title: "Successfully applied tweaks!",
                    message: "Respring your device to see changes.",
                    onRespring: { manager.shouldRespring = true }
                )
            case .failure(let error):
                print("(cn) failed to apply configuration tweaks: \(error.localizedDescription)")
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to apply Tweaks!",
                    message: "Check logs for more info."
                )
            }
        }
    }
}

struct VehicleQuickActionBackground: ViewModifier {
    var frosted: Bool = false
    var disableGlassButtons: Bool = false

    func body(content: Content) -> some View {
        if frosted {
            content.background(Color(uiColor: .systemGray).opacity(0.88), in: Circle())
        } else if disableGlassButtons {
            content.background(.ultraThinMaterial, in: Circle())
        } else if #available(iOS 19.0, *) {
            content.glassEffect(.clear.interactive(), in: .circle)
        } else {
            content.background(.ultraThinMaterial, in: .circle)
        }
    }
}
