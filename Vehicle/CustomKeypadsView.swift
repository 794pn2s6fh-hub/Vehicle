import SwiftUI
import UniformTypeIdentifiers
import UIKit
import PhotosUI

private enum VehicleKeypadTarget: String, CaseIterable, Identifiable {
    case passcode
    case phone

    var id: String { rawValue }
    var title: String { self == .passcode ? "Passcode" : "Phone" }
}

private enum VehicleKeypadAction: Hashable {
    case getCurrentKeys
    case clearKeys
    case resetKeys
}

@MainActor
struct CustomKeypadsView: View {
    @ObservedObject private var airlift = AirliftBridge.shared
    @StateObject private var dialer = VehicleDialerKeypadManager.shared

    @AppStorage("vehicle.customKeypads.target") private var targetRaw = VehicleKeypadTarget.passcode.rawValue
    @AppStorage("vehicle.customKeypads.size") private var keySizeRaw = KPSize.defSize.rawValue
    @AppStorage("vehicle.customKeypads.customWidth") private var customWidth = 0
    @AppStorage("vehicle.customKeypads.customHeight") private var customHeight = 0

    @State private var showingImporter = false
    @State private var showingImagePicker = false
    @State private var selectedPhoneKey: VehicleDialerKeypadID?
    @State private var selectedPasscodeDigit: String?
    @State private var isPhoneApplying = false
    @State private var awaitingPasscodeApply = false

    private var target: VehicleKeypadTarget {
        if vehicleIsIOS272OrLater() { return .phone }
        return VehicleKeypadTarget(rawValue: targetRaw) ?? .passcode
    }

