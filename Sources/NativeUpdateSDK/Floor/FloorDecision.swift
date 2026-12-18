import Foundation

/// What the update floor shows for one check: the plugin's `decideFloor` (src/update-floor/decide.ts), rule for rule.
/// Pure: no I/O, no clock and no storage, so every row of the decision table is a unit test.
///
/// - A read that succeeded always decides. A stored episode stands in only when the read failed, and it is cleared
///   when the device meets the floor (with a recovered ping) or the floor is lowered or removed.
/// - Only a cold start counts, and only when the read succeeded. A resume, the end of the first run's wait and a start
///   right after the app relaunched itself for an OTA bundle never count.
/// - Garbage never blocks: a malformed floor is no floor, a malformed stored episode is none, and a version the floor
///   cannot compare allows.
/// - Time never runs backwards inside an episode, so turning the clock back cannot extend the grace.
struct FloorDecision {
    var verdict: FloorVerdict
    var reason: FloorReason
    /// The episode to store, or nil to clear it.
    var episode: FloorEpisode?
    /// The floor in force: the one read, or the stored one when the read failed.
    var floor: FloorSettings?
    var counted: Bool
    var runLayer1: Bool
    var sendReport: Bool
    /// The episode that ended because the device reached its floor: send the recovered ping for it.
    var recovered: FloorEpisode?
    /// When the first run's wait ends (epoch ms), while the verdict is `wait`.
    var waitUntil: Int64?
    var required: Bool
    var startsLeft: Int?
    var daysLeft: Int?

    /// The server's defaults, used when a setting is missing or out of range.
    static let defaultFirstRunWaitMinutes = 10
    static let defaultGraceStarts = 3
    static let defaultExtensionGraceDays = 7
    /// A cold start this soon after the app relaunched itself for an OTA bundle is the same run continuing.
    static let selfReloadWindowMs: Int64 = 2 * 60_000

    private static let minuteMs: Int64 = 60_000
    private static let dayMs: Int64 = 86_400_000
    private static let maxStarts = 100_000

    private enum Position { case below, atOrAbove, unknown }

    /// A device below its floor at time `t`: the episode to store and what this check did with it.
    private struct Outcome {
        var episode: FloorEpisode
        var platform: FloorPlatform
        var t: Int64
        var detected: Bool
        var counted: Bool
        var runLayer1: Bool
        var readOk: Bool
    }

    /// Decide one check. See the type notes for the rules.
    static func decide(_ input: FloorDecisionInput) -> FloorDecision {
        let platform = input.platform.flatMap(FloorPlatform.init(rawValue:)) ?? .web
        if platform == .web { return allow(.notApplicable, nil, nil) }

        let stored = normalizeEpisode(input.stored)
        let clock = FloorValues.timestamp(input.now)
        let t: Int64?
        if let clock { t = max(clock, stored?.lastSeenAt ?? clock) } else { t = stored?.lastSeenAt }
        guard let t else { return allow(.unknownTime, nil, nil) }

        let coldStart = (input.trigger.flatMap(FloorCheck.init(rawValue:)) ?? .resume) == .coldStart
        let installed = FloorInstalled(
            versionName: FloorVersions.floorVersion(input.installed?.versionName),
            versionCode: FloorVersions.floorVersionCode(input.installed?.versionCode)
        )
        let wire: Any?
        switch input.read ?? .failed(.invalid) {
        case .failed(let reason, _):
            return fromStored(reason, stored, installed, platform, t, coldStart)
        case .ok(let value):
            wire = value
        }

        let recovered = stored.flatMap { position(installed, $0.floor) == .atOrAbove ? $0 : nil }
        guard let floor = normalizeFloor(wire) else {
            if stored == nil { return allow(.noFloor, nil, nil) }
            if let recovered { return allow(.recovered, nil, nil, recovered) }
            return allow(.floorLowered, nil, nil)
        }

        switch position(installed, floor) {
        case .unknown:
            return allow(.notComparable, stored, floor)
        case .atOrAbove:
            if stored == nil { return allow(.atOrAbove, nil, floor) }
            if let recovered { return allow(.recovered, nil, floor, recovered) }
            return allow(.floorLowered, nil, floor)
        case .below:
            break
        }

        guard let stored, recovered == nil, !lowered(stored.floor, floor) else {
            let episode = FloorEpisode(floor: floor, firstSeenAt: t, starts: 0, lastSeenAt: t, reportSentAt: nil,
                                       selfReloadAt: nil, log: [])
            let outcome = Outcome(episode: episode, platform: platform, t: t, detected: true, counted: false,
                                  runLayer1: true, readOk: true)
            return below(outcome, recovered)
        }

        let sinceReload = stored.selfReloadAt.map { t - $0 }
        let continuesReload = sinceReload.map { $0 >= 0 && $0 <= selfReloadWindowMs } ?? false
        let counted = coldStart && !continuesReload
        var episode = stored
        episode.floor = floor
        episode.starts = counted ? min(stored.starts + 1, maxStarts) : stored.starts
        episode.lastSeenAt = t
        if coldStart { episode.selfReloadAt = nil }
        return below(Outcome(episode: episode, platform: platform, t: t, detected: false, counted: counted,
                             runLayer1: counted, readOk: true))
    }

