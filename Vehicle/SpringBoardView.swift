import SwiftUI
import UIKit
import Combine

private struct VehicleSpringBoardToggle: Identifiable, Sendable {
    let title: String
    let key: String
    var companionKeys: [String] = []
    /// These Glass controls are stored only in .GlobalPreferences.
    var mirrorsToSpringBoard: Bool = true
    var id: String { key }
}

nonisolated private struct VehicleSpringBoardLoadedPreferences: @unchecked Sendable {
    let global: [String: Any]
}

@MainActor
final class VehicleSpringBoardModel: ObservableObject {
    static let shared = VehicleSpringBoardModel()
    static let specularOpacityKey = "UISolariumFloatingContentViewSpecularHighlightOpacity"
    static let borderOpacityKey = "UISolariumFloatingContentViewUnfocusedBorderOpacity"
    private static let legacyLockScreenGlassKey = "SBDisallowGlassLockScreen"
    private static let glassButtonsKey = "SBDisallowGlassButtons"

    fileprivate static let appsToggles: [VehicleSpringBoardToggle] = [
        .init(title: "Force Liquid Glass in Apps", key: "com.apple.SwiftUI.IgnoreSolariumLinkedOnCheck", companionKeys: ["com.apple.SwiftUI.IgnoreSolariumOptOut"]),
        .init(title: "Flat Icons", key: "SBUseFlatIconsEverywhere"),
        .init(title: "Disable Liquid Glass in SwiftUI", key: "com.apple.SwiftUI.DisableSolarium")
    ]

    fileprivate static let liquidGlassToggles: [VehicleSpringBoardToggle] = [
        .init(title: "Disable Liquid Glass on Dock", key: "SBDisableGlassDock"),
        .init(title: "Disable Liquid Glass on Buttons", key: glassButtonsKey, mirrorsToSpringBoard: false),
        .init(title: "Disable Liquid Glass on Clock", key: "SBDisallowGlassTime", mirrorsToSpringBoard: false),
        .init(title: "Disable Liquid Glass Shadows", key: "SBExcludeAllClearGlassShadows"),
        .init(title: "Ignore Liquid Glass Check", key: "com.apple.SwiftUI.IgnoreSolariumHardwareCheck"),
        .init(title: "Frosted Glass", key: "UISolariumForceFallback", companionKeys: ["SolariumForceFallback"])
    ]

    fileprivate static let edgesToggles: [VehicleSpringBoardToggle] = [
        .init(title: "Disable Dock Rim Highlight", key: "SBDisableDockSpecular"),
        .init(title: "Disable Folders Rim Highlight", key: "SBDisableFolderSpecular"),
        .init(title: "Disable Widgets Rim Highlight", key: "SBDisableWidgetSpecular"),
        .init(title: "Disable Rim Highlights", key: "SBDisableSpecularEverywhere", companionKeys: ["SBDisableSpecularEverywhereUsingLSSAssertion"])
    ]

    fileprivate static let toggles = appsToggles + liquidGlassToggles + edgesToggles

    @Published var values: [String: Bool] = [:]
    @Published var highlightIntensityEnabled = false
    @Published var unfocusedBorderEnabled = false
    @Published var highlightIntensity = 0.10
    @Published var unfocusedBorder = 0.05
    @Published private(set) var isLoaded = false
    @Published private(set) var isBusy = false

    private var baselineValues: [String: Bool] = [:]
    private var baselineHighlightEnabled = false
    private var baselineBorderEnabled = false
    private var baselineHighlight: Double?
    private var baselineBorder: Double?
    private var needsLegacyLockScreenGlassMigration = false

    private var didStartInitialLoad = false
    private var didCompleteInitialLoad = false
    private var initialLoadTask: Task<Result<VehicleSpringBoardLoadedPreferences, NSError>, Never>?

    var isDirty: Bool {
        values != baselineValues
            || highlightIntensityEnabled != baselineHighlightEnabled
            || (highlightIntensityEnabled && optionalSliderDirty(highlightIntensity, baseline: baselineHighlight, defaultValue: 0.10))
            || unfocusedBorderEnabled != baselineBorderEnabled
            || (unfocusedBorderEnabled && optionalSliderDirty(unfocusedBorder, baseline: baselineBorder, defaultValue: 0.05))
            || needsLegacyLockScreenGlassMigration
    }