    private var keySize: KPSize {
        KPSize(rawValue: keySizeRaw) ?? .defSize
    }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    var body: some View {
        List {
            keypadContent
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 20, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            Section {
                Button("Hide Keys") {
                    hideSelectedKeys()
                }
            } header: {
                HeaderLabel("Actions", symbol: "gearshape")
            }
        }
        .listStyle(.insetGrouped)
        .scrollIndicators(.hidden)
        .background(KeypadsSwipeBackDisabler())
        .onAppear { enforceTargetForCurrentOS() }
        .navigationTitle("Keypads")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ControlGroup {
                    Button {
                        showingImporter = true
                    } label: {
                        Image(systemName: "arrow.down.to.line")
                            .symbolRenderingMode(.monochrome)
                            .foregroundStyle(Color(uiColor: .label))
                    }
                    .tint(Color(uiColor: .label))
                    .accessibilityLabel("Import keypad theme")

                    NavigationLink {
                        CustomKeypadsSettingsView()
                    } label: {
                        Image(systemName: "gear")
                            .symbolRenderingMode(.monochrome)
                            .foregroundStyle(Color(uiColor: .label))
                    }
                    .tint(Color(uiColor: .label))
                    .accessibilityLabel("Keypads Settings")
                }
                .tint(Color(uiColor: .label))
            }

            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    applySelectedTarget()
                } label: {
                    Image(systemName: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .tint(VehicleTheme.accent)
                .disabled(!canApply || isPhoneApplying || airlift.passcodeFlashRunning || airlift.readRunning)
                .accessibilityLabel("Apply custom keys")
            }
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: false
        ) { result in
            importSelectedTheme(result)
        }
        .sheet(isPresented: $showingImagePicker) {
            VehicleKeypadImagePicker { data in
                guard !data.isEmpty, let image = UIImage(data: data) else { return }
                if target == .passcode, let digit = selectedPasscodeDigit {
                    airlift.setPasscodeKeyImage(digit: digit, image: image, data: data)
                } else if target == .phone, let id = selectedPhoneKey {
                    let processed = resizedPhoneImage(data)
                    dialer.update(id, imageData: processed, originalData: data)
                }
            }
        }
        .onChange(of: targetRaw) { _, newValue in
            if newValue == VehicleKeypadTarget.phone.rawValue {
                dialer.changeSize(size: keySize, customWidth: customWidth, customHeight: customHeight)
            }
        }
        .onChange(of: keySizeRaw) { _, newValue in
            let selected = KPSize(rawValue: newValue) ?? .defSize
            if selected == .custom {
                VehicleAlertPresenter.shared.showCustomKeypadSizePrompt(
                    width: customWidth,
                    height: customHeight,
                    onCancel: {
                        keySizeRaw = KPSize.defSize.rawValue
                    },
                    onSet: { enteredWidth, enteredHeight in
                        let width = min(max(enteredWidth, Int(KPSizeLimits.min)), Int(KPSizeLimits.max))
                        let height = min(max(enteredHeight, Int(KPSizeLimits.min)), Int(KPSizeLimits.max))
                        customWidth = width
                        customHeight = height
                        if target == .phone {
                            dialer.changeSize(size: .custom, customWidth: width, customHeight: height)
                        }
                    }
                )
            } else if target == .phone {
                dialer.changeSize(size: selected)
            }
        }
        .onChange(of: airlift.passcodeFlashRunning) { wasRunning, isRunning in
            guard awaitingPasscodeApply, wasRunning, !isRunning else { return }
            awaitingPasscodeApply = false
            if airlift.passcodeLastApplySucceeded == true {
                VehicleAlertPresenter.shared.showOK(
                    title: "Successfully applied custom keys!",
                    message: "Lock your device to see applied changes."
                )
                VehicleHaptics.soft()
            } else {
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to apply custom keys!",
                    message: "Check logs for more info."
                )
            }
        }
    }

    private func enforceTargetForCurrentOS() {
        if vehicleIsIOS272OrLater(), targetRaw != VehicleKeypadTarget.phone.rawValue {
            targetRaw = VehicleKeypadTarget.phone.rawValue
        }
    }

    private var canApply: Bool {
        if target == .passcode {
            return airlift.passcodeTheme != nil
        }
        return dialer.hasArtwork
    }

    private var keypadContent: some View {
        VStack(spacing: 10) {
            VStack(spacing: 2) {
                Text("Key Size")
                Picker("", selection: $keySizeRaw) {
                    ForEach(KPSize.allCases, id: \.rawValue) { item in
                        Text(item.label + (item == .custom && customWidth > 0 && customHeight > 0 ? " (\(customWidth)x\(customHeight))" : ""))
                            .tag(item.rawValue)
                    }
                }
                .tint(VehicleTheme.accent)
            }
            .frame(maxWidth: .infinity)
            .padding(6)
            // Keep this control transparent in both appearances; the List-style
            // system background made a visible rounded rectangle in light mode.
            .background(Color.clear, in: .rect(cornerRadius: 18))
            .zIndex(1)

            keypadGrid(for: target)
                .zIndex(0)
        }
        // Keep the same overall width as Erosion's Dialer Themer container.
        .frame(maxWidth: 325)
        .frame(maxWidth: .infinity, alignment: .top)
        .padding(.top, 8)
    }

    private func hideSelectedKeys() {
        let transparent = VehicleTransparentKeyImage.data
        if target == .passcode {
            guard let image = UIImage(data: transparent) else { return }
            for digit in ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"] {
                airlift.setPasscodeKeyImage(digit: digit, image: image, data: transparent)
            }
        } else {
            dialer.hideKeys(with: transparent)
        }
        VehicleHaptics.soft()
    }

    @ViewBuilder
    private func keypadGrid(for selectedTarget: VehicleKeypadTarget) -> some View {
        if selectedTarget == .passcode {
            LazyVGrid(columns: columns, alignment: .center, spacing: 14) {
                ForEach(Array(VehicleDialerKeypadID.allCases.filter { $0 != .star && $0 != .pound && $0 != .zero }), id: \.self) { id in
                    keypadButton(for: id, target: selectedTarget)
                }
                Color.clear.frame(width: 80, height: 80)
                keypadButton(for: .zero, target: selectedTarget)
                Color.clear.frame(width: 80, height: 80)
            }
        } else {
            LazyVGrid(columns: columns, alignment: .center, spacing: 14) {
                ForEach(VehicleDialerKeypadID.allCases) { id in
                    keypadButton(for: id, target: selectedTarget)
                }
            }
        }
    }

    private func keypadButton(for id: VehicleDialerKeypadID, target selectedTarget: VehicleKeypadTarget) -> some View {
        let data = imageData(for: id, target: selectedTarget)
        let horizontalOffset: CGFloat = {
            switch id {
            case .one, .four, .seven, .star: return 10
            case .three, .six, .nine, .pound: return -10
            default: return 0
            }
        }()

        return Button {
            if selectedTarget == .passcode {
                selectedPasscodeDigit = id.dialerNumber
            } else {
                selectedPhoneKey = id
            }
            showingImagePicker = true
        } label: {
            Group {
                if let data, let image = UIImage(data: data) {
                    VehicleKeypadArtworkImage(image: image)
                } else {
                    VStack(spacing: 1) {
                        Text(id.dialerNumber)
                            .font(.system(size: 34, weight: .regular))
                        if !id.dialerLetters.isEmpty {
                            Text(id.dialerLetters)
                                .font(.system(size: 11, weight: .medium))
                                .tracking(1.5)
                        }
                    }
                    .frame(width: 78, height: 78)
                    .aspectRatio(1, contentMode: .fit)
                    .foregroundStyle(Color(uiColor: .label))
                    .glassEffect(.clear.interactive(), in: .circle)
                }
            }
            .frame(width: 80, height: 80)
            .aspectRatio(1, contentMode: .fit)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(width: 80, height: 80)
        .offset(x: horizontalOffset)
        .accessibilityLabel("Edit \(id.dialerNumber) key")
    }

    private func imageData(for id: VehicleDialerKeypadID, target selectedTarget: VehicleKeypadTarget) -> Data? {
        if selectedTarget == .phone {
            return dialer.items.first(where: { $0.keypadID == id })?.imageData
        }
        guard let theme = airlift.passcodeTheme else { return nil }
        let digit = id.dialerNumber
        let data = theme.rawData[digit] ?? theme.keys[digit]?.pngData()
        guard let data else { return nil }
        return resizedPasscodeImage(data)
    }

    private func resizedPhoneImage(_ data: Data) -> Data {
        switch keySize {
        case .defSize:
            return KeypadManager.shared.resizeAndRet(withData: data, isDefault: true)
        case .custom:
            guard let image = UIImage(data: data) else { return data }
            let width = customWidth > 0 ? customWidth : Int(image.size.width)
            let height = customHeight > 0 ? customHeight : Int(image.size.height)
            return KeypadManager.shared.resizeAndRet(withData: data, customSize: CGSize(width: width, height: height))
        default:
            return KeypadManager.shared.resizeAndRet(withData: data, newSize: keySize.float)
        }
    }

    private func resizedPasscodeImage(_ data: Data) -> Data {
        switch keySize {
        case .defSize:
            return KeypadManager.shared.resizeAndRet(withData: data, isDefault: true)
        case .custom:
            guard let image = UIImage(data: data) else { return data }
            let width = customWidth > 0 ? customWidth : Int(image.size.width)
            let height = customHeight > 0 ? customHeight : Int(image.size.height)
            return KeypadManager.shared.resizeAndRet(withData: data, customSize: CGSize(width: width, height: height))
        default:
            return KeypadManager.shared.resizeAndRet(withData: data, newSize: keySize.float)
        }
    }

    private func applySelectedTarget() {
        guard canApply else { return }
        if target == .passcode {
            guard airlift.airliftFeatureReady() else {
                print("(kp) Passcode Apply blocked: LocalDevVPN and a valid pairing file are required")
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to apply custom keys!",
                    message: "Enable LocalDevVPN and import a valid pairing file."
                )
                return
            }
            awaitingPasscodeApply = true
            airlift.flashPasscodeTheme(
                keySize: keySize,
                customWidth: customWidth,
                customHeight: customHeight
            )
        } else {
            guard !isPhoneApplying else { return }
            isPhoneApplying = true
            Task {
                let result = await dialer.applyKeypadItems()
                isPhoneApplying = false
                if result.0 {
                    VehicleHaptics.soft()
                    VehicleAlertPresenter.shared.showCancelAndAction(
                        title: "Successfully applied custom keys!",
                        message: "Open Phone app to see applied changes.",
                        actionTitle: "Open Phone",
                        action: { VehiclePhoneLauncher.open() }
                    )
                } else {
                    VehicleAlertPresenter.shared.showOK(
                        title: "Failed to apply custom keys!",
                        message: "Check logs for more info. \(result.1)"
                    )
                }
            }
        }
    }

    private func importSelectedTheme(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            Task {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if target == .passcode {
                    if airlift.loadPasscodeTheme(url: url, logMessages: false) {
                        VehicleHaptics.soft()
                        print("(kp) imported and saved Passcode theme \(url.deletingPathExtension().lastPathComponent)")
                    } else {
                        VehicleAlertPresenter.shared.showOK(
                            title: "Failed to import file!",
                            message: "The .passthm archive does not contain compatible passcode key artwork."
                        )
                    }
                } else {
                    let imported = await dialer.importTheme(fromURL: url)
                    if imported {
                        dialer.changeSize(size: keySize, customWidth: customWidth, customHeight: customHeight)
                        VehicleHaptics.soft()
                    } else {
                        VehicleAlertPresenter.shared.showOK(
                            title: "Failed to import file!",
                            message: dialer.lastImportError ?? "The archive does not contain compatible TelephonyUI keypad images."
                        )
                    }
                }
            }
        case .failure(let error):
            print("(kp) failed to import keypad theme: \(error.localizedDescription)")
            VehicleAlertPresenter.shared.showOK(title: "Failed to import file!", message: error.localizedDescription)
        }
    }


}

