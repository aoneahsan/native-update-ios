import Foundation
import os

/// Signed over-the-air asset updates for a native iOS app.
///
/// A bundle is a ZIP of files the app reads (images, JSON config, copy, a web or JS bundle), never native code (App
/// Store Review Guideline 2.5.2). Every bundle is checked against its SHA-256 and RSA-SHA256 signature before it is
/// used and again on every cold start. A bundle that does not reach ``notifyAppReady()`` within two cold starts is
/// rolled back. Protocol: `docs/protocol/CLIENT-PROTOCOL.md`.
///
/// ```swift
/// // application(_:didFinishLaunchingWithOptions:)
/// try NativeUpdate.initialize(config)
/// // once the first screen is up and working
/// NativeUpdate.notifyAppReady()
/// // reading a file that may have been updated, falling back to the one in the app
/// let flags = NativeUpdate.file("config/flags.json") ?? Bundle.main.url(forResource: "flags", withExtension: "json")
/// ```
public enum NativeUpdate {
    /// This SDK's version, sent as `X-Sdk-Version`.
    public static let sdkVersion = "1.4.0"

    static let log = Logger(subsystem: "com.aoneahsan.nativeupdate", category: "NativeUpdate")

    struct State {
        let config: NativeUpdateConfig
        let clientSdk: String
        let sdkVersion: String
        let accepted: Set<String>
        let store: BundleStore
        let client: UpdateClient
        let binary: String
        let builtInVersion: String
        let debuggable: Bool
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var state: State?
    private nonisolated(unsafe) static var droppedReason: String?
    /// Patch offers from the latest checks, by bundle id (see ``checkForUpdate()``).
    private nonisolated(unsafe) static var offeredDeltas: [String: DeltaInfo] = [:]

    /// Starts the SDK. Call once, early, before reading any updated file. Runs the cold-start checks on the calling
    /// thread: one SHA-256 and signature check of the active bundle.
    ///
    /// Calling it again with an identical configuration does nothing; a different one is refused until ``reset()``.
    /// `clientSdk` and `sdkVersion` are for the Flutter and React Native wrappers; apps leave them out.
    public static func initialize(_ config: NativeUpdateConfig, clientSdk: String = "ios",
                                  sdkVersion: String = NativeUpdate.sdkVersion) throws {
        try initialize(config, clientSdk: clientSdk, sdkVersion: sdkVersion, store: BundleStore(), bundle: .main)
    }

    static func initialize(_ config: NativeUpdateConfig, clientSdk: String, sdkVersion: String, store: BundleStore,
                           bundle: Bundle) throws {
        lock.lock()
        defer { lock.unlock() }
        let accepted = acceptedPayloads(clientSdk)
        if let current = state {
            if current.config == config && current.clientSdk == clientSdk && current.accepted == accepted { return }
            throw NativeUpdateError(ErrorCodes.validationError,
                                    "Configuration is locked after initialization; call reset() first")
        }
        let debuggable = AppInfo.isDebuggable(bundle)
        if NativeUpdateConfig.isLoopbackHttp(config.serverUrl) && !debuggable {
            throw NativeUpdateError(ErrorCodes.insecureUrl, "A plain-http test server is allowed only in debug builds")
        }
        let binary = AppInfo.binaryIdentity(bundle)
        let fresh = State(
            config: config, clientSdk: clientSdk, sdkVersion: sdkVersion, accepted: accepted, store: store,
            client: UpdateClient(allowLoopbackHttp: debuggable), binary: binary,
            builtInVersion: config.builtInVersion ?? AppInfo.versionName(bundle) ?? "0.0.0", debuggable: debuggable
        )
        droppedReason = store.onColdStart(binary: binary) { id in verifyStored(fresh, id) }
        if let reason = droppedReason {
            let now = store.activeId != nil ? "the previous update" : "the files built into the app"
            log.warning("Updated files were set aside because \(reason, privacy: .public); using \(now, privacy: .public).")
        }
        state = fresh
    }

    /// True once ``initialize(_:clientSdk:sdkVersion:)`` has run in this process.
    public static var isInitialized: Bool { current() != nil }

    /// Why the last cold start set a bundle aside (rollback, failed check, new binary), or nil.
    public static var lastDroppedReason: String? {
        lock.lock()
        defer { lock.unlock() }
        return droppedReason
    }

    /// Version of the files in use: the active bundle's, or the one shipped in the app.
    public static func currentVersion() throws -> String {
        let current = try require()
        return current.store.activeId.flatMap(current.store.versionOf) ?? current.builtInVersion
    }

