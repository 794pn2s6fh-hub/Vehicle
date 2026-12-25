import Foundation

/// Shared dialer/passcode asset prefix selection for TelephonyUI keypad assets.
enum DialerPasscodePrefix {
    static let defaultsKey = "vehicle.customKeypads.detectedPrefix"
    static let manualOverrideKey = "vehicle.customKeypads.prefixOverride"
    static let manualOverrideEnabledKey = "vehicle.customKeypads.prefixWasManuallySet"
    static var defaultDisplayValue: String { "\(preferredLanguageCode)-" }

    static func normalizeForSettings(_ raw: String) -> String { normalize(raw) }

    /// Converts the editable Prefix field into the filename prefix used by Dialer operations.
    /// Unlike currentCode, this never substitutes an automatically detected or system prefix.
    static func assetPrefix(fromSettings raw: String) -> String { normalize(raw) }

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
    /// Reads the MobilePhone TelephonyUI-10 prefix when the user presses Prefix Fetch.
    static func scanNow(completion: @escaping (String?) -> Void) {
        scanQueue.async {
            let detected = VehicleContainerAccess.resolveContainer(
                bundleID: "com.apple.mobilephone",
                defaultsKey: "mpContainerPath",
                forceRefresh: true
            ).map { container in
                let cache = URL(fileURLWithPath: container, isDirectory: true)
                    .appendingPathComponent("Library/Caches/TelephonyUI-10", isDirectory: true)
                return VehicleContainerAccess.detectedPrefix(in: cache)
            }
            DispatchQueue.main.async {
                completion(detected)
            }
        }
    }

    private static func normalize(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let withoutTrailingSeparator = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return String(withoutTrailingSeparator.filter { $0.isLetter || $0.isNumber || $0 == "_" })
    }
}