@MainActor
struct CustomKeypadsSettingsView: View {
    @ObservedObject private var airlift = AirliftBridge.shared
    @StateObject private var dialer = VehicleDialerKeypadManager.shared

    @AppStorage("vehicle.customKeypads.target") private var targetRaw = VehicleKeypadTarget.passcode.rawValue
    @AppStorage("vehicle.customKeypads.size") private var keySizeRaw = KPSize.defSize.rawValue
    @AppStorage("vehicle.customKeypads.customWidth") private var customWidth = 0
    @AppStorage("vehicle.customKeypads.customHeight") private var customHeight = 0
    @AppStorage(DialerPasscodePrefix.defaultsKey) private var detectedPrefix = ""
    @AppStorage(DialerPasscodePrefix.manualOverrideKey) private var savedManualPrefix = ""
    @AppStorage(DialerPasscodePrefix.manualOverrideEnabledKey) private var manualPrefixEnabled = false
    @AppStorage("vehicle.worseQueryHashFetching") private var worseQueryFetching = false

    @State private var containerPath = ""
    @State private var isFetchingPath = false
    @State private var prefixValue = ""
    @State private var processingActions: Set<VehicleKeypadAction> = []
    @State private var isFetchingKeys = false
    @State private var isResettingKeys = false
    @State private var airliftReady = false
    @Environment(\.scenePhase) private var scenePhase

