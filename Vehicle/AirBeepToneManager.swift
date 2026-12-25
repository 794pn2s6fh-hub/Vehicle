// Tone-file handling adapted from AirBeep by Simon Münch (GPL-3.0-only).
// The corresponding license is preserved in ThirdPartyLicenses/AirBeep-GPL-3.0.txt.
import Combine
import Foundation
import Darwin

nonisolated private enum AirBeepToneError: LocalizedError {
    case unsupported
    case fileOperation(String, String)
    case invalidToneBundle
    case verificationFailed(String)
    case verificationUnavailable
    case toneFilesLocked
    case toneLockVerificationFailed
    case noToneFilesFound
    case missingTone(String)

    var errorDescription: String? {
        switch self {
        case .unsupported:
            return "This device or system version is not supported."
        case .fileOperation(let name, let detail):
            return "Could not access \(name): \(detail)"
        case .invalidToneBundle:
            return "The bundled silent recording tones are missing."
        case .verificationFailed(let name):
            return "Could not verify \(name) after writing."
        case .verificationUnavailable:
            return "The tone files were written, but their new state could not be verified."
        case .toneFilesLocked:
            return "The recording tone files are locked. Unlock them before changing the tones."
        case .toneLockVerificationFailed:
            return "The tone file lock state could not be verified."
        case .noToneFilesFound:
            return "No recording tone files were found to lock."
        case .missingTone(let name):
            return "The optional tone file \(name) is not present."
        }
    }
}


nonisolated private struct AirBeepDeviceStateSnapshot: Sendable {
    let toneSilenced: Bool?
    let toneFilesLocked: Bool?
    let hasCompleteRequiredBackup: Bool?
}

nonisolated private struct AirBeepToneProbeFile: Sendable {
    let name: String
    let systemPath: String
    let backupName: String
    let resourceName: String
    let resourceExtension: String
    let optional: Bool
}

/// Serializes tone-file Hotd0g probes away from the main actor.
nonisolated private enum AirBeepToneIO {
    static let queue = DispatchQueue(
        label: "com.ceoca.Vehicle.airbeep-tone-hotd0g",
        qos: .userInitiated
    )
}

