import Foundation

/// Quiet startup lookup for the MobilePhone data container, matching Erosion's
/// Worse Query discovery path. A manually supplied/cached path is never replaced.
enum MobilePhoneContainerResolver {
    private static let queue = DispatchQueue(
        label: "com.ceoca.vehicle.mobilephone-container-prefetch",
        qos: .background
    )
    private static var scheduled = false

    static func prefetchWorseQueryIfMissing() {
        guard !vehicleIsIOS26(), !scheduled else { return }
        scheduled = true
        queue.asyncAfter(deadline: .now() + 24) {
            let existing = UserDefaults.standard.string(forKey: "mpContainerPath") ?? ""
            guard existing.isEmpty else { return }
            guard let resolution = VehicleContainerPathResolver.resolve(bundleID: "com.apple.mobilephone") else { return }
            let found = resolution.path
            UserDefaults.standard.set(found, forKey: "mpContainerPath")
            UserDefaults.standard.set(resolution.source.rawValue, forKey: "mpContainerPathSource")
        }
    }
}