    /// Directory of the active bundle's files, or nil while the app's own files are in use.
    public static func currentBundleDirectory() throws -> URL? {
        let current = try require()
        return current.store.activeId.map(current.store.directoryOf)
    }

    /// Payload type of the bundle in use (`assets` or `web_bundle`), or nil while the app's own files run.
    public static func activePayloadType() throws -> String? {
        let current = try require()
        return current.store.activeId.flatMap(current.store.payloadOf)
    }

    /// The updated copy of `relativePath` (for example `config/flags.json`), or nil when the active bundle does not
    /// contain it or no bundle is active. The app then uses the copy inside its own bundle.
    public static func file(_ relativePath: String) -> URL? {
        guard let directory = try? currentBundleDirectory() else { return nil }
        let root = directory.standardizedFileURL.resolvingSymlinksInPath().path
        let candidate = directory.appendingPathComponent(relativePath).standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard candidate.path.hasPrefix(root + "/"),
              FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return nil
        }
        return candidate
    }

    /// Asks the server whether a newer bundle exists for this device. Network errors throw ``NativeUpdateError``.
    public static func checkForUpdate() async throws -> UpdateCheckResult {
        let current = try require()
        let version = try currentVersion()
        let identity = ClientIdentity(
            apiKey: current.config.apiKey, deviceId: current.store.deviceId, currentVersion: version,
            appVersion: AppInfo.versionName(), iosHeaders: AppInfo.iosHeaders(), clientSdk: current.clientSdk,
            sdkVersion: current.sdkVersion, acceptPayload: current.accepted.sorted().joined(separator: ",")
        )
        let result = try await current.client.check(serverUrl: current.config.serverUrl, channel: current.config.channel,
                                                    identity: identity)
        guard case .available(let info) = result else { return result }
        if let delta = info.delta {
            // The Flutter and React Native bridges pass UpdateInfo through Dart and JS maps without the patch offer,
            // so it is remembered here by bundle id for download().
            lock.withLock { offeredDeltas[info.bundleId] = delta }
        }
        if !current.accepted.contains(info.payloadType) {
            return .upToDate(message: "The latest release is not a payload this SDK can apply", code: "PAYLOAD_NOT_SUPPORTED")
        }
        if current.store.isRejected(info.bundleId) {
            return .upToDate(message: "This release rolled back on this device", code: "ROLLED_BACK")
        }
        if !Versions.isNewer(info.version, than: version) {
            return .upToDate(message: "Already on the latest version", code: nil)
        }
        return result
    }

    /// Downloads, verifies and unpacks `info`, then switches to it at `activation`. Nothing is kept when any check
    /// fails. Returns the version that will be in use.
    @discardableResult
    public static func download(_ info: UpdateInfo, activation: Activation = .nextStart) async throws -> String {
        let current = try require()
        let store = current.store
        if store.activeId == info.bundleId { return try currentVersion() }
        guard store.isValidId(info.bundleId) else {
            throw NativeUpdateError(ErrorCodes.validationError, "Bundle id is malformed")
        }
        let partial = try store.newDownloadFile()
        do {
            if await rebuildFromDelta(current, info, into: partial) {
                log.notice("Rebuilt \(info.version, privacy: .public) from a delta")
            } else {
                try await current.client.download(info.downloadUrl, to: partial, maxBytes: current.config.maxBundleBytes)
            }
            guard BundleVerifier.checksumMatches(partial, info.checksum) else {
                throw NativeUpdateError(ErrorCodes.checksumError, "Bundle checksum does not match")
            }
            try checkSignature(current, partial, info.signature, info.signatureAlgorithm)
            try ZipExtractor.extract(partial, to: store.directoryOf(info.bundleId),
                                     maxUncompressedBytes: current.config.maxUnpackedBytes)
            let zip = store.zipOf(info.bundleId)
            try? FileManager.default.removeItem(at: zip)
            do {
                try FileManager.default.moveItem(at: partial, to: zip)
            } catch {
                throw NativeUpdateError(ErrorCodes.extractionError, "Bundle could not be stored")
            }
            store.record(id: info.bundleId, version: info.version, checksum: info.checksum.lowercased(),
                         signature: info.signature, payloadType: info.payloadType)
            switch activation {
            case .nextStart: store.stage(info.bundleId, binary: current.binary)
            case .now: store.activate(info.bundleId, binary: current.binary)
            }
            return info.version
        } catch {
            try? FileManager.default.removeItem(at: partial)
            if store.activeId != info.bundleId && store.stagedId != info.bundleId { store.delete(info.bundleId) }
            if let known = error as? NativeUpdateError { throw known }
            throw NativeUpdateError(ErrorCodes.downloadError, "Bundle could not be applied")
        }
    }

