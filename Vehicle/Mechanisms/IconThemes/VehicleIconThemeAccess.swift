// SPDX-License-Identifier: GPL-3.0-only
// Objective-C bridge for Samae's CSStore reader, routed through Vehicle's
// existing ResSet27 Hotd0g grant implementation.

import Foundation

@objc(VehicleIconThemeAccess)
public nonisolated final class VehicleIconThemeAccess: NSObject {
    @objc public static func grant(_ path: String) -> Bool {
        do {
            try VehicleResSet27Hotd0gBridge.ensureAccess(to: path, requireWritable: false)
            return true
        } catch {
            return false
        }
    }
}
