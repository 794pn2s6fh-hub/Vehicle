import SwiftUI
import Foundation
import Dispatch

nonisolated private struct VehicleSystemTweakTarget: @unchecked Sendable {
    let domain: VehicleSpringBoardPreferenceDomain
    let key: String
    let enabledValue: Any
}

nonisolated private struct VehicleSystemTweak: Identifiable, Sendable {
    let id: String
    let title: String
    let targets: [VehicleSystemTweakTarget]
}

nonisolated private enum VehicleSystemTweaksCatalog {
    static let springBoard: [VehicleSystemTweak] = [
        .init(id: "disable-lock-after-respring", title: "Disable Lock after Respring", targets: [
            .init(domain: .globalPreferences, key: "SBDontLockAfterCrash", enabledValue: true)
        ]),
        .init(id: "disable-breadcrumb", title: "Disable Breadcrumb", targets: [
            .init(domain: .globalPreferences, key: "SBNeverBreadcrumb", enabledValue: true)
        ]),
        .init(id: "disable-low-battery-alert", title: "Disable Low Battery Alert", targets: [
            .init(domain: .globalPreferences, key: "SBHideLowPowerAlerts", enabledValue: true)
        ]),
        .init(id: "disable-clock-icon-seconds", title: "Disable Clock Icon Seconds", targets: [
            .init(domain: .globalPreferences, key: "SBDisableClockIconSecondsHand", enabledValue: true)
        ]),
        .init(id: "disable-dynamic-island-ui", title: "Disable Dynamic Island UI", targets: [
            .init(domain: .globalPreferences, key: "SBSuppressDynamicIslandCompletely", enabledValue: true)
        ]),
        .init(id: "action-button-as-camera-control", title: "Action Button as Camera Control", targets: [
            .init(domain: .globalPreferences, key: "SBSimulateCaptureButtonUsingActionButton", enabledValue: true)
        ]),
        .init(id: "show-di-on-screenshots", title: "Show DI on Screenshots", targets: [
            .init(domain: .globalPreferences, key: "SBAlwaysShowSystemApertureInSnapshots", enabledValue: true)
        ]),
        .init(id: "bypass-airdrop-10m", title: "Bypass AirDrop 10m", targets: [
            .init(domain: .sharingd, key: "OverrideTimeLimitEveryoneMode", enabledValue: true)
        ]),
        .init(id: "right-to-left-layout", title: "Right-to-Left Layout", targets: [
            .init(domain: .globalPreferences, key: "NSForceRightToLeftWritingDirection", enabledValue: true)
        ])
    ]

    static let internalTweaks: [VehicleSystemTweak] = [
        .init(id: "show-hidden-apps", title: "Show Hidden Apps", targets: [
            .init(domain: .tapToRadar, key: "SBIconVisibility", enabledValue: 1),
            .init(domain: .wifiApp, key: "SBIconVisibility", enabledValue: 1)
        ]),
        .init(id: "show-internal-widgets", title: "Show Internal Widgets", targets: [
            .init(domain: .chronod, key: "showInternalWidgets", enabledValue: true)
        ]),
        .init(id: "show-build-in-status-bar", title: "Show Build in Status Bar", targets: [
            .init(domain: .globalPreferences, key: "UIStatusBarShowBuildVersion", enabledValue: true)
        ]),
        .init(id: "metal-performance-hud", title: "Metal Performance HUD", targets: [
            .init(domain: .globalPreferences, key: "MetalForceHudEnabled", enabledValue: true)
        ]),
        .init(id: "hit-test-regions-debugging", title: "Hit Test Regions Debugging", targets: [
            .init(domain: .backboardd, key: "BKDigitizerVisualizeHitTestRegions", enabledValue: true)
        ]),
        .init(id: "accessory-developer-mode", title: "Accessory Developer Mode", targets: [
            .init(domain: .globalPreferences, key: "AccessoryDeveloperEnabled", enabledValue: true)
        ]),
        .init(id: "incompatible-watches-pairing", title: "Incompatible Watches Pairing", targets: [
            .init(domain: .nanoRegistry, key: "IOS_PAIRING_EOL_MIN_PAIRING_COMPATIBILITY_VERSION_CHIPIDS", enabledValue: ""),
            .init(domain: .nanoRegistry, key: "maxPairingCompatibilityVersion", enabledValue: 37),
            .init(domain: .nanoRegistry, key: "lastRestoreIdentifier", enabledValue: "CD97EEB8-BCD2-486B-BC13-C384E6B916C4"),
            .init(domain: .nanoRegistry, key: "minPairingCompatibilityVersionWithChipID", enabledValue: 1),
            .init(domain: .nanoRegistry, key: "lastRestoreIdentifier_state", enabledValue: 0),
            .init(domain: .nanoRegistry, key: "AdvertisingIdentifierSeed", enabledValue: "85E70251-1960-4DA0-A321-B68AC118FAB5"),
            .init(domain: .nanoRegistry, key: "minPairingCompatibilityVersion", enabledValue: 1)
        ]),
        .init(id: "unlimited-safari-tabs", title: "Unlimited Safari Tabs", targets: [
            .init(domain: .safari, key: "DebugUnlimitedTabsEnabled", enabledValue: true)
        ]),
        .init(id: "hide-apple-logo", title: "Hide Apple Logo on Launch", targets: [
            .init(domain: .backboardd, key: "BKHideAppleLogoOnLaunch", enabledValue: true)
        ]),
        .init(id: "taps-debugging", title: "Taps Debugging", targets: [
            .init(domain: .backboardd, key: "BKDigitizerVisualizeTouches", enabledValue: true)
        ]),
        .init(id: "facetime-debugging", title: "FaceTime Debugging", targets: [
            .init(domain: .globalPreferences, key: "VCDiagnosticsEnabled", enabledValue: true)
        ]),
        .init(id: "imessage-debugging", title: "iMessage Debugging", targets: [
            .init(domain: .globalPreferences, key: "iMessageDiagnosticsEnabled", enabledValue: true)
        ]),
        .init(id: "continuity-debugging", title: "Continuity Debugging", targets: [
            .init(domain: .globalPreferences, key: "IDSDiagnosticsEnabled", enabledValue: true)
        ])
    ]

    static let lockScreen: [VehicleSystemTweak] = [
        .init(id: "disable-icon-fly-in", title: "Disable Icon Fly-In", targets: [
            .init(domain: .globalPreferences, key: "SBDisableIconFlyInAnimation", enabledValue: true)
        ]),
        .init(id: "disable-auto-dim", title: "Disable Auto-Dim", targets: [
            .init(domain: .globalPreferences, key: "SBDisableAutoDim", enabledValue: true)
        ]),
        .init(id: "hide-notifications", title: "Hide Notifications", targets: [
            .init(domain: .globalPreferences, key: "SBHideNotifications", enabledValue: true)
        ]),
        .init(id: "show-supervision-text", title: "Show Supervision Text", targets: [
            .init(domain: .globalPreferences, key: "SBShowSupervisionTextOnLockScreen", enabledValue: true)
        ]),
        .init(id: "show-authentication-lines", title: "Show Authentication Lines", targets: [
            .init(domain: .globalPreferences, key: "SBShowAuthenticationEngineeringUI", enabledValue: true)
        ])
    ]

    // Keep the removed legacy key in Reset cleanup without exposing its toggle.
    static let retiredTargets: [VehicleSystemTweakTarget] = [
        .init(domain: .globalPreferences, key: "SBSuppressDynamicIsland", enabledValue: true)
    ]

    static let all = springBoard + internalTweaks + lockScreen

    static var resetKeys: [VehicleSpringBoardPreferenceDomain: Set<String>] {
        var result: [VehicleSpringBoardPreferenceDomain: Set<String>] = [:]
        for target in all.flatMap(\.targets) + retiredTargets {
            result[target.domain, default: []].insert(target.key)
        }
        return result
    }
}

