import SwiftUI
import UIKit
import UniformTypeIdentifiers
import ObjectiveC.runtime

let fm = FileManager.default
let device = UIDevice.current
var pipe = Pipe()
var sema = DispatchSemaphore(value: 0)

@main
struct VehicleApp: App {
    init() {
        // Configure log capture first so a failed Hotd0g startup probe is visible.
        setvbuf(stdout, nil, _IONBF, 0)
        dup2(pipe.fileHandleForWriting.fileDescriptor, STDOUT_FILENO)

        // This is intentionally the first app mechanism to run. Its bounded
        // XPC check completes before launch scans, App Group discovery or UI.
        VehicleManager.shared.checkHotd0gConnectionAtLaunch()
        VehicleHotd0gCarrierBookmark.restoreSavedBookmark()

        UserDefaults.standard.register(defaults: ["atomic_write": true])
        VehicleDocumentPickerCompatibility.installOnce()
        group = wq.getAppGroup()
        DialerPasscodePrefix.scanAtAppLaunch()
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
        }
    }
}



/// Mirrors Erosion's UIDocumentPickerController fix for importing archive files.
private enum VehicleDocumentPickerCompatibility {
    private static var didInstall = false

    static func installOnce() {
        guard !didInstall else { return }
        didInstall = true
        guard
            let original = class_getInstanceMethod(
                UIDocumentPickerViewController.self,
                #selector(UIDocumentPickerViewController.init(forOpeningContentTypes:asCopy:))
            ),
            let replacement = class_getInstanceMethod(
                UIDocumentPickerViewController.self,
                #selector(UIDocumentPickerViewController.vehicle_fix_init(forOpeningContentTypes:asCopy:))
            ) else { return }
        method_exchangeImplementations(original, replacement)
    }
}

private extension UIDocumentPickerViewController {
    @objc func vehicle_fix_init(forOpeningContentTypes contentTypes: [UTType], asCopy: Bool) -> UIDocumentPickerViewController {
        // BlobSwap-style folder selection must retain a security-scoped URL.
        // Archive and ordinary file importers keep Vehicle's copy behavior.
        let shouldCopy = contentTypes.contains(.folder) ? false : true
        return vehicle_fix_init(forOpeningContentTypes: contentTypes, asCopy: shouldCopy)
    }
}