    var frostedGlass: Bool { values["UISolariumForceFallback"] ?? false }
    var disableGlassButtons: Bool { values[Self.glassButtonsKey] ?? false }

    func setHighlightIntensity(_ value: Double) { highlightIntensity = value }
    func setUnfocusedBorder(_ value: Double) { unfocusedBorder = value }

    /// Starts this screen's own preference read in the background. Its first
    /// visit waits for this result; it does not depend on another section.
    func startInitialLoadAtLaunch() {
        guard !didStartInitialLoad else { return }
        didStartInitialLoad = true
        if isLoaded {
            didCompleteInitialLoad = true
            return
        }

        isBusy = true
        initialLoadTask = Task.detached(priority: .userInitiated) {
            hd_set_log_suppressed(true)
            defer { hd_set_log_suppressed(false) }
            do {
                let global = try VehicleSpringBoardPreferenceStore.dictionary(for: .globalPreferences)
                return .success(VehicleSpringBoardLoadedPreferences(global: global))
            } catch {
                return .failure(error as NSError)
            }
        }
    }

    /// Load preferences asynchronously before enabling the controls.
    func loadInitialPreferencesBeforeOpening() async {
        startInitialLoadAtLaunch()
        guard !didCompleteInitialLoad, let task = initialLoadTask else { return }
        let result = await task.value
        guard !didCompleteInitialLoad else { return }
        finishInitialLoad(result)
    }

    private func finishInitialLoad(_ result: Result<VehicleSpringBoardLoadedPreferences, NSError>) {
        switch result {
        case .success(let snapshot):
            applyLoadedPreferences(snapshot)
        case .failure(let error):
            print("(statb) load failed: \(error.localizedDescription)")
            isLoaded = true
        }
        isBusy = false
        didCompleteInitialLoad = true
    }

    private func applyLoadedPreferences(_ snapshot: VehicleSpringBoardLoadedPreferences) {
        var loaded: [String: Bool] = [:]
        for item in Self.toggles {
            loaded[item.key] = (snapshot.global[item.key] as? NSNumber)?.boolValue == true
        }

        // Migrate the former Lock Screen switch to the new Buttons switch.
        // The old preference affected the preview's button material; preserve
        // that state while ensuring Apply removes the obsolete key.
        let legacyButtonsValue = (snapshot.global[Self.legacyLockScreenGlassKey] as? NSNumber)?.boolValue == true
        if legacyButtonsValue {
            loaded[Self.glassButtonsKey] = true
        }
        needsLegacyLockScreenGlassMigration = legacyButtonsValue

        values = loaded
        baselineValues = loaded

        let highlight = snapshot.global[Self.specularOpacityKey] as? NSNumber
        let border = snapshot.global[Self.borderOpacityKey] as? NSNumber
        highlightIntensityEnabled = highlight != nil
        unfocusedBorderEnabled = border != nil
        highlightIntensity = highlight?.doubleValue ?? 0.10
        unfocusedBorder = border?.doubleValue ?? 0.05
        baselineHighlightEnabled = highlight != nil
        baselineBorderEnabled = border != nil
        baselineHighlight = highlight?.doubleValue
        baselineBorder = border?.doubleValue
        isLoaded = true
    }

    private func optionalSliderDirty(_ value: Double, baseline: Double?, defaultValue: Double) -> Bool {
        abs(value - (baseline ?? defaultValue)) > 0.001
    }

    func load() async {
        guard !isBusy else { return }
        let result = await Task.detached(priority: .userInitiated) { () -> Result<VehicleSpringBoardLoadedPreferences, NSError> in
            do {
                let global = try VehicleSpringBoardPreferenceStore.dictionary(for: .globalPreferences)
                return .success(VehicleSpringBoardLoadedPreferences(global: global))
            } catch {
                return .failure(error as NSError)
            }
        }.value
        switch result {
        case .success(let snapshot):
            applyLoadedPreferences(snapshot)
        case .failure(let error):
            print("(statb) load failed: \(error.localizedDescription)")
            isLoaded = true
        }
    }

