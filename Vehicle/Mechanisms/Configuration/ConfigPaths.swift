import Foundation

nonisolated enum VehicleConfigPaths {
    static let systemGroup = URL(fileURLWithPath: "/private/var/containers/Shared/SystemGroup")
    static let profiles = systemGroup.appendingPathComponent(
        "systemgroup.com.apple.configurationprofiles/Library/ConfigurationProfiles",
        isDirectory: true
    )
    static let sharedDeviceConfiguration = profiles.appendingPathComponent("SharedDeviceConfiguration.plist")
    static let cloudConfiguration = profiles.appendingPathComponent("CloudConfigurationDetails.plist")
}
