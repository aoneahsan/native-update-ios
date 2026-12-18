import Foundation
import XCTest
@testable import NativeUpdateSDK

/// The update floor's decision table (docs/protocol/CLIENT-PROTOCOL.md §6), row for row the plugin's
/// tests/update-floor-decide.test.ts and the Kotlin core's UpdateFloorDecisionTest, so every client decides alike.
final class UpdateFloorDecisionTests: XCTestCase {
    static let t0: Int64 = 1_796_979_600_000 // 2026-12-11T09:00:00Z
    static let minute: Int64 = 60_000
    static let day: Int64 = 86_400_000
    static let store = "https://apps.apple.com/app/id1234567890"

    private lazy var observe = wire()
    private lazy var blocking = wire { $0["mode"] = "block" }
    private let old = FloorInstalled(versionName: "1.15.2", versionCode: 15)
    private let updated = FloorInstalled(versionName: "1.16.0", versionCode: 16)
    private let t0 = UpdateFloorDecisionTests.t0
    private let minute = UpdateFloorDecisionTests.minute
    private let day = UpdateFloorDecisionTests.day

    func testRow01WebIsNeverBelowAFloor() {
        let result = decide(platform: "web", stored: episodeAfter(3))
        assertVerdict(result, .allow, .notApplicable)
        XCTAssertNil(result.episode)
        XCTAssertFalse(result.runLayer1)
    }

    func testRow02AFailedReadWithNothingStoredAllows() {
        assertVerdict(decide(read: .failed(.network)), .allow, .unreadable)
        XCTAssertEqual(.notConfigured, decide(read: .failed(.notConfigured)).reason)
    }

    func testRow03NoFloorAllows() {
        let result = decide(read: .ok(nil))
        assertVerdict(result, .allow, .noFloor)
        XCTAssertNil(result.episode)
    }

    func testRow04AtOrAboveAllowsAndStoresNothing() {
        let result = decide(installed: updated)
        assertVerdict(result, .allow, .atOrAbove)
        XCTAssertNil(result.episode)
    }

    func testRow05FirstDetectionStoresTheEpisodeStartsLayer1AndWaits() throws {
        let result = decide()
        assertVerdict(result, .wait, .detected)
        XCTAssertFalse(result.counted)
        XCTAssertTrue(result.runLayer1)
        XCTAssertFalse(result.sendReport)
        XCTAssertEqual(t0 + 10 * minute, result.waitUntil)
        XCTAssertEqual(3, result.startsLeft)
        let episode = try XCTUnwrap(result.episode)
        XCTAssertEqual(t0, episode.firstSeenAt)
        XCTAssertEqual(0, episode.starts)
        XCTAssertNil(episode.reportSentAt)
        XCTAssertTrue(episode.log.isEmpty)
    }

    func testRow05AZeroWaitShowsTheNoticeAndAResumeCanDetect() {
        XCTAssertEqual(.notice, decide(read: .ok(wire { $0["firstRunWaitMinutes"] = 0 })).verdict)
        let resumed = decide(trigger: "resume")
        XCTAssertEqual(.detected, resumed.reason)
        XCTAssertTrue(resumed.runLayer1)
        XCTAssertFalse(resumed.counted)
    }

    func testRow06AResumeInsideTheWaitKeepsWaitingAndCountsNothing() {
        let result = decide(trigger: "resume", stored: episodeAfter(0), now: t0 + 4 * minute)
        assertVerdict(result, .wait, .firstRunWait)
        XCTAssertFalse(result.counted)
        XCTAssertFalse(result.runLayer1)
        XCTAssertEqual(0, result.episode?.starts)
    }

    func testRow07WhenTheWaitRunsOutTheNoticeShowsThreeStartsLeft() {
        let result = decide(trigger: "wait-elapsed", stored: episodeAfter(0), now: t0 + 10 * minute)
        assertVerdict(result, .notice, .below)
        XCTAssertEqual(3, result.startsLeft)
        XCTAssertFalse(result.counted)
        XCTAssertFalse(result.runLayer1)
    }

