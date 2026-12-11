import SwiftUI
import UIKit

let fm = FileManager.default
let device = UIDevice.current
var pipe = Pipe()
var sema = DispatchSemaphore(value: 0)

@main
struct VehicleApp: App {
    init() {
        UserDefaults.standard.register(defaults: ["atomic_write": true])
        // Resolve the effective App Group from this signed installation. A sideloader
        // may rewrite the entitlement; never substitute a made-up logged value.
        group = wq.getAppGroup()
        if !vehicleIsUnsupportedBuild() {
            if !vehicleIsIOS26() {
                VehiclePosterBoardPathResolver.prefetchWorseQueryIfMissing()
                MobilePhoneContainerResolver.prefetchWorseQueryIfMissing()
            }
            DialerPasscodePrefix.scanAtAppLaunch()
        }
        setvbuf(stdout, nil, _IONBF, 0)
        dup2(pipe.fileHandleForWriting.fileDescriptor, STDOUT_FILENO)
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .tint(VehicleTheme.accent)
        }
    }
}

enum VehicleTheme {
    static let accent = Color(red: 240.0 / 255.0, green: 0, blue: 0)
}
