import Foundation

/// Where a floor applies. `web` never has one: a web app updates itself.
enum FloorPlatform: String {
    case android, ios, desktop, `extension`, web
}

/// What woke a decision. `waitElapsed` decides again from this run's last read, without a request.
enum FloorCheck: String {
    case coldStart = "cold-start"
    case resume
    case waitElapsed = "wait-elapsed"
}

/// One self-update path. iOS uses the OTA bundle and Update Now; the rest are read from logs.
enum FloorStep: String {
    case storeUpdate = "store-update"
    case ota
    case extensionUpdate = "extension-update"
    case desktopUpdate = "desktop-update"
    case updateNow = "update-now"
}

/// The floor as the client uses it, after the server's answer was checked.
struct FloorSettings: Equatable {
    var minVersion: String?
    var minVersionCode: Int64?
    var mode: FloorMode
    var firstRunWaitMinutes: Int
    var graceStarts: Int
    var extensionGraceDays: Int
    var storeUrl: String?

    func toJson() -> [String: Any] {
        [
            "minVersion": FloorValues.json(minVersion), "minVersionCode": FloorValues.json(minVersionCode),
            "mode": mode.rawValue, "firstRunWaitMinutes": firstRunWaitMinutes, "graceStarts": graceStarts,
            "extensionGraceDays": extensionGraceDays, "storeUrl": FloorValues.json(storeUrl)
        ]
    }
}

/// One entry of the episode's ring buffer of self-update attempts. `code` and `detail` are already cleaned.
struct FloorLogEntry: Equatable {
    var at: Int64
    var start: Int64
    var step: FloorStep
    var result: FloorStepResult
    var code: String?
    var durationMs: Int64
    var detail: String?

    func toJson() -> [String: Any] {
        var json: [String: Any] = [
            "at": at, "start": start, "step": step.rawValue, "result": result.rawValue, "durationMs": durationMs
        ]
        if let code { json["code"] = code }
        if let detail { json["detail"] = detail }
        return json
    }
}

/// What the device keeps while it is below a floor: `{floor, firstSeenAt, starts, log}` and the times around them.
struct FloorEpisode: Equatable {
    var floor: FloorSettings
    var firstSeenAt: Int64
    var starts: Int
    /// The latest time this episode has seen; time never runs backwards inside an episode.
    var lastSeenAt: Int64
    var reportSentAt: Int64?
    /// Set when the app relaunched itself to apply an OTA bundle, so that start is not counted.
    var selfReloadAt: Int64?
    var log: [FloorLogEntry]

    func toJson() -> [String: Any] {
        [
            "floor": floor.toJson(), "firstSeenAt": firstSeenAt, "starts": starts, "lastSeenAt": lastSeenAt,
            "reportSentAt": FloorValues.json(reportSentAt), "selfReloadAt": FloorValues.json(selfReloadAt),
            "log": log.map { $0.toJson() }
        ]
    }
}

/// The running build: the newer of the binary and the active OTA bundle decides.
struct FloorInstalled: Equatable {
    var versionName: String?
    var versionCode: Int64?
    var binaryVersion: String?
    var bundleVersion: String?
}

/// Why a floor read gave no answer.
enum FloorReadFailure { case offline, network, http, invalid, notConfigured }

/// This run's floor read. `ok` holds the server's raw `floor` value, checked by ``FloorDecision/decide(_:)``.
enum FloorRead {
    case ok(Any?)
    case failed(FloorReadFailure, status: Int? = nil)
}

/// Input of ``FloorDecision/decide(_:)``. `platform` and `trigger` are wire names (anything unknown reads as `web`
/// and `resume`); `now` is epoch ms, nil when the clock is unusable; `stored` is the stored episode, a JSON object or
/// anything else, and garbage is never a block.
struct FloorDecisionInput {
    var platform: String?
    var trigger: String?
    var now: Int64?
    var installed: FloorInstalled?
    var read: FloorRead?
    var stored: Any?
}