    /// Check a floor from the server or from storage. Nil (no floor) when neither minimum is usable, so a malformed
    /// answer can never block anyone. Out-of-range settings take the defaults, an unknown mode observes, and a store
    /// link must be HTTPS.
    static func normalizeFloor(_ raw: Any?) -> FloorSettings? {
        guard let source = raw as? [String: Any] else { return nil }
        let minVersion = FloorVersions.floorVersion(FloorValues.field(source, "minVersion", "min_version"))
        let minVersionCode = FloorVersions.floorVersionCode(FloorValues.field(source, "minVersionCode", "min_version_code"))
        if minVersion == nil && minVersionCode == nil { return nil }
        return FloorSettings(
            minVersion: minVersion,
            minVersionCode: minVersionCode,
            mode: FloorValues.string(FloorValues.value(source, "mode")) == "block" ? .block : .observe,
            firstRunWaitMinutes: FloorValues.wholeNumber(
                FloorValues.field(source, "firstRunWaitMinutes", "first_run_wait_minutes"), min: 0, max: 1440,
                fallback: defaultFirstRunWaitMinutes),
            graceStarts: FloorValues.wholeNumber(
                FloorValues.field(source, "graceStarts", "grace_starts"), min: 1, max: 50, fallback: defaultGraceStarts),
            extensionGraceDays: FloorValues.wholeNumber(
                FloorValues.field(source, "extensionGraceDays", "extension_grace_days"), min: 1, max: 365,
                fallback: defaultExtensionGraceDays),
            storeUrl: FloorUrls.https(FloorValues.field(source, "storeUrl", "store_url"))
        )
    }

    /// Check a stored episode (a ``FloorEpisode`` or its JSON). Anything malformed reads as no episode.
    static func normalizeEpisode(_ raw: Any?) -> FloorEpisode? {
        let candidate: Any? = (raw as? FloorEpisode)?.toJson() ?? raw
        guard let source = candidate as? [String: Any],
              let floor = normalizeFloor(FloorValues.value(source, "floor")),
              let firstSeenAt = FloorValues.timestamp(FloorValues.value(source, "firstSeenAt")),
              let starts = FloorValues.number(FloorValues.value(source, "starts")),
              FloorValues.isInteger(starts), starts >= 0, starts <= Double(maxStarts) else {
            return nil
        }
        return FloorEpisode(
            floor: floor,
            firstSeenAt: firstSeenAt,
            starts: Int(starts),
            lastSeenAt: max(FloorValues.timestamp(FloorValues.value(source, "lastSeenAt")) ?? firstSeenAt, firstSeenAt),
            reportSentAt: FloorValues.timestamp(FloorValues.value(source, "reportSentAt")),
            selfReloadAt: FloorValues.timestamp(FloorValues.value(source, "selfReloadAt")),
            log: FloorLog.normalize(FloorValues.value(source, "log"))
        )
    }

    /// A failed read: the stored episode stands in, counts nothing and sends nothing.
    private static func fromStored(_ reason: FloorReadFailure, _ stored: FloorEpisode?, _ installed: FloorInstalled,
                                   _ platform: FloorPlatform, _ t: Int64, _ coldStart: Bool) -> FloorDecision {
        guard var stored else { return allow(reason == .notConfigured ? .notConfigured : .unreadable, nil, nil) }
        switch position(installed, stored.floor) {
        case .atOrAbove:
            return allow(.recovered, nil, nil, stored)
        case .unknown:
            return allow(.notComparable, stored, stored.floor)
        case .below:
            stored.lastSeenAt = t
            if coldStart { stored.selfReloadAt = nil }
            return below(Outcome(episode: stored, platform: platform, t: t, detected: false, counted: false,
                                 runLayer1: false, readOk: false))
        }
    }

