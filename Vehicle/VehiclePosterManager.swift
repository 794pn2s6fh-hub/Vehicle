import Foundation
import Combine
import ZIPFoundation

/// Keeps the imported .tendies packages in the same Documents/Wallpapers layout as Flake.
final class VehiclePosterManager: ObservableObject {
    static let shared = VehiclePosterManager()

    @Published private(set) var imports: [VehicleImportedWallpaper] = []

    private let fileManager = FileManager.default
    private let bundleIdentifier = "com.apple.PosterBoard"

    private var wallpapersDirectory: URL {
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("Wallpapers", isDirectory: true)
    }

    private init() {
        do {
            try fileManager.createDirectory(
                at: wallpapersDirectory,
                withIntermediateDirectories: true
            )
        } catch {
            print("(pb) failed to create imported wallpapers directory: \(error.localizedDescription)")
        }
        refresh()
    }

    // MARK: Import (.tendies)

    func importWallpaper(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            print("(pb) file import failed: \(error.localizedDescription)")

        case .success(let fileURL):
            let hasAccess = fileURL.startAccessingSecurityScopedResource()
            defer {
                if hasAccess {
                    fileURL.stopAccessingSecurityScopedResource()
                }
            }

            let packageName = fileURL.deletingPathExtension().lastPathComponent
            let temporaryDirectory = fileManager.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)

            do {
                try fileManager.createDirectory(
                    at: temporaryDirectory,
                    withIntermediateDirectories: true
                )
                defer { try? fileManager.removeItem(at: temporaryDirectory) }

                try fileManager.unzipItem(at: fileURL, to: temporaryDirectory)
                let topLevelItems = try fileManager.contentsOfDirectory(
                    at: temporaryDirectory,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ).filter {
                    $0.lastPathComponent != "__MACOSX" && $0.lastPathComponent != ".DS_Store"
                }

                if let descriptorDirectory = topLevelItems.first(where: {
                    let name = $0.lastPathComponent.lowercased()
                    return name == "descriptors" || name == "descriptor"
                }) {
                    try importDescriptorFolders(
                        from: descriptorDirectory,
                        packageName: packageName,
                        isMercury: false
                    )
                } else if let containerParent = topLevelItems.first(where: { item in
                    guard let children = try? fileManager.contentsOfDirectory(
                        at: item,
                        includingPropertiesForKeys: nil
                    ) else { return false }
                    return children.contains { $0.lastPathComponent.lowercased() == "container" }
                }),
                let containerDirectory = try? fileManager.contentsOfDirectory(
                    at: containerParent,
                    includingPropertiesForKeys: nil
                ).first(where: { $0.lastPathComponent.lowercased() == "container" }) {
                    try importMercuryFolders(
                        from: containerDirectory,
                        packageName: packageName
                    )
                } else {
                    throw VehiclePosterError.invalidPackage
                }

                refresh()
                print("(pb) imported .tendies package: \(packageName)")
            } catch {
                print("(pb) failed to import \(fileURL.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    private func importMercuryFolders(from containerDirectory: URL, packageName: String) throws {
        guard let enumerator = fileManager.enumerator(
            at: containerDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw VehiclePosterError.mercuryDescriptorsNotFound
        }

        var descriptorDirectory: URL?
        while let candidate = enumerator.nextObject() as? URL {
            if candidate.lastPathComponent.lowercased() == "descriptors",
               candidate.path.contains("com.apple.MercuryPoster") {
                descriptorDirectory = candidate
                break
            }
        }

        guard let descriptorDirectory else {
            throw VehiclePosterError.mercuryDescriptorsNotFound
        }

        try importDescriptorFolders(
            from: descriptorDirectory,
            packageName: packageName,
            isMercury: true
        )
    }

    private func importDescriptorFolders(
        from descriptorDirectory: URL,
        packageName: String,
        isMercury: Bool
    ) throws {
        let descriptorFolders = try fileManager.contentsOfDirectory(
            at: descriptorDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ).filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                && $0.lastPathComponent != "__MACOSX"
                && $0.lastPathComponent != ".DS_Store"
        }

        guard !descriptorFolders.isEmpty else {
            throw VehiclePosterError.noDescriptorsFound
        }

        for descriptorFolder in descriptorFolders {
            let suffix = isMercury ? "_MP" : ""
            let wrapper = wallpapersDirectory.appendingPathComponent(
                "\(packageName)__\(UUID().uuidString)\(suffix)",
                isDirectory: true
            )
            try fileManager.createDirectory(at: wrapper, withIntermediateDirectories: true)

            let storedDescriptor = wrapper.appendingPathComponent(
                UUID().uuidString,
                isDirectory: true
            )
            try fileManager.moveItem(at: descriptorFolder, to: storedDescriptor)

            if !isMercury {
                randomizeWallpaperIdentifiers(in: storedDescriptor)
            }
        }
    }

