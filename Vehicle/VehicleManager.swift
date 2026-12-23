import Foundation
import Combine

final class VehicleManager: ObservableObject {
    static let shared = VehicleManager()

    @Published var shouldRespring = false
    @Published private(set) var hasActiveAppGroup = false
    @Published private(set) var activeAppGroupIdentifier: String?
    @Published private(set) var hotd0gAvailable = false

    static let hotd0gAvailabilityDefaultsKey = "vehicle.hotd0g.availableAtLaunch"
    static var launchHotd0gAvailable: Bool {
        UserDefaults.standard.bool(forKey: hotd0gAvailabilityDefaultsKey)
    }

    /// Run before all other app mechanisms. A quiet success leaves no log line;
    /// failure is captured by the app's stdout log pipe and gates Hotd0g-only UI.
    func checkHotd0gConnectionAtLaunch() {
        let result = hd_probe_connection()
        let available = (result?["ok"] as? Bool) ?? false
        hotd0gAvailable = available
        UserDefaults.standard.set(available, forKey: Self.hotd0gAvailabilityDefaultsKey)
        if !available {
            print("[!] hotd0g could not be connected")
        }
    }

    func refreshAppGroupStatus() {
        let identifier = WorseQuery.resolvedAppGroupIdentifier()
        activeAppGroupIdentifier = identifier
        hasActiveAppGroup = identifier != nil
        group = identifier ?? WorseQuery.fallbackGroupIdentifier
    }

    private init() {}
}
