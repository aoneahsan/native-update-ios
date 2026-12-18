import Foundation

/// The stuck report and the recovered ping (docs/protocol/CLIENT-PROTOCOL.md §6, Reports), the same bodies as the
/// plugin's (src/update-floor/report.ts). No personal data: no name, account, device name or location. A value outside
/// the backend's limits is sent as null rather than refused as a whole.
enum FloorReport {
    private static let versionLike = "^[0-9A-Za-z.+_-]{1,32}$"
    private static let sdkName = "^[a-z0-9-]{1,24}$"
    private static let word = "^[A-Za-z0-9_.:-]{1,16}$"
    private static let maxStarts = 65_535
    private static let maxOs = 24
    private static let maxOsVersion = 32
    private static let maxModel = 64

    /// Who is sending. `sdkName` and `sdkVersion` are the wrapper's (`ios`, `flutter`, `react-native`).
    struct Sender {
        var platform: String
        var installId: String
        var installed: FloorInstalled
        var sdkName: String?
        var sdkVersion: String?
    }

    /// Model and OS only, never the device's own name.
    struct Device {
        var os: String?
        var osVersion: String?
        var model: String?
    }

    /// The stuck report, sent once the update is required: every attempt still in the ring buffer, oldest first, plus
    /// what a support person needs to see why self-update failed.
    static func stuckReport(_ sender: Sender, _ episode: FloorEpisode, _ device: Device, networkType: String?)
        -> [String: Any] {
        var body = message(sender, episode)
        body["mode"] = episode.floor.mode.rawValue
        body["detectedAt"] = iso(episode.firstSeenAt)
        body["os"] = FloorValues.json(text(device.os, maxOs))
        body["osVersion"] = FloorValues.json(text(device.osVersion, maxOsVersion))
        body["deviceModel"] = FloorValues.json(text(device.model, maxModel))
        body["networkType"] = FloorValues.json(networkType.flatMap { Pattern.matches(word, $0) ? $0 : nil })
        body["attempts"] = episode.log.map(attempt)
        return body
    }

    /// The one small ping after the device reaches its floor: the version it reached and the floor it was held to.
    static func recoveredPing(_ sender: Sender, _ episode: FloorEpisode) -> [String: Any] { message(sender, episode) }

    /// Epoch ms as `2026-12-11T09:00:00.000Z`.
    static func iso(_ time: Int64) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return formatter.string(from: Date(timeIntervalSince1970: Double(time) / 1000))
    }

    private static func message(_ sender: Sender, _ episode: FloorEpisode) -> [String: Any] {
        let code = sender.installed.versionCode
        return [
            "platform": sender.platform,
            "installId": sender.installId,
            "installedVersion": matching(sender.installed.versionName, versionLike) ?? code.map(String.init) ?? "unknown",
            "installedVersionCode": FloorValues.json(code),
            "floorVersion": FloorValues.json(matching(episode.floor.minVersion, versionLike)),
            "floorVersionCode": FloorValues.json(episode.floor.minVersionCode),
            "starts": min(episode.starts, maxStarts),
            "clientSdk": FloorValues.json(matching(sender.sdkName, sdkName)),
            "pluginVersion": FloorValues.json(matching(sender.sdkVersion, versionLike))
        ]
    }

    private static func attempt(_ entry: FloorLogEntry) -> [String: Any] {
        var json: [String: Any] = [
            "type": entry.step.rawValue, "at": iso(entry.at), "durationMs": entry.durationMs,
            "result": entry.result.rawValue
        ]
        if let code = entry.code { json["code"] = code }
        if let detail = entry.detail { json["message"] = detail }
        return json
    }

    /// A short printable string without control characters, or nil.
    private static func text(_ value: String?, _ max: Int) -> String? {
        guard let value else { return nil }
        var printable = String.UnicodeScalarView()
        for scalar in value.unicodeScalars where !(scalar.value <= 0x1F || scalar.value == 0x7F) { printable.append(scalar) }
        let trimmed = FloorValues.jsTrim(String(printable))
        let short = String(decoding: Array(trimmed.utf16.prefix(max)), as: UTF16.self)
        return short.isEmpty ? nil : short
    }

    private static func matching(_ value: String?, _ pattern: String) -> String? {
        value.flatMap { Pattern.matches(pattern, $0) ? $0 : nil }
    }
}
