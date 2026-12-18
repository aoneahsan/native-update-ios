import Foundation

/// Error codes shared with every Native Update SDK (docs/protocol/CLIENT-PROTOCOL.md §7).
public enum ErrorCodes {
    public static let networkError = "NETWORK_ERROR"
    public static let downloadError = "DOWNLOAD_ERROR"
    public static let checksumError = "CHECKSUM_ERROR"
    public static let signatureError = "SIGNATURE_ERROR"
    public static let extractionError = "EXTRACTION_ERROR"
    public static let insecureUrl = "INSECURE_URL"
    public static let validationError = "VALIDATION_ERROR"
    public static let notInitialized = "NOT_INITIALIZED"
}

/// A failure the host app can act on. `code` is one of ``ErrorCodes``; the message never holds paths or keys.
public struct NativeUpdateError: Error, LocalizedError, Equatable {
    public let code: String
    public let message: String

    public init(_ code: String, _ message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? { message }
}