nonisolated private enum AirBeepDeviceStateReader {
    private static let files = [
        AirBeepToneProbeFile(
            name: "StartDisclosureWithTone.m4a",
            systemPath: "/private/var/mobile/Library/CallServices/Greetings/default/StartDisclosureWithTone.m4a",
            backupName: "StartDisclosureWithTone.m4a",
            resourceName: "AirBeepStartSilence",
            resourceExtension: "m4a",
            optional: false
        ),
        AirBeepToneProbeFile(
            name: "StartDisclosure.caf",
            systemPath: "/private/var/mobile/Library/CallServices/Greetings/default/StartDisclosure.caf",
            backupName: "StartDisclosure.caf",
            resourceName: "AirBeepStartSilence",
            resourceExtension: "caf",
            optional: true
        ),
        AirBeepToneProbeFile(
            name: "StopDisclosure.caf",
            systemPath: "/private/var/mobile/Library/CallServices/Greetings/default/StopDisclosure.caf",
            backupName: "StopDisclosure.caf",
            resourceName: "AirBeepStopSilence",
            resourceExtension: "caf",
            optional: true
        )
    ]

    private static var backupDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appending(path: "AirBeepBackups", directoryHint: .isDirectory)
    }

    static func readOnSerialQueue() async -> AirBeepDeviceStateSnapshot {
        await withCheckedContinuation { continuation in
            AirBeepToneIO.queue.async {
                continuation.resume(returning: read())
            }
        }
    }

    static func read() -> AirBeepDeviceStateSnapshot {
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 else {
            return AirBeepDeviceStateSnapshot(
                toneSilenced: nil,
                toneFilesLocked: nil,
                hasCompleteRequiredBackup: nil
            )
        }

        let locked = try? readToneLockState()
        let backups = (try? readBackupsTolerant()) ?? []
        let backupReady = isCompleteRequiredBackup(backups)

        do {
            let current = try readTonesTolerant()
            let silent = try silentTones()
            let silenced = tones(current, equal: silent, requireAll: false)
            if silenced && !backupReady {
                ToneBackupStateCache.save(true)
            }
            return AirBeepDeviceStateSnapshot(
                toneSilenced: silenced,
                toneFilesLocked: locked,
                hasCompleteRequiredBackup: backupReady
            )
        } catch {
            return AirBeepDeviceStateSnapshot(
                toneSilenced: nil,
                toneFilesLocked: locked,
                hasCompleteRequiredBackup: backupReady
            )
        }
    }

    private static func readTonesTolerant() throws -> [Data?] {
        var tones: [Data?] = []
        tones.reserveCapacity(files.count)
        var firstError: Error?
        for file in files {
            do {
                tones.append(try readToneFile(file))
            } catch {
                if firstError == nil { firstError = error }
                tones.append(nil)
            }
        }
        if tones.allSatisfy({ $0 == nil }), let firstError { throw firstError }
        return tones
    }

    private static func readToneLockState() throws -> Bool {
        var anyLocked = false
        for file in files {
            do {
                if try readToneLockFlag(file) {
                    anyLocked = true
                }
            } catch AirBeepToneError.missingTone where file.optional {
                continue
            }
        }
        return anyLocked
    }

    /// These synchronous calls run only on AirBeepToneIO.queue, never on MainActor.
    private static func readToneFile(_ file: AirBeepToneProbeFile) throws -> Data {
        let result = dictionary(hd_read_file(file.systemPath))
        guard result["ok"] as? Bool == true else {
            throw AirBeepToneError.fileOperation(
                file.name,
                result["detail"] as? String ?? "Hotd0g read failed"
            )
        }
        guard let data = result["data"] as? Data else {
            throw AirBeepToneError.fileOperation(file.name, "Hotd0g returned no file data")
        }
        return data
    }

    private static func readToneLockFlag(_ file: AirBeepToneProbeFile) throws -> Bool {
        let result = dictionary(hd_file_flags(file.systemPath))
        guard result["ok"] as? Bool == true else {
            let stage = result["stage"] as? String ?? ""
            let errnoValue = (result["errnoValue"] as? NSNumber)?.int32Value
            if stage == "lstat", errnoValue == ENOENT {
                throw AirBeepToneError.missingTone(file.name)
            }
            throw AirBeepToneError.fileOperation(
                file.name,
                result["detail"] as? String ?? "Hotd0g could not read file flags"
            )
        }
        guard let locked = result["locked"] as? Bool else {
            throw AirBeepToneError.fileOperation(file.name, "Hotd0g returned no file flags")
        }
        return locked
    }

    private static func dictionary(_ value: Any?) -> [String: Any] {
        if let value = value as? [String: Any] { return value }
        if let value = value as? NSDictionary {
            var result: [String: Any] = [:]
            for (key, item) in value {
                if let key = key as? String { result[key] = item }
            }
            return result
        }
        return [:]
    }

    private static func silentTones() throws -> [Data?] {
        try files.map { file in
            guard let url = Bundle.main.url(forResource: file.resourceName, withExtension: file.resourceExtension)
                ?? Bundle.main.url(forResource: file.resourceName, withExtension: file.resourceExtension, subdirectory: "Resources")
                ?? Bundle.main.url(forResource: file.resourceName, withExtension: file.resourceExtension, subdirectory: "SilentTones") else {
                throw AirBeepToneError.invalidToneBundle
            }
            return try Data(contentsOf: url)
        }
    }

    private static func readBackupsTolerant() throws -> [Data?] {
        try files.map { file in
            let url = backupDirectory.appending(path: file.backupName)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return try Data(contentsOf: url)
        }
    }

    private static func backupReady() -> Bool {
        let backups = (try? readBackupsTolerant()) ?? []
        return isCompleteRequiredBackup(backups)
    }

    private static func isCompleteRequiredBackup(_ backups: [Data?]) -> Bool {
        guard backups.count == files.count else { return false }
        return zip(files, backups).allSatisfy { file, data in
            file.optional || data?.isEmpty == false
        }
    }

    private static func tones(_ lhs: [Data?], equal rhs: [Data?], requireAll: Bool) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (left, right) in zip(lhs, rhs) {
            switch (left, right) {
            case (nil, _), (_, nil):
                if requireAll { return false }
            case let (left?, right?):
                guard left == right else { return false }
            }
        }
        return true
    }
}