    private var target: VehicleKeypadTarget {
        if vehicleIsIOS272OrLater() { return .phone }
        return VehicleKeypadTarget(rawValue: targetRaw) ?? .passcode
    }

    private var availableTargets: [VehicleKeypadTarget] {
        vehicleIsIOS272OrLater() ? [.phone] : VehicleKeypadTarget.allCases
    }

    private var prefixBinding: Binding<String> {
        Binding(
            get: { prefixValue },
            set: { newValue in
                prefixValue = newValue
                // Keep the field editable while its contents are being replaced.
                // In particular, do not restore the detected prefix when the user
                // temporarily empties the field to type a different code.
                manualPrefixEnabled = true
                savedManualPrefix = newValue
            }
        )
    }

    var body: some View {
        List {
            Section {
                TextField("Container Path", text: $containerPath, axis: .vertical)

                Button("Fetch") {
                    fetchMobilePhonePath()
                }
                .disabled(isFetchingPath || (!worseQueryFetching && vehicleIsIOS27OrLater() && !airliftReady))
            } header: {
                HeaderLabel("Dialer Hash", symbol: "phone")
            }

            Section {
                ForEach(availableTargets) { item in
                    Button {
                        withAnimation(.snappy(duration: 0.12)) {
                            targetRaw = item.rawValue
                        }
                    } label: {
                        HStack {
                            Text(item.title).foregroundStyle(.primary)
                            Spacer()
                            if target == item {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 19, weight: .semibold))
                                    .foregroundStyle(VehicleTheme.accent)
                                    .transition(.symbolEffect(.drawOn, options: .speed(3)))
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                HeaderLabel("Target", symbol: "scope")
            }

            Section {
                Button(actionTitle(for: .getCurrentKeys, default: "Get Current Keys")) {
                    performAction(.getCurrentKeys)
                }
                .disabled(isActionDisabled(.getCurrentKeys))

                Button(actionTitle(for: .clearKeys, default: "Clear Keys")) {
                    performAction(.clearKeys)
                }
                .disabled(isActionDisabled(.clearKeys))

                Button(role: .destructive) {
                    performAction(.resetKeys)
                } label: {
                    Text(actionTitle(for: .resetKeys, default: "Reset Keys"))
                }
                .disabled(isActionDisabled(.resetKeys))
            } header: {
                HeaderLabel("Actions", symbol: "gearshape")
            }

            Section {
                TextField("Prefix", text: prefixBinding)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Button("Fetch") {
                    DialerPasscodePrefix.scanNow { foundPrefix in
                        guard let foundPrefix else {
                            print("(kp) Prefix Fetch did not find a TelephonyUI language prefix")
                            return
                        }
                        let normalized = DialerPasscodePrefix.normalizeForSettings(foundPrefix)
                        guard !normalized.isEmpty else { return }
                        let value = "\(normalized)-"
                        prefixValue = value
                        savedManualPrefix = value
                        manualPrefixEnabled = true
                        print("(kp) Prefix Fetch found and saved \(value)")
                        VehicleHaptics.soft()
                    }
                }
            } header: {
                HeaderLabel("Prefix", symbol: "gear")
            }
        }
        .navigationTitle("Keypads Settings")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            containerPath = UserDefaults.standard.string(forKey: "mpContainerPath") ?? ""
            if vehicleIsIOS272OrLater() { targetRaw = VehicleKeypadTarget.phone.rawValue }
            refreshDisplayedPrefix()
        }
        .task { refreshAirliftReadiness() }
        .onChange(of: airlift.pairingStatus) { _, _ in refreshAirliftReadiness() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshAirliftReadiness() }
        }
        .onChange(of: containerPath) { _, value in
            UserDefaults.standard.set(value, forKey: "mpContainerPath")
            if !value.isEmpty {
                UserDefaults.standard.set("manual", forKey: "mpContainerPathSource")
            }
        }
        .onChange(of: detectedPrefix) { _, _ in
            guard !manualPrefixEnabled else { return }
            refreshDisplayedPrefix()
        }
    }

