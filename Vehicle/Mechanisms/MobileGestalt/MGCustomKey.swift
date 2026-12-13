import Foundation

struct MGCustomKey: Identifiable, Codable, Equatable {
    var id: String { key }
    let key: String
    var value: Int
    var isOn = false
}
