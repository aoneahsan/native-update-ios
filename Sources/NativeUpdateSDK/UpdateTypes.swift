import Foundation

/// One available bundle, as the server described it.
public struct UpdateInfo: Equatable, Sendable {
    public let version: String
    public let bundleId: String
    public let downloadUrl: String
    public let checksum: String
    public let signature: String?
    public let signatureAlgorithm: String?
    public let payloadType: String
    public let size: Int64
    public let mandatory: Bool
    public let releaseNotes: String?
    public let minNativeVersion: String?
    /// A patch from the version this device runs, when the server holds one; ``NativeUpdate/download(_:activation:)``
    /// uses it.
    public let delta: DeltaInfo?

    public init(
        version: String, bundleId: String, downloadUrl: String, checksum: String, signature: String?,
        signatureAlgorithm: String?, payloadType: String, size: Int64, mandatory: Bool, releaseNotes: String?,
        minNativeVersion: String?, delta: DeltaInfo? = nil
    ) {
        self.version = version
        self.bundleId = bundleId
        self.downloadUrl = downloadUrl
        self.checksum = checksum
        self.signature = signature
        self.signatureAlgorithm = signatureAlgorithm
        self.payloadType = payloadType
        self.size = size
        self.mandatory = mandatory
        self.releaseNotes = releaseNotes
        self.minNativeVersion = minNativeVersion
        self.delta = delta
    }
}

/// A `NUDELTA/1` patch from `fromVersion` to the offered bundle (docs/protocol/CLIENT-PROTOCOL.md, Delta).
public struct DeltaInfo: Equatable, Sendable {
    public let fromVersion: String
    public let patchUrl: String
    public let patchSize: Int64
    public let patchChecksum: String
    public let targetChecksum: String

    public init(fromVersion: String, patchUrl: String, patchSize: Int64, patchChecksum: String, targetChecksum: String) {
        self.fromVersion = fromVersion
        self.patchUrl = patchUrl
        self.patchSize = patchSize
        self.patchChecksum = patchChecksum
        self.targetChecksum = targetChecksum
    }
}

/// The answer to ``NativeUpdate/checkForUpdate()``.
public enum UpdateCheckResult: Equatable, Sendable {
    /// Nothing newer for this device. `code` is set for a reason the app may care about.
    case upToDate(message: String?, code: String?)
    /// A newer bundle this SDK can apply.
    case available(UpdateInfo)
    /// A newer bundle needs a newer app binary first.
    case nativeUpdateRequired(minNativeVersion: String)
    /// A newer release exists, but delivery is paused for the developer's account.
    case held(version: String?, message: String?)
}

/// When a downloaded bundle replaces the running one.
public enum Activation: Sendable {
    /// At the next cold start: files never change under a running screen. The default.
    case nextStart
    /// Now: the next ``NativeUpdate/file(_:)`` read returns the new files.
    case now
}