    @MainActor
    private func refreshAirliftReadiness() {
        airliftReady = airlift.airliftFeatureReady()
    }

    private func refreshDisplayedPrefix() {
        if manualPrefixEnabled, !savedManualPrefix.isEmpty {
            prefixValue = savedManualPrefix
        } else {
            prefixValue = "\(DialerPasscodePrefix.currentCode)-"
        }
    }

    private func actionTitle(for action: VehicleKeypadAction, default title: String) -> String {
        // Clear Keys is intentionally immediate: never replace its title.
        guard action != .clearKeys else { return title }
        return target == .passcode && processingActions.contains(action) ? "Processing..." : title
    }

    private func isActionDisabled(_ action: VehicleKeypadAction) -> Bool {
        // Clear Keys must always remain enabled for both targets.
        guard action != .clearKeys else { return false }
        return target == .passcode && processingActions.contains(action)
    }

    private func performAction(_ action: VehicleKeypadAction) {
        // Clear Keys never enters a Processing state, even for Passcode.
        let showsPasscodeProgress = target == .passcode && action != .clearKeys
        if showsPasscodeProgress {
            processingActions.insert(action)
        }

        switch action {
        case .getCurrentKeys:
            getCurrentKeys {
                finishAction(action, showsPasscodeProgress: showsPasscodeProgress)
            }
        case .clearKeys:
            clearSelectedKeys()
            finishAction(action, showsPasscodeProgress: showsPasscodeProgress)
        case .resetKeys:
            resetSelectedKeys {
                finishAction(action, showsPasscodeProgress: showsPasscodeProgress)
            }
        }
    }

