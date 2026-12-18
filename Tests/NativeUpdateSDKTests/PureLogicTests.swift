import Foundation
import XCTest
@testable import NativeUpdateSDK

/// Logic whose mistakes are invisible on a device until they hurt: versions, response parsing, verification, unpacking.
final class PureLogicTests: FileTestCase {
    func testVersionsCompareNumerically() {
        XCTAssertTrue(Versions.isNewer("1.10.0", than: "1.9.0"))
        XCTAssertTrue(Versions.isNewer("2.0.0", than: "1.99.99"))
        XCTAssertFalse(Versions.isNewer("1.2.0", than: "1.2.0"))
        XCTAssertFalse(Versions.isNewer("1.2.0-beta", than: "1.2.0"))
        XCTAssertEqual(0, Versions.compare("1.2", "1.2.0"))
        XCTAssertFalse(Versions.isVersion("abc"))
        XCTAssertFalse(Versions.isNewer("not-a-version", than: "1.0.0"))
        XCTAssertFalse(Versions.isNewer("1.0.0", than: "abc"), "an unreadable current version never takes an update")
    }

    /// ISSUE-36: OTA tags `<version>-nu<N>`, in the order the plugin and the server's `version_compare` give them.
    func testALaterOtaTagOnTheSameVersionIsNewer() {
        XCTAssertTrue(Versions.isNewer("1.16.1-nu2", than: "1.16.1-nu1"))
        XCTAssertTrue(Versions.isNewer("1.16.1-nu10", than: "1.16.1-nu9"))
        XCTAssertTrue(Versions.isNewer("1.16.1-nu1", than: "1.16.0"))
        XCTAssertTrue(Versions.isNewer("1.16.1", than: "1.16.1-nu3"))
        XCTAssertFalse(Versions.isNewer("1.16.1-nu3", than: "1.16.1"))
        XCTAssertFalse(Versions.isNewer("1.16.1-nu1", than: "1.16.1-nu2"))
    }

    func testTheUpdateCheckNamesTheAppForItsIosRestriction() {
        let identity = ClientIdentity(apiKey: "nu_app_example", deviceId: "device-1", currentVersion: "1.0.0",
                                      appVersion: "1.0.0", iosHeaders: ["X-Ios-Bundle-Id": "com.example.app"],
                                      clientSdk: "ios", sdkVersion: "1.4.0", acceptPayload: "assets")
        let headers = UpdateClient.checkHeaders(identity)
        XCTAssertEqual("com.example.app", headers["X-Ios-Bundle-Id"])
        XCTAssertEqual("ios", headers["X-Platform"])
        XCTAssertEqual("ios", headers["X-Client-Sdk"])
        XCTAssertEqual("assets", headers["X-Accept-Payload"])
        XCTAssertNil(headers["X-Android-Package"])
    }

    func testParsesAnAvailableUpdate() throws {
        let body = #"{"available":true,"version":"1.4.0","bundleId":"b1","downloadUrl":"https://x/y","checksum":"ab","#
            + #""signature":"c2ln","signatureAlgorithm":"RSA-SHA256","payloadType":"assets","size":12,"mandatory":true,"#
            + #""releaseNotes":null,"minNativeVersion":null}"#
        guard case .available(let info) = try UpdateClient.parseCheck(Data(body.utf8)) else { return XCTFail("not available") }
        XCTAssertEqual("1.4.0", info.version)
        XCTAssertEqual("assets", info.payloadType)
        XCTAssertEqual(12, info.size)
        XCTAssertTrue(info.mandatory)
        XCTAssertNil(info.releaseNotes)
    }

