import CryptoKit
import Foundation
import Security
import XCTest
import ZIPFoundation
@testable import NativeUpdateSDK

/// A fresh folder per test, removed afterwards.
class FileTestCase: XCTestCase {
    var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("nu-sdk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func file(_ name: String = UUID().uuidString, _ bytes: Data = Data()) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try bytes.write(to: url)
        return url
    }

    func zip(_ entries: [(String, String)]) throws -> URL {
        let url = folder.appendingPathComponent("\(UUID().uuidString).zip")
        let archive = try Archive(url: url, accessMode: .create)
        for (name, body) in entries {
            let data = Data(body.utf8)
            try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count)) { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
        return url
    }

    func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    func expectCode(_ code: String, _ block: () throws -> Void, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try block(), file: file, line: line) { error in
            XCTAssertEqual((error as? NativeUpdateError)?.code, code, file: file, line: line)
        }
    }
}

/// A throwaway RSA key pair, its public half as X.509 PEM.
struct TestKey {
    let privateKey: SecKey
    let pem: String

    init() throws {
        var error: Unmanaged<CFError>?
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2048]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error),
              let publicKey = SecKeyCopyPublicKey(key),
              let pkcs1 = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw error!.takeRetainedValue() as Error
        }
        // The X.509 SubjectPublicKeyInfo header for a 2048-bit RSA key, as servers and OpenSSL write it.
        let header = Data([0x30, 0x82, 0x01, 0x22, 0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01,
                           0x01, 0x01, 0x05, 0x00, 0x03, 0x82, 0x01, 0x0f, 0x00])
        privateKey = key
        pem = "-----BEGIN PUBLIC KEY-----\n" + (header + pkcs1).base64EncodedString(options: .lineLength64Characters)
            + "\n-----END PUBLIC KEY-----"
    }

    func sign(_ data: Data) throws -> String {
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256, data as CFData,
                                                    &error) as Data? else {
            throw error!.takeRetainedValue() as Error
        }
        return signature.base64EncodedString()
    }
}