    /// Below when any minimum the device can be compared on is higher than what it runs.
    private static func position(_ installed: FloorInstalled, _ floor: FloorSettings) -> Position {
        var compared = false
        if let minimum = floor.minVersion, let name = installed.versionName {
            compared = true
            if Versions.compare(name, minimum) < 0 { return .below }
        }
        if let minimum = floor.minVersionCode, let code = installed.versionCode {
            compared = true
            if code < minimum { return .below }
        }
        return compared ? .atOrAbove : .unknown
    }

    /// A minimum set in both floors went down.
    private static func lowered(_ previous: FloorSettings, _ next: FloorSettings) -> Bool {
        if let before = previous.minVersion, let after = next.minVersion, Versions.compare(after, before) < 0 { return true }
        if let before = previous.minVersionCode, let after = next.minVersionCode, after < before { return true }
        return false
    }

    private static func allow(_ reason: FloorReason, _ episode: FloorEpisode?, _ floor: FloorSettings?,
                              _ recovered: FloorEpisode? = nil) -> FloorDecision {
        FloorDecision(verdict: .allow, reason: reason, episode: episode, floor: floor, counted: false, runLayer1: false,
                      sendReport: false, recovered: recovered, waitUntil: nil, required: false, startsLeft: nil,
                      daysLeft: nil)
    }

    /// What a device below its floor shows: the first run's wait, the notice with what is left, or the block.
    private static func below(_ outcome: Outcome, _ recovered: FloorEpisode? = nil) -> FloorDecision {
        let episode = outcome.episode
        let floor = episode.floor
        let timeBased = outcome.platform == .extension
        let elapsed = outcome.t - episode.firstSeenAt
        let graceMs = Int64(floor.extensionGraceDays) * dayMs
        let required = timeBased ? elapsed >= graceMs : episode.starts >= floor.graceStarts
        let waitUntil = episode.firstSeenAt + Int64(floor.firstRunWaitMinutes) * minuteMs
        let waiting = !required && episode.starts == 0 && outcome.t < waitUntil
        let verdict: FloorVerdict = required ? (floor.mode == .block ? .block : .notice) : (waiting ? .wait : .notice)
        let reason: FloorReason = outcome.detected ? .detected : (required ? .required : (waiting ? .firstRunWait : .below))
        return FloorDecision(
            verdict: verdict, reason: reason, episode: episode, floor: floor, counted: outcome.counted,
            runLayer1: outcome.runLayer1, sendReport: outcome.readOk && required && episode.reportSentAt == nil,
            recovered: recovered, waitUntil: waiting ? waitUntil : nil, required: required,
            startsLeft: timeBased ? nil : max(0, floor.graceStarts - episode.starts),
            daysLeft: timeBased ? max(0, Int((Double(graceMs - elapsed) / Double(dayMs)).rounded(.up))) : nil
        )
    }
}

/// The store link a floor may carry.
enum FloorUrls {
    private static let maxLength = 2048

    /// An HTTPS link in the form a browser's `URL.href` gives it, or nil.
    static func https(_ value: Any?) -> String? {
        guard let text = FloorValues.string(value), text.utf16.count <= maxLength,
              let components = URLComponents(string: FloorValues.jsTrim(text)),
              components.scheme?.lowercased() == "https",
              let host = components.percentEncodedHost, !host.isEmpty else {
            return nil
        }
        var user = ""
        if let name = components.percentEncodedUser {
            user = name + (components.percentEncodedPassword.map { ":" + $0 } ?? "") + "@"
        }
        let port = components.port.map { $0 == 443 ? "" : ":\($0)" } ?? ""
        let path = components.percentEncodedPath.isEmpty ? "/" : normalizedPath(components.percentEncodedPath)
        let query = components.percentEncodedQuery.map { "?" + $0 } ?? ""
        let fragment = components.percentEncodedFragment.map { "#" + $0 } ?? ""
        return "https://\(user)\(host.lowercased())\(port)\(path)\(query)\(fragment)"
    }

    /// `.` and `..` segments resolved, as `java.net.URI.normalize()` and the browser do.
    private static func normalizedPath(_ path: String) -> String {
        var segments: [String] = []
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for (index, part) in parts.enumerated() {
            if part == "." { if index == parts.count - 1 { segments.append("") }; continue }
            if part == ".." {
                if segments.count > 1 { segments.removeLast() }
                if index == parts.count - 1 { segments.append("") }
                continue
            }
            segments.append(part)
        }
        let joined = segments.joined(separator: "/")
        return joined.hasPrefix("/") ? joined : "/" + joined
    }
}