    func apply() async -> Result<Void, NSError> {
        guard isLoaded, !isBusy, isDirty else {
            return .failure(NSError(domain: "Vehicle.SpringBoard", code: 2,
                                    userInfo: [NSLocalizedDescriptionKey: "No changes to apply or an operation is already running."]))
        }
        isBusy = true
        let desired = values
        let base = baselineValues
        let highlightEnabled = highlightIntensityEnabled
        let borderEnabled = unfocusedBorderEnabled
        let wasHighlightEnabled = baselineHighlightEnabled
        let wasBorderEnabled = baselineBorderEnabled
        let specular = highlightIntensity
        let oldSpecular = baselineHighlight
        let border = unfocusedBorder
        let oldBorder = baselineBorder
        let toggleDefinitions = Self.toggles
        let specularKey = Self.specularOpacityKey
        let borderKey = Self.borderOpacityKey
        let migrateLegacyLockScreenGlass = needsLegacyLockScreenGlassMigration
        let legacyLockScreenGlassKey = Self.legacyLockScreenGlassKey
        let glassButtonsKey = Self.glassButtonsKey

        let result: Result<Void, NSError> = await Task.detached(priority: .userInitiated) {
            do {
                var globalChanges: [String: Any?] = [:]
                var springBoardChanges: [String: Any?] = [:]
                for item in toggleDefinitions where desired[item.key] != base[item.key] {
                    let value: Any? = desired[item.key] == true ? true : nil
                    globalChanges.updateValue(value, forKey: item.key)
                    for companion in item.companionKeys { globalChanges.updateValue(value, forKey: companion) }
                    if item.mirrorsToSpringBoard && VehicleSpringBoardPreferenceStore.springboardDomainWritable && item.key.hasPrefix("SB") {
                        springBoardChanges.updateValue(value, forKey: item.key)
                        for companion in item.companionKeys where companion.hasPrefix("SB") {
                            springBoardChanges.updateValue(value, forKey: companion)
                        }
                    }
                }

                if migrateLegacyLockScreenGlass {
                    globalChanges.updateValue(nil, forKey: legacyLockScreenGlassKey)
                    if desired[glassButtonsKey] == true {
                        globalChanges.updateValue(true, forKey: glassButtonsKey)
                    }
                    if VehicleSpringBoardPreferenceStore.springboardDomainWritable {
                        springBoardChanges.updateValue(nil, forKey: legacyLockScreenGlassKey)
                    }
                }

                if highlightEnabled {
                    if !wasHighlightEnabled || abs(specular - (oldSpecular ?? 0.10)) > 0.001 {
                        globalChanges.updateValue(specular, forKey: specularKey)
                    }
                } else if wasHighlightEnabled {
                    globalChanges.updateValue(nil, forKey: specularKey)
                }

                if borderEnabled {
                    if !wasBorderEnabled || abs(border - (oldBorder ?? 0.05)) > 0.001 {
                        globalChanges.updateValue(border, forKey: borderKey)
                    }
                } else if wasBorderEnabled {
                    globalChanges.updateValue(nil, forKey: borderKey)
                }

                if !globalChanges.isEmpty {
                    try VehicleSpringBoardPreferenceStore.write(.globalPreferences, changes: globalChanges)
                }
                if !springBoardChanges.isEmpty {
                    try VehicleSpringBoardPreferenceStore.write(.springboard, changes: springBoardChanges)
                }
                return .success(())
            } catch {
                return .failure(error as NSError)
            }
        }.value

        isBusy = false
        switch result {
        case .success:
            await load()
        case .failure:
            break
        }
        return result
    }
}