    func testRow08EachLaterColdStartCountsRunsLayer1AndShowsWhatIsLeft() {
        let first = decide(stored: episodeAfter(0), now: later(1))
        XCTAssertEqual(.notice, first.verdict)
        XCTAssertTrue(first.counted)
        XCTAssertTrue(first.runLayer1)
        XCTAssertEqual(2, first.startsLeft)
        XCTAssertFalse(first.sendReport)
        let second = decide(stored: first.episode, now: later(2))
        XCTAssertEqual(.notice, second.verdict)
        XCTAssertEqual(1, second.startsLeft)
        XCTAssertFalse(second.required)
    }

    func testRow09TheThirdRestartInObserveModeReportsAndKeepsTheNotice() {
        let result = decide(stored: episodeAfter(2), now: later(3))
        assertVerdict(result, .notice, .required)
        XCTAssertTrue(result.required)
        XCTAssertEqual(0, result.startsLeft)
        XCTAssertTrue(result.sendReport)
        XCTAssertTrue(result.runLayer1)
    }

    func testRow10TheThirdRestartInBlockModeReportsAndBlocks() {
        let result = decide(read: .ok(blocking), stored: episodeAfter(2, blocking), now: later(3))
        XCTAssertEqual(.block, result.verdict)
        XCTAssertTrue(result.required)
        XCTAssertTrue(result.sendReport)
    }

    func testRow11AResumeAfterTheBlockKeepsBlockingCountsNothingAndDoesNotReportTwice() {
        var delivered = episodeAfter(3, blocking)
        delivered.reportSentAt = later(3)
        let result = decide(trigger: "resume", read: .ok(blocking), stored: delivered, now: later(4))
        XCTAssertEqual(.block, result.verdict)
        XCTAssertFalse(result.counted)
        XCTAssertFalse(result.runLayer1)
        XCTAssertFalse(result.sendReport)
        XCTAssertEqual(3, result.episode?.starts)
    }

    func testRow12AReportThatWasNotDeliveredIsSentAgainOnTheNextGoodRead() {
        XCTAssertTrue(decide(trigger: "resume", stored: episodeAfter(3), now: later(4)).sendReport)
    }

    func testRow13ReachingTheFloorClearsTheStateAndSendsOneRecoveredPing() {
        let stuck = episodeAfter(2)
        let result = decide(installed: updated, stored: stuck, now: later(5))
        assertVerdict(result, .allow, .recovered)
        XCTAssertNil(result.episode)
        XCTAssertEqual(stuck, result.recovered)
    }

    func testRow14AFloorRemovedOrLoweredUnderTheDeviceClearsTheStateWithoutAPing() {
        let removed = decide(read: .ok(nil), stored: episodeAfter(2), now: later(5))
        assertVerdict(removed, .allow, .floorLowered)
        XCTAssertNil(removed.episode)
        XCTAssertNil(removed.recovered)
        let under = wire { $0["minVersion"] = "1.15.0"; $0["minVersionCode"] = 15 }
        let lowered = decide(read: .ok(under), stored: episodeAfter(2), now: later(5))
        XCTAssertEqual(.floorLowered, lowered.reason)
        XCTAssertNil(lowered.episode)
        XCTAssertNil(lowered.recovered)
    }

    func testRow15ALoweredFloorStillAboveTheDeviceClearsTheStateAndStartsAgain() {
        let lower = wire { $0["minVersion"] = "1.15.9"; $0["minVersionCode"] = NSNull() }
        let result = decide(read: .ok(lower), stored: episodeAfter(2), now: later(5))
        assertVerdict(result, .wait, .detected)
        XCTAssertTrue(result.runLayer1)
        XCTAssertNil(result.recovered)
        XCTAssertEqual(later(5), result.episode?.firstSeenAt)
        XCTAssertEqual(0, result.episode?.starts)
    }

    func testRow16ARaisedFloorKeepsCountingAndSwitchingToBlockBlocksAtOnce() {
        let raised = wire { $0["minVersion"] = "1.17.0"; $0["minVersionCode"] = 17 }
        let result = decide(read: .ok(raised), stored: episodeAfter(1), now: later(2))
        XCTAssertEqual(.below, result.reason)
        XCTAssertTrue(result.counted)
        XCTAssertEqual(1, result.startsLeft)
        XCTAssertEqual("1.17.0", result.episode?.floor.minVersion)
        let nowBlocking = decide(trigger: "resume", read: .ok(blocking), stored: episodeAfter(3), now: later(4))
        XCTAssertEqual(.block, nowBlocking.verdict)
    }