    private func finishAction(_ action: VehicleKeypadAction, showsPasscodeProgress: Bool) {
        guard showsPasscodeProgress else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            processingActions.remove(action)
        }
    }

    private func getCurrentKeys(completion: @escaping () -> Void) {
        guard !isFetchingKeys else {
            completion()
            return
        }
        isFetchingKeys = true

        if target == .passcode {
            guard airlift.airliftFeatureReady() else {
                isFetchingKeys = false
                print("(kp) Get Current Keys blocked: LocalDevVPN and a valid pairing file are required")
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to get current keys!",
                    message: "Enable LocalDevVPN and import a valid pairing file."
                )
                completion()
                return
            }

            airlift.getCurrentPasscodeKeys()
            Task { @MainActor in
                while airlift.readRunning {
                    try? await Task.sleep(for: .milliseconds(150))
                }
                isFetchingKeys = false
                if airlift.passcodeCurrentReadSucceeded == true {
                    let count = airlift.passcodeTheme?.rawData.count ?? airlift.passcodeTheme?.keys.count ?? 0
                    print("(kp) fetched and saved current Passcode keys (\(count)/10)")
                    VehicleHaptics.soft()
                } else {
                    print("(kp) Get Current Passcode Keys failed")
                    VehicleAlertPresenter.shared.showOK(
                        title: "Failed to get current keys!",
                        message: "Airlift could not read the current Passcode keys. Check logs for more info."
                    )
                }
                completion()
            }
        } else {
            Task { @MainActor in
                let result = await dialer.fetchCurrentKeys(
                    size: KPSize(rawValue: keySizeRaw) ?? .defSize,
                    customWidth: customWidth,
                    customHeight: customHeight
                )
                isFetchingKeys = false
                if result.0 {
                    VehicleHaptics.soft()
                } else {
                    print("(kp) Get Current Keys failed: \(result.1)")
                    VehicleAlertPresenter.shared.showOK(title: "Failed to get current keys!", message: result.1)
                }
                completion()
            }
        }
    }

    private func clearSelectedKeys() {
        if target == .passcode {
            airlift.clearPasscodeKeys()
        } else {
            dialer.clearKeypads()
        }
        VehicleHaptics.soft()
    }

    private func resetSelectedKeys(completion: @escaping () -> Void) {
        guard !isResettingKeys else {
            completion()
            return
        }
        isResettingKeys = true
        Task { @MainActor in
            if target == .passcode {
                let succeeded = await airlift.resetPasscodeKeys()
                if succeeded { airlift.clearPasscodeKeys() }
                isResettingKeys = false
                if succeeded {
                    VehicleAlertPresenter.shared.showOK(title: "Successfully reset keys!", message: "Passcode keys were reset on the device and in Vehicle.")
                } else {
                    VehicleAlertPresenter.shared.showOK(title: "Failed to reset keys!", message: "Check logs for more info.")
                }
            } else {
                let result = await dialer.resetKeypadItems()
                isResettingKeys = false
                if result.0 {
                    VehicleAlertPresenter.shared.showOK(title: "Successfully reset keys!", message: "Phone keys were reset on the device and in Vehicle.")
                } else {
                    VehicleAlertPresenter.shared.showOK(title: "Failed to reset keys!", message: result.1)
                }
            }
            completion()
        }
    }

    private func fetchMobilePhonePath() {
        guard !isFetchingPath else { return }
        isFetchingPath = true
        Task { @MainActor in
            defer { isFetchingPath = false }

            if worseQueryFetching {
                let path = await Task.detached(priority: .utility) {
                    fsHandlers.getContainerPathWithWorseQuery(forMatch: "com.apple.mobilephone")
                }.value

                guard !path.isEmpty else {
                    print("(kp) Worse Query fetch failed for com.apple.mobilephone")
                    VehicleAlertPresenter.shared.showOK(
                        title: "Failed to get MobilePhone path!",
                        message: "Worse Query could not locate the MobilePhone container. Check Logs."
                    )
                    return
                }

                containerPath = path
                UserDefaults.standard.set(path, forKey: "mpContainerPath")
                UserDefaults.standard.set("worse_query", forKey: "mpContainerPathSource")
                print("(kp) Worse Query fetched MobilePhone container path: \(path)")
                VehicleHaptics.soft()
                return
            }

            guard airlift.airliftFeatureReady() else {
                var reasons: [String] = []
                if !NetworkStatus.loopbackVPNUp() { reasons.append("LocalDevVPN is not connected") }
                if !airlift.hasPairing() { reasons.append("pairing file is missing or empty") }
                let reason = reasons.isEmpty ? "Airlift is not ready" : reasons.joined(separator: "; ")
                print("(kp) InstallationProxy fetch failed for com.apple.mobilephone: \(reason)")
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to get MobilePhone path!",
                    message: "Check logs for more details."
                )
                return
            }

            let path: String?
            if vehicleIsIOS26() {
                path = await airlift.findAppContainer(bundleID: "com.apple.mobilephone", logFeature: "dialer")
            } else {
                path = await airlift.resolveInstalledAppContainerPath(bundleID: "com.apple.mobilephone", logTag: "kp")
            }
            guard let path, !path.isEmpty else {
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to get MobilePhone path!",
                    message: "Check logs for more details."
                )
                return
            }

            containerPath = path
            UserDefaults.standard.set(path, forKey: "mpContainerPath")
            UserDefaults.standard.set(vehicleIsIOS26() ? "airlift" : "installationProxy", forKey: "mpContainerPathSource")
            print("(kp) fetched and saved MobilePhone container path")
            VehicleHaptics.soft()
        }
    }
}

