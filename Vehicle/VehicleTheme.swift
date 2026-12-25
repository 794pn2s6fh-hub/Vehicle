import SwiftUI
import UIKit

enum VehicleTheme {
    static let accentDefaultsKey = "vehicle.accentColorHex"
    static let defaultAccentHex = "F00000FF"

    static var currentUIColor: UIColor {
        let storedHex = UserDefaults.standard.string(forKey: accentDefaultsKey) ?? defaultAccentHex
        return UIColor(color(fromHex: storedHex))
    }

    static func color(fromHex hex: String) -> Color {
        let value = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard (value.count == 6 || value.count == 8), let rgba = UInt64(value, radix: 16) else {
            return Color(red: 240.0 / 255.0, green: 0, blue: 0)
        }
        let hasAlpha = value.count == 8
        let alpha = hasAlpha ? Int(rgba & 0xFF) : 255
        let rgb = hasAlpha ? (rgba >> 8) : rgba
        return Color(
            .sRGB,
            red: Double((rgb >> 16) & 0xFF) / 255.0,
            green: Double((rgb >> 8) & 0xFF) / 255.0,
            blue: Double(rgb & 0xFF) / 255.0,
            opacity: Double(alpha) / 255.0
        )
    }

    /// Returns nil for near-black and near-white so the picker cannot select
    /// either extreme as the app accent.
    static func permittedHex(from color: Color) -> String? {
        let uiColor = UIColor(color)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return nil
        }

        let r = Int((red * 255).rounded())
        let g = Int((green * 255).rounded())
        let b = Int((blue * 255).rounded())

        let isNearBlack = r <= 5 && g <= 5 && b <= 5
        let isNearWhite = r >= 250 && g >= 250 && b >= 250
        guard !isNearBlack, !isNearWhite else { return nil }

        let a = Int((alpha * 255).rounded())
        return String(format: "%02X%02X%02X%02X", r, g, b, a)
    }
}

private struct VehicleAccentColorKey: EnvironmentKey {
    static let defaultValue = VehicleTheme.color(fromHex: VehicleTheme.defaultAccentHex)
}

extension EnvironmentValues {
    var vehicleAccentColor: Color {
        get { self[VehicleAccentColorKey.self] }
        set { self[VehicleAccentColorKey.self] = newValue }
    }
}