/// Keeps the same device-side tone detection and replacement flow as AirBeep.
/// It deliberately does not write diagnostics to Vehicle's log view or console.
@MainActor
final class AirBeepToneManager: ObservableObject {
    static let shared = AirBeepToneManager()

    @Published private(set) var toneSilenced: Bool?
    @Published private(set) var isBusy = false
    @Published private(set) var toneFilesLocked: Bool?
    @Published private(set) var hasCompleteRequiredBackup: Bool?
    @Published private(set) var operationError: String?

    @Published private(set) var didStartInitialStateCheck = false
    private var didCompleteInitialStateCheck = false
    private var initialStateTask: Task<AirBeepDeviceStateSnapshot, Never>?
    private var isDeviceProbeRunning = false

    private struct ToneFile {
        let name: String
        let systemPath: String
        let backupName: String
        let resourceName: String
        let resourceExtension: String
        let optional: Bool
    }

    private let files = [
        ToneFile(
            name: "StartDisclosureWithTone.m4a",
            systemPath: "/private/var/mobile/Library/CallServices/Greetings/default/StartDisclosureWithTone.m4a",
            backupName: "StartDisclosureWithTone.m4a",
            resourceName: "AirBeepStartSilence",
            resourceExtension: "m4a",
            optional: false
        ),
        ToneFile(
            name: "StartDisclosure.caf",
            systemPath: "/private/var/mobile/Library/CallServices/Greetings/default/StartDisclosure.caf",
            backupName: "StartDisclosure.caf",
            resourceName: "AirBeepStartSilence",
            resourceExtension: "caf",
            optional: true
        ),
        ToneFile(
            name: "StopDisclosure.caf",
            systemPath: "/private/var/mobile/Library/CallServices/Greetings/default/StopDisclosure.caf",
            backupName: "StopDisclosure.caf",
            resourceName: "AirBeepStopSilence",
            resourceExtension: "caf",
            optional: true
        )
    ]

