import Foundation
import XCTest
@testable import NativeUpdateSDK

/// The floor's version order (tests/version-order.test.ts), its attempt log, the answer it reads, the headers it sends,
/// the record it stores and the report bodies, against docs/protocol/CLIENT-PROTOCOL.md §6.
final class UpdateFloorWireTests: XCTestCase {
    static let t0: Int64 = 1_796_979_600_000 // 2026-12-11T09:00:00Z
    private let messageKeys: Set<String> = [
        "platform", "installId", "installedVersion", "installedVersionCode", "floorVersion", "floorVersionCode",
        "starts", "clientSdk", "pluginVersion"
    ]
    private let reportKeys: Set<String> = ["mode", "detectedAt", "os", "osVersion", "deviceModel", "networkType", "attempts"]

    func testOtaTagsOrderTheirCounterNumericallyPastNine() {
        XCTAssertEqual(1, Versions.compare("1.16.1-nu10", "1.16.1-nu9"))
        XCTAssertEqual(1, Versions.compare("1.16.1-nu2", "1.16.1-nu1"))
        XCTAssertEqual(0, Versions.compare("1.16.1-nu1", "1.16.1-nu1"))
    }

    func testAnOtaTagRanksBelowItsBaseAndAboveThePreviousBase() {
        XCTAssertEqual(-1, Versions.compare("1.16.1-nu5", "1.16.1"))
        XCTAssertEqual(1, Versions.compare("1.16.1-nu1", "1.16.0"))
        XCTAssertEqual(1, Versions.compare("1.17.0", "1.16.1-nu12"))
        XCTAssertEqual(1, Versions.compare("1.16.2-nu1", "1.16.1-nu40"))
    }

    func testPlainSemverOrderHolds() {
        XCTAssertEqual(1, Versions.compare("1.10.0", "1.9.0"))
        XCTAssertEqual(-1, Versions.compare("1.0.0-alpha", "1.0.0"))
        XCTAssertEqual(-1, Versions.compare("1.0.0-1", "1.0.0-alpha"))
        XCTAssertEqual(1, Versions.compare("1.0.0-alpha.1", "1.0.0-alpha"))
        XCTAssertEqual(0, Versions.compare("1.0.0+build.7", "1.0.0"))
        XCTAssertEqual(0, Versions.compare("1.0", "1.0.0"))
        XCTAssertEqual(1, Versions.compare("1.2.3.4", "1.2.3"))
        XCTAssertEqual(0, Versions.compare("v1.2.3", "1.2.3"))
    }

    func testTheLogKeepsTheNewestEntriesOnly() {
        var log: [FloorLogEntry] = []
        for index in 1...(FloorLog.limit + 5) { log = FloorLog.append(log, entry(Self.t0 + Int64(index))) }
        XCTAssertEqual(FloorLog.limit, log.count)
        XCTAssertEqual(Self.t0 + 6, log.first?.at)
    }

    func testSignedQueryStringsPathsAndTokensAreStrippedBeforeAMessageIsStored() {
        let message = "GET https://cdn.example.com/b.zip?X-Amz-Signature=abc123 failed at /var/mobile/Containers/x"
        XCTAssertEqual("GET https://cdn.example.com/b.zip failed at <path>", FloorLog.cleanDetail(message))
        XCTAssertEqual("key <redacted> refused", FloorLog.cleanDetail("key \(String(repeating: "a", count: 40)) refused"))
        XCTAssertEqual("GET https://cdn.example.com/b.zip", FloorLog.cleanDetail("GET https://user:pass@cdn.example.com/b.zip#x"))
        XCTAssertNil(FloorLog.cleanDetail(" \n "))
        XCTAssertEqual("BAD_CODE_", FloorLog.cleanCode("bad code!"))
        XCTAssertEqual("ERROR", FloorLog.errorCode(URLError(.timedOut)))
        XCTAssertEqual("CHECKSUM_ERROR", FloorLog.errorCode(NativeUpdateError(ErrorCodes.checksumError, "x")))
    }

    func testAStoredLogDropsMalformedEntries() {
        let raw: [Any] = [
            entry(Self.t0).toJson(),
            ["at": Self.t0, "step": "teleport", "result": "none"],
            ["at": -5, "step": "ota", "result": "none"],
            ["at": Self.t0, "step": "ota", "result": "applied", "start": -2, "durationMs": 2.6]
        ]
        let log = FloorLog.normalize(raw)
        XCTAssertEqual(2, log.count)
        XCTAssertEqual(0, log[1].start)
        XCTAssertEqual(3, log[1].durationMs)
    }

