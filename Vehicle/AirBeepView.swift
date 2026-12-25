import SwiftUI

struct AirBeepView: View {
    @StateObject private var toneManager = AirBeepToneManager.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var didFinishInitialLoad = false

    var body: some View {
        List {
            Section {
                statusCard
            } header: {
                HeaderLabel("Status", symbol: "gear")
            }

            Toggle("Silence Tones", isOn: silenceBinding)
                .disabled(!toneManager.canToggleSilence)

        }
        .navigationTitle("Recording Tones")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await toneManager.loadInitialDeviceStateBeforeOpening()
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                didFinishInitialLoad = true
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await toneManager.refreshDeviceState() }
            }
        }
        .alert(
            "Recording Tones",
            isPresented: Binding(
                get: { toneManager.operationError != nil },
                set: { presented in
                    if !presented { toneManager.clearOperationError() }
                }
            )
        ) {
            Button("OK") { toneManager.clearOperationError() }
        } message: {
            Text(toneManager.operationError ?? "")
        }
    }

    private var statusCard: some View {
        HStack(spacing: 14) {
            Image(systemName: statusSymbol)
                .foregroundStyle(.primary)
                .imageScale(.large)
                .frame(width: 26, height: 26, alignment: .center)
                .contentTransition(.symbolEffect(.replace.magic(fallback: .downUp)))
                .transaction { transaction in
                    if !didFinishInitialLoad {
                        transaction.disablesAnimations = true
                    }
                }
                .animation(
                    didFinishInitialLoad ? .smooth(duration: 0.342) : nil,
                    value: toneManager.toneSilenced
                )
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(statusTitle)
                    .fontWeight(.medium)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(statusSubtitle)
                    .font(.subheadline)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }

    private var statusSymbol: String {
        toneManager.toneSilenced == true ? "speaker.slash.fill" : "speaker.wave.1.fill"
    }

    private var statusTitle: String {
        switch toneManager.toneSilenced {
        case .some(true): return "Silenced."
        case .some(false): return "Not Silenced!"
        case .none: return toneManager.isBusy ? "Checking…" : "Status Unavailable"
        }
    }

    private var statusSubtitle: String {
        switch toneManager.toneSilenced {
        case .some(true): return "Your recording tones are silenced. You can unsilence them at any moment."
        case .some(false): return "Your tones are not silenced. You can silence them by enabling option below."
        case .none: return toneManager.isBusy
            ? "Checking your recording tones."
            : "Unable to check your recording tones."
        }
    }

    private var silenceBinding: Binding<Bool> {
        Binding(
            get: { toneManager.toneSilenced ?? false },
            set: { silenced in
                Task { await toneManager.setSilenced(silenced) }
            }
        )
    }

}