    private var backupDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appending(path: "AirBeepBackups", directoryHint: .isDirectory)
    }

    private init() {}

    var canToggleSilence: Bool {
        guard !isBusy, !isDeviceProbeRunning, toneSilenced != nil, toneFilesLocked != true else { return false }
        if toneSilenced == true && hasCompleteRequiredBackup != true { return false }
        return true
    }

    /// Starts one device-state read off the main actor. An unavailable or
    /// denied Hotd0g read stays unknown; it is not retried forever in a loop.
    func startInitialDeviceStateCheckIfNeeded() {
        guard !didStartInitialStateCheck else { return }
        didStartInitialStateCheck = true
        isBusy = true
        isDeviceProbeRunning = true
        initialStateTask = Task.detached(priority: .userInitiated) {
            await AirBeepDeviceStateReader.readOnSerialQueue()
        }
    }

    /// Await the first snapshot asynchronously. SwiftUI remains responsive
    /// while the same device-side read runs on its serial background queue.
    func loadInitialDeviceStateBeforeOpening() async {
        startInitialDeviceStateCheckIfNeeded()
        guard !didCompleteInitialStateCheck, let task = initialStateTask else { return }
        let snapshot = await task.value
        guard !didCompleteInitialStateCheck else { return }
        applyInitialDeviceStateSnapshot(snapshot)
    }

    private func applyInitialDeviceStateSnapshot(_ snapshot: AirBeepDeviceStateSnapshot) {
        isDeviceProbeRunning = false
        toneSilenced = snapshot.toneSilenced
        toneFilesLocked = snapshot.toneFilesLocked
        hasCompleteRequiredBackup = snapshot.hasCompleteRequiredBackup
        isBusy = false
        didCompleteInitialStateCheck = true
    }

    /// Quietly reads the live system files. A failed read leaves the state
    /// unknown instead of presenting a guessed switch position.
    func refreshDeviceState() async {
        guard didStartInitialStateCheck, !isBusy, !isDeviceProbeRunning else { return }
        isBusy = true
        isDeviceProbeRunning = true

        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, !Task.isCancelled, self.isDeviceProbeRunning else { return }
            self.isBusy = false
            print("(airbeep) tone-state refresh timed out; leaving the last known state unchanged")
        }

        let snapshot = await AirBeepDeviceStateReader.readOnSerialQueue()
        timeoutTask.cancel()
        isDeviceProbeRunning = false
        toneSilenced = snapshot.toneSilenced
        toneFilesLocked = snapshot.toneFilesLocked
        hasCompleteRequiredBackup = snapshot.hasCompleteRequiredBackup
        didCompleteInitialStateCheck = true
        isBusy = false
    }

    func setSilenced(_ silenced: Bool) async {
        guard canToggleSilence, let current = toneSilenced, current != silenced else { return }
        isBusy = true
        operationError = nil
        defer { isBusy = false }

        do {
            try ensureSupported()
            try await ensureTonesUnlocked()
            if silenced {
                try await applySilentTones()
            } else {
                try await restoreOriginalTones()
            }
        } catch {
            operationError = error.localizedDescription
        }
    }

    /// Uses the same UF_IMMUTABLE file-flag mechanism as Facet's ToneStore.
    /// Only the immutable bit is changed; all other file flags are preserved by Hotd0g.
    func setToneFilesLocked(_ locked: Bool) async {
        guard !isBusy, toneFilesLocked != nil else { return }
        isBusy = true
        operationError = nil
        defer { isBusy = false }

        do {
            try ensureSupported()
            var handledAnyFile = false
            for file in files {
                do {
                    _ = try await AirBeepToneTransport.shared.isLocked(
                        path: file.systemPath,
                        displayName: file.name
                    )
                    try await AirBeepToneTransport.shared.setLocked(
                        path: file.systemPath,
                        locked: locked,
                        displayName: file.name
                    )
                    handledAnyFile = true
                } catch AirBeepToneError.missingTone where file.optional {
                    continue
                }
            }

            guard handledAnyFile else { throw AirBeepToneError.noToneFilesFound }
            let verifiedState = try await readToneLockState()
            toneFilesLocked = verifiedState
            guard verifiedState == locked else {
                throw AirBeepToneError.toneLockVerificationFailed
            }
        } catch {
            operationError = error.localizedDescription
            toneFilesLocked = try? await readToneLockState()
        }
    }

    func clearOperationError() {
        operationError = nil
    }

    private func ensureSupported() throws {
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 else {
            throw AirBeepToneError.unsupported
        }
    }

    // MARK: - Detection

    private func readTonesTolerant() async throws -> [Data?] {
        var tones: [Data?] = []
        tones.reserveCapacity(files.count)
        var firstError: Error?

        for file in files {
            do {
                tones.append(try await AirBeepToneTransport.shared.read(
                    path: file.systemPath,
                    displayName: file.name
                ))
            } catch {
                if firstError == nil { firstError = error }
                tones.append(nil)
            }
        }

        if tones.allSatisfy({ $0 == nil }), let firstError {
            throw firstError
        }
        return tones
    }

    private static func tones(_ lhs: [Data?], equal rhs: [Data?], requireAll: Bool) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (left, right) in zip(lhs, rhs) {
            switch (left, right) {
            case (nil, _), (_, nil):
                if requireAll { return false }
            case let (left?, right?):
                guard left == right else { return false }
            }
        }
        return true
    }

    private func readToneLockState() async throws -> Bool {
        var anyLocked = false
        for file in files {
            do {
                if try await AirBeepToneTransport.shared.isLocked(
                    path: file.systemPath,
                    displayName: file.name
                ) {
                    anyLocked = true
                }
            } catch AirBeepToneError.missingTone where file.optional {
                continue
            }
        }
        return anyLocked
    }

    private func ensureTonesUnlocked() async throws {
        let locked = try await readToneLockState()
        toneFilesLocked = locked
        if locked { throw AirBeepToneError.toneFilesLocked }
    }

    // MARK: - Silent files and backups

    private func silentTones() throws -> [Data?] {
        try files.map { file in
            guard let url = resourceURL(for: file) else {
                throw AirBeepToneError.invalidToneBundle
            }
            return try Data(contentsOf: url)
        }
    }

    private func resourceURL(for file: ToneFile) -> URL? {
        Bundle.main.url(forResource: file.resourceName, withExtension: file.resourceExtension)
            ?? Bundle.main.url(forResource: file.resourceName, withExtension: file.resourceExtension, subdirectory: "Resources")
            ?? Bundle.main.url(forResource: file.resourceName, withExtension: file.resourceExtension, subdirectory: "SilentTones")
    }

    private func ensureBackup(_ current: [Data?]) throws {
        let silent = try silentTones()
        try FileManager.default.createDirectory(
            at: backupDirectory,
            withIntermediateDirectories: true
        )

        for (index, file) in files.enumerated() {
            guard current.indices.contains(index), let data = current[index] else { continue }
            let url = backupURL(for: file)
            guard !FileManager.default.fileExists(atPath: url.path) else { continue }
            if let silentData = silent[index], data == silentData { continue }
            try data.write(to: url, options: .atomic)
        }
    }

    private func readBackupsTolerant() throws -> [Data?] {
        try files.map { file in
            let url = backupURL(for: file)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return try Data(contentsOf: url)
        }
    }

    private func isCompleteRequiredBackup(_ backups: [Data?]) -> Bool {
        guard backups.count == files.count else { return false }
        return zip(files, backups).allSatisfy { file, data in
            file.optional || data?.isEmpty == false
        }
    }

    private func backupURL(for file: ToneFile) -> URL {
        backupDirectory.appending(path: file.backupName)
    }

    private func skippingUnreadableOptional(_ tones: [Data?], current: [Data?]) -> [Data?] {
        zip(files, tones).enumerated().map { index, pair in
            let (file, data) = pair
            guard file.optional, index < current.count, current[index] == nil else { return data }
            return nil
        }
    }

    // MARK: - Apply / restore

    private func applySilentTones() async throws {
        let current = try await readTonesTolerant()
        let silent = try silentTones()
        if Self.tones(current, equal: silent, requireAll: true) {
            let backups = (try? readBackupsTolerant()) ?? []
            let backupReady = isCompleteRequiredBackup(backups)
            hasCompleteRequiredBackup = backupReady
            ToneBackupStateCache.save(!backupReady)
            toneSilenced = true
            return
        }

        try ensureBackup(current)
        let backups = (try? readBackupsTolerant()) ?? []
        let hasBackup = isCompleteRequiredBackup(backups)
        hasCompleteRequiredBackup = hasBackup

        let verified: Bool
        do {
            verified = try await writeTones(
                skippingUnreadableOptional(silent, current: current)
            )
        } catch {
            _ = try? await writeTones(current)
            throw error
        }
        ToneBackupStateCache.save(!hasBackup)
        toneSilenced = verified ? true : nil
        if !verified { throw AirBeepToneError.verificationUnavailable }
    }

    private func restoreOriginalTones() async throws {
        let current = try await readTonesTolerant()
        let silent = try silentTones()
        let backups = try? readBackupsTolerant()

        guard let backups, isCompleteRequiredBackup(backups) else {
            guard ToneBackupStateCache.load() else {
                toneSilenced = false
                hasCompleteRequiredBackup = false
                return
            }
            if !Self.tones(current, equal: silent, requireAll: false) {
                toneSilenced = false
                hasCompleteRequiredBackup = false
                ToneBackupStateCache.save(false)
                return
            }
            toneSilenced = true
            hasCompleteRequiredBackup = false
            return
        }

        if Self.tones(current, equal: backups, requireAll: true) {
            toneSilenced = false
            hasCompleteRequiredBackup = true
            ToneBackupStateCache.save(false)
            return
        }

        let verified: Bool
        do {
            verified = try await writeTones(
                skippingUnreadableOptional(backups, current: current)
            )
        } catch {
            _ = try? await writeTones(current)
            throw error
        }
        guard verified else {
            toneSilenced = nil
            throw AirBeepToneError.verificationUnavailable
        }
        toneSilenced = false
        hasCompleteRequiredBackup = true
        ToneBackupStateCache.save(false)
    }

    @discardableResult
    private func writeTones(_ tones: [Data?]) async throws -> Bool {
        var wroteAny = false
        for (file, data) in zip(files, tones) {
            guard let data else { continue }
            try await AirBeepToneTransport.shared.write(
                path: file.systemPath,
                data: data,
                displayName: file.name
            )
            wroteAny = true
        }
        guard wroteAny else { return true }

        let verified: [Data?]
        do {
            verified = try await readTonesTolerant()
        } catch {
            return false
        }

        var allVerified = true
        for (index, file) in files.enumerated() {
            guard tones.indices.contains(index), let expected = tones[index] else { continue }
            guard verified.indices.contains(index), let actual = verified[index] else {
                allVerified = false
                continue
            }
            guard actual == expected else {
                throw AirBeepToneError.verificationFailed(file.name)
            }
        }
        return allVerified
    }
}

