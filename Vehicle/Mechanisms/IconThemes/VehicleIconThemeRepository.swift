// SPDX-License-Identifier: GPL-3.0-only
//
// ZIP icon extraction adapted from Samae's IconThemeRepo (GPL-3.0-only).
// Vehicle imports PNG files whose names are reverse-DNS Bundle IDs.

import Foundation
import UIKit
import ImageIO
import ZIPFoundation

nonisolated enum VehicleIconThemeRepository {
    static func icons(fromZipAt zipURL: URL) throws -> [VehicleIconImport] {
        let securityScope = zipURL.startAccessingSecurityScopedResource()
        defer {
            if securityScope { zipURL.stopAccessingSecurityScopedResource() }
        }

        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: output) }

        do {
            try FileManager.default.unzipItem(at: zipURL, to: output)
        } catch {
            throw VehicleIconThemeError.io("The theme archive could not be opened: \(error.localizedDescription)")
        }
        return try icons(fromFolder: output)
    }

    static func icons(fromFolder folder: URL) throws -> [VehicleIconImport] {
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw VehicleIconThemeError.io("The selected folder could not be read.")
        }

        var seen = Set<String>()
        var result: [VehicleIconImport] = []
        for case let file as URL in enumerator {
            guard file.pathExtension.lowercased() == "png",
                  let bundleID = bundleID(fromFileName: file.lastPathComponent),
                  seen.insert(bundleID.lowercased()).inserted,
                  let png = render(file) else {
                continue
            }
            result.append(VehicleIconImport(
                bundleID: bundleID,
                title: VehicleIconThemeStore.friendlyName(for: bundleID),
                png: png
            ))
        }

        guard !result.isEmpty else {
            throw VehicleIconThemeError.invalidInput(
                "No PNG icons named by Bundle ID were found in this ZIP."
            )
        }
        return result.sorted {
            let order = $0.title.localizedCaseInsensitiveCompare($1.title)
            if order == .orderedSame {
                return $0.bundleID.localizedCaseInsensitiveCompare($1.bundleID) == .orderedAscending
            }
            return order == .orderedAscending
        }
    }

    static func bundleID(fromFileName name: String) -> String? {
        var base = (name as NSString).deletingPathExtension.trimmingCharacters(in: .whitespaces)
        for suffix in ["-large", "@3x", "@2x"] where base.hasSuffix(suffix) {
            base = String(base.dropLast(suffix.count))
            break
        }
        base = base.trimmingCharacters(in: .whitespaces)
        return base.isEmpty ? nil : base
    }

    static func render(_ fileURL: URL) -> Data? {
        autoreleasepool {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 512
            ]
            guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
                  let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            return png(from: UIImage(cgImage: cgImage), size: CGSize(width: 256, height: 256))
        }
    }

    /// Same centered aspect-fill output used by Samae's icon ZIP importer.
    static func png(from image: UIImage, size: CGSize) -> Data? {
        guard image.size.width > 0, image.size.height > 0,
              size.width > 0, size.height > 0 else { return nil }

        let scale = max(size.width / image.size.width, size.height / image.size.height)
        let scaledSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let origin = CGPoint(
            x: (size.width - scaledSize.width) / 2,
            y: (size.height - scaledSize.height) / 2
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: origin, size: scaledSize))
        }.pngData()
    }
}
