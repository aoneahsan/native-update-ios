import Foundation

/// Where bundles live and which one is in use (docs/protocol/CLIENT-PROTOCOL.md §3).
///
/// Layout: `Library/Application Support/native-update-sdk/bundles/<bundleId>/` holds the unpacked files and
/// `<bundleId>.zip` the verified ZIP, kept so every cold start can re-check its checksum and signature. The folder is
/// excluded from iCloud backup. State is in its own UserDefaults suite.
final class BundleStore: @unchecked Sendable {
    static let suiteName = "com.aoneahsan.nativeupdate.sdk"
    static let maxUnconfirmedStarts = 2
    private static let maxRejected = 20

    private let defaults: UserDefaults
    let bundlesDir: URL

    init(defaults: UserDefaults? = nil, root: URL? = nil) {
        self.defaults = defaults ?? UserDefaults(suiteName: Self.suiteName) ?? .standard
        let support = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        bundlesDir = support.appendingPathComponent("native-update-sdk/bundles", isDirectory: true)
    }

    var deviceId: String {
        if let existing = defaults.string(forKey: Key.deviceId) { return existing }
        let made = UUID().uuidString.lowercased()
        defaults.set(made, forKey: Key.deviceId)
        return made
    }

    var activeId: String? { defaults.string(forKey: Key.active) }
    var pendingId: String? { defaults.string(forKey: Key.pending) }
    var stagedId: String? { defaults.string(forKey: Key.staged) }

    func versionOf(_ id: String) -> String? { defaults.string(forKey: Key.version + id) }
    func checksumOf(_ id: String) -> String? { defaults.string(forKey: Key.checksum + id) }
    func signatureOf(_ id: String) -> String? { defaults.string(forKey: Key.signature + id) }

    /// `assets` or `web_bundle`, as the server delivered it. Nothing is ever run as native code on iOS.
    func payloadOf(_ id: String) -> String? { defaults.string(forKey: Key.payload + id) }

    /// A bundle id is used as a folder name: letters, digits, dot, underscore and dash only, never `..`.
    func isValidId(_ id: String) -> Bool {
        id != "." && id != ".." && Pattern.matches("^[A-Za-z0-9._-]{1,128}$", id)
    }

    func directoryOf(_ id: String) -> URL { bundlesDir.appendingPathComponent(id, isDirectory: true) }
    func zipOf(_ id: String) -> URL { bundlesDir.appendingPathComponent("\(id).zip") }

    func newDownloadFile() throws -> URL {
        try prepareDirectory()
        return bundlesDir.appendingPathComponent("download-\(UUID().uuidString).part")
    }

    /// True when this bundle rolled back on this device; it is never offered again here.
    func isRejected(_ id: String) -> Bool { rejected.contains(id) }

    /// Remembers a verified, unpacked bundle.
    func record(id: String, version: String, checksum: String, signature: String?, payloadType: String) {
        defaults.set(payloadType, forKey: Key.payload + id)
        defaults.set(version, forKey: Key.version + id)
        defaults.set(checksum, forKey: Key.checksum + id)
        defaults.set(signature, forKey: Key.signature + id)
    }

    /// Makes `id` the bundle used from the next cold start of this same binary.
    func stage(_ id: String, binary: String) {
        defaults.set(id, forKey: Key.staged)
        defaults.set(binary, forKey: Key.binary)
    }

    /// Makes `id` active now: the old active becomes the rollback target and `id` waits for its first healthy start.
    func activate(_ id: String, binary: String) {
        if let current = activeId, current != id { defaults.set(current, forKey: Key.previous) }
        defaults.set(id, forKey: Key.active)
        defaults.set(id, forKey: Key.pending)
        defaults.set(0, forKey: Key.attempts)
        defaults.set(binary, forKey: Key.binary)
        defaults.removeObject(forKey: Key.staged)
    }

