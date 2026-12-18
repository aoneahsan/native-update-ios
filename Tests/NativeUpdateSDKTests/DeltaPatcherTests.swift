import Foundation
import XCTest
@testable import NativeUpdateSDK

/// NUDELTA/1 rebuilds: a wrong byte here installs a bundle nobody published, so every bound is tested.
final class DeltaPatcherTests: FileTestCase {
    private let base = Data("HEADER-old-body-FOOTER".utf8)
    private let target = Data("HEADER-new body!-FOOTER".utf8)

    private func copy(_ offset: Int, _ length: Int) -> [String: Any] { ["op": "copy", "offset": offset, "length": length] }
    private func literal(_ text: String) -> [String: Any] { ["op": "literal", "data": Data(text.utf8).base64EncodedString()] }
    private func good() -> [[String: Any]] { [copy(0, 7), literal("new body!"), copy(15, 7)] }

    private func patch(_ operations: [[String: Any]], baseChecksum: String? = nil, targetSize: Int? = nil) throws -> URL {
        let document: [String: Any] = [
            "format": "NUDELTA/1", "fromVersion": "1.0.0", "baseChecksum": baseChecksum ?? sha(base),
            "targetChecksum": sha(target), "targetSize": targetSize ?? target.count, "operations": operations
        ]
        return try file(UUID().uuidString, JSONSerialization.data(withJSONObject: document))
    }

    private func apply(
        _ patchFile: URL, from version: String = "1.0.0", maxBytes: Int64 = 1_000, out: URL? = nil
    ) throws -> Bool {
        try DeltaPatcher.apply(base: file("base", base), patch: patchFile, output: out ?? folder.appendingPathComponent("out"),
                               fromVersion: version, targetChecksum: sha(target), maxBytes: maxBytes)
    }

    func testRebuildsTheTargetFromCopiesAndLiterals() throws {
        let out = folder.appendingPathComponent("rebuilt")
        XCTAssertTrue(try apply(patch(good()), out: out))
        XCTAssertEqual(target, try Data(contentsOf: out))
    }

    func testRefusesACopyPastTheEndOfTheBase() throws {
        XCTAssertFalse(try apply(patch([copy(0, 7), literal("new body!"), copy(15, 99)])))
    }

    func testRefusesAPatchMadeForAnotherBase() throws {
        XCTAssertFalse(try apply(patch(good(), baseChecksum: sha(Data("other".utf8)))))
    }

    func testRefusesAWrongVersionOrAnOversizeTarget() throws {
        XCTAssertFalse(try apply(patch(good()), from: "0.9.0"))
        XCTAssertFalse(try apply(patch(good()), maxBytes: 10))
    }

    func testRefusesAResultThatIsNotTheTarget() throws {
        XCTAssertFalse(try apply(patch([copy(0, 7), literal("NEW body!"), copy(15, 7)])))
    }

    func testParsesTheServersPatchOffer() throws {
        var body: [String: Any] = [
            "available": true, "version": "1.1.0", "bundleId": "b1", "downloadUrl": "https://example.com/b1.zip",
            "checksum": sha(target),
            "delta": ["format": "NUDELTA/1", "fromVersion": "1.0.0", "patchUrl": "https://example.com/p.json",
                      "patchSize": 42, "patchChecksum": "ab", "targetChecksum": sha(target)]
        ]
        guard case .available(let info) = try UpdateClient.parseCheck(JSONSerialization.data(withJSONObject: body)) else {
            return XCTFail("not available")
        }
        XCTAssertEqual("1.0.0", info.delta?.fromVersion)
        XCTAssertEqual(42, info.delta?.patchSize)
        body["delta"] = NSNull()
        guard case .available(let plain) = try UpdateClient.parseCheck(JSONSerialization.data(withJSONObject: body)) else {
            return XCTFail("not available")
        }
        XCTAssertNil(plain.delta)
    }
}
