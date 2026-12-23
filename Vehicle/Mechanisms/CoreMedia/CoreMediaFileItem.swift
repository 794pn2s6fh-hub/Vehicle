import Foundation
import UniformTypeIdentifiers

struct FileItem: Identifiable {
    var id: String { fileURL.standardizedFileURL.path }
    var name: String
    var fileURL: URL
    var destURL: URL
    var type: FileType
    var uttype: UTType
    var size: Int
    var creationDate: Date
    var modifiedDate: Date
    var creationDateStr: String
    var modifiedDateStr: String
    var hidden: Bool
    var posixPerms: String
    var owner: String
    var group: String
    var readable: Bool?
    var writable: Bool?
    var executable: Bool?
}

enum FileType: String {
    case file, folder, symlink
    var sortOrder: Int {
        switch self {
        case .file: return 0
        case .symlink: return 1
        case .folder: return 2
        }
    }
}
