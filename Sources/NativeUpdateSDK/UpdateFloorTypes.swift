import Foundation

/// What the app shows for the update floor (docs/protocol/CLIENT-PROTOCOL.md §6). The SDK draws nothing and has no
/// words of its own: the app renders the notice and the block from ``UpdateFloorStatus``.
public enum FloorVerdict: String, Sendable {
    /// Nothing to show.
    case allow
    /// Below the floor on its first run. Self-update has until ``UpdateFloorStatus/waitUntil``; then the notice shows.
    case wait
    /// Below the floor: a notice the person can dismiss until the next start.
    case notice
    /// The update is required in block mode: a full-screen block whose one action is Update Now. No close, no back.
    case block
}

/// Why the floor reached its verdict. Stable values for logs and tests, the same as the TypeScript client's.
public enum FloorReason: String, Sendable {
    case notApplicable = "not-applicable"
    case notConfigured = "not-configured"
    case notChecked = "not-checked"
    case notComparable = "not-comparable"
    case unknownTime = "unknown-time"
    case unreadable
    case noFloor = "no-floor"
    case atOrAbove = "at-or-above"
    case recovered
    case floorLowered = "floor-lowered"
    case detected
    case firstRunWait = "first-run-wait"
    case below
    case required
}

/// `observe` (the default) keeps the notice once the update is required; `block` shows the full-screen block.
public enum FloorMode: String, Sendable {
    case observe
    case block
}

/// What woke the floor check. Only a cold start is counted; a resume never is.
public enum FloorTrigger: Sendable {
    /// A new run of the app, after its first screen is drawn. Call it once per process.
    case coldStart
    /// The app came back to the foreground.
    case resume
}

/// How a self-update step or Update Now ended.
public enum FloorStepResult: String, Sendable {
    case started, applied, staged, opened, none, held, skipped, unsupported, failed
}

/// The floor's state for this run. `startsLeft` counts the cold starts left until the update is required (0 means
/// required now); `waitUntil` and `firstSeenAt` are epoch milliseconds.
public struct UpdateFloorStatus: Equatable, Sendable {
    public let verdict: FloorVerdict
    public let reason: FloorReason
    public let required: Bool
    public let startsLeft: Int?
    public let daysLeft: Int?
    /// The person dismissed the notice in this run; hide it until the next start.
    public let noticeDismissed: Bool
    public let mode: FloorMode?
    public let minVersion: String?
    public let minVersionCode: Int64?
    public let installedVersion: String?
    public let storeUrl: String?
    public let firstSeenAt: Int64?
    public let waitUntil: Int64?

    /// The status as the Flutter and React Native bridges send it: the same keys and values as the TypeScript client.
    public func toDictionary() -> [String: Any] {
        [
            "verdict": verdict.rawValue, "reason": reason.rawValue, "platform": "ios", "required": required,
            "startsLeft": FloorValues.json(startsLeft), "daysLeft": FloorValues.json(daysLeft),
            "noticeDismissed": noticeDismissed, "mode": FloorValues.json(mode?.rawValue),
            "minVersion": FloorValues.json(minVersion), "minVersionCode": FloorValues.json(minVersionCode),
            "installedVersion": FloorValues.json(installedVersion), "storeUrl": FloorValues.json(storeUrl),
            "firstSeenAt": FloorValues.json(firstSeenAt), "waitUntil": FloorValues.json(waitUntil)
        ]
    }

    func dismissed() -> UpdateFloorStatus {
        UpdateFloorStatus(verdict: verdict, reason: reason, required: required, startsLeft: startsLeft,
                          daysLeft: daysLeft, noticeDismissed: true, mode: mode, minVersion: minVersion,
                          minVersionCode: minVersionCode, installedVersion: installedVersion, storeUrl: storeUrl,
                          firstSeenAt: firstSeenAt, waitUntil: waitUntil)
    }

    /// A status with nothing to show.
    static func empty(_ reason: FloorReason) -> UpdateFloorStatus {
        UpdateFloorStatus(verdict: .allow, reason: reason, required: false, startsLeft: nil, daysLeft: nil,
                          noticeDismissed: false, mode: nil, minVersion: nil, minVersionCode: nil,
                          installedVersion: nil, storeUrl: nil, firstSeenAt: nil, waitUntil: nil)
    }
}

/// What Update Now did: ``FloorStepResult/opened`` when the store page or link opened, with a `code` for the details.
public struct UpdateFloorActionResult: Equatable, Sendable {
    public let result: FloorStepResult
    public let code: String?

    /// The result as the bridges send it, `{step, result, code?}` like the TypeScript client.
    public func toDictionary() -> [String: Any] {
        var map: [String: Any] = ["step": "update-now", "result": result.rawValue]
        if let code { map["code"] = code }
        return map
    }
}

/// Self-update while below the floor. iOS has no in-app store update, so the one step is `otaUpdate`: check for,
/// download and stage a signed bundle that the next cold start uses.
public struct UpdateFloorOptions: Sendable {
    public let otaUpdate: Bool

    public init(otaUpdate: Bool = true) { self.otaUpdate = otaUpdate }
}