    // Flake's descriptor identifier normalization, retained for non-Mercury packages.
    private func randomizeWallpaperIdentifiers(in descriptorURL: URL) {
        let identifier = Int.random(in: 9999...99999)
        var regularFiles: [URL] = []

        if let enumerator = fileManager.enumerator(
            at: descriptorURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) {
            for case let fileURL as URL in enumerator {
                if (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    regularFiles.append(fileURL)
                }
            }
        }

        for fileURL in regularFiles {
            switch fileURL.lastPathComponent {
            case "com.apple.posterkit.provider.descriptor.identifier":
                try? String(identifier).data(using: .utf8)?.write(to: fileURL)
            case "com.apple.posterkit.provider.contents.userInfo":
                setPropertyListValue(fileURL, key: "wallpaperRepresentingIdentifier", value: identifier)
            case "Wallpaper.plist":
                setPropertyListValue(fileURL, key: "identifier", value: identifier)
            default:
                continue
            }
        }
    }

    private func setPropertyListValue(_ url: URL, key: String, value: Any) {
        do {
            guard let data = fileManager.contents(atPath: url.path),
                  var dictionary = try PropertyListSerialization.propertyList(
                    from: data,
                    options: [],
                    format: nil
                  ) as? [String: Any] else {
                throw VehiclePosterError.invalidPropertyList
            }

            dictionary[key] = value
            let updatedData = try PropertyListSerialization.data(
                fromPropertyList: dictionary,
                format: .binary,
                options: 0
            )
            try updatedData.write(to: url)
        } catch {
            print("(pb) failed to update wallpaper plist: \(error.localizedDescription)")
        }
    }

    // MARK: Imported list (Flake's list / delete behavior)

    func refresh() {
        do {
            let urls = try fileManager.contentsOfDirectory(
                at: wallpapersDirectory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
            let found = urls.compactMap { url -> VehicleImportedWallpaper? in
                guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                    return nil
                }
                return VehicleImportedWallpaper(url: url)
            }
            if Thread.isMainThread {
                imports = found
            } else {
                DispatchQueue.main.async { self.imports = found }
            }
        } catch {
            print("(pb) failed to list imported wallpapers: \(error.localizedDescription)")
            if Thread.isMainThread {
                imports = []
            } else {
                DispatchQueue.main.async { self.imports = [] }
            }
        }
    }

    func deleteImported(_ item: VehicleImportedWallpaper) {
        deleteImported([item])
    }