/// Disables the interactive edge-swipe that would leave the Keypads screen.
/// The native back gesture is restored as soon as another screen is pushed or
/// this screen is dismissed.
private struct KeypadsSwipeBackDisabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller {
        Controller()
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.disableInteractivePopGesture()
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.restoreInteractivePopGesture()
    }

    final class Controller: UIViewController {
        private weak var savedGesture: UIGestureRecognizer?
        private var savedEnabledState: Bool?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            disableInteractivePopGesture()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            restoreInteractivePopGesture()
        }

        func disableInteractivePopGesture() {
            guard let gesture = navigationControllerInParentChain()?.interactivePopGestureRecognizer else { return }
            if savedGesture !== gesture {
                savedGesture = gesture
                savedEnabledState = gesture.isEnabled
            }
            gesture.isEnabled = false
        }

        func restoreInteractivePopGesture() {
            guard let gesture = savedGesture else { return }
            if let savedEnabledState {
                gesture.isEnabled = savedEnabledState
            }
            savedGesture = nil
            savedEnabledState = nil
        }

        private func navigationControllerInParentChain() -> UINavigationController? {
            var ancestor: UIViewController? = self
            while let current = ancestor {
                if let navigationController = current as? UINavigationController {
                    return navigationController
                }
                ancestor = current.parent
            }
            return nil
        }
    }
}

private enum VehicleTransparentKeyImage {
    static let data: Data = {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1))
        return renderer.pngData { _ in }
    }()
}

private struct VehicleKeypadImagePicker: UIViewControllerRepresentable {
    var completion: ((Data) -> Void)? = nil

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: VehicleKeypadImagePicker
        init(_ parent: VehicleKeypadImagePicker) { self.parent = parent }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard let provider = results.first?.itemProvider,
                  provider.canLoadObject(ofClass: UIImage.self) else { return }
            provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
                guard let data = (object as? UIImage)?.pngData(), !data.isEmpty else { return }
                DispatchQueue.main.async { self?.parent.completion?(data) }
            }
        }
    }
}

private enum VehiclePhoneLauncher {
    static func open() {
        // Match Erosion's existing launcher: resolve the private workspace class
        // dynamically so the app does not link against an unavailable class symbol.
        guard let workspaceClass = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type,
              let workspace = workspaceClass
                .perform(NSSelectorFromString("defaultWorkspace"))?
                .takeUnretainedValue() as? NSObject else {
            print("(kp) could not access LSApplicationWorkspace")
            return
        }

        let result = workspace.perform(
            NSSelectorFromString("openApplicationWithBundleID:"),
            with: "com.apple.mobilephone"
        )
        if result == nil {
            print("(kp) LSApplicationWorkspace did not open com.apple.mobilephone")
        }
    }
}

