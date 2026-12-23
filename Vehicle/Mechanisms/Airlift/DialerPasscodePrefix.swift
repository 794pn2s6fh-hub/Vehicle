import Foundation
import ZIPFoundation

/// Shared dialer/passcode asset prefix selection used by Erosion's Airlift theme writer.
enum DialerPasscodePrefix {
    static let defaultsKey = "vehicle.customKeypads.detectedPrefix"
    static let manualOverrideKey = "vehicle.customKeypads.prefixOverride"
    static let manualOverrideEnabledKey = "vehicle.customKeypads.prefixWasManuallySet"
    static var defaultDisplayValue: String { "\(preferredLanguageCode)-" }

    static func normalizeForSettings(_ raw: String) -> String { normalize(raw) }

    static var currentCode: String {
        let defaults = UserDefaults.standard
        let manual = defaults.string(forKey: manualOverrideKey) ?? ""
        let detected = defaults.string(forKey: defaultsKey) ?? ""
        let stored = defaults.bool(forKey: manualOverrideEnabledKey) && !manual.isEmpty
            ? manual
            : (detected.isEmpty ? defaultDisplayValue : detected)
        let code = normalize(stored)
        return code.isEmpty ? preferredLanguageCode : code
    }

    private static var preferredLanguageCode: String {
        let language = Locale.preferredLanguages.first ?? "en"
        let code = String(language.split(separator: "-").first ?? Substring(language.prefix(2)))
        let normalized = normalize(code)
        return normalized.isEmpty ? "en" : normalized
    }

    private static let scanQueue = DispatchQueue(
        label: "com.ceoca.vehicle.dialer-passcode-prefix-scan",
        qos: .background
    )
    private static var scanScheduledForProcess = false

    /// Detects the installed TelephonyUI-10 language prefix once per process.
    /// Uses Airlift on iOS 26 and the bounded Worse Query -> Hotd0g resolver later.
    static func scanAtAppLaunch() {
        guard !scanScheduledForProcess else { return }
        scanScheduledForProcess = true
        scanQueue.asyncAfter(deadline: .now() + 12) {
            Task {
                let defaults = UserDefaults.standard
                guard !defaults.bool(forKey: manualOverrideEnabledKey) else { return }
                guard defaults.string(forKey: defaultsKey)?.isEmpty != false else { return }
                guard let detected = await discoverInstalledPrefix() else { return }
                // Re-check after the potentially slow scan so a value entered
                // manually while discovery was running is never overwritten.
                guard !defaults.bool(forKey: manualOverrideEnabledKey) else { return }
                defaults.set("\(detected)-", forKey: defaultsKey)
            }
        }
    }

    /// Explicitly reruns the same InCallService prefix scan used at launch.
    /// Unlike the launch scan, this manual request is allowed to replace a saved prefix.
    static func scanNow(completion: @escaping (String?) -> Void) {
        scanQueue.async {
            Task {
                let detected = await discoverInstalledPrefix()
                DispatchQueue.main.async {
                    completion(detected)
                }
            }
        }
    }

    /// iOS 26 uses Erosion's Airlift container/read route; newer supported
    /// versions try Worse Query first and Hotd0g if it cannot resolve the container.
    private static func discoverInstalledPrefix() async -> String? {
        if vehicleIsIOS26() {
            return await discoverInstalledPrefixViaAirlift()
        }
        return discoverInstalledPrefixViaWorseQuery()
    }

    private static func discoverInstalledPrefixViaWorseQuery() -> String? {
        guard let resolution = VehicleContainerPathResolver.resolve(bundleID: "com.apple.InCallService") else {
            return nil
        }
        let target = URL(fileURLWithPath: resolution.path, isDirectory: true)
            .appendingPathComponent("Library/Caches/TelephonyUI-10", isDirectory: true)
        let access = VehicleContainerPathResolver.grantAccess(path: target.path)
        guard access.0 else { return nil }
        defer { if access.1 >= 0 { releaseSandboxAccess(access.1) } }

        guard let names = try? FileManager.default.contentsOfDirectory(atPath: target.path) else {
            return nil
        }
        return selectPrefix(from: names)
    }

    private static func discoverInstalledPrefixViaAirlift() async -> String? {
        let bridge = AirliftBridge.shared
        guard let container = await bridge.findAppContainer(
            bundleID: "com.apple.InCallService",
            logFeature: "dialer"
        ) else { return nil }

        let target = URL(fileURLWithPath: container, isDirectory: true)
            .appendingPathComponent("Library/Caches/TelephonyUI-10", isDirectory: true).path + "/"
        let archiveData: Data? = await withCheckedContinuation { continuation in
            bridge.readRemoteFolderArchive(
                path: target,
                logLabel: "InCallService prefix scan",
                feature: "dialer"
            ) { data in
                continuation.resume(returning: data)
            }
        }
        guard let archiveData, !archiveData.isEmpty else { return nil }

        let archiveURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("Vehicle-Prefix-\(UUID().uuidString).zip")
        let extractionRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("Vehicle-Prefix-\(UUID().uuidString)", isDirectory: true)
        do {
            try archiveData.write(to: archiveURL, options: .atomic)
            defer {
                try? FileManager.default.removeItem(at: archiveURL)
                try? FileManager.default.removeItem(at: extractionRoot)
            }
            try FileManager.default.createDirectory(at: extractionRoot, withIntermediateDirectories: true)
            try FileManager.default.unzipItem(at: archiveURL, to: extractionRoot)
            let files = (FileManager.default.enumerator(
                at: extractionRoot,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )?.allObjects.compactMap { $0 as? URL } ?? [])
            return selectPrefix(from: files.map(\.lastPathComponent))
        } catch {
            bridge.appendFeatureLog("dialer", "InCallService Airlift prefix scan failed: \(error.localizedDescription)")
            try? FileManager.default.removeItem(at: archiveURL)
            try? FileManager.default.removeItem(at: extractionRoot)
            return nil
        }
    }

    private static func selectPrefix(from filenames: [String]) -> String? {
        let available = Set(filenames.compactMap(prefixFromTelephonyFilename))
        guard !available.isEmpty else { return nil }
        if available.contains(preferredLanguageCode) { return preferredLanguageCode }
        if available.contains("other") { return "other" }
        if available.contains("en") { return "en" }
        return available.sorted().first
    }

    private static func prefixFromTelephonyFilename(_ filename: String) -> String? {
        guard let separator = filename.firstIndex(of: "-") else { return nil }
        let candidate = String(filename[..<separator]).lowercased()
        guard !candidate.isEmpty,
              candidate.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else {
            return nil
        }
        let remainder = filename[filename.index(after: separator)...]
        guard let key = remainder.first,
              key.isNumber || key == "*" || key == "#",
              remainder.contains("--mask") || remainder.contains("--white") else {
            return nil
        }
        return candidate
    }

    private static func normalize(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let withoutTrailingSeparator = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return String(withoutTrailingSeparator.filter { $0.isLetter || $0.isNumber || $0 == "_" })
    }
}