nonisolated private enum ToneBackupStateCache {
    private static let key = "CallRecordingToneSilencedWithoutBackup"

    static func load() -> Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    static func save(_ value: Bool) {
        UserDefaults.standard.set(value, forKey: key)
    }
}

/// Runs blocking Hotd0g calls off the main thread. A dedicated serial queue
/// prevents overlapping C/XPC file operations even while actor methods await.
private actor AirBeepToneTransport {
    static let shared = AirBeepToneTransport()

    func read(path: String, displayName: String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            AirBeepToneIO.queue.async {
                hd_set_log_suppressed(true)
                defer { hd_set_log_suppressed(false) }
                do {
                    let result = Self.dictionary(hd_read_file(path))
                    guard result["ok"] as? Bool == true else {
                        throw AirBeepToneError.fileOperation(
                            displayName,
                            result["detail"] as? String ?? "Hotd0g read failed"
                        )
                    }
                    guard let data = result["data"] as? Data else {
                        throw AirBeepToneError.fileOperation(displayName, "Hotd0g returned no file data")
                    }
                    continuation.resume(returning: data)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func write(path: String, data: Data, displayName: String) async throws {
        try await withCheckedThrowingContinuation { continuation in
            AirBeepToneIO.queue.async {
                hd_set_log_suppressed(true)
                defer { hd_set_log_suppressed(false) }
                do {
                    let result = Self.dictionary(hd_write_file(path, data))
                    guard result["ok"] as? Bool == true else {
                        throw AirBeepToneError.fileOperation(
                            displayName,
                            result["detail"] as? String ?? "Hotd0g write failed"
                        )
                    }
                    continuation.resume(returning: ())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func isLocked(path: String, displayName: String) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            AirBeepToneIO.queue.async {
                hd_set_log_suppressed(true)
                defer { hd_set_log_suppressed(false) }
                do {
                    let result = Self.dictionary(hd_file_flags(path))
                    guard result["ok"] as? Bool == true else {
                        let stage = result["stage"] as? String ?? ""
                        let errnoValue = (result["errnoValue"] as? NSNumber)?.int32Value
                        if stage == "lstat", errnoValue == ENOENT {
                            throw AirBeepToneError.missingTone(displayName)
                        }
                        throw AirBeepToneError.fileOperation(
                            displayName,
                            result["detail"] as? String ?? "Hotd0g could not read file flags"
                        )
                    }
                    guard let locked = result["locked"] as? Bool else {
                        throw AirBeepToneError.fileOperation(displayName, "Hotd0g returned no file flags")
                    }
                    continuation.resume(returning: locked)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func setLocked(path: String, locked: Bool, displayName: String) async throws {
        try await withCheckedThrowingContinuation { continuation in
            AirBeepToneIO.queue.async {
                hd_set_log_suppressed(true)
                defer { hd_set_log_suppressed(false) }
                do {
                    let result = Self.dictionary(hd_set_file_locked(path, locked))
                    guard result["ok"] as? Bool == true else {
                        throw AirBeepToneError.fileOperation(
                            displayName,
                            result["detail"] as? String ?? "Hotd0g could not change the file lock state"
                        )
                    }
                    guard let actual = (result["locked"] as? NSNumber)?.boolValue, actual == locked else {
                        throw AirBeepToneError.toneLockVerificationFailed
                    }
                    continuation.resume(returning: ())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func dictionary(_ value: Any?) -> [String: Any] {
        if let dictionary = value as? [String: Any] { return dictionary }
        if let dictionary = value as? NSDictionary {
            var result: [String: Any] = [:]
            for (key, item) in dictionary {
                if let key = key as? String { result[key] = item }
            }
            return result
        }
        return [:]
    }
}
