import SwiftUI

struct MobileGestaltView: View {
    @EnvironmentObject private var manager: VehicleManager
    @StateObject private var store = GestaltStore.shared
    private let showHiddenTweaks = true

    @State private var mgSubtype = 0
    @State private var mgOgSubtype = 0
    @State private var mgOgDeviceName = ""
    @State private var mgEnableDeviceName = false
    @State private var mgProductType = ""
    @State private var accessHandle: Int64 = -1
    @State private var isPreparingAccess = false
    @State private var legacyWQAccessPrepared = false
    @State private var applyWhenAccessReady = false

    private var usesSplorkAccess: Bool {
        vehicleIsIOS26() || vehicleIsIOS273DB2OrLater()
    }

    private var usesLegacyWQCompatibility: Bool {
        vehicleIsIOS27OrLater() && !vehicleIsIOS273DB2OrLater()
    }

    private var hasWriteAccessForCurrentRoute: Bool {
        usesSplorkAccess ? accessHandle >= 0 : (usesLegacyWQCompatibility ? legacyWQAccessPrepared : accessHandle >= 0)
    }

    @AppStorage("mgDeviceName") private var mgDeviceName = ""
    @AppStorage("ogMachineName") private var ogMachineName = ""
    @AppStorage("mgCustKeyArray") private var customKeys: [MGCustomKey] = []