nonisolated private enum VehicleSystemTweaksStore {
    static func load() throws -> [String: Bool] {
        let domains = Set(VehicleSystemTweaksCatalog.all.flatMap { $0.targets.map(\.domain) })
        var dictionaries: [VehicleSpringBoardPreferenceDomain: [String: Any]] = [:]
        for domain in domains.sorted(by: { $0.rawValue < $1.rawValue }) {
            dictionaries[domain] = try VehicleSpringBoardPreferenceStore.dictionary(for: domain)
        }

        var result: [String: Bool] = [:]
        for tweak in VehicleSystemTweaksCatalog.all {
            if tweak.id == "show-hidden-apps" {
                result[tweak.id] = tweak.targets.contains { target in
                    Self.matches(
                        dictionaries[target.domain]?[target.key],
                        expected: target.enabledValue
                    )
                }
            } else {
                result[tweak.id] = tweak.targets.allSatisfy { target in
                    Self.matches(
                        dictionaries[target.domain]?[target.key],
                        expected: target.enabledValue
                    )
                }
            }
        }
        return result
    }

    static func apply(values: [String: Bool], comparedTo baseline: [String: Bool]) throws {
        var grouped: [VehicleSpringBoardPreferenceDomain: [String: Any?]] = [:]
        for tweak in VehicleSystemTweaksCatalog.all {
            let enabled = values[tweak.id] ?? false
            guard enabled != (baseline[tweak.id] ?? false) else { continue }
            for target in tweak.targets {
                grouped[target.domain, default: [:]].updateValue(
                    enabled ? target.enabledValue : nil,
                    forKey: target.key
                )
            }
        }

        for domain in grouped.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard let changes = grouped[domain] else { continue }
            try VehicleSpringBoardPreferenceStore.write(domain, changes: changes)
        }
    }

    static func reset() throws -> [String: Bool] {
        let restored = try VehicleSpringBoardPreferenceStore.restoreOriginals(
            for: VehicleSystemTweaksCatalog.resetKeys
        )

        // Older or partially-applied tweaks may have no saved original snapshot.
        // Restore saved originals above; only for still-active keys with no
        // snapshot, remove the Vehicle override so Reset still disables them.
        let unsnapshottedTargets = (VehicleSystemTweaksCatalog.all
            .flatMap(\.targets) + VehicleSystemTweaksCatalog.retiredTargets)
            .filter { target in
                !restored.contains(target.domain.rawValue + "|" + target.key)
            }
        let domains = Set(unsnapshottedTargets.map(\.domain))
        var dictionaries: [VehicleSpringBoardPreferenceDomain: [String: Any]] = [:]
        for domain in domains.sorted(by: { $0.rawValue < $1.rawValue }) {
            dictionaries[domain] = try VehicleSpringBoardPreferenceStore.dictionary(for: domain)
        }

        var fallbackChanges: [VehicleSpringBoardPreferenceDomain: [String: Any?]] = [:]
        var fallbackKeys: [VehicleSpringBoardPreferenceDomain: Set<String>] = [:]
        for target in unsnapshottedTargets {
            guard matches(dictionaries[target.domain]?[target.key], expected: target.enabledValue) else {
                continue
            }
            fallbackChanges[target.domain, default: [:]].updateValue(nil, forKey: target.key)
            fallbackKeys[target.domain, default: []].insert(target.key)
        }

        for domain in fallbackChanges.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            if let changes = fallbackChanges[domain] {
                try VehicleSpringBoardPreferenceStore.write(domain, changes: changes)
            }
        }
        if !fallbackKeys.isEmpty {
            try VehicleSpringBoardPreferenceStore.discardOriginals(for: fallbackKeys)
        }
        return try load()
    }

    private static func matches(_ current: Any?, expected: Any) -> Bool {
        guard let current else { return false }
        if let lhs = current as? NSNumber, let rhs = expected as? NSNumber {
            return lhs == rhs
        }
        if let lhs = current as? String, let rhs = expected as? String {
            return lhs == rhs
        }
        return false
    }
}