    func testANoContentAnswerOrAJsonNullFloorIsNoFloor() {
        let empty = FloorWire.parseAnswer(status: 204, body: nil, dateHeader: "Fri, 11 Dec 2026 09:00:00 GMT")
        XCTAssertTrue(isNoFloor(empty.read))
        XCTAssertEqual(Self.t0, empty.serverTime)
        XCTAssertTrue(isNoFloor(FloorWire.parseAnswer(status: 200, body: Data(#"{"floor":null}"#.utf8), dateHeader: nil).read))
    }

    func testTheFloorUnderDataIsReadAndServerTimeCorrectsTheClock() {
        let body = #"{"data":{"floor":{"minVersion":"1.16.0"},"serverTime":"2026-12-11T09:00:00.000Z"}}"#
        let outcome = FloorWire.parseAnswer(status: 200, body: Data(body.utf8), dateHeader: "Thu, 10 Dec 2026 09:00:00 GMT")
        guard case .ok(let floor) = outcome.read else { return XCTFail("not read") }
        XCTAssertEqual("1.16.0", (floor as? [String: Any])?["minVersion"] as? String)
        XCTAssertEqual(Self.t0, outcome.serverTime)
        let dated = FloorWire.parseAnswer(
            status: 200, body: Data(#"{"floor":null}"#.utf8), dateHeader: "Fri, 11 Dec 2026 09:00:00 GMT"
        )
        XCTAssertEqual(Self.t0, dated.serverTime)
    }

    func testAnyOtherAnswerIsAFailedReadThatClearsNothing() {
        for body in ["not json", "{}", "[]", "null", #"{"floor":null} extra"#, #"{"data":{"other":1}}"#] {
            let answer = FloorWire.parseAnswer(status: 200, body: Data(body.utf8), dateHeader: nil)
            guard case .failed(.invalid, _) = answer.read else {
                return XCTFail(body)
            }
        }
        let unavailable = FloorWire.parseAnswer(status: 503, body: Data("{}".utf8), dateHeader: nil)
        guard case .failed(.http, let status) = unavailable.read else {
            return XCTFail("503")
        }
        XCTAssertEqual(503, status)
        let failedDated = FloorWire.parseAnswer(
            status: 503, body: Data("{}".utf8), dateHeader: "Fri, 11 Dec 2026 09:00:00 GMT"
        )
        XCTAssertNil(failedDated.serverTime)
        guard case .failed(.invalid, _) = FloorWire.parseAnswer(status: 200, body: nil, dateHeader: nil).read else {
            return XCTFail("no body")
        }
    }

    func testOnlyTheFloorsOwnHeadersAreSent() {
        let wire = FloorWire.Wire(
            serverUrl: "https://api.example.com/api", apiKey: "key", installId: "install-1234",
            headers: ["x-platform": "ios", "Authorization": "Bearer x", "X-App-Version": "", "X-API-Key": "other",
                      "x-ios-bundle-id": "com.example.app"],
            allowLoopbackHttp: false
        )
        XCTAssertEqual([
            "Accept": "application/json", "Content-Type": "application/json", "X-Platform": "ios",
            "X-Ios-Bundle-Id": "com.example.app", "X-API-Key": "key", "X-Device-ID": "install-1234"
        ], FloorWire.headers(wire, json: true))
    }

    func testTheBaseMustBeHttpsWithoutAQueryAndSendsRetryOnlyWhenItMayWork() {
        XCTAssertEqual("https://api.example.com/api", FloorWire.base(" https://api.example.com/api/ ", allowLoopbackHttp: false))
        XCTAssertNil(FloorWire.base("http://api.example.com/api", allowLoopbackHttp: false))
        XCTAssertNil(FloorWire.base("https://api.example.com/api?x=1", allowLoopbackHttp: false))
        XCTAssertNil(FloorWire.base("http://127.0.0.1:8000/api", allowLoopbackHttp: false))
        XCTAssertEqual("http://127.0.0.1:8000/api", FloorWire.base("http://127.0.0.1:8000/api", allowLoopbackHttp: true))
        XCTAssertEqual(.delivered, FloorWire.sendResult(202))
        XCTAssertEqual(.retry, FloorWire.sendResult(408))
        XCTAssertEqual(.retry, FloorWire.sendResult(503))
        XCTAssertEqual(.refused, FloorWire.sendResult(422))
    }

    func testTheStoredRecordSurvivesARoundTripAndGarbageStartsFresh() throws {
        let episode = stuckEpisode()
        let ping: [String: Any] = ["platform": "ios", "installId": "install-1234", "installedVersion": "1.16.0"]
        let record = FloorRecord(installId: "install-1234", episode: episode,
                                 pendingRecovered: PendingRecovered(firstSeenAt: Self.t0, ping: ping))
        let text = try XCTUnwrap(String(bytes: JSONSerialization.data(withJSONObject: record.toJson()), encoding: .utf8))
        let read = FloorRecord.parse(text)
        XCTAssertEqual("install-1234", read.installId)
        XCTAssertEqual(episode, read.episode)
        XCTAssertEqual(Self.t0, read.pendingRecovered?.firstSeenAt)
        let fresh = FloorRecord.parse("{not json")
        XCTAssertNil(fresh.episode)
        XCTAssertTrue(Pattern.matches("^[A-Za-z0-9-]{8,64}$", fresh.installId))
        let badId = FloorRecord.parse(#"{"v":1,"installId":"short","episode":null,"pendingRecovered":{"firstSeenAt":1}}"#)
        XCTAssertNotEqual("short", badId.installId)
        XCTAssertNil(badId.pendingRecovered)
    }

    func testTheReportsCarryTheProtocolFieldsAndNothingPersonal() {
        let sender = FloorReport.Sender(platform: "ios", installId: "install-1234",
                                        installed: FloorInstalled(versionName: "1.15.2"), sdkName: "flutter", sdkVersion: "1.4.0")
        XCTAssertEqual(messageKeys, Set(FloorReport.recoveredPing(sender, stuckEpisode()).keys))
        let report = FloorReport.stuckReport(sender, stuckEpisode(),
                                             FloorReport.Device(os: "ios", osVersion: "16.7", model: "iPhone10,3\u{0}"),
                                             networkType: "wifi")
        XCTAssertEqual(messageKeys.union(reportKeys), Set(report.keys))
        XCTAssertEqual("2026-12-11T09:00:00.000Z", report["detectedAt"] as? String)
        XCTAssertEqual("iPhone10,3", report["deviceModel"] as? String)
        XCTAssertEqual(2, report["starts"] as? Int)
        XCTAssertTrue(report["installedVersionCode"] is NSNull)
        let attempt = (report["attempts"] as? [[String: Any]])?.first
        XCTAssertEqual(["type", "at", "durationMs", "result"], Set(attempt?.keys ?? [:].keys))
        let unknown = FloorReport.Sender(platform: "ios", installId: "install-1234", installed: FloorInstalled(versionName: nil),
                                         sdkName: "Not An SDK", sdkVersion: "1.4.0")
        let bare = FloorReport.recoveredPing(unknown, stuckEpisode())
        XCTAssertEqual("unknown", bare["installedVersion"] as? String)
        XCTAssertTrue(bare["clientSdk"] is NSNull)
    }

    private func isNoFloor(_ read: FloorRead) -> Bool {
        if case .ok(let value) = read { return value == nil }
        return false
    }

    private func entry(_ at: Int64) -> FloorLogEntry {
        FloorLogEntry(at: at, start: 0, step: .ota, result: .none, code: nil, durationMs: 5, detail: nil)
    }

    /// Detection at t0, then two counted cold starts, with one logged attempt.
    private func stuckEpisode() -> FloorEpisode {
        var episode = decide(nil, Self.t0).episode
        for hour in 1...2 { episode = decide(episode?.toJson(), Self.t0 + Int64(hour) * 3_600_000).episode }
        var result = episode!
        result.log = FloorLog.append(result.log, entry(Self.t0 + 1_000))
        return result
    }

    private func decide(_ stored: Any?, _ now: Int64) -> FloorDecision {
        FloorDecision.decide(FloorDecisionInput(platform: "ios", trigger: "cold-start", now: now,
                                                installed: FloorInstalled(versionName: "1.15.2"),
                                                read: .ok(["minVersion": "1.16.0"]), stored: stored))
    }
}
