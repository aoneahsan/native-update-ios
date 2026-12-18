import Foundation

/// Settings for ``NativeUpdate/initialize(_:clientSdk:sdkVersion:)``. `build()` refuses an insecure or incomplete
/// setup.
///
/// ```swift
/// let config = try NativeUpdateConfig.Builder(
///     serverUrl: "https://nativeupdatebe.aoneahsan.com/api",
///     apiKey: Secrets.nativeUpdateKey,
///     publicKey: Secrets.nativeUpdatePublicKey
/// ).channel("production").build()
/// ```
public struct NativeUpdateConfig: Equatable, Sendable {
    /// Canonical server base ending in `/api`. HTTPS only.
    public let serverUrl: String
    /// The app's `nu_app_…` device key.
    public let apiKey: String
    /// RSA public key (PEM or bare base64) that verifies every bundle.
    public let publicKey: String
    /// `production`, `staging` or `development`.
    public let channel: String
    /// The version of the files shipped inside the app; nil uses `CFBundleShortVersionString`.
    public let builtInVersion: String?
    /// Refuse a bundle without a valid signature. Only a debuggable build may turn this off.
    public let requireSignature: Bool
    /// Largest bundle ZIP accepted, in bytes.
    public let maxBundleBytes: Int64
    /// Largest unpacked size accepted, in bytes.
    public let maxUnpackedBytes: Int64

    /// Fluent builder.
    public final class Builder {
        private let serverUrl: String
        private let apiKey: String
        private let publicKey: String
        private var channel = "production"
        private var builtInVersion: String?
        private var requireSignature = true
        private var maxBundleBytes: Int64 = 100 * 1024 * 1024
        private var maxUnpackedBytes: Int64 = 300 * 1024 * 1024

        public init(serverUrl: String, apiKey: String, publicKey: String) {
            self.serverUrl = serverUrl
            self.apiKey = apiKey
            self.publicKey = publicKey
        }

        @discardableResult public func channel(_ value: String) -> Builder { channel = value; return self }
        @discardableResult public func builtInVersion(_ value: String) -> Builder { builtInVersion = value; return self }
        /// Unsigned bundles are accepted only when the app is debuggable; release builds always verify.
        @discardableResult public func requireSignature(_ value: Bool) -> Builder { requireSignature = value; return self }
        @discardableResult public func maxBundleBytes(_ value: Int64) -> Builder { maxBundleBytes = value; return self }
        @discardableResult public func maxUnpackedBytes(_ value: Int64) -> Builder { maxUnpackedBytes = value; return self }

        public func build() throws -> NativeUpdateConfig {
            func invalid(_ reason: String) -> NativeUpdateError { NativeUpdateError(ErrorCodes.validationError, reason) }
            if !serverUrl.hasPrefix("https://") && !NativeUpdateConfig.isLoopbackHttp(serverUrl) {
                throw NativeUpdateError(ErrorCodes.insecureUrl, "serverUrl must use https")
            }
            if !apiKey.hasPrefix("nu_app_") { throw invalid("apiKey must be the app's nu_app_ key") }
            if requireSignature && publicKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw invalid("publicKey is required when signatures are required")
            }
            if !NativeUpdateConfig.channels.contains(channel) {
                throw invalid("channel must be one of \(NativeUpdateConfig.channels.sorted().joined(separator: ", "))")
            }
            if maxBundleBytes <= 0 || maxUnpackedBytes <= 0 { throw invalid("size limits must be positive") }
            var base = serverUrl
            while base.hasSuffix("/") { base.removeLast() }
            return NativeUpdateConfig(
                serverUrl: base, apiKey: apiKey, publicKey: publicKey, channel: channel, builtInVersion: builtInVersion,
                requireSignature: requireSignature, maxBundleBytes: maxBundleBytes, maxUnpackedBytes: maxUnpackedBytes
            )
        }
    }

    static let channels: Set<String> = ["production", "staging", "development"]

    /// `http://127.0.0.1` or `http://localhost`: a test server on the Mac running the Simulator. Allowed only in a
    /// debuggable build (``NativeUpdate/initialize(_:clientSdk:sdkVersion:)`` refuses it otherwise).
    static func isLoopbackHttp(_ url: String) -> Bool {
        Pattern.matches(#"^http://(127\.0\.0\.1|localhost)(:[0-9]+)?(/.*)?$"#, url)
    }
}

/// Whole-string regular expression matching, compiled once per pattern.
enum Pattern {
    private static let lock = NSLock()
    private static var cache: [String: NSRegularExpression] = [:]

    static func matches(_ pattern: String, _ text: String) -> Bool {
        guard let expression = compiled(pattern) else { return false }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = expression.firstMatch(in: text, options: [.anchored], range: range) else { return false }
        return match.range == range
    }

    static func compiled(_ pattern: String) -> NSRegularExpression? {
        lock.lock()
        defer { lock.unlock() }
        if let existing = cache[pattern] { return existing }
        let made = try? NSRegularExpression(pattern: pattern)
        cache[pattern] = made
        return made
    }
}