    func testRow17AFailedReadLetsTheStoredStateStandInWithoutCountingOrSending() {
        let notice = decide(read: .failed(.offline), stored: episodeAfter(1), now: later(2))
        XCTAssertEqual(.notice, notice.verdict)
        XCTAssertFalse(notice.counted)
        XCTAssertFalse(notice.runLayer1)
        XCTAssertFalse(notice.sendReport)
        XCTAssertEqual(2, notice.startsLeft)
        let blocked = decide(read: .failed(.offline), stored: episodeAfter(3, blocking), now: later(4))
        XCTAssertEqual(.block, blocked.verdict)
        XCTAssertFalse(blocked.sendReport)
    }

    func testRow18AFailedReadAfterTheDeviceReachedItsStoredFloorStillRecovers() {
        let stuck = episodeAfter(1)
        let result = decide(read: .failed(.network), installed: updated, stored: stuck, now: later(2))
        assertVerdict(result, .allow, .recovered)
        XCTAssertNil(result.episode)
        XCTAssertEqual(stuck, result.recovered)
    }

    func testRow19TheColdStartRightAfterASelfUpdateReloadIsNotANewStart() {
        var marked = episodeAfter(1)
        marked.selfReloadAt = later(2)
        let reload = decide(stored: marked, now: later(2) + 30_000)
        XCTAssertFalse(reload.counted)
        XCTAssertFalse(reload.runLayer1)
        XCTAssertEqual(1, reload.episode?.starts)
        XCTAssertNil(reload.episode?.selfReloadAt)
        let realStart = decide(stored: marked, now: later(2) + 5 * minute)
        XCTAssertTrue(realStart.counted)
        XCTAssertEqual(2, realStart.episode?.starts)
    }

    func testRow20AnExtensionCountsDaysNotStarts() {
        func ext(_ trigger: String, _ stored: FloorEpisode?, _ now: Int64) -> FloorDecision {
            decide(platform: "extension", trigger: trigger, read: .ok(blocking), stored: stored, now: now)
        }
        let detection = ext("cold-start", nil, t0)
        XCTAssertEqual(7, detection.daysLeft)
        XCTAssertNil(detection.startsLeft)
        var episode = detection.episode
        for start in 1...5 { episode = ext("cold-start", episode, later(start)).episode }
        let dayThree = ext("resume", episode, t0 + 3 * day)
        XCTAssertEqual(.notice, dayThree.verdict)
        XCTAssertFalse(dayThree.required)
        XCTAssertEqual(4, dayThree.daysLeft)
        let daySeven = ext("resume", episode, t0 + 7 * day)
        XCTAssertEqual(.block, daySeven.verdict)
        XCTAssertTrue(daySeven.required)
        XCTAssertEqual(0, daySeven.daysLeft)
        XCTAssertTrue(daySeven.sendReport)
    }

    func testRow21ARunningVersionTheFloorCannotCompareAllowsAndKeepsTheStoredState() {
        let stuck = episodeAfter(1)
        let result = decide(installed: FloorInstalled(versionName: "debug"), stored: stuck, now: later(2))
        assertVerdict(result, .allow, .notComparable)
        XCTAssertFalse(result.counted)
        XCTAssertEqual(stuck, result.episode)
    }

    func testRow22AVersionCodeFloorHoldsABinaryAnOtaBundleCannotReplace() {
        let codeOnly = wire { $0["minVersion"] = NSNull(); $0["minVersionCode"] = 16 }
        let result = decide(read: .ok(codeOnly), installed: FloorInstalled(versionName: "1.17.0", versionCode: 15))
        XCTAssertEqual(.detected, result.reason)
    }