@MainActor
final class VehicleSystemTweaksLaunchScan {
    static let shared = VehicleSystemTweaksLaunchScan()

    private var didStart = false
    private var loadTask: Task<Result<[String: Bool], NSError>, Never>?
    private var completedResult: Result<[String: Bool], NSError>?

    func startAtLaunch() {
        guard !didStart else { return }
        didStart = true
        loadTask = Task.detached(priority: .userInitiated) {
            hd_set_log_suppressed(true)
            defer { hd_set_log_suppressed(false) }
            do {
                return .success(try VehicleSystemTweaksStore.load())
            } catch {
                return .failure(error as NSError)
            }
        }
    }

    func loadInitial() async -> Result<[String: Bool], NSError>? {
        startAtLaunch()
        if let completedResult { return completedResult }
        guard let loadTask else { return nil }
        let result = await loadTask.value
        completedResult = result
        return result
    }
}

struct SystemTweaksView: View {
    @EnvironmentObject private var manager: VehicleManager
    @State private var values: [String: Bool] = [:]
    @State private var baseline: [String: Bool] = [:]
    @State private var isLoading = true
    @State private var loadSucceeded = false
    @State private var isWorking = false
    @State private var didResolveInitialLoad = false

    private var hasChanges: Bool { values != baseline }

