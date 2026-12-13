import Foundation
import UIKit

// The size options used by Erosion's Airlift passcode-theme writer.
enum KPSize: Int, CaseIterable {
    case defSize, small, medium, large, custom
    
    var float: CGFloat {
        switch self {
        case .small: return CGFloat(150)
        case .medium: return CGFloat(205)
        case .large: return CGFloat(225)
        default: return CGFloat(0)
        }
    }
    
    var label: String {
        switch self {
        case .defSize: return "Default"
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        case .custom: return "Custom"
        }
    }
}

enum KPSizeLimits {
    static let min = CGFloat(50)
    static let max = CGFloat(2500)
}

/// Shared image processing helper used by Airlift's passcode-theme export path.
/// The resizing and circular clipping algorithm is copied from Erosion's KeypadManager.
final class KeypadManager {
    static let shared = KeypadManager()

    func resizeAndRet(
        withData data: Data,
        newSize: CGFloat = 0,
        customSize: CGSize? = nil,
        shallCircle: Bool = false,
        isDefault: Bool = false
    ) -> Data {
        guard let image = UIImage(data: data) else { return data }
        var width = isDefault ? image.size.width : (customSize?.width ?? newSize)
        var height = isDefault ? image.size.height : (customSize?.height ?? newSize)
        width = min(max(width, KPSizeLimits.min), KPSizeLimits.max)
        height = min(max(height, KPSizeLimits.min), KPSizeLimits.max)
        let resized = image.resized(
            to: CGSize(width: width, height: height),
            shouldCircle: shallCircle
        )
        return resized.pngData() ?? data
    }
}

extension UIImage {
    func resized(to size: CGSize, scale: CGFloat = 1.0, shouldCircle: Bool = false) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false

        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let ctx = context.cgContext

            if shouldCircle {
                ctx.addEllipse(in: CGRect(origin: .zero, size: size))
                ctx.clip()

                let fillScale = max(size.width / self.size.width, size.height / self.size.height)
                let drawSize = CGSize(width: self.size.width * fillScale, height: self.size.height * fillScale)
                let origin = CGPoint(
                    x: (size.width - drawSize.width) / 2,
                    y: (size.height - drawSize.height) / 2
                )
                draw(in: CGRect(origin: origin, size: drawSize))
            } else {
                draw(in: CGRect(origin: .zero, size: size))
            }
        }
    }
}
