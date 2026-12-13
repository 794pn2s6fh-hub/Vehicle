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
    @AppStorage("vehicle.importFromFiles") private var importFromFiles = false

    @State private var showingImporter = false
    @State private var showingImagePicker = false
    @State private var showingImageFileImporter = false
    @State private var selectedPhoneKey: VehicleDialerKeypadID?
    @State private var selectedPasscodeDigit: String?
    @State private var isPhoneApplying = false
    @State private var isPasscodeApplying = false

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
                .disabled(!canApply || isPhoneApplying || isPasscodeApplying || airlift.passcodeFlashRunning || airlift.readRunning)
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
        .background {
            Color.clear.fileImporter(
                isPresented: $showingImageFileImporter,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                importKeyImageFromFiles(result)
            }
        }
        .sheet(isPresented: $showingImagePicker) {
            VehicleKeypadImagePicker { data in
                applyImportedKeyImage(data)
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
            if importFromFiles {
                showingImageFileImporter = true
            } else {
                showingImagePicker = true
            }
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
            guard !isPasscodeApplying, let theme = airlift.passcodeTheme else { return }
            var rawPayloads = theme.rawData
            for (digit, image) in theme.keys where rawPayloads[digit] == nil {
                if let data = image.pngData() { rawPayloads[digit] = data }
            }

            var payloads: [Int: Data] = [:]
            for (digitString, data) in rawPayloads {
                guard let digit = Int(digitString), (0...9).contains(digit) else { continue }
                payloads[digit] = processPasscodeKeyData(
                    data,
                    size: keySize,
                    customWidth: customWidth,
                    customHeight: customHeight,
                    mask: false
                )
            }
            guard !payloads.isEmpty else {
                print("(kp) Passcode Apply skipped: selected theme contains no readable key images")
                return
            }

            isPasscodeApplying = true
            Task {
                let outcome = await Task.detached(priority: .userInitiated) { () -> (VehicleHotd0gPasscodeApplyResult?, String?) in
                    do {
                        return (try VehicleHotd0gPasscodeStore.apply(payloads), nil)
                    } catch {
                        return (nil, error.localizedDescription)
                    }
                }.value
                isPasscodeApplying = false
                if let result = outcome.0 {
                    VehicleHaptics.soft()
                    VehicleAlertPresenter.shared.showOK(
                        title: "Successfully applied custom keys!",
                        message: "Lock your device to see applied changes."
                    )
                } else {
                    AirliftBridge.shared.appendFeatureLog("passcode", "Hotd0g Apply failed: \(outcome.1 ?? "unknown error")")
                    VehicleAlertPresenter.shared.showOK(
                        title: "Failed to apply custom keys!",
                        message: "Check logs for more info."
                    )
                }
            }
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

    private func applyImportedKeyImage(_ data: Data) {
        guard !data.isEmpty, let image = UIImage(data: data),
              let normalizedData = image.pngData(), !normalizedData.isEmpty else { return }
        if target == .passcode, let digit = selectedPasscodeDigit {
            airlift.setPasscodeKeyImage(digit: digit, image: image, data: normalizedData)
        } else if target == .phone, let id = selectedPhoneKey {
            let processed = resizedPhoneImage(normalizedData)
            dialer.update(id, imageData: processed, originalData: normalizedData)
        }
    }

    private func importKeyImageFromFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            Task {
                do {
                    let data = try await VehicleFileImageImporter.loadData(from: url)
                    applyImportedKeyImage(data)
                } catch {
                    VehicleAlertPresenter.shared.showOK(
                        title: "Failed to import image!",
                        message: error.localizedDescription
                    )
                }
            }
        case .failure(let error):
            if (error as? CocoaError)?.code != .userCancelled {
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to import image!",
                    message: error.localizedDescription
                )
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

    @State private var containerPath = ""
    @State private var isFetchingPath = false
    @State private var prefixValue = ""
    @State private var isFetchingKeys = false
    @State private var isResettingKeys = false

    private var target: VehicleKeypadTarget {
        if vehicleIsIOS272OrLater() { return .phone }
        return VehicleKeypadTarget(rawValue: targetRaw) ?? .passcode
    }

    private var availableTargets: [VehicleKeypadTarget] {
        vehicleIsIOS272OrLater() ? [.phone] : VehicleKeypadTarget.allCases
    }

    private var containerPathBinding: Binding<String> {
        Binding(
            get: { containerPath },
            set: { newValue in
                containerPath = newValue
                UserDefaults.standard.set(newValue, forKey: "mpContainerPath")
                if !newValue.isEmpty {
                    UserDefaults.standard.set("manual", forKey: "mpContainerPathSource")
                }
            }
        )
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
                TextField("Container Path", text: containerPathBinding, axis: .vertical)

                Button("Fetch") {
                    fetchMobilePhonePath()
                }
                // The request runs in the background; keep Fetch visually active.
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
        .onChange(of: detectedPrefix) { _, _ in
            guard !manualPrefixEnabled else { return }
            refreshDisplayedPrefix()
        }
    }

    private func refreshDisplayedPrefix() {
        if manualPrefixEnabled, !savedManualPrefix.isEmpty {
            prefixValue = savedManualPrefix
        } else {
            prefixValue = "\(DialerPasscodePrefix.currentCode)-"
        }
    }

    private func actionTitle(for action: VehicleKeypadAction, default title: String) -> String {
        // Keep the original button labels visible for both Phone and Passcode.
        title
    }

    private func isActionDisabled(_ action: VehicleKeypadAction) -> Bool {
        // Get Current Keys, Clear Keys and Reset Keys remain available while operations run.
        false
    }

    private func performAction(_ action: VehicleKeypadAction) {
        switch action {
        case .getCurrentKeys:
            getCurrentKeys(completion: {})
        case .clearKeys:
            clearSelectedKeys()
        case .resetKeys:
            resetSelectedKeys(completion: {})
        }
    }

    private func getCurrentKeys(completion: @escaping () -> Void) {
        guard !isFetchingKeys else {
            completion()
            return
        }
        isFetchingKeys = true

        if target == .passcode {
            let language = Locale.preferredLanguages.first.map { String($0.prefix(2)).lowercased() } ?? "en"
            let preferWhite = UIScreen.main.traitCollection.userInterfaceStyle == .dark
            Task {
                let outcome = await Task.detached(priority: .utility) { () -> (VehicleHotd0gPasscodeScan?, String?) in
                    do {
                        return (try VehicleHotd0gPasscodeStore.readCurrentKeys(
                            preferredLanguage: language,
                            preferWhite: preferWhite
                        ), nil)
                    } catch {
                        return (nil, error.localizedDescription)
                    }
                }.value

                isFetchingKeys = false
                if let scan = outcome.0 {
                    var images: [String: UIImage] = [:]
                    for (digit, data) in scan.dataByDigit {
                        if let image = UIImage(data: data) { images[digit] = image }
                    }
                    if !images.isEmpty {
                        let theme = VehiclePasscodeTheme(
                            url: URL(fileURLWithPath: scan.directory),
                            name: "Current Keys",
                            keys: images,
                            rawData: scan.dataByDigit,
                            fileCount: scan.fileCount
                        )
                        airlift.installPasscodeThemeFromHotd0g(theme)
                        VehicleHaptics.soft()
                    } else {
                        AirliftBridge.shared.appendFeatureLog("passcode", "Hotd0g Get Current Keys returned no decodable images")
                        VehicleAlertPresenter.shared.showOK(
                            title: "Failed to get current keys!",
                            message: "Airlift could not read the current Passcode keys. Check logs for more info."
                        )
                    }
                } else {
                    AirliftBridge.shared.appendFeatureLog("passcode", "Hotd0g Get Current Keys failed: \(outcome.1 ?? "unknown error")")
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
                let outcome = await Task.detached(priority: .userInitiated) { () -> (VehicleHotd0gPasscodeResetResult?, String?) in
                    do {
                        return (try VehicleHotd0gPasscodeStore.reset(), nil)
                    } catch {
                        return (nil, error.localizedDescription)
                    }
                }.value
                isResettingKeys = false
                if let result = outcome.0, result.failed == 0 {
                    airlift.clearPasscodeTheme()
                    VehicleHaptics.soft()
                    VehicleAlertPresenter.shared.showOK(
                        title: "Successfully reset keys!",
                        message: "Passcode keys were reset on the device and in Vehicle."
                    )
                } else {
                    AirliftBridge.shared.appendFeatureLog("passcode", "Hotd0g Reset failed: \(outcome.1 ?? "failed to remove \(outcome.0?.failed ?? 0) file(s)")")
                    VehicleAlertPresenter.shared.showOK(
                        title: "Failed to reset keys!",
                        message: "Check logs for more info."
                    )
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

            if vehicleIsIOS26() {
                guard airlift.airliftFeatureReady() else {
                    VehicleAlertPresenter.shared.showOK(
                        title: "Failed to get MobilePhone path!",
                        message: "Check logs for more details."
                    )
                    return
                }
                let path = await airlift.findAppContainer(bundleID: "com.apple.mobilephone", logFeature: "dialer")
                guard let path, !path.isEmpty else {
                    VehicleAlertPresenter.shared.showOK(
                        title: "Failed to get MobilePhone path!",
                        message: "Check logs for more details."
                    )
                    return
                }
                containerPath = path
                UserDefaults.standard.set(path, forKey: "mpContainerPath")
                UserDefaults.standard.set("airlift", forKey: "mpContainerPathSource")
                VehicleHaptics.soft()
                return
            }

            let resolution = await Task.detached(priority: .utility) {
                VehicleContainerPathResolver.resolve(bundleID: "com.apple.mobilephone")
            }.value
            guard let resolution, !resolution.path.isEmpty else {
                print("(kp) Could not resolve MobilePhone container through Worse Query or Hotd0g")
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to get MobilePhone path!",
                    message: "Check logs for more details."
                )
                return
            }

            containerPath = resolution.path
            UserDefaults.standard.set(resolution.path, forKey: "mpContainerPath")
            UserDefaults.standard.set(resolution.source.rawValue, forKey: "mpContainerPathSource")
            print("(kp) fetched MobilePhone container through \(resolution.source.rawValue): \(resolution.path)")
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

