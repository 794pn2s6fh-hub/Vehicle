import Foundation
import Combine

final class VehicleManager: ObservableObject {
    static let shared = VehicleManager()

    @Published var shouldRespring = false

    private init() {}
}