    func testRow23AnOtaTagSitsBelowItsBaseSoAFloorNamesTheTagToAcceptIt() {
        let tagged = FloorInstalled(versionName: "1.16.0-nu2", versionCode: 16)
        XCTAssertEqual(.detected, decide(installed: tagged).reason)
        XCTAssertEqual(.atOrAbove, decide(read: .ok(wire { $0["minVersion"] = "1.16.0-nu2" }), installed: tagged).reason)
    }

    func testAnIosDeviceWithoutAVersionCodeComparesByVersionOnly() {
        let ios = FloorInstalled(versionName: "1.15.2")
        XCTAssertEqual(.detected, decide(platform: "ios", installed: ios).reason)
        XCTAssertEqual(.atOrAbove, decide(platform: "ios", installed: FloorInstalled(versionName: "1.16.0")).reason)
    }

    func testAMalformedFloorIsNoFloor() {
        let floors: [Any] = [
            "1.16.0", [Any](), [String: Any](), ["minVersion": "latest"], ["minVersion": 12], ["minVersionCode": -3],
            ["minVersionCode": 1.5], ["minVersion": "1.16.0.0.1"], ["minVersion": "1.16.0-"],
            ["minVersion": "1." + String(repeating: "1", count: 64)], ["minVersionCode": "16a"], ["minVersionCode": 0],
            ["minVersionCode": 2_100_000_001], ["minVersion": true]
        ]
        for floor in floors { XCTAssertEqual(.noFloor, decide(read: .ok(floor)).reason, "\(floor)") }
    }

    func testOutOfRangeSettingsFallBackToTheDefaultsAndOnlyHttpsStoreLinksSurvive() {
        let garbage: [String: Any] = [
            "min_version": "1.16.0", "grace_starts": 0, "first_run_wait_minutes": -1, "extension_grace_days": 4000,
            "mode": "hard", "store_url": "javascript:alert(1)"
        ]
        XCTAssertEqual(settings("1.16.0", nil, store: nil), FloorDecision.normalizeFloor(garbage))
        XCTAssertNil(FloorDecision.normalizeFloor(wire { $0["storeUrl"] = "http://example.com/app" })?.storeUrl)
    }

    func testWrongTypesAndEdgesOfTheRanges() {
        let wrongTypes = wire {
            $0["graceStarts"] = "3"; $0["firstRunWaitMinutes"] = true; $0["extensionGraceDays"] = 2.5; $0["mode"] = 1
        }
        XCTAssertEqual(settings("1.16.0", 16), FloorDecision.normalizeFloor(wrongTypes))
        let edges = wire { $0["firstRunWaitMinutes"] = 1440; $0["graceStarts"] = 50; $0["extensionGraceDays"] = 365 }
        XCTAssertEqual(settings("1.16.0", 16, wait: 1440, grace: 50, days: 365), FloorDecision.normalizeFloor(edges))
        let pastEdges = wire { $0["firstRunWaitMinutes"] = 1441; $0["graceStarts"] = 51; $0["extensionGraceDays"] = 366 }
        XCTAssertEqual(settings("1.16.0", 16), FloorDecision.normalizeFloor(pastEdges))
        let digits = wire { $0["minVersion"] = " v1.16.0 "; $0["minVersionCode"] = "16" }
        XCTAssertEqual("v1.16.0", FloorDecision.normalizeFloor(digits)?.minVersion)
        XCTAssertEqual(16, FloorDecision.normalizeFloor(digits)?.minVersionCode)
    }

    func testAStoreLinkIsKeptInTheFormABrowserGivesIt() {
        func link(_ url: String) -> String? { FloorDecision.normalizeFloor(wire { $0["storeUrl"] = url })?.storeUrl }
        XCTAssertEqual("https://apps.apple.com/app/id1?l=en", link(" HTTPS://Apps.Apple.com/app/id1?l=en "))
        XCTAssertEqual("https://example.com/", link("https://example.com"))
        XCTAssertEqual("https://example.com/a", link("https://example.com:443/a"))
        XCTAssertNil(link("ftp://example.com/app.ipa"))
        XCTAssertNil(link("https://"))
        XCTAssertNil(link("not a url"))
    }

