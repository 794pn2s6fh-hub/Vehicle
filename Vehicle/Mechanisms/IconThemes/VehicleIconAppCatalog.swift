// SPDX-License-Identifier: GPL-3.0-only
// LaunchServices CoreServicesStore reader adapted from Samae's AppCatalog.

import Foundation

nonisolated enum VehicleIconAppCatalog {
    struct Entry: Sendable {
        let bundleID: String
        let name: String
        let containerUUID: String?
    }

    private static let condition = NSCondition()
    private static var cachedEntries: [Entry] = []
    private static var cachedNames: [String: String] = [:]
    private static var cachedNamesByLowercaseID: [String: String] = [:]
    private static var didAttemptLoad = false
    private static var isLoading = false

    /// Only one caller performs the potentially slow LaunchServices read.
    /// Other callers wait for that exact result instead of receiving an empty
    /// cache while the first catalog scan is still running.
    static func entries() -> [Entry] {
        condition.lock()
        // Wait for the active reader. If it failed, this caller becomes the
        // next reader instead of treating the failed in-flight attempt as a
        // successful empty application catalog.
        while isLoading { condition.wait() }
        if didAttemptLoad {
            let result = cachedEntries
            condition.unlock()
            return result
        }
        isLoading = true
        condition.unlock()

        var output: [Entry] = []
        let apps = try? CSStore.shared.loadApps()
        if let apps {
            for app in apps where !app.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                output.append(Entry(
                    bundleID: app.bundleID.trimmingCharacters(in: .whitespacesAndNewlines),
                    name: app.name,
                    containerUUID: app.containerUUID.isEmpty ? nil : app.containerUUID
                ))
            }
        }
        output.sort {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            if order == .orderedSame {
                return $0.bundleID.localizedCaseInsensitiveCompare($1.bundleID) == .orderedAscending
            }
            return order == .orderedAscending
        }

        condition.lock()
        if apps != nil {
            cachedEntries = output
            cachedNames = Dictionary(output.map { ($0.bundleID, $0.name) },
                                     uniquingKeysWith: { first, _ in first })
            cachedNamesByLowercaseID = Dictionary(output.map { ($0.bundleID.lowercased(), $0.name) },
                                                  uniquingKeysWith: { first, _ in first })
            didAttemptLoad = true
        } else {
            // A failed attempt is retryable on the next independent request.
            didAttemptLoad = false
        }
        isLoading = false
        let result = cachedEntries
        condition.broadcast()
        condition.unlock()
        return result
    }

    static func nameByBundleID() -> [String: String] {
        _ = entries()
        condition.lock()
        let result = cachedNames
        condition.unlock()
        return result
    }

    /// A non-blocking cache-only lookup for UI/friendly-name fallbacks.
    static func cachedName(for bundleID: String) -> String? {
        condition.lock()
        let cleanID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = cachedNames[cleanID] ?? cachedNamesByLowercaseID[cleanID.lowercased()]
        condition.unlock()
        return result
    }

    static func name(for bundleID: String) -> String? {
        _ = entries()
        return cachedName(for: bundleID)
    }
}
