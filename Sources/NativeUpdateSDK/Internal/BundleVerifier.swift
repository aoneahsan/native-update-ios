import CryptoKit
import Foundation
import Security

/// SHA-256 and RSA-SHA256 checks over the exact ZIP bytes (docs/protocol/CLIENT-PROTOCOL.md §2).
enum BundleVerifier {
    private static let bufferSize = 64 * 1024

    /// The file's SHA-256, streamed.
    static func sha256(of file: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: bufferSize), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return Data(hasher.finalize())
    }

    /// Lowercase hex SHA-256 of the file.
    static func sha256Hex(of file: URL) throws -> String {
        try sha256(of: file).map { String(format: "%02x", $0) }.joined()
    }

    /// True when `expected` (any case) equals the file's SHA-256.
    static func checksumMatches(_ file: URL, _ expected: String) -> Bool {
        let wanted = expected.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty, let actual = try? sha256Hex(of: file) else { return false }
        return actual == wanted
    }

    /// Verifies a base64 `SHA256withRSA` (PKCS#1 v1.5) signature of the file with an X.509 public key, given as PEM
    /// or bare base64. Any malformed input is a failed verification, never a throw.
    static func signatureValid(_ file: URL, signature: String, publicKey: String) -> Bool {
        guard let key = rsaKey(publicKey),
              let signatureData = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines),
                                       options: .ignoreUnknownCharacters),
              let digest = try? sha256(of: file) else {
            return false
        }
        return SecKeyVerifySignature(
            key, .rsaSignatureDigestPKCS1v15SHA256, digest as CFData, signatureData as CFData, nil
        )
    }

    /// The RSA public key from PEM or base64 X.509 SubjectPublicKeyInfo (or a bare PKCS#1 key).
    static func rsaKey(_ text: String) -> SecKey? {
        let body = text
            .replacingOccurrences(of: "-----BEGIN PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----END PUBLIC KEY-----", with: "")
            .components(separatedBy: .whitespacesAndNewlines).joined()
        guard let der = Data(base64Encoded: body) else { return nil }
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic
        ]
        return SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil)
    }
}