    func testAMalformedStoredEpisodeReadsAsNone() {
        let stored: [Any] = [
            "episode", 42, [String: Any](), ["floor": observe],
            ["floor": observe, "firstSeenAt": t0, "starts": -1],
            ["floor": [String: Any](), "firstSeenAt": t0, "starts": 1],
            ["floor": observe, "firstSeenAt": "T0", "starts": 1],
            ["floor": observe, "firstSeenAt": t0, "starts": 1.5]
        ]
        for value in stored {
            let result = decide(stored: value, now: later(1))
            XCTAssertEqual(.detected, result.reason, "\(value)")
            XCTAssertFalse(result.counted)
        }
    }

    func testTurningTheClockBackCannotExtendAnExtensionGrace() throws {
        var detection = try XCTUnwrap(decide(platform: "extension", read: .ok(blocking)).episode)
        detection.lastSeenAt = t0 + 7 * day
        let result = decide(platform: "extension", trigger: "resume", read: .ok(blocking), stored: detection, now: t0 + day)
        XCTAssertEqual(.block, result.verdict)
        XCTAssertEqual(0, result.daysLeft)
    }

    func testAnUnusableClockFallsBackToTheLastTimeSeenOrAllows() {
        XCTAssertEqual(later(1), decide(stored: episodeAfter(1), now: nil).episode?.lastSeenAt)
        XCTAssertEqual(later(1), decide(stored: episodeAfter(1), now: -1).episode?.lastSeenAt)
        assertVerdict(decide(now: nil), .allow, .unknownTime)
    }

    func testAResumeOrAnUnknownTriggerNeverCounts() {
        var episode = episodeAfter(1)
        for trigger in ["resume", "resume", "boot"] {
            episode = decide(trigger: trigger, stored: episode, now: later(3)).episode!
        }
        XCTAssertEqual(1, episode.starts)
    }

    func testAnUnknownPlatformOrAMissingReadIsTreatedSafely() {
        XCTAssertEqual(.notApplicable, decide(platform: "windows").reason)
        let missing = FloorDecisionInput(
            platform: "android", trigger: "cold-start", now: t0, installed: old, read: nil, stored: nil
        )
        XCTAssertEqual(.unreadable, FloorDecision.decide(missing).reason)
    }

    private func wire(_ edit: (inout [String: Any]) -> Void = { _ in }) -> [String: Any] {
        var floor: [String: Any] = [
            "minVersion": "1.16.0", "minVersionCode": 16, "mode": "observe", "firstRunWaitMinutes": 10,
            "graceStarts": 3, "extensionGraceDays": 7, "storeUrl": Self.store
        ]
        edit(&floor)
        return floor
    }

    private func settings(_ version: String?, _ code: Int64?, wait: Int = 10, grace: Int = 3, days: Int = 7,
                          store: String? = UpdateFloorDecisionTests.store) -> FloorSettings {
        FloorSettings(minVersion: version, minVersionCode: code, mode: .observe, firstRunWaitMinutes: wait,
                      graceStarts: grace, extensionGraceDays: days, storeUrl: store)
    }

    private func decide(platform: String = "android", trigger: String = "cold-start", read: FloorRead? = nil,
                        installed: FloorInstalled? = nil, stored: Any? = nil,
                        now: Int64? = UpdateFloorDecisionTests.t0) -> FloorDecision {
        FloorDecision.decide(FloorDecisionInput(platform: platform, trigger: trigger, now: now,
                                                installed: installed ?? old, read: read ?? .ok(observe), stored: stored))
    }

    /// Detection at t0, then `starts` counted cold starts one hour apart.
    private func episodeAfter(_ starts: Int, _ floor: [String: Any]? = nil) -> FloorEpisode {
        let floor = floor ?? observe
        var episode = decide(read: .ok(floor)).episode
        if starts > 0 {
            for index in 1...starts { episode = decide(read: .ok(floor), stored: episode, now: later(index)).episode }
        }
        return episode!
    }

    private func assertVerdict(_ result: FloorDecision, _ verdict: FloorVerdict, _ reason: FloorReason,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(verdict, result.verdict, file: file, line: line)
        XCTAssertEqual(reason, result.reason, file: file, line: line)
    }

    private func later(_ hours: Int) -> Int64 { t0 + Int64(hours) * 60 * minute }
}