    /// The app started cleanly on the files in use: confirms a new bundle and removes bundles that can no longer be
    /// used. Call it on every healthy start, once the first screen works.
    public static func notifyAppReady() {
        guard let store = current()?.store else { return }
        store.confirm()
        store.prune()
    }

    /// Back to the files inside the app; every downloaded bundle is removed. ``initialize(_:clientSdk:sdkVersion:)``
    /// may be called again after it.
    public static func reset() {
        lock.lock()
        defer { lock.unlock() }
        (state?.store ?? BundleStore()).reset()
        state = nil
        droppedReason = nil
        offeredDeltas = [:]
    }

    /// What the update floor needs from this SDK, or nil before ``initialize(_:clientSdk:sdkVersion:)``.
    static func floorHost() -> FloorHost? {
        guard let current = current() else { return nil }
        return FloorHost(
            serverUrl: current.config.serverUrl, apiKey: current.config.apiKey, clientSdk: current.clientSdk,
            sdkVersion: current.sdkVersion, debuggable: current.debuggable,
            activeBundleVersion: current.store.activeId.flatMap(current.store.versionOf)
        )
    }

    static func current() -> State? {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    private static func require() throws -> State {
        guard let current = current() else {
            throw NativeUpdateError(ErrorCodes.notInitialized, "Call NativeUpdate.initialize() first")
        }
        return current
    }

    /// React Native applies JS bundles; native apps and Flutter apply asset bundles. Never code.
    static func acceptedPayloads(_ clientSdk: String) -> Set<String> {
        clientSdk == "react-native" ? ["web_bundle"] : ["assets"]
    }

    /// Builds `into` from the active bundle's ZIP and the `NUDELTA/1` patch the server offered for `info`, when there
    /// is one for the version in use. False means use the full download; the result is checked like a full one.
    private static func rebuildFromDelta(_ current: State, _ info: UpdateInfo, into output: URL) async -> Bool {
        let remembered = lock.withLock { offeredDeltas[info.bundleId] }
        guard let delta = info.delta ?? remembered, let activeId = current.store.activeId,
              delta.fromVersion == (try? currentVersion()),
              delta.targetChecksum.lowercased() == info.checksum.lowercased(),
              let patch = try? current.store.newDownloadFile() else {
            return false
        }
        defer { try? FileManager.default.removeItem(at: patch) }
        do {
            try await current.client.download(delta.patchUrl, to: patch, maxBytes: current.config.maxBundleBytes)
            guard BundleVerifier.checksumMatches(patch, delta.patchChecksum) else { return false }
            let applied = try DeltaPatcher.apply(
                base: current.store.zipOf(activeId), patch: patch, output: output, fromVersion: delta.fromVersion,
                targetChecksum: delta.targetChecksum, maxBytes: current.config.maxBundleBytes
            )
            if applied { log.info("Built \(info.version, privacy: .public) from a patch") }
            return applied
        } catch {
            log.warning("Patch not used, downloading the full bundle")
            return false
        }
    }

    /// Signatures are mandatory unless the app is debuggable AND the config turned them off.
    private static func checkSignature(_ current: State, _ zip: URL, _ signature: String?, _ algorithm: String?) throws {
        let required = current.config.requireSignature || !current.debuggable
        guard let signature, !signature.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if required { throw NativeUpdateError(ErrorCodes.signatureError, "Bundle signature is required") }
            return
        }
        if (algorithm ?? "RSA-SHA256") != "RSA-SHA256" {
            throw NativeUpdateError(ErrorCodes.signatureError, "Unsupported signature algorithm")
        }
        if current.config.publicKey.isEmpty ||
            !BundleVerifier.signatureValid(zip, signature: signature, publicKey: current.config.publicKey) {
            throw NativeUpdateError(ErrorCodes.signatureError, "Bundle signature validation failed")
        }
    }

    private static func verifyStored(_ current: State, _ id: String) -> Bool {
        let zip = current.store.zipOf(id)
        guard let checksum = current.store.checksumOf(id), BundleVerifier.checksumMatches(zip, checksum) else {
            return false
        }
        guard let signature = current.store.signatureOf(id), !signature.isEmpty else {
            return !(current.config.requireSignature || !current.debuggable)
        }
        return !current.config.publicKey.isEmpty &&
            BundleVerifier.signatureValid(zip, signature: signature, publicKey: current.config.publicKey)
    }
}