    func testParsesTheNoUpdateShapes() throws {
        func parse(_ text: String) throws -> UpdateCheckResult { try UpdateClient.parseCheck(Data(text.utf8)) }
        XCTAssertEqual(.upToDate(message: "Already on latest version", code: nil),
                       try parse(#"{"available":false,"message":"Already on latest version"}"#))
        XCTAssertEqual(
            .nativeUpdateRequired(minNativeVersion: "2.0.0"),
            try parse(#"{"available":false,"minNativeVersion":"2.0.0"}"#)
        )
        XCTAssertEqual(.held(version: nil, message: nil), try parse(#"{"available":false,"held":true,"code":"BILLING_HOLD"}"#))
        XCTAssertEqual(.upToDate(message: nil, code: "PAYLOAD_NOT_SUPPORTED"),
                       try parse(#"{"available":false,"code":"PAYLOAD_NOT_SUPPORTED"}"#))
    }

    func testMalformedOrIncompleteResponsesAreErrorsNotUpdates() {
        expectCode(ErrorCodes.networkError) { _ = try UpdateClient.parseCheck(Data("<html>".utf8)) }
        expectCode(ErrorCodes.networkError) {
            _ = try UpdateClient.parseCheck(Data(#"{"available":true,"version":"1.0.0"}"#.utf8))
        }
    }

    func testChecksumAndSignatureVerifyTheExactBytes() throws {
        let zip = try file("bundle.zip", Data("payload".utf8))
        let key = try TestKey()
        let signature = try key.sign(Data("payload".utf8))
        XCTAssertTrue(BundleVerifier.checksumMatches(zip, try BundleVerifier.sha256Hex(of: zip).uppercased()))
        XCTAssertTrue(BundleVerifier.signatureValid(zip, signature: signature, publicKey: key.pem))

        let other = try TestKey()
        XCTAssertFalse(BundleVerifier.signatureValid(zip, signature: signature, publicKey: other.pem), "a foreign key")
        XCTAssertFalse(BundleVerifier.signatureValid(zip, signature: "not base64!", publicKey: key.pem), "garbage")

        try Data("payload!".utf8).write(to: zip)
        XCTAssertFalse(BundleVerifier.checksumMatches(zip, sha(Data("payload".utf8))), "one changed byte, checksum")
        XCTAssertFalse(
            BundleVerifier.signatureValid(zip, signature: signature, publicKey: key.pem), "one changed byte, signature"
        )
    }

    func testUnpacksANormalBundle() throws {
        let archive = try zip([("config/flags.json", "{}"), ("img/logo.svg", "<svg/>")])
        let out = folder.appendingPathComponent("out")
        try ZipExtractor.extract(archive, to: out, maxUncompressedBytes: 1_000_000)
        XCTAssertEqual("{}", try String(contentsOf: out.appendingPathComponent("config/flags.json"), encoding: .utf8))
    }

    func testRefusesZipSlipAndOversizeBundles() throws {
        let evil = try zip([("../evil.txt", "x")])
        let big = try zip([("big.bin", String(repeating: "x", count: 2_000))])
        expectCode(ErrorCodes.extractionError) {
            try ZipExtractor.extract(evil, to: self.folder.appendingPathComponent("a"), maxUncompressedBytes: 1_000)
        }
        expectCode(ErrorCodes.extractionError) {
            try ZipExtractor.extract(big, to: self.folder.appendingPathComponent("b"), maxUncompressedBytes: 1_000)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("evil.txt").path))
    }

    func testOnlyLoopbackMayUsePlainHttp() {
        XCTAssertTrue(NativeUpdateConfig.isLoopbackHttp("http://127.0.0.1:8765/api"))
        XCTAssertTrue(NativeUpdateConfig.isLoopbackHttp("http://localhost/api"))
        XCTAssertFalse(NativeUpdateConfig.isLoopbackHttp("http://127.0.0.1.evil.com/api"))
        XCTAssertFalse(NativeUpdateConfig.isLoopbackHttp("http://localhost.evil.com"))
        XCTAssertFalse(NativeUpdateConfig.isLoopbackHttp("http://10.0.0.2/api"))
        XCTAssertFalse(NativeUpdateConfig.isLoopbackHttp("https://127.0.0.1/api"))
        expectCode(ErrorCodes.insecureUrl) {
            _ = try NativeUpdateConfig.Builder(serverUrl: "http://example.com/api", apiKey: "nu_app_x", publicKey: "k").build()
        }
    }

    func testOnlyAssetsAndJsBundlesAreAccepted() {
        XCTAssertEqual(["assets"], NativeUpdate.acceptedPayloads("ios"))
        XCTAssertEqual(["assets"], NativeUpdate.acceptedPayloads("flutter"))
        XCTAssertEqual(["web_bundle"], NativeUpdate.acceptedPayloads("react-native"))
    }
}