    var body: some View {
        List {
            Section {
                tweakRows(VehicleSystemTweaksCatalog.springBoard)
            } header: {
                HeaderLabel("SpringBoard", symbol: "app.badge")
            }

            Section {
                tweakRows(VehicleSystemTweaksCatalog.internalTweaks)
            } header: {
                HeaderLabel("Internal", symbol: "ant")
            }

            Section {
                tweakRows(VehicleSystemTweaksCatalog.lockScreen)
            } header: {
                HeaderLabel("Lock Screen", symbol: "lock")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Miscellaneous")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    resetTweaks()
                } label: {
                    Image(systemName: "arrow.circlepath")
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(Color(uiColor: .label))
                }
                .tint(Color(uiColor: .label))
                .disabled(isLoading || !loadSucceeded || isWorking)
                .accessibilityLabel("Reset tweaks")

                Button {
                    applyTweaks()
                } label: {
                    Image(systemName: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isLoading || !loadSucceeded || isWorking || !hasChanges)
                .accessibilityLabel("Apply tweaks")
            }
        }
        .task { await loadTweaksBeforeDisplaying() }
    }

    @ViewBuilder
    private func tweakRows(_ tweaks: [VehicleSystemTweak]) -> some View {
        ForEach(tweaks) { tweak in
            Toggle(tweak.title, isOn: binding(for: tweak.id))
                .disabled(isLoading || !loadSucceeded || isWorking)
        }
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(
            get: { values[id] ?? false },
            set: { values[id] = $0 }
        )
    }

    /// Await this section's own launch scan without blocking the main thread.
    private func loadTweaksBeforeDisplaying() async {
        guard !didResolveInitialLoad else { return }
        let result = await VehicleSystemTweaksLaunchScan.shared.loadInitial()
        switch result {
        case .success(let loaded):
            values = loaded
            baseline = loaded
            loadSucceeded = true
        case .failure(let error):
            print("(mc) failed to load Miscellaneous: \(error.localizedDescription)")
            VehicleAlertPresenter.shared.showOK(
                title: "Failed to load tweaks!",
                message: "Check logs for more info."
            )
        case .none:
            print("(mc) failed to load Miscellaneous: no scan result")
            VehicleAlertPresenter.shared.showOK(
                title: "Failed to load tweaks!",
                message: "Check logs for more info."
            )
        }
        isLoading = false
        didResolveInitialLoad = true
    }

    private func applyTweaks() {
        guard !isWorking, hasChanges else { return }
        isWorking = true
        let desired = values
        let original = baseline
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<Void, Error> in
                do {
                    try VehicleSystemTweaksStore.apply(values: desired, comparedTo: original)
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            isWorking = false
            switch result {
            case .success:
                baseline = desired
                VehicleHaptics.soft()
                VehicleAlertPresenter.shared.showCancelAndRespringPrompt(
                    title: "Successfully applied tweaks!",
                    message: "You might need to have reboot for some tweaks.",
                    onRespring: { manager.shouldRespring = true }
                )
            case .failure(let error):
                print("(mc) failed to apply Miscellaneous: \(error.localizedDescription)")
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to apply Tweaks!",
                    message: "Check logs for more info."
                )
            }
        }
    }

    private func resetTweaks() {
        guard !isWorking else { return }
        isWorking = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<[String: Bool], Error> in
                do { return .success(try VehicleSystemTweaksStore.reset()) }
                catch { return .failure(error) }
            }.value
            isWorking = false
            switch result {
            case .success(let restored):
                values = restored
                baseline = restored
                VehicleHaptics.soft()
                VehicleAlertPresenter.shared.showCancelAndRespringPrompt(
                    title: "Successfully reseted tweaks!",
                    message: "Respring your device to take changes.",
                    onRespring: { manager.shouldRespring = true }
                )
            case .failure(let error):
                print("(mc) failed to reset Miscellaneous: \(error.localizedDescription)")
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to reset Tweaks!",
                    message: "Check logs for more info."
                )
            }
        }
    }
}