    var body: some View {
        List {
            Section {
                Picker("Subtype", selection: $mgSubtype) {
                    Text("Original (\(mgOgSubtype))").tag(mgOgSubtype)
                    if isDynamIslandHD() && doubleSysVrs() < 19.0 {
                        Text("Disable Dynamic Island").tag(2436)
                    }
                    Text("iPhone 14 Pro").tag(2436)
                    Text("iPhone 14 Pro Max").tag(2796)
                    Text("iPhone 15 Pro Max").tag(2976)
                    if doubleSysVrs() >= 18.0 {
                        Text("iPhone 16 Pro").tag(2622)
                        Text("iPhone 16 Pro Max").tag(2868)
                    }
                    if doubleSysVrs() >= 26.0 {
                        Text("iPhone Air").tag(2736)
                    }
                    if doubleSysVrs() >= 27.0 {
                        Text("iPhone 18 Pro Max").tag(2670)
                    }
                    if isHomeButtonHD() || showHiddenTweaks {
                        Text("iPhone X Gestures").tag(2436)
                    }
                }

                Toggle("Custom Device Name", isOn: $mgEnableDeviceName)
                if mgEnableDeviceName {
                    TextField("Device Name", text: $mgDeviceName)
                }
            } header: {
                HeaderLabel("Device", symbol: "iphone")
            }

            Section {
                if !isDynamIslandHD() || showHiddenTweaks {
                    VehiclePlainToggle(
                        "Dynamic Island Capability",
                        minVrs: 19.0,
                        isOn: store.mgKeyBinding([MGKey.island])
                    )
                }

                if !isAODHD() || showHiddenTweaks {
                    VehiclePlainToggle(
                        "Always On",
                        minVrs: 18.0,
                        isOn: store.mgKeyBinding([MGKey.AOD, MGKey.AOTime])
                    )
                    if store.isEnabled([MGKey.AOD]) || showHiddenTweaks {
                        VehiclePlainToggle(
                            "AOD Vibrancy",
                            minVrs: 18.0,
                            isOn: store.mgKeyBinding([MGKey.AODVibrancy])
                        )
                    }
                }

                if !isBootChimeHD() || showHiddenTweaks {
                    VehiclePlainToggle("Boot/Shutdown Chime", isOn: store.mgKeyBinding([MGKey.bootChime]))
                }

                VehiclePlainToggle(
                    "Disable Wallpaper Parallax",
                    isOn: store.mgKeyBinding([MGKey.wallpaperParallax], enableValue: 0)
                )

                if !isChargeLimitHD() || showHiddenTweaks {
                    VehiclePlainToggle(
                        "Charge Limit",
                        minVrs: 17.0,
                        isOn: store.mgKeyBinding([MGKey.chargeLim])
                    )
                }

                if isHomeButtonHD() || showHiddenTweaks {
                    VehiclePlainToggle("Tap to Wake", isOn: store.mgKeyBinding([MGKey.tapToWake]))
                }
            } header: {
                HeaderLabel("Software & Hardware", symbol: "gearshape")
            }

            Section {
                if !isPWMHD() || showHiddenTweaks {
                    VehiclePlainToggle(
                        "Pulse Width Modulation",
                        minVrs: 19.0,
                        isOn: store.mgKeyBinding([MGKey.pwm])
                    )
                }
                if !isCrashDectHD() || showHiddenTweaks {
                    VehiclePlainToggle("Crash Detection", isOn: store.mgKeyBinding([MGKey.crashDet]))
                }
                if ogMachineName.contains("iPhone") || showHiddenTweaks {
                    VehiclePlainToggle("Apple Pencil", isOn: store.mgKeyBinding([MGKey.appPencil]))
                }
                if !isActionButtonHD() || showHiddenTweaks {
                    VehiclePlainToggle(
                        "Action Button",
                        minVrs: 17.0,
                        isOn: store.mgKeyBinding([MGKey.actButton])
                    )
                }
                if !isCamControlHD() || showHiddenTweaks {
                    VehiclePlainToggle(
                        "Camera Control",
                        minVrs: 18.0,
                        isOn: store.mgKeyBinding([MGKey.camButton, MGKey.grapPefr])
                    )
                }
            } header: {
                HeaderLabel("Bundles", symbol: "gear")
            }

            Section {
                VehiclePlainToggle(
                    "Disable Regional Restrictions",
                    isOn: store.mgRegionRestrictionsBinding()
                )

                VehiclePlainToggle(
                    "Security Research Device",
                    minVrs: 26.0,
                    isOn: store.mgKeyBinding([MGKey.srd])
                )

                if !isAppleIntellHD() || showHiddenTweaks {
                    VehiclePlainToggle(
                        "Apple Intelligence",
                        minVrs: 18.1,
                        isOn: store.mgKeyBinding([MGKey.appIntell])
                    )
                    .onChange(of: store.mgKeyBinding([MGKey.appIntell]).wrappedValue) { _, isEnabled in
                        if isEnabled {
                            store.mgPullKeys([MGKey.intBuild, MGKey.intInstall])
                        }
                    }
                }

                Picker("Spoofing", selection: $mgProductType) {
                    Text("Default").tag(ogMachineName)
                    if ogMachineName.contains("Pad") {
                        if doubleSysVrs() >= 17.4 {
                            Text("iPad Pro 11-inch (M4)").tag("iPad16,3")
                            Text("iPad Pro 11-inch (M4, Cellular)").tag("iPad16,4")
                        }
                        Text("iPad Pro 11-inch (4th Gen)").tag("iPad14,3")
                        Text("iPad Pro 11-inch (4th Gen, Cellular)").tag("iPad14,4")
                    } else {
                        Text("iPhone 15 Pro").tag("iPhone16,1")
                        Text("iPhone 15 Pro Max").tag("iPhone16,2")
                        if doubleSysVrs() >= 18.0 {
                            Text("iPhone 16").tag("iPhone17,3")
                            Text("iPhone 16 Plus").tag("iPhone17,4")
                            Text("iPhone 16 Pro").tag("iPhone17,1")
                            Text("iPhone 16 Pro Max").tag("iPhone17,2")
                        }
                        if doubleSysVrs() >= 19.0 {
                            Text("iPhone 17").tag("iPhone18,3")
                            Text("iPhone 17 Pro").tag("iPhone18,1")
                            Text("iPhone 17 Pro Max").tag("iPhone18,2")
                            Text("iPhone Air").tag("iPhone18,4")
                        }
                        if doubleSysVrs() >= 27.0 {
                            Text("iPhone 18 Pro").tag("iPhone19,2")
                            Text("iPhone 18 Pro Max").tag("iPhone19,3")
                            Text("iPhone Duo").tag("iPhone19,4")
                        }
                    }
                }
            } header: {
                HeaderLabel("Eligibility Flags", symbol: "flag")
            }

            Section {
                VehiclePlainToggle("Internal Install", isOn: store.mgKeyBinding([MGKey.intInstall]))
                VehiclePlainToggle("Internal Build", isOn: store.mgKeyBinding([MGKey.intBuild]))
            } header: {
                HeaderLabel("Internal", symbol: "ant")
            }
            .disabled(store.isEnabled([MGKey.appIntell]))

            Section {
                if machineName().contains("iPad") || showHiddenTweaks {
                    VehiclePlainToggle("Stage Manager", isOn: store.mgKeyBinding([MGKey.stageMgr]))
                }

                VehiclePlainToggle(
                    "iPadOS Apps",
                    isOn: store.mgArrayKeyBinding(MGKey.ipadApps, value: [1, 2])
                )

                if store.strVal(forKey: MGKey.deviceClass) == "iPhone" || showHiddenTweaks {
                    VehiclePlainToggle("iPadOS UI", isOn: store.mgTrollPadBinding())
                }
            } header: {
                HeaderLabel("iPad", symbol: "ipad")
            }
        }
        .navigationTitle("MobileGestalt")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: applyTweaks) {
                    Image(systemName: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel("Apply tweaks")
            }
        }
        .onAppear(perform: prepareMobileGestalt)
        .onDisappear(perform: releaseMobileGestaltAccess)
    }

    private func prepareMobileGestalt() {
        guard accessHandle < 0, !legacyWQAccessPrepared, !isPreparingAccess else { return }

        if ogMachineName.isEmpty {
            ogMachineName = machineName()
        }

        // Preserve the supplied old implementation verbatim for iOS 27 through
        // 27.3 Developer Beta 1: load the dictionary before requesting WQ access.
        // This keeps the original toggle state populated on the first render.
        if usesLegacyWQCompatibility {
            store.mgCurrentDict = loadMobileGestalt()
            if !fm.isWritableFile(atPath: MGURL.fsGestaltURL.path) {
                let result = wq.grantAccess(path: MGURL.fsGestaltURL.deletingLastPathComponent().path)
                guard result.0 else {
                    print("(mg) failed to get write access to MobileGestalt: \(result.2)")
                    VehicleAlertPresenter.shared.showOK(
                        title: "Failed to get write access to MobileGestalt!",
                        message: "Tweaks will not apply. Check logs for more info."
                    )
                    return
                }
            }
            legacyWQAccessPrepared = true
            if applyWhenAccessReady {
                applyWhenAccessReady = false
                applyTweaks()
            }
            return
        }

        isPreparingAccess = true
        let useSplork = usesSplorkAccess
        Task {
            let grant = await Task.detached(priority: .userInitiated) { () -> (Int64, String) in
                if useSplork {
                    let handle = VehicleSplorkAccess.acquireMobileGestalt()
                    let detail = handle >= 0 ? "succeeded" : VehicleSplorkAccess.mobileGestaltErrorDescription(handle)
                    return (handle, detail)
                }

                let result = WorseQuery.grantAccessWorseQueryOnly(
                    path: MGURL.fsGestaltURL.deletingLastPathComponent().path
                )
                return (result.0 ? result.1 : -1, result.2)
            }.value

            isPreparingAccess = false
            guard grant.0 >= 0 else {
                let method = useSplork ? "Splork" : "Worse Query"
                print("(mg) \(method) failed to get write access to MobileGestalt: \(grant.1)")
                VehicleAlertPresenter.shared.showOK(
                    title: "Failed to get write access to MobileGestalt!",
                    message: "Tweaks will not apply. Check logs for more info."
                )
                return
            }

            accessHandle = grant.0
            store.mgCurrentDict = loadMobileGestalt()
            if applyWhenAccessReady {
                applyWhenAccessReady = false
                applyTweaks()
            }
        }
    }

    private func releaseMobileGestaltAccess() {
        guard accessHandle >= 0 else { return }
        if usesSplorkAccess {
            VehicleSplorkAccess.releaseHandle(accessHandle)
        } else {
            releaseSandboxAccess(accessHandle)
        }
        accessHandle = -1
    }

    private func loadMobileGestalt() -> NSMutableDictionary {
        do {
            let currentData = try Data(contentsOf: MGURL.fsGestaltURL)
            if !fm.fileExists(atPath: MGURL.savedGestaltURL.path) {
                try currentData.write(to: MGURL.savedGestaltURL)
            }

            guard let original = NSDictionary(contentsOf: MGURL.savedGestaltURL),
                  let originalCache = original["CacheExtra"] as? NSDictionary,
                  let originalArtwork = originalCache[MGKey.artwork] as? NSDictionary else {
                throw "failed to get original MobileGestalt artwork information"
            }

            mgOgSubtype = originalArtwork["ArtworkDeviceSubType"] as? Int ?? 0
            mgOgDeviceName = originalArtwork["ArtworkDeviceProductDescription"] as? String ?? ""

            guard let current = NSMutableDictionary(contentsOf: MGURL.fsGestaltURL) else {
                throw "failed to read MobileGestalt dictionary"
            }

            if let cacheExtra = current["CacheExtra"] as? NSDictionary,
               let artwork = cacheExtra[MGKey.artwork] as? NSDictionary {
                mgSubtype = artwork["ArtworkDeviceSubType"] as? Int ?? 0
                mgDeviceName = artwork["ArtworkDeviceProductDescription"] as? String ?? ""
                mgEnableDeviceName = mgDeviceName != mgOgDeviceName
                mgProductType = cacheExtra[MGKey.prodType] as? String ?? machineName()
            }

            return current
        } catch {
            print("(mg) failed to get MobileGestalt: \(error.localizedDescription)")
            VehicleAlertPresenter.shared.showOK(
                title: "Failed to get MobileGestalt!",
                message: "Tweaks will not work properly. Check logs for more info."
            )
            return NSMutableDictionary()
        }
    }

    private func applyTweaks() {
        guard hasWriteAccessForCurrentRoute, !isPreparingAccess else {
            applyWhenAccessReady = true
            if !isPreparingAccess { prepareMobileGestalt() }
            return
        }
        do {
            let dictionary = store.mgCurrentDict
            guard let cacheExtra = dictionary["CacheExtra"] as? NSMutableDictionary,
                  let artwork = cacheExtra[MGKey.artwork] as? NSMutableDictionary else {
                throw "failed to access MobileGestalt CacheExtra/ArtworkTraits"
            }

            artwork["ArtworkDeviceSubType"] = mgSubtype
            if mgEnableDeviceName {
                artwork["ArtworkDeviceProductDescription"] = mgDeviceName
            }
            cacheExtra[MGKey.prodType] = mgProductType

            for item in customKeys {
                if item.isOn {
                    cacheExtra[item.key] = true
                } else {
                    cacheExtra.removeObject(forKey: item.key)
                }
            }

            let data = try PropertyListSerialization.data(
                fromPropertyList: dictionary,
                format: .binary,
                options: 0
            )

            guard mgWrite(data) else {
                throw "MobileGestalt write operation failed"
            }

            print("(mg) successfully applied MobileGestalt tweaks")
            VehicleHaptics.soft()
            VehicleAlertPresenter.shared.showRespringPrompt(
                title: "Successfully applied tweaks!",
                message: "Respring your device to see changes.",
                onRespring: { manager.shouldRespring = true }
            )
        } catch {
            print("(mg) failed to apply MobileGestalt tweaks: \(error.localizedDescription)")
            VehicleAlertPresenter.shared.showOK(
                title: "Failed to apply Tweaks!",
                message: "Check logs for more info."
            )
        }
    }
}