    func deleteImported(_ items: [VehicleImportedWallpaper]) {
        for item in items {
            do {
                try fileManager.removeItem(at: item.url)
                print("(pb) deleted imported package: \(item.names)")
            } catch {
                print("(pb) failed to delete \(item.url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        refresh()
    }

    func cleanImported() {
        do {
            try fileManager.createDirectory(at: wallpapersDirectory, withIntermediateDirectories: true)
            for item in try fileManager.contentsOfDirectory(at: wallpapersDirectory, includingPropertiesForKeys: nil) {
                try fileManager.removeItem(at: item)
            }
            print("(pb) cleaned imported wallpapers")
        } catch {
            print("(pb) failed to clean imported wallpapers: \(error.localizedDescription)")
        }
        refresh()
    }

    // MARK: Apply selected imports

    func applySelected(_ selected: [VehicleImportedWallpaper], containerPath: String) throws {
        let normalizedContainer = containerPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedContainer.isEmpty else { throw VehiclePosterError.containerPathMissing }
        guard !selected.isEmpty else { throw VehiclePosterError.noPackagesSelected }

        let work: [(source: URL, destinationRoot: URL)] = try selected.flatMap { item in
            let children = try fileManager.contentsOfDirectory(
                at: item.url,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ).filter {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    && $0.lastPathComponent != "__MACOSX"
                    && $0.lastPathComponent != ".DS_Store"
            }

            guard !children.isEmpty else { throw VehiclePosterError.noDescriptorsFound }
            let isMercury = item.url.lastPathComponent.hasSuffix("_MP")
            let relativePath = isMercury
                ? VehiclePosterPaths.mercuryDescriptors
                : VehiclePosterPaths.collectionsDescriptors
            let destination = URL(fileURLWithPath: normalizedContainer, isDirectory: true)
                .appendingPathComponent(relativePath, isDirectory: true)
            return children.map { (source: $0, destinationRoot: destination) }
        }

        let destinationRoots = Dictionary(grouping: work, by: { $0.destinationRoot.path })
            .values.compactMap { $0.first?.destinationRoot }
        var handles: [Int64] = []
        defer { handles.forEach(releaseSandboxAccess) }

        for destination in destinationRoots {
            let hotd0gAvailable = VehicleManager.launchHotd0gAvailable
            let access = VehicleContainerPathResolver.grantAccess(
                path: destination.path,
                preferHotd0g: hotd0gAvailable && vehicleIsIOS273DB1OrLater(),
                allowHotd0g: hotd0gAvailable
            )
            guard access.0 else {
                print("(pb) Worse Query/Hotd0g access failed for \(destination.path): \(access.2)")
                throw VehiclePosterError.accessDenied(access.2)
            }
            if access.1 >= 0 { handles.append(access.1) }
        }

        for entry in work {
            let target = entry.destinationRoot.appendingPathComponent(
                entry.source.lastPathComponent,
                isDirectory: true
            )
            do {
                if fileManager.fileExists(atPath: target.path) {
                    try fileManager.removeItem(at: target)
                }
                try fileManager.copyItem(at: entry.source, to: target)
                print("(pb) copied \(entry.source.lastPathComponent) to \(target.path)")
            } catch {
                print("(pb) failed to copy \(entry.source.lastPathComponent): \(error.localizedDescription)")
                throw error
            }
        }
    }

    func applySelectedAirlift(_ selected: [VehicleImportedWallpaper]) async throws {
        guard !selected.isEmpty else { throw VehiclePosterError.noPackagesSelected }
        let bridge = AirliftBridge.shared
        guard bridge.airliftFeatureReady() else { throw VehiclePosterError.airliftNotReady }
        guard let container = await bridge.findAppContainer(bundleID: bundleIdentifier, logFeature: "wallpapers") else {
            throw VehiclePosterError.airliftContainerMissing
        }
        print("(pb) Airlift PosterBoard container: \(container)")

        for item in selected {
            let children = try fileManager.contentsOfDirectory(
                at: item.url,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ).filter {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    && $0.lastPathComponent != "__MACOSX"
                    && $0.lastPathComponent != ".DS_Store"
            }
            guard !children.isEmpty else { throw VehiclePosterError.noDescriptorsFound }
            let isMercury = item.url.lastPathComponent.hasSuffix("_MP")
            let extensionID = isMercury ? "com.apple.MercuryPoster" : "com.apple.WallpaperKit.CollectionsPoster"
            let parent = URL(fileURLWithPath: container, isDirectory: true)
                .appendingPathComponent("Library/Application Support/PRBPosterExtensionDataStore/61/Extensions/\(extensionID)/descriptors", isDirectory: true).path

            for source in children {
                let flashUUID = UUID().uuidString.uppercased()
                let stageRoot = fileManager.temporaryDirectory
                    .appendingPathComponent("Vehicle-PB-\(UUID().uuidString)", isDirectory: true)
                let stagedDescriptor = stageRoot.appendingPathComponent(flashUUID, isDirectory: true)
                do {
                    try fileManager.createDirectory(at: stageRoot, withIntermediateDirectories: true)
                    try fileManager.copyItem(at: source, to: stagedDescriptor)
                    randomizeWallpaperIdentifiers(in: stagedDescriptor)
                    let remoteTarget = URL(fileURLWithPath: parent, isDirectory: true)
                        .appendingPathComponent(flashUUID, isDirectory: true).path
                    guard await bridge.createRemoteDirectory(localURL: stagedDescriptor, remotePath: remoteTarget) else {
                        throw VehiclePosterError.airliftWriteFailed("Could not inject descriptor \(source.lastPathComponent). Check Logs.")
                    }
                    if !isMercury {
                        let modernParent = URL(fileURLWithPath: container, isDirectory: true)
                            .appendingPathComponent("Library/Application Support/PRBPosterExtensionDataStore/61/Extensions/com.apple.Posters.CollectionsPosterApp/descriptors", isDirectory: true)
                        let modernTarget = modernParent.appendingPathComponent(flashUUID, isDirectory: true).path
                        _ = await bridge.createRemoteDirectory(localURL: stagedDescriptor, remotePath: modernTarget)
                    }
                } catch {
                    try? fileManager.removeItem(at: stageRoot)
                    throw error
                }
                try? fileManager.removeItem(at: stageRoot)
            }
        }

        let preferenceStage = fileManager.temporaryDirectory
            .appendingPathComponent("Vehicle-PB-Prefs-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: preferenceStage, withIntermediateDirectories: true)
            defer { try? fileManager.removeItem(at: preferenceStage) }
            let preferences: [String: Any] = [
                "PBF_RESET_FILE_PROTECTIONS": true,
                "PBF_LOCALE_DID_CHANGE": false,
                "PersistedPosterContainerBundleIdentifiers": [
                    "com.apple.Posters.CollectionsPosterApp",
                    "com.apple.WallpaperKit.CollectionsPoster"
                ],
                "CompletedPosterBundleIdentifierMigrations": [
                    "com.apple.Posters.UnityPosterApp.ExtragalacticPoster",
                    "com.apple.Posters.WeatherPosterApp.WeatherPoster",
                    "com.apple.Posters.UnityPosterApp.Unity2025Poster",
                    "com.apple.Posters.UnityPosterExtension",
                    "com.apple.Posters.UnityPosterApp.RhizomePoster",
                    "com.apple.Posters.KaleidoscopePosterApp.KaleidoscopePoster"
                ]
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: preferences, format: .binary, options: 0)
            try data.write(to: preferenceStage.appendingPathComponent("com.apple.PosterBoard.unprotectedUserDefaults.plist"))
            let appPreferences = URL(fileURLWithPath: container, isDirectory: true)
                .appendingPathComponent("Library/Preferences", isDirectory: true).path
            guard await bridge.writeDirectoryBatch(localDirectoryURL: preferenceStage, remotePath: appPreferences, logFeature: "wallpapers") else {
                throw VehiclePosterError.airliftWriteFailed("Could not write PosterBoard preferences to the app container.")
            }
            _ = await bridge.writeDirectoryBatch(
                localDirectoryURL: preferenceStage,
                remotePath: "/var/mobile/Library/Preferences",
                logFeature: "wallpapers"
            )
        } catch {
            try? fileManager.removeItem(at: preferenceStage)
            throw error
        }
        UserDefaults.standard.set(container, forKey: "pbContainerPath")
        UserDefaults.standard.set("airlift", forKey: "pbContainerPathSource")
        print("(pb) Airlift wallpaper injection completed")
    }

    func resetRemoteAirlift(relativePath: String) async -> Bool {
        let bridge = AirliftBridge.shared
        guard bridge.airliftFeatureReady() else { return false }
        guard let container = await bridge.findAppContainer(bundleID: bundleIdentifier, logFeature: "wallpapers") else { return false }
        let target = URL(fileURLWithPath: container, isDirectory: true)
            .appendingPathComponent(relativePath, isDirectory: true).path
        let removed = await bridge.removeRemotePath(target, logFeature: "wallpapers")
        if !removed { return false }
        let stageRoot = fileManager.temporaryDirectory
            .appendingPathComponent("Vehicle-PB-Reset-\(UUID().uuidString)", isDirectory: true)
        let emptyFolder = stageRoot.appendingPathComponent("descriptors", isDirectory: true)
        do {
            try fileManager.createDirectory(at: emptyFolder, withIntermediateDirectories: true)
            defer { try? fileManager.removeItem(at: stageRoot) }
            return await bridge.createRemoteDirectory(localURL: emptyFolder, remotePath: target)
        } catch {
            try? fileManager.removeItem(at: stageRoot)
            print("(pb) Airlift reset staging failed: \(error.localizedDescription)")
            return false
        }
    }
}

struct VehicleImportedWallpaper: Identifiable, Hashable {
    let url: URL
    var id: URL { url }

    var names: String {
        let name = url.lastPathComponent
        guard let separator = name.range(of: "__") else { return name }
        return String(name[..<separator.lowerBound])
    }
}

enum VehiclePosterPaths {
    static let collectionsDescriptors = "Library/Application Support/PRBPosterExtensionDataStore/61/Extensions/com.apple.WallpaperKit.CollectionsPoster/descriptors"
    static let mercuryDescriptors = "Library/Application Support/PRBPosterExtensionDataStore/61/Extensions/com.apple.MercuryPoster/descriptors"
}

enum VehiclePosterError: LocalizedError {
    case invalidPackage
    case mercuryDescriptorsNotFound
    case noDescriptorsFound
    case invalidPropertyList
    case containerPathMissing
    case noPackagesSelected
    case accessDenied(String)
    case airliftNotReady
    case airliftContainerMissing
    case airliftWriteFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidPackage:
            return "The selected archive does not contain a supported WallpaperKit or MercuryPoster descriptor package."
        case .mercuryDescriptorsNotFound:
            return "Could not find the com.apple.MercuryPoster Descriptors directory in this package."
        case .noDescriptorsFound:
            return "No wallpaper descriptor folders were found in the selected package."
        case .invalidPropertyList:
            return "A wallpaper property list could not be read or serialized."
        case .containerPathMissing:
            return "Fetch or enter the PosterBoard container path in PosterBoard Settings first."
        case .noPackagesSelected:
            return "Select at least one imported wallpaper package."
        case .accessDenied(let reason):
            return "Worse Query and Hotd0g could not grant access to the PosterBoard descriptor directory: \(reason)"
        case .airliftNotReady:
            return "Enable LocalDevVPN and import a valid pairing file before using PosterBoard on iOS 26."
        case .airliftContainerMissing:
            return "Airlift could not resolve the PosterBoard application container."
        case .airliftWriteFailed(let reason):
            return reason
        }
    }
}

/// Shared PosterBoard container lookup for optional silent prefetches.
/// Interactive Fetch uses the same resolver directly from PosterBoard Settings.
enum VehiclePosterBoardPathResolver {
    static func prefetchWorseQueryIfMissing() {
        guard !vehicleIsIOS26() else { return }
        let initialPath = UserDefaults.standard.string(forKey: "pbContainerPath") ?? ""
        guard initialPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        DispatchQueue.global(qos: .utility).async {
            guard let result = VehicleContainerPathResolver.resolve(
                bundleID: "com.apple.PosterBoard",
                allowHotd0gFallback: VehicleManager.launchHotd0gAvailable
            ) else { return }
            let latestPath = UserDefaults.standard.string(forKey: "pbContainerPath") ?? ""
            guard latestPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            UserDefaults.standard.set(result.path, forKey: "pbContainerPath")
            UserDefaults.standard.set(result.source.rawValue, forKey: "pbContainerPathSource")
        }
    }

}