    /// Runs once per process before anything reads a file. Returns why a bundle was dropped, or nil.
    ///
    /// Order: retire bundles from an older binary, switch to a staged bundle, count an unconfirmed start (the third
    /// rolls back), then re-check the active bundle's checksum and signature.
    func onColdStart(binary: String, verify: (String) -> Bool) -> String? {
        let recordedBinary = defaults.string(forKey: Key.binary)
        if activeId != nil || stagedId != nil, let recordedBinary, recordedBinary != binary {
            clearState()
            deleteAllBundles()
            return "the app binary changed"
        }
        if let staged = stagedId {
            if isDirectory(directoryOf(staged)) {
                activate(staged, binary: binary)
            } else {
                defaults.removeObject(forKey: Key.staged)
            }
        }
        if let pending = pendingId {
            let attempt = defaults.integer(forKey: Key.attempts) + 1
            if attempt > Self.maxUnconfirmedStarts {
                rollback(pending)
                return "it did not confirm a healthy start"
            }
            defaults.set(attempt, forKey: Key.attempts)
        }
        guard let active = activeId else { return nil }
        if !isDirectory(directoryOf(active)) || !verify(active) {
            rollback(active)
            return "its files failed verification"
        }
        return nil
    }

    /// The app started cleanly on the active bundle.
    func confirm() {
        defaults.removeObject(forKey: Key.pending)
        defaults.removeObject(forKey: Key.attempts)
    }

    /// Back to the previous bundle, or to the files inside the app when there is none. `failed` is never reused.
    func rollback(_ failed: String) {
        let previous = defaults.string(forKey: Key.previous).flatMap { $0 != failed && isDirectory(directoryOf($0)) ? $0 : nil }
        defaults.set(previous, forKey: Key.active)
        defaults.removeObject(forKey: Key.previous)
        defaults.removeObject(forKey: Key.pending)
        defaults.removeObject(forKey: Key.attempts)
        if stagedId == failed { defaults.removeObject(forKey: Key.staged) }
        var list = rejected.filter { $0 != failed }
        list.append(failed)
        defaults.set(Array(list.suffix(Self.maxRejected)), forKey: Key.rejected)
        delete(failed)
    }

    /// Keeps the active, rollback, pending and staged bundles; deletes every other bundle and stray download.
    func prune() {
        let keep = Set([activeId, defaults.string(forKey: Key.previous), pendingId, stagedId].compactMap { $0 })
        for file in contents() {
            let name = file.lastPathComponent
            let stray = name.hasSuffix(".part")
            let id = name.hasSuffix(".zip") ? String(name.dropLast(4)) : name
            if stray || !keep.contains(id) {
                try? FileManager.default.removeItem(at: file)
                if !stray && !name.hasSuffix(".zip") { forget(id) }
            }
        }
    }

    /// Back to the files inside the app, everything downloaded removed. The device id is kept.
    func reset() {
        clearState()
        deleteAllBundles()
    }

    func delete(_ id: String) {
        try? FileManager.default.removeItem(at: directoryOf(id))
        try? FileManager.default.removeItem(at: zipOf(id))
        forget(id)
    }

    private var rejected: [String] { defaults.stringArray(forKey: Key.rejected) ?? [] }

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: bundlesDir, withIntermediateDirectories: true)
        var parent = bundlesDir.deletingLastPathComponent()
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? parent.setResourceValues(values)
    }

    private func contents() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: bundlesDir, includingPropertiesForKeys: nil)) ?? []
    }

    private func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    private func forget(_ id: String) {
        for prefix in [Key.version, Key.checksum, Key.signature, Key.payload] {
            defaults.removeObject(forKey: prefix + id)
        }
    }

    private func clearState() {
        for key in [Key.active, Key.previous, Key.pending, Key.attempts, Key.staged, Key.binary] {
            defaults.removeObject(forKey: key)
        }
    }

    private func deleteAllBundles() {
        for file in contents() {
            let name = file.lastPathComponent
            forget(name.hasSuffix(".zip") ? String(name.dropLast(4)) : name)
            try? FileManager.default.removeItem(at: file)
        }
    }

    private enum Key {
        static let deviceId = "device_id"
        static let active = "active"
        static let previous = "previous"
        static let pending = "pending"
        static let attempts = "pending_attempts"
        static let staged = "staged"
        static let binary = "active_binary"
        static let rejected = "rejected"
        static let version = "version:"
        static let checksum = "checksum:"
        static let signature = "signature:"
        static let payload = "payload:"
    }
}