struct LiquidGlassView: View {
    @EnvironmentObject private var vehicleManager: VehicleManager
    @StateObject private var model = VehicleSpringBoardModel.shared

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
                            .modifier(VehicleQuickActionBackground(
                                frosted: model.frostedGlass,
                                disableGlassButtons: model.disableGlassButtons
                            ))
                            // The shared Facet background uses the same system-gray
                            // color at 88% opacity. An identical opaque base beneath
                            // it preserves the color while making the result 100% solid.
                            .background {
                                if model.frostedGlass {
                                    Circle().fill(Color(uiColor: .systemGray))
                                }
                            }
                        Spacer()
                        Image(systemName: "camera.fill")
                            .resizable()
                            .foregroundStyle(.white)
                            .scaledToFit()
                            .frame(width: 26, height: 26)
                            .padding()
                            .modifier(VehicleQuickActionBackground(
                                frosted: model.frostedGlass,
                                disableGlassButtons: model.disableGlassButtons
                            ))
                            // The shared Facet background uses the same system-gray
                            // color at 88% opacity. An identical opaque base beneath
                            // it preserves the color while making the result 100% solid.
                            .background {
                                if model.frostedGlass {
                                    Circle().fill(Color(uiColor: .systemGray))
                                }
                            }
                    }
                    .padding(.horizontal, 35)

                    Capsule()
                        .fill(.white)
                        .frame(width: 145, height: 4)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 25)
                .padding(.bottom, 18)
                .listRowInsets(EdgeInsets())
                .listRowBackground(
                    Image("VehicleSpringBoardPreviewBackground")
                        .resizable()
                        .scaledToFill()
                        .offset(y: 10)
                        .clipShape(UnevenRoundedRectangle(
                            topLeadingRadius: 14,
                            bottomLeadingRadius: 24,
                            bottomTrailingRadius: 24,
                            topTrailingRadius: 14,
                            style: .continuous
                        ))
                )
            } header: {
                HeaderLabel("Preview", symbol: "photo.stack")
            }

            springBoardToggleSection(
                title: "Apps",
                symbol: "app",
                toggles: VehicleSpringBoardModel.appsToggles
            )

            springBoardToggleSection(
                title: "Liquid Glass",
                symbol: "drop.halffull",
                toggles: VehicleSpringBoardModel.liquidGlassToggles
            )

            Section {
                ForEach(VehicleSpringBoardModel.edgesToggles) { item in
                    toggleRow(item)
                }

                Toggle("Highlight Strength", isOn: $model.highlightIntensityEnabled)
                    .disabled(!model.isLoaded || model.isBusy)
                if model.highlightIntensityEnabled {
                    HStack(spacing: 14) {
                        Text("\(Int((model.highlightIntensity * 100).rounded()))%")
                            .monospacedDigit()
                            .frame(minWidth: 42, alignment: .leading)
                        Slider(value: Binding(
                            get: { model.highlightIntensity },
                            set: { model.setHighlightIntensity($0) }
                        ), in: 0...1, step: 0.02)
                        .disabled(!model.isLoaded || model.isBusy)
                    }
                }

                Toggle("Unfocused Border Strength", isOn: $model.unfocusedBorderEnabled)
                    .disabled(!model.isLoaded || model.isBusy)
                if model.unfocusedBorderEnabled {
                    HStack(spacing: 14) {
                        Text("\(Int((model.unfocusedBorder * 100).rounded()))%")
                            .monospacedDigit()
                            .frame(minWidth: 42, alignment: .leading)
                        Slider(value: Binding(
                            get: { model.unfocusedBorder },
                            set: { model.setUnfocusedBorder($0) }
                        ), in: 0...1, step: 0.01)
                        .disabled(!model.isLoaded || model.isBusy)
                    }
                }
            } header: {
                HeaderLabel("Edges", symbol: "sun.max")
            }

        }
        .listStyle(.insetGrouped)
        .navigationTitle("Liquid Glass")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await applyChanges() }
                } label: {
                    Image(systemName: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.isLoaded || model.isBusy || !model.isDirty)
                .accessibilityLabel("Apply Liquid Glass tweaks")
            }
        }
        .task {
            await model.loadInitialPreferencesBeforeOpening()
        }
    }

    @ViewBuilder
    private func springBoardToggleSection(
        title: String,
        symbol: String,
        toggles: [VehicleSpringBoardToggle]
    ) -> some View {
        Section {
            ForEach(toggles) { item in
                toggleRow(item)
            }
        } header: {
            HeaderLabel(title, symbol: symbol)
        }
    }

    private func toggleRow(_ item: VehicleSpringBoardToggle) -> some View {
        Toggle(item.title, isOn: Binding(
            get: { model.values[item.key] ?? false },
            set: { model.values[item.key] = $0 }
        ))
        .disabled(!model.isLoaded || model.isBusy)
    }

    @MainActor
    private func applyChanges() async {
        let result = await model.apply()
        switch result {
        case .success:
            print("(statb) successfully applied Liquid Glass tweaks")
            VehicleAlertPresenter.shared.showCancelAndRespringPrompt(
                title: "Successfully applied tweaks!",
                message: "Respring your device to take changes. Some tweaks may require reboot.",
                onRespring: { vehicleManager.shouldRespring = true }
            )
        case .failure(let error):
            print("(statb) apply failed: \(error.localizedDescription)")
            VehicleAlertPresenter.shared.showOK(
                title: "Failed to apply Tweaks!",
                message: "Check logs for more info."
            )
        }
    }
}
