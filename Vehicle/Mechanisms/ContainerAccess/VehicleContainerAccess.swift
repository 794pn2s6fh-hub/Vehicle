import Foundation
import Darwin

/// Direct app-container access, restricted to /var/mobile/Containers.
/// Container enumeration is deferred until an explicit feature operation.
nonisolated enum VehicleContainerAccess {
    static let appContainersPath = "/var/mobile/Containers/Data/Application"
    private static let containersRootPath = "/var/mobile/Containers"
    private static let carrierBookmarkKey = "vehicle.containerAccess.carrierBookmark"
    private static let carrierMarkerName = ".VehicleContainersCarrier"
    private static let accessLock = NSLock()
    nonisolated(unsafe) private static var didGrantContainersAccess = false

    /// Creates the local FileProvider carrier and grants only the Containers root.
    /// The global Library and Media roots are never requested.
    static func ensureContainersAccess() -> Bool {
        accessLock.lock()
        defer { accessLock.unlock() }

        if didGrantContainersAccess { return true }
        guard let bookmark = loadOrCreateCarrierBookmark() else { return false }

        bs_set_carrier(bookmark)
        let granted = containersRootPath.withCString { bs_grant($0) }
        guard granted else { return false }

        didGrantContainersAccess = true
        return true
    }

    /// Lists only the immediate children of Data/Application.
    static func getDirPathsFM(_ path: String = appContainersPath) -> [String] {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: path) else {
            return []
        }
        return items.map { path + "/" + $0 }
    }

    /// Resolves the requested app by its ContainerManager metadata identifier.
    static func getContainerPath(_ containers: [String], forMatch match: String) -> String? {
        for path in containers {
            guard let bundleID = vehicleContainerBundleIdentifier(at: path) else { continue }
            if bundleID == match { return path }
        }
        return nil
    }

    /// Uses a saved UUID only after validating that it still identifies the requested app.
    static func resolveContainer(
        bundleID: String,
        defaultsKey: String,
        forceRefresh: Bool = false
    ) -> String? {
        guard ensureContainersAccess() else { return nil }
        let defaults = UserDefaults.standard

        if !forceRefresh,
           let cached = defaults.string(forKey: defaultsKey),
           let validated = validatedContainerPath(cached, bundleID: bundleID, grantAccess: false) {
            defaults.set(validated, forKey: defaultsKey)
            defaults.set("container-access", forKey: defaultsKey + "Source")
            return validated
        }

        let candidates = getDirPathsFM()
        guard let path = getContainerPath(candidates, forMatch: bundleID) else { return nil }
        defaults.set(path, forKey: defaultsKey)
        defaults.set("container-access", forKey: defaultsKey + "Source")
        return path
    }

    /// Validates a saved or manually entered path as a direct child of Data/Application.
    static func validatedContainerPath(
        _ path: String,
        bundleID: String,
        grantAccess: Bool = true
    ) -> String? {
        if grantAccess && !ensureContainersAccess() { return nil }
        let canonical = URL(fileURLWithPath: path).standardizedFileURL.path
        let prefix = appContainersPath + "/"
        guard canonical.hasPrefix(prefix) else { return nil }
        let child = String(canonical.dropFirst(prefix.count))
        guard !child.isEmpty, !child.contains("/"), child != ".", child != "..",
              vehicleContainerBundleIdentifier(at: canonical) == bundleID else {
            return nil
        }
        return canonical
    }

    /// Reads the detected language prefix from the existing TelephonyUI cache filenames.
    static func detectedPrefix(in directory: URL) -> String {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ), let first = urls.first,
           let prefix = first.lastPathComponent.split(separator: "-").first else {
            return "other"
        }
        return String(prefix)
    }

    private static func loadOrCreateCarrierBookmark() -> Data? {
        let defaults = UserDefaults.standard
        if let existing = defaults.data(forKey: carrierBookmarkKey), !existing.isEmpty {
            return existing
        }

        guard let documents = FileManager.default.urls(
            for: .documentDirectory,
            in: .userDomainMask
        ).first else { return nil }

        let marker = documents.appendingPathComponent(carrierMarkerName, isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: marker,
                withIntermediateDirectories: true
            )
            let bookmark = try marker.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            defaults.set(bookmark, forKey: carrierBookmarkKey)
            return bookmark
        } catch {
            return nil
        }
    }
}
