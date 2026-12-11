import Foundation
import Darwin

let mobileGestaltOSVersion = ProcessInfo.processInfo.operatingSystemVersion

func doubleSysVrs() -> Double {
    let pieces = [String(mobileGestaltOSVersion.majorVersion), String(mobileGestaltOSVersion.minorVersion)]
    return Double(pieces.joined(separator: ".")) ?? 0.0
}

func machineName() -> String {
    var systemInfo = utsname()
    uname(&systemInfo)
    let machineMirror = Mirror(reflecting: systemInfo.machine)
    return machineMirror.children.reduce("") { identifier, element in
        guard let value = element.value as? Int8, value != 0 else { return identifier }
        return identifier + String(UnicodeScalar(UInt8(value)))
    }
}
